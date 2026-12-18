import 'dart:math';

import '../../data/models/im_channel_binding.dart';
import '../pacing_engine.dart';
import 'im_soft_line_breaks.dart';

class ImScheduledSegment {
  const ImScheduledSegment({
    required this.text,
    required this.wireText,
    required this.delay,
    required this.sequence,
  });

  final String text;

  /// Presentation for delivery only, never persisted over the original bubble.
  final String wireText;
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
    final parts = PacingEngine.splitReplyParts(rawReply);
    if (!useSplit) {
      // Keep the existing single-message trimming and fallback behavior, but
      // preserve paragraph/split boundaries separately for the wire.
      final group = parts.length > 1
          ? parts
          : [
              PacingReplyPart(
                trimmed,
                preserveLineBreaks:
                    parts.isNotEmpty && parts.first.preserveLineBreaks,
              ),
            ];
      final firstDelayMs = min(900, max(350, minIntervalMs ~/ 2));
      return [
        ImScheduledSegment(
          text: PacingEngine.joinForHistory(group),
          wireText: textForDelivery(binding.type, group),
          delay: Duration(milliseconds: firstDelayMs),
          sequence: 1,
        ),
      ];
    }

    if (parts.isEmpty) return const [];
    final capped = PacingEngine.groupParts(
      parts,
      maxBubbles: maxBubblesFor(binding.type),
    );
    final extraSlowdownMs = binding.type == ImChannelType.oneBotV11 ? 750 : 500;

    final scheduled = <ImScheduledSegment>[];
    for (var i = 0; i < capped.length; i++) {
      final group = capped[i];
      final seg = PacingEngine.joinForHistory(group);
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
        ImScheduledSegment(
          text: seg,
          wireText: textForDelivery(binding.type, group),
          delay: delay,
          sequence: i + 1,
        ),
      );
    }

    return scheduled;
  }

  /// QQ displays plain text, unlike the local Markdown assistant bubble.
  /// Normalize within each part, never after joining distinct parts.
  static String textForDelivery(
    ImChannelType type,
    List<PacingReplyPart> parts,
  ) {
    if (type == ImChannelType.wechatClawBot) {
      return PacingEngine.joinForHistory(parts);
    }
    final output = StringBuffer();
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      if (i > 0) output.write(part.separatorBefore);
      output.write(
        part.preserveLineBreaks
            ? part.text
            : normalizeImSoftLineBreaks(part.text),
      );
    }
    return output.toString();
  }
}
