import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/models/im_channel_binding.dart';
import '../pacing_engine.dart';
import 'im_pacing_scheduler.dart';
import 'im_channel_adapter.dart';
import 'onebot_v11_adapter.dart';
import 'qq_official_bot_adapter.dart';
import 'wechat_clawbot_adapter.dart';

typedef ImAdapterFactory = ImChannelAdapter Function(ImChannelBinding binding);

typedef ImInboundHandler = Future<void> Function(
  ImChannelBinding binding,
  ImChannelAdapter adapter,
  ImInboundMessage message,
);

typedef ImDelayFn = Future<void> Function(Duration duration);

typedef ImAutoDisableHandler = Future<void> Function(
  String channelId,
  String? reason,
);

/// Outcome of delivering a proactive check-in across bound external IM channels.
class ProactiveImDeliveryResult {
  const ProactiveImDeliveryResult({
    this.deliveredCount = 0,
    this.attemptedCount = 0,
    this.errors = const [],
  });

  final int deliveredCount;
  final int attemptedCount;
  final List<String> errors;
}

/// Manages lifecycle, status tracking, and per-persona serialized message
/// dispatch across all configured external IM channels.
class ImChannelManager {
  ImChannelManager({
    ImAdapterFactory? adapterFactory,
    ImDelayFn? delayFn,
    this.onInboundMessage,
    this.onStatusChanged,
    this.onChannelAutoDisabled,
  })  : _adapterFactory = adapterFactory ?? _defaultAdapterFactory,
        _delayFn = delayFn ?? Future<void>.delayed;

  final ImAdapterFactory _adapterFactory;
  final ImDelayFn _delayFn;
  ImInboundHandler? onInboundMessage;
  VoidCallback? onStatusChanged;
  ImAutoDisableHandler? onChannelAutoDisabled;

  final Map<String, _ManagedAdapter> _active = {};
  final Map<String, ImChannelRuntimeStatus> _statuses = {};
  final Map<String, Future<void>> _personaQueues = {};
  final Map<String, DateTime> _lastOutboundAt = {};
  Future<void> _syncChain = Future<void>.value();

  bool _disposed = false;

  static ImChannelAdapter _defaultAdapterFactory(ImChannelBinding binding) {
    return switch (binding.type) {
      ImChannelType.qqOfficial => QqOfficialBotAdapter(binding),
      ImChannelType.oneBotV11 => OneBotV11Adapter(binding),
      ImChannelType.wechatClawBot => WechatClawBotAdapter(binding),
    };
  }

  Map<String, ImChannelRuntimeStatus> get statuses =>
      Map.unmodifiable(_statuses);

  ImChannelRuntimeStatus statusFor(String channelId) {
    return _statuses[channelId] ?? ImChannelRuntimeStatus(channelId: channelId);
  }

  /// Clears any retained auto-disable error notice when the user manually
  /// edits or toggles a channel.
  void clearChannelError(String channelId) {
    final current = _statuses[channelId];
    if (current == null) return;
    _statuses[channelId] = current.copyWith(
      clearLastError: true,
      autoDisabled: false,
    );
  }

  int get onlineCount => _statuses.values.where((s) => s.isOnline).length;

  bool hasOnlineChannelForPersona(
    String personaId,
    List<ImChannelBinding> bindings,
  ) {
    return onlineChannelTypesForPersona(personaId, bindings).isNotEmpty;
  }

  Set<ImChannelType> onlineChannelTypesForPersona(
    String personaId,
    List<ImChannelBinding> bindings,
  ) {
    final types = <ImChannelType>{};
    for (final b in bindings) {
      if (b.personaId == personaId && b.enabled && statusFor(b.id).isOnline) {
        types.add(b.type);
      }
    }
    return types;
  }

