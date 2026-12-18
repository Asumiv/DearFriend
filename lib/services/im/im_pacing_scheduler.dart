import 'dart:math';

import '../../data/models/im_channel_binding.dart';
import '../pacing_engine.dart';
import '../assistant_reply_text.dart';

class ImScheduledSegment {
  const ImScheduledSegment({
    required this.text,
    required this.delay,
    required this.sequence,
  });

  /// One canonical assistant output, used by both persistence and delivery.
  final String text;
  final Duration delay;

  /// 1-based sequence number (used as `msg_seq` on QQ Official passive replies).
  final int sequence;
}

/// Adapts [PacingEngine] humanized bubble splitting for external IM channels:
/// - Caps segment counts to channel limits (e.g. QQ Official Bot allows at most
///   4 passive replies per inbound `msg_id`) by merging overflow segments cleanly
///   without dropping any content.
/// - Slows inter-bubble intervals with subtle jitter to stay human-like and
///   avoid triggering anti-spam rate limits.
class ImPacingScheduler {
  static const int qqOfficialMaxPassiveReplies = 4;
  static const int oneBotDefaultMaxBubbles = 4;
  static const int wechatClawBotDefaultMaxBubbles = 4;

  static int maxBubblesFor(ImChannelType type) {
    return switch (type) {
      ImChannelType.qqOfficial => qqOfficialMaxPassiveReplies,
      ImChannelType.oneBotV11 => oneBotDefaultMaxBubbles,
      ImChannelType.wechatClawBot => wechatClawBotDefaultMaxBubbles,
    };
  }

  static List<ImScheduledSegment> planSegments(
    String rawReply, {
    required bool personaHumanizedPacing,
    required ImChannelBinding binding,
    int? pacingTarget,
    Random? random,
  }) {
    final trimmed = rawReply.trim();
    if (trimmed.isEmpty) return const [];

    final rng = random ?? Random();
    final minIntervalMs = binding.minReplyIntervalMs.clamp(
      ImChannelBinding.minAllowedReplyIntervalMs,
      ImChannelBinding.maxAllowedReplyIntervalMs,
    );

    final useSplit =
        binding.pacingMode == ImPacingMode.followPersona &&
        personaHumanizedPacing;
    final parts = AssistantReplyText.prepareParts(rawReply);
    if (parts.isEmpty) return const [];
    if (!useSplit) {
      final firstDelayMs = min(900, max(350, minIntervalMs ~/ 2));
      return [
        ImScheduledSegment(
          text: AssistantReplyText.joinParts(parts, preserveParagraphs: true),
          delay: Duration(milliseconds: firstDelayMs),
          sequence: 1,
        ),
      ];
    }

    final capped = PacingEngine.groupParts(
      parts,
      maxBubbles: min(pacingTarget ?? PacingEngine.maxBubbles, maxBubblesFor(binding.type)),
    );
    final extraSlowdownMs = binding.type == ImChannelType.oneBotV11 ? 750 : 500;

    final scheduled = <ImScheduledSegment>[];
    for (var i = 0; i < capped.length; i++) {
      final group = capped[i];
      final seg = AssistantReplyText.joinParts(group);
      final Duration delay;
      if (i == 0) {
        final baseMs = PacingEngine.computeTypingDelay(
          seg,
          index: 0,
        ).inMilliseconds;
        final jitterMs = rng.nextInt(220);
        delay = Duration(
          milliseconds: min(1150, max(400, baseMs + 160)) + jitterMs,
        );
      } else {
        final baseTypingMs = PacingEngine.computeTypingDelay(
          seg,
          index: i,
        ).inMilliseconds;
        final slowedMs = baseTypingMs + extraSlowdownMs;
        final upperBoundMs = max(minIntervalMs, 3400);
        final clampedMs = slowedMs.clamp(minIntervalMs, upperBoundMs);
        final jitterMs = rng.nextInt(420);
        delay = Duration(milliseconds: clampedMs + jitterMs);
      }

      scheduled.add(
        ImScheduledSegment(text: seg, delay: delay, sequence: i + 1),
      );
    }

    return scheduled;
  }
}
