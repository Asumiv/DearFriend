import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../../data/models/im_channel_binding.dart';
import '../../data/models/chat_message.dart';

typedef ImWebSocketConnector = Future<WebSocket> Function(
  String url, {
  Map<String, dynamic>? headers,
});

class ImAdapterException implements Exception {
  const ImAdapterException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode != null ? '[$statusCode] $message' : message;
}

class ImConnectionTestResult {
  const ImConnectionTestResult({
    required this.success,
    required this.message,
    this.accountLabel,
    this.latencyMs,
  });

  final bool success;
  final String message;
  final String? accountLabel;
  final int? latencyMs;
}

/// Identifies where an adapter should deliver a reply.
class ImReplyTarget {
  const ImReplyTarget({
    required this.senderId,
    this.groupId,
    this.replyToMessageId,
    this.contextToken,
  });

  final String senderId;
  final String? groupId;
  final String? replyToMessageId;

  /// Optional session routing token required by channels like WeChat ClawBot
  /// (iLink `context_token`).
  final String? contextToken;

  bool get isGroup => groupId != null && groupId!.isNotEmpty;
}

/// Normalized inbound message produced by any [ImChannelAdapter].
class ImInboundMessage {
  const ImInboundMessage({
    required this.channelId,
    required this.personaId,
    required this.channelType,
    required this.messageId,
    required this.text,
    required this.target,
    required this.receivedAt,
    this.imageUrls = const [],
  });

  final String channelId;
  final String personaId;
  final ImChannelType channelType;
  final String messageId;
  final String text;
  final ImReplyTarget target;
  final DateTime receivedAt;

  /// Optional remote image URLs attached to this inbound IM message.
  final List<String> imageUrls;

  bool get hasImages => imageUrls.isNotEmpty;

  // Only the normalized, validated direct adapter event certifies that a
  // historic QQ row didn't come from a group. Older bare tags stay ambiguous.
  String get historySource => target.groupId == null && target.senderId.trim().isNotEmpty
      ? switch (channelType) {
          ImChannelType.qqOfficial => 'qq_official_direct',
          ImChannelType.oneBotV11 => 'onebot_v11_direct',
          _ => channelType.messageSource,
        }
      : channelType.messageSource;

  QqGroupMember? get qqMember => !target.isGroup || channelType.isWechat ? null : (
    channelType: channelType.storageKey, channelId: channelId,
    groupId: target.groupId!, senderId: target.senderId,
  );
}

/// Unified contract for external IM channels (QQ Official, OneBot v11, and
/// WeChat ClawBot).
abstract class ImChannelAdapter {
  static const int defaultMaxConsecutiveFailures = 5;

  ImChannelBinding get binding;
  Stream<ImInboundMessage> get inboundMessages;
  Stream<ImChannelRuntimeStatus> get statusStream;
  ImChannelRuntimeStatus get currentStatus;

  Future<void> connect();
  Future<void> disconnect();
  Future<void> sendText(
    ImReplyTarget target,
    String text, {
    int sequence = 1,
  });
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping});
  Future<ImConnectionTestResult> testConnection();
  Future<void> dispose();
}

/// Ensures secrets/tokens never leak into UI status strings, errors, or logs.
class ImSecretSanitizer {
  static final RegExp _authHeaderPattern = RegExp(
    r'(?:Bearer|QQBot)\s+[A-Za-z0-9._\-]+',
    caseSensitive: false,
  );
  static final RegExp _tokenQueryPattern = RegExp(
    r'(access_token|clientSecret|appSecret|bot_token|token)=([^&\s"]+)',
    caseSensitive: false,
  );
  static final RegExp _jsonSecretPattern = RegExp(
    r'("(?:clientSecret|appSecret|bot_token|access_token|refresh_token|secret)"\s*:\s*")[^"]*(")',
    caseSensitive: false,
  );

  static String redact(Object error, {Iterable<String> secrets = const []}) {
    var text = error.toString();
    for (final raw in secrets) {
      final s = raw.trim();
      if (s.length >= 4) {
        text = text.replaceAll(s, '[REDACTED]');
      }
    }
    text = text.replaceAll(_authHeaderPattern, '[REDACTED_AUTH]');
    text = text.replaceAllMapped(
      _tokenQueryPattern,
      (m) => '${m.group(1)}=[REDACTED]',
    );
    text = text.replaceAllMapped(
      _jsonSecretPattern,
      (m) => '${m.group(1)}[REDACTED]${m.group(2)}',
    );
    return text;
  }
}

final math.Random _backoffJitterRandom = math.Random();

/// Computes an exponential backoff duration with ±15% random jitter to prevent
/// synchronized reconnect storms across multiple IM channels.
Duration computeBackoffDelay({
  required int attempt,
  required Duration baseDelay,
  Duration maxDelay = const Duration(seconds: 30),
  math.Random? random,
}) {
  final multiplier = math.pow(2, math.min(attempt.clamp(0, 10), 4)).toInt();
  final rawMs = math.min(
    maxDelay.inMilliseconds,
    baseDelay.inMilliseconds * multiplier,
  );
  if (rawMs <= 10) return Duration(milliseconds: rawMs);
  final rng = random ?? _backoffJitterRandom;
  final jitterFactor = 0.85 + rng.nextDouble() * 0.30; // [0.85, 1.15]
  final jitteredMs = (rawMs * jitterFactor).round().clamp(
    1,
    maxDelay.inMilliseconds,
  );
  return Duration(milliseconds: jitteredMs);
}

/// Bounded FIFO deduplicator for external message IDs backed by a single
/// insertion-ordered [Set] (`LinkedHashSet`) for O(1) eviction.
class BoundedIdCache {
  BoundedIdCache({this.maxEntries = 256});

  final int maxEntries;
  final Set<String> _seen = <String>{};

  /// Returns `true` if [id] was already seen; otherwise records it and returns
  /// `false`. Empty IDs are never deduplicated.
  bool checkAndRemember(String id) {
    final key = id.trim();
    if (key.isEmpty) return false;
    if (_seen.contains(key)) return true;
    _seen.add(key);
    if (_seen.length > maxEntries) {
      _seen.remove(_seen.first);
    }
    return false;
  }
}