  /// Synchronizes live adapters against the persisted list of [bindings].
  /// Serializes overlapping calls so a slow `dispose()` can never race with a
  /// concurrent sync and leak duplicate adapters.
  Future<void> syncBindings(List<ImChannelBinding> bindings) {
    final snapshot = List<ImChannelBinding>.from(bindings);
    final next = _syncChain.then((_) => _syncBindingsSerial(snapshot));
    _syncChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _syncBindingsSerial(List<ImChannelBinding> bindings) async {
    if (_disposed) return;

    final nextById = {for (final b in bindings) b.id: b};

    // 1. Stop adapters that were removed, disabled, or reconfigured.
    final toStop = <String>[];
    for (final entry in _active.entries) {
      final id = entry.key;
      final next = nextById[id];
      if (next == null ||
          !next.enabled ||
          _configFingerprint(next) != entry.value.fingerprint) {
        toStop.add(id);
      }
    }

    for (final id in toStop) {
      final managed = _active.remove(id);
      if (managed != null) {
        await managed.dispose();
      }
      if (!nextById.containsKey(id)) {
        _statuses.remove(id);
        _lastOutboundAt.remove(id);
      } else if (!(nextById[id]!.enabled)) {
        final prev = _statuses[id];
        final keepAutoError = prev?.autoDisabled == true;
        _statuses[id] = ImChannelRuntimeStatus(
          channelId: id,
          lastError: keepAutoError ? prev?.lastError : null,
          autoDisabled: keepAutoError,
          lastSeenSenderId: prev?.lastSeenSenderId,
          lastActiveAt: prev?.lastActiveAt,
        );
      }
    }

    // 2. Clean stale statuses for deleted channels and ensure disabled channels
    // have a default disconnected status.
    _statuses.removeWhere((id, _) => !nextById.containsKey(id));
    for (final binding in bindings) {
      _statuses.putIfAbsent(
        binding.id,
        () => ImChannelRuntimeStatus(channelId: binding.id),
      );
    }

    // 3. Start newly enabled or updated bindings.
    for (final binding in bindings) {
      if (!binding.enabled) continue;
      if (_active.containsKey(binding.id)) continue;

      final adapter = _adapterFactory(binding);
      final fingerprint = _configFingerprint(binding);

      late final StreamSubscription<ImChannelRuntimeStatus> statusSub;
      late final StreamSubscription<ImInboundMessage> inboundSub;

      var autoDisableNotified = false;
      statusSub = adapter.statusStream.listen((status) {
        if (_disposed) return;
        _statuses[binding.id] = status;
        onStatusChanged?.call();
        if (status.autoDisabled && !autoDisableNotified) {
          autoDisableNotified = true;
          final handler = onChannelAutoDisabled;
          if (handler != null) {
            unawaited(handler(binding.id, status.lastError));
          }
        }
      });

      inboundSub = adapter.inboundMessages.listen((msg) {
        if (_disposed) return;
        _enqueueInbound(binding, adapter, msg);
      });

      _active[binding.id] = _ManagedAdapter(
        binding: binding,
        adapter: adapter,
        fingerprint: fingerprint,
        statusSub: statusSub,
        inboundSub: inboundSub,
      );
      _statuses[binding.id] = adapter.currentStatus;
      unawaited(adapter.connect());
      _statuses[binding.id] = adapter.currentStatus;
    }

    onStatusChanged?.call();
  }

  void _enqueueInbound(
    ImChannelBinding binding,
    ImChannelAdapter adapter,
    ImInboundMessage message,
  ) {
    final handler = onInboundMessage;
    if (handler == null || _disposed) return;

    final personaId = binding.personaId;
    final prev = _personaQueues[personaId] ?? Future<void>.value();
    late final Future<void> next;
    next = prev.then((_) async {
      if (_disposed) return;
      try {
        await handler(binding, adapter, message);
      } catch (_) {
        // Handler errors are surfaced cleanly inside AppState / status.
      }
    }).whenComplete(() {
      if (identical(_personaQueues[personaId], next)) {
        _personaQueues.remove(personaId);
      }
    });
    _personaQueues[personaId] = next;
  }

  /// Sends a single text segment through [adapter] while respecting the
  /// channel's anti-risk minimum cooldown interval.
  Future<bool> sendThrottledSegment({
    required ImChannelBinding binding,
    required ImChannelAdapter adapter,
    required ImReplyTarget target,
    required String text,
    required int sequence,
    Duration plannedDelay = Duration.zero,
    Future<bool> Function()? maySend,
  }) async {
    if (_disposed) return false;

    var waitMs = plannedDelay.inMilliseconds;
    final lastSent = _lastOutboundAt[binding.id];
    if (lastSent != null) {
      final elapsedMs = DateTime.now().difference(lastSent).inMilliseconds;
      final neededCooldown = binding.minReplyIntervalMs - elapsedMs;
      if (neededCooldown > waitMs) {
        waitMs = neededCooldown;
      }
    }

    if (waitMs > 0) {
      await _delayFn(Duration(milliseconds: waitMs));
    }
    if (_disposed || (maySend != null && !await maySend())) return false;
    await adapter.sendText(target, text, sequence: sequence);
    _lastOutboundAt[binding.id] = DateTime.now();
    return true;
  }

  /// Sends proactive check-in segments to any enabled external IM channel bound
  /// to [personaId] (WeChat ClawBot, OneBot v11, and QQ Official Bot).
  ///
  /// QQ Official preserves the persona's bubbles unless the channel requests
  /// a single message to save proactive quota. For HTTP-based channels (WeChat
  /// ClawBot and QQ Official), sending is allowed even while the receive loop
  /// is still in `connecting` / `reconnecting` state.
  Future<ProactiveImDeliveryResult> sendProactiveSegmentsForPersona({
    required String personaId,
    required List<ImChannelBinding> bindings,
    required List<String> segments,
    List<List<PacingReplyPart>>? sourceParts,
    Future<bool> Function()? maySend,
  }) async {
    if (_disposed || segments.isEmpty) {
      return const ProactiveImDeliveryResult();
    }

    var delivered = 0;
    var attempted = 0;
    final errors = <String>[];

    for (final binding in bindings) {
      if (binding.personaId != personaId || !binding.enabled) continue;
      final managed = _active[binding.id];
      final status = statusFor(binding.id);
      if (managed == null) continue;

      final isHttpOutbound = binding.type == ImChannelType.wechatClawBot ||
          binding.type == ImChannelType.qqOfficial;
      final canSendNow = status.isOnline ||
          (isHttpOutbound &&
              (status.state == ImConnectionState.connecting ||
                  status.state == ImConnectionState.reconnecting));
      if (!canSendNow) {
        errors.add('${_channelLabel(binding)}：通道尚未连接');
        continue;
      }

      final target = _resolveProactiveTarget(binding, status);
      if (target == null) {
        errors.add('${_channelLabel(binding)}：尚未记录接收者 ID，请先在外部 IM 发一条消息或在通道里填写白名单');
        continue;
      }

      attempted++;
      final collapse = binding.type == ImChannelType.qqOfficial &&
          binding.pacingMode == ImPacingMode.singleMessage &&
          segments.length > 1;
      final List<String> toSend;
      if (binding.type == ImChannelType.wechatClawBot) {
        toSend = segments;
      } else {
        // The caller retains source pieces when it had to cap proactive
        // bubbles. Never normalize a string whose LFs already join bubbles.
        final partsBySegment = sourceParts ?? [
          for (final segment in segments)
            [PacingReplyPart(segment, separatorBefore: '\n')],
        ];
        if (collapse) {
          toSend = [ImPacingScheduler.textForDelivery(
            binding.type,
            [for (final group in partsBySegment) ...group],
          )];
        } else {
          toSend = [
            for (final group in partsBySegment)
              ImPacingScheduler.textForDelivery(binding.type, group),
          ];
        }
      }

      try {
        var sentAny = false;
        for (var i = 0; i < toSend.length; i++) {
          if (_disposed) break;
          final sent = await sendThrottledSegment(
            binding: binding,
            adapter: managed.adapter,
            target: target,
            text: toSend[i],
            maySend: maySend,
            sequence: i + 1,
            plannedDelay: i == 0
                ? Duration.zero
                : Duration(milliseconds: binding.minReplyIntervalMs),
          );
          if (!sent) break;
          sentAny = true;
        }
        if (sentAny) delivered++;
      } catch (e) {
        final safe = ImSecretSanitizer.redact(e, secrets: [binding.secret]);
        errors.add('${_channelLabel(binding)}：$safe');
      }
    }
    return ProactiveImDeliveryResult(
      deliveredCount: delivered,
      attemptedCount: attempted,
      errors: errors,
    );
  }

  String _channelLabel(ImChannelBinding binding) {
    final name = binding.displayName.trim();
    if (name.isNotEmpty) return name;
    return switch (binding.type) {
      ImChannelType.wechatClawBot => '微信 ClawBot',
      ImChannelType.oneBotV11 => 'OneBot QQ',
      ImChannelType.qqOfficial => 'QQ 官方机器人',
    };
  }

  ImReplyTarget? _resolveProactiveTarget(
    ImChannelBinding binding,
    ImChannelRuntimeStatus status,
  ) {
    final allowed = binding.allowedSenderIds;
    if (binding.type == ImChannelType.oneBotV11 && allowed.isEmpty) {
      return null;
    }

    bool isAllowed(String candidate) {
      if (candidate.isEmpty) return false;
      if (allowed.isEmpty) return true;
      return allowed.contains(candidate);
    }

    final persistedSender = binding.lastSenderId.trim();
    final seenSender = (status.lastSeenSenderId ?? '').trim();
    String senderId = '';
    if (isAllowed(persistedSender)) {
      senderId = persistedSender;
    } else if (isAllowed(seenSender)) {
      senderId = seenSender;
    } else if (allowed.isNotEmpty) {
      senderId = allowed.first;
    }
    if (senderId.isEmpty) return null;

    if (binding.type == ImChannelType.wechatClawBot) {
      final token = senderId == persistedSender
          ? binding.lastContextToken.trim()
          : '';
      // Pass null when not yet persisted so WechatClawBotAdapter can also
      // fall back to its in-memory `_contextTokens[senderId]` cache.
      return ImReplyTarget(
        senderId: senderId,
        contextToken: token.isNotEmpty ? token : null,
      );
    }

    return ImReplyTarget(senderId: senderId);
  }

  /// Runs a one-shot connection check without disturbing active adapters.
  Future<ImConnectionTestResult> testConnection(ImChannelBinding binding) async {
    final adapter = _adapterFactory(binding);
    try {
      return await adapter.testConnection();
    } finally {
      await adapter.dispose();
    }
  }

  String _configFingerprint(ImChannelBinding b) {
    return [
      b.personaId,
      b.type.storageKey,
      b.enabled,
      b.appId.trim(),
      b.normalizedEndpointUrl,
      b.secret.trim(),
      b.allowedSenderIdsRaw.trim(),
      b.sandbox,
      b.allowGroupAt,
    ].join('|');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final managedList = List.of(_active.values);
    _active.clear();
    for (final m in managedList) {
      await m.dispose();
    }
    _statuses.clear();
    _personaQueues.clear();
    _lastOutboundAt.clear();
  }
}

class _ManagedAdapter {
  _ManagedAdapter({
    required this.binding,
    required this.adapter,
    required this.fingerprint,
    required this.statusSub,
    required this.inboundSub,
  });

  final ImChannelBinding binding;
  final ImChannelAdapter adapter;
  final String fingerprint;
  final StreamSubscription<ImChannelRuntimeStatus> statusSub;
  final StreamSubscription<ImInboundMessage> inboundSub;

  Future<void> dispose() async {
    await statusSub.cancel();
    await inboundSub.cancel();
    await adapter.dispose();
  }
}
