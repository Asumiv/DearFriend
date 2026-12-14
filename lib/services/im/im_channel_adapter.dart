import 'dart:async';
import 'dart:io';

import '../../data/models/im_channel_binding.dart';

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
    r'(access_token|clientSecret|appSecret|token)=([^&\s"]+)',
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
    return text;
  }
}

/// Bounded FIFO deduplicator for external message IDs.
class BoundedIdCache {
  BoundedIdCache({this.maxEntries = 256});

  final int maxEntries;
  final List<String> _order = <String>[];
  final Set<String> _seen = <String>{};

  /// Returns `true` if [id] was already seen; otherwise records it and returns
  /// `false`. Empty IDs are never deduplicated.
  bool checkAndRemember(String id) {
    final key = id.trim();
    if (key.isEmpty) return false;
    if (_seen.contains(key)) return true;
    _seen.add(key);
    _order.add(key);
    if (_order.length > maxEntries) {
      final evicted = _order.removeAt(0);
      _seen.remove(evicted);
    }
    return false;
  }
}
