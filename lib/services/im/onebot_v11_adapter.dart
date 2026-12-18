import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../data/models/im_channel_binding.dart';
import 'im_channel_adapter.dart';

/// Forward WebSocket client speaking the standard OneBot v11 protocol
/// (compatible with NapCatQQ and other OneBot v11 implementations).
class OneBotV11Adapter implements ImChannelAdapter {
  OneBotV11Adapter(
    this._binding, {
    ImWebSocketConnector? webSocketConnector,
    Duration initialReconnectDelay = const Duration(seconds: 2),
    this.maxConsecutiveFailures = ImChannelAdapter.defaultMaxConsecutiveFailures,
  })  : _wsConnector = webSocketConnector ?? WebSocket.connect,
        _reconnectDelay = initialReconnectDelay,
        _status = ImChannelRuntimeStatus(channelId: _binding.id);

  final ImChannelBinding _binding;
  final ImWebSocketConnector _wsConnector;
  final Duration _reconnectDelay;
  final int maxConsecutiveFailures;

  final _inboundController = StreamController<ImInboundMessage>.broadcast();
  final _statusController = StreamController<ImChannelRuntimeStatus>.broadcast();
  final _dedup = BoundedIdCache(maxEntries: 256);
  final Map<String, Completer<Map<String, dynamic>>> _pendingActions = {};

  ImChannelRuntimeStatus _status;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _reconnectTimer;

  bool _shouldRun = false;
  bool _disposed = false;
  int _connectEpoch = 0;
  int _reconnectAttempt = 0;
  int _consecutiveFailures = 0;
  bool _receivedValidFrameOnSocket = false;
  int _echoSeq = 0;
  String? _selfId;

  static final RegExp _cqTagPattern = RegExp(r'\[CQ:[^\]]+\]');

  @override
  ImChannelBinding get binding => _binding;

  @override
  Stream<ImInboundMessage> get inboundMessages => _inboundController.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => _statusController.stream;

  @override
  ImChannelRuntimeStatus get currentStatus => _status;

  String _sanitize(Object err) =>
      ImSecretSanitizer.redact(err, secrets: [_binding.secret]);

  void _emitStatus(ImChannelRuntimeStatus next) {
    _status = next;
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  Map<String, dynamic>? _buildHeaders() {
    final token = _binding.secret.trim();
    if (token.isEmpty) return null;
    return {'Authorization': 'Bearer $token'};
  }

  /// Extracts clean plain text from either a OneBot v11 message segment array
  /// (`List<Map>`) or a legacy CQ-code string.
  static String extractPlainText({
    dynamic rawMessage,
    dynamic fallbackRaw,
  }) {
    if (rawMessage is List) {
      final buf = StringBuffer();
      for (final seg in rawMessage) {
        if (seg is Map && seg['type']?.toString() == 'text') {
          final data = seg['data'];
          if (data is Map && data['text'] != null) {
            buf.write(data['text'].toString());
          }
        }
      }
      return buf.toString().trim();
    }

    final rawStr = (rawMessage is String && rawMessage.isNotEmpty)
        ? rawMessage
        : (fallbackRaw is String ? fallbackRaw : '');
    if (rawStr.isEmpty) return '';

    final stripped = rawStr.replaceAll(_cqTagPattern, '');
    return stripped
        .replaceAll('&#91;', '[')
        .replaceAll('&#93;', ']')
        .replaceAll('&#44;', ',')
        .replaceAll('&amp;', '&')
        .trim();
  }

  static final RegExp _cqImageUrlPattern = RegExp(
    r'\[CQ:image,[^\]]*?\burl=([^,\]]+)',
    caseSensitive: false,
  );

  /// Extracts safe HTTP(S) image URLs from OneBot v11 message segments or
  /// legacy `[CQ:image,...]` tags.
  static List<String> extractImageUrls({
    dynamic rawMessage,
    dynamic fallbackRaw,
  }) {
    final urls = <String>[];
    void addIfHttp(String? raw) {
      if (raw == null) return;
      final unescaped = raw
          .trim()
          .replaceAll('&amp;', '&')
          .replaceAll('&#44;', ',')
          .replaceAll('&#91;', '[')
          .replaceAll('&#93;', ']');
      final uri = Uri.tryParse(unescaped);
      if (uri == null || !uri.hasAuthority) return;
      final scheme = uri.scheme.toLowerCase();
      if ((scheme == 'https' || scheme == 'http') && !urls.contains(unescaped)) {
        urls.add(unescaped);
      }
    }

    if (rawMessage is List) {
      for (final seg in rawMessage) {
        if (seg is Map && seg['type']?.toString() == 'image') {
          final data = seg['data'];
          if (data is Map) {
            addIfHttp(data['url']?.toString() ?? data['file']?.toString());
          }
        }
      }
      return urls;
    }

    final rawStr = (rawMessage is String && rawMessage.isNotEmpty)
        ? rawMessage
        : (fallbackRaw is String ? fallbackRaw : '');
    if (rawStr.isEmpty) return const [];
    for (final m in _cqImageUrlPattern.allMatches(rawStr)) {
      addIfHttp(m.group(1));
    }
    return urls;
  }

  /// Checks whether a group message explicitly `@` mentions [selfId].
  static bool isMentioningSelf({
    dynamic rawMessage,
    dynamic fallbackRaw,
    required String selfId,
  }) {
    final normalizedSelf = selfId.trim();
    if (normalizedSelf.isEmpty) return false;

    if (rawMessage is List) {
      for (final seg in rawMessage) {
        if (seg is Map && seg['type']?.toString() == 'at') {
          final data = seg['data'];
          final qq = data is Map ? data['qq']?.toString().trim() : null;
          if (qq == normalizedSelf) return true;
        }
      }
      return false;
    }

    final rawStr = (rawMessage is String && rawMessage.isNotEmpty)
        ? rawMessage
        : (fallbackRaw is String ? fallbackRaw : '');
    return rawStr.contains('[CQ:at,qq=$normalizedSelf]');
  }

  @override
  Future<void> connect() async {
    if (_disposed) return;
    _shouldRun = true;
    _reconnectAttempt = 0;
    _consecutiveFailures = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _openConnection();
  }

  Future<void> _openConnection() async {
    if (!_shouldRun || _disposed) return;
    final epoch = ++_connectEpoch;
    await _closeSocketOnly();
    if (epoch != _connectEpoch || !_shouldRun || _disposed) return;

    if (!_binding.isValidEndpointUrl) {
      _shouldRun = false;
      _emitStatus(
        _status.copyWith(
          state: ImConnectionState.error,
          lastError: 'WebSocket 地址无效，请以 ws:// 或 wss:// 开头',
          autoDisabled: true,
        ),
      );
      return;
    }

    _emitStatus(
      _status.copyWith(
        state: _reconnectAttempt > 0
            ? ImConnectionState.reconnecting
            : ImConnectionState.connecting,
        clearLastError: true,
        autoDisabled: false,
      ),
    );

    try {
      final ws = await _wsConnector(
        _binding.normalizedEndpointUrl,
        headers: _buildHeaders(),
      ).timeout(const Duration(seconds: 12));

      if (epoch != _connectEpoch || !_shouldRun || _disposed) {
        await ws.close();
        return;
      }

      ws.pingInterval = const Duration(seconds: 25);
      _socket = ws;
      _receivedValidFrameOnSocket = false;
      _reconnectAttempt = 0;

      _socketSub = ws.listen(
        _handleFrame,
        onError: (Object err) {
          if (epoch != _connectEpoch) return;
          _handleSocketClosed(errorMessage: _sanitize(err));
        },
        onDone: () {
          if (epoch != _connectEpoch) return;
          _handleSocketClosed();
        },
        cancelOnError: true,
      );

      _emitStatus(
        _status.copyWith(
          state: ImConnectionState.connected,
          clearLastError: true,
          autoDisabled: false,
        ),
      );

      // Query login info opportunistically for friendly UI status display.
      unawaited(_fetchLoginInfoBestEffort());
    } catch (e) {
      if (epoch != _connectEpoch || !_shouldRun || _disposed) return;
      _recordFailureAndMaybeReconnect(_sanitize(e));
    }
  }

  void _recordFailureAndMaybeReconnect(String sanitized) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      _shouldRun = false;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _emitStatus(
        _status.copyWith(
          state: ImConnectionState.error,
          lastError:
              '连续连接失败 $maxConsecutiveFailures 次，已自动关闭：$sanitized',
          autoDisabled: true,
        ),
      );
      return;
    }
    _emitStatus(
      _status.copyWith(
        state: ImConnectionState.error,
        lastError:
            '$sanitized（重试 $_consecutiveFailures/$maxConsecutiveFailures）',
        autoDisabled: false,
      ),
    );
    _scheduleReconnect();
  }

  Future<void> _fetchLoginInfoBestEffort() async {
    try {
      final resp = await _callAction('get_login_info', const {});
      final data = resp['data'];
      if (data is Map) {
        final uid = data['user_id']?.toString().trim() ?? '';
        final nick = data['nickname']?.toString().trim() ?? '';
        if (uid.isNotEmpty) _selfId = uid;
        final label = nick.isNotEmpty && uid.isNotEmpty
            ? '$nick ($uid)'
            : (nick.isNotEmpty ? nick : uid);
        if (label.isNotEmpty && _status.isOnline) {
          _emitStatus(_status.copyWith(accountLabel: label));
        }
      }
    } catch (_) {
      // Some lightweight proxies omit get_login_info; keep connection alive.
    }
  }

  void _handleFrame(dynamic raw) {
    if (_disposed || !_shouldRun) return;
    if (raw is! String) return;

    Map<String, dynamic> packet;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      packet = decoded;
    } catch (_) {
      return;
    }

    _receivedValidFrameOnSocket = true;
    _consecutiveFailures = 0;

    // 1. Action response matching a pending echo ID.
    final echo = packet['echo']?.toString();
    if (echo != null && _pendingActions.containsKey(echo)) {
      final completer = _pendingActions.remove(echo)!;
      if (!completer.isCompleted) {
        completer.complete(packet);
      }
      return;
    }

    // 2. Capture self_id from meta_event or message packets.
    final packetSelfId = packet['self_id']?.toString().trim();
    if (packetSelfId != null && packetSelfId.isNotEmpty) {
      _selfId = packetSelfId;
    }

    // 3. Inbound message events.
    if (packet['post_type']?.toString() != 'message') return;

    final messageType = packet['message_type']?.toString() ?? '';
    final isPrivate = messageType == 'private';
    final isGroup = messageType == 'group';
    if (!isPrivate && !(isGroup && _binding.allowGroupAt)) {
      return;
    }

    final senderId = packet['user_id']?.toString().trim() ?? '';
    if (senderId.isEmpty) return;
    if (_selfId != null && senderId == _selfId) return;

    final msgId = packet['message_id']?.toString().trim() ?? '';
    if (_dedup.checkAndRemember(msgId)) return;

    final groupId = isGroup ? (packet['group_id']?.toString().trim() ?? '') : null;
    if (isGroup) {
      if (groupId!.isEmpty) return;
      final self = _selfId ?? packetSelfId ?? '';
      if (!isMentioningSelf(
        rawMessage: packet['message'],
        fallbackRaw: packet['raw_message'],
        selfId: self,
      )) {
        return;
      }
    }

    final now = DateTime.now();
    _emitStatus(
      _status.copyWith(
        lastSeenSenderId: senderId,
        lastActiveAt: now,
      ),
    );

    // Safety guard: OneBot v11 personal QQ requires an explicit whitelist so
    // strangers/friends cannot accidentally trigger LLM replies or risk bans.
    final allowed = _binding.allowedSenderIds;
    if (allowed.isEmpty) return;
    final senderAllowed = allowed.contains(senderId) ||
        (groupId != null && groupId.isNotEmpty && allowed.contains(groupId));
    if (!senderAllowed) return;

    final text = extractPlainText(
      rawMessage: packet['message'],
      fallbackRaw: packet['raw_message'],
    );
    final imageUrls = extractImageUrls(
      rawMessage: packet['message'],
      fallbackRaw: packet['raw_message'],
    );
    if (text.isEmpty && imageUrls.isEmpty) return;

    if (!_inboundController.isClosed) {
      _inboundController.add(
        ImInboundMessage(
          channelId: _binding.id,
          personaId: _binding.personaId,
          channelType: ImChannelType.oneBotV11,
          messageId: msgId,
          text: text,
          imageUrls: imageUrls,
          target: ImReplyTarget(
            senderId: senderId,
            groupId: groupId,
            replyToMessageId: msgId,
          ),
          receivedAt: now,
        ),
      );
    }
  }

  Future<Map<String, dynamic>> _callAction(
    String action,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final ws = _socket;
    if (ws == null || ws.readyState != WebSocket.open) {
      throw const ImAdapterException('OneBot WebSocket 尚未连接');
    }

    final echo = 'df_${++_echoSeq}_${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Map<String, dynamic>>();
    _pendingActions[echo] = completer;

    try {
      ws.add(
        jsonEncode({
          'action': action,
          'params': params,
          'echo': echo,
        }),
      );
      final resp = await completer.future.timeout(timeout);
      final status = resp['status']?.toString().toLowerCase();
      final retcode = (resp['retcode'] as num?)?.toInt();
      if ((status != null && status != 'ok' && status != 'async') ||
          (retcode != null && retcode != 0)) {
        final msg =
            resp['wording']?.toString() ?? resp['message']?.toString() ?? '调用失败';
        throw ImAdapterException(
          'OneBot 接口错误（retcode=$retcode）：${_sanitize(msg)}',
        );
      }
      return resp;
    } on TimeoutException {
      _pendingActions.remove(echo);
      throw ImAdapterException('OneBot 请求超时（$action）');
    } catch (e) {
      _pendingActions.remove(echo);
      if (e is ImAdapterException) rethrow;
      throw ImAdapterException('OneBot 请求失败：${_sanitize(e)}');
    }
  }

  @override
  Future<void> sendText(
    ImReplyTarget target,
    String text, {
    int sequence = 1,
  }) async {
    // The assistant output is already prepared. Trim only for the empty
    // check: leading indentation can be part of a code block.
    if (text.trim().isEmpty) return;

    final segments = [
      {
        'type': 'text',
        'data': {'text': text},
      },
    ];

    if (target.isGroup) {
      final groupId = int.tryParse(target.groupId!) ?? target.groupId!;
      await _callAction('send_group_msg', {
        'group_id': groupId,
        'message': segments,
      });
    } else {
      final userId = int.tryParse(target.senderId) ?? target.senderId;
      await _callAction('send_private_msg', {
        'user_id': userId,
        'message': segments,
      });
    }

    _emitStatus(_status.copyWith(lastActiveAt: DateTime.now()));
  }

  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {
    // Standard OneBot v11 has no portable typing indicator action.
  }

  @override
  Future<ImConnectionTestResult> testConnection() async {
    final sw = Stopwatch()..start();
    if (!_binding.isValidEndpointUrl) {
      return const ImConnectionTestResult(
        success: false,
        message: 'WebSocket 地址无效，请填写 ws:// 或 wss:// 地址',
      );
    }

    WebSocket? tempSocket;
    StreamSubscription<dynamic>? tempSub;
    try {
      tempSocket = await _wsConnector(
        _binding.normalizedEndpointUrl,
        headers: _buildHeaders(),
      ).timeout(const Duration(seconds: 8));

      final echo = 'df_test_${DateTime.now().microsecondsSinceEpoch}';
      final completer = Completer<Map<String, dynamic>>();

      tempSub = tempSocket.listen(
        (raw) {
          if (raw is! String) return;
          try {
            final parsed = jsonDecode(raw);
            if (parsed is Map<String, dynamic> &&
                parsed['echo']?.toString() == echo &&
                !completer.isCompleted) {
              completer.complete(parsed);
            }
          } catch (_) {}
        },
        onError: (Object err) {
          if (!completer.isCompleted) completer.completeError(err);
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.completeError(
              const ImAdapterException('连接被服务端关闭，请检查 Access Token 是否正确'),
            );
          }
        },
      );

      tempSocket.add(
        jsonEncode({
          'action': 'get_login_info',
          'params': const <String, dynamic>{},
          'echo': echo,
        }),
      );

      final resp = await completer.future.timeout(const Duration(seconds: 8));
      sw.stop();

      final data = resp['data'];
      String? accountLabel;
      if (data is Map) {
        final uid = data['user_id']?.toString().trim() ?? '';
        final nick = data['nickname']?.toString().trim() ?? '';
        if (nick.isNotEmpty && uid.isNotEmpty) {
          accountLabel = '$nick ($uid)';
        } else if (nick.isNotEmpty || uid.isNotEmpty) {
          accountLabel = nick.isNotEmpty ? nick : uid;
        }
      }

      return ImConnectionTestResult(
        success: true,
        message: accountLabel != null
            ? '已连接到 OneBot：$accountLabel'
            : 'OneBot WebSocket 连接正常',
        accountLabel: accountLabel,
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return ImConnectionTestResult(
        success: false,
        message: _sanitize(e),
        latencyMs: sw.elapsedMilliseconds,
      );
    } finally {
      await tempSub?.cancel();
      try {
        await tempSocket?.close();
      } catch (_) {}
    }
  }

  void _failAllPendingActions(Object error) {
    final entries = List.of(_pendingActions.values);
    _pendingActions.clear();
    for (final c in entries) {
      if (!c.isCompleted) {
        c.completeError(error);
      }
    }
  }

  void _handleSocketClosed({String? errorMessage}) {
    final hadValidFrame = _receivedValidFrameOnSocket;
    _receivedValidFrameOnSocket = false;
    _socketSub = null;
    _socket = null;
    _failAllPendingActions(
      ImAdapterException(errorMessage ?? 'OneBot WebSocket 连接已断开'),
    );

    if (!_shouldRun || _disposed) {
      _emitStatus(_status.copyWith(state: ImConnectionState.disconnected));
      return;
    }

    if (!hadValidFrame) {
      _recordFailureAndMaybeReconnect(
        errorMessage ?? 'OneBot WebSocket 握手后立即断开，请检查地址或访问令牌',
      );
      return;
    }

    _emitStatus(
      _status.copyWith(
        state: ImConnectionState.reconnecting,
        lastError: errorMessage,
      ),
    );
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_shouldRun || _disposed) return;
    _reconnectTimer?.cancel();
    final delay = computeBackoffDelay(
      attempt: _reconnectAttempt,
      baseDelay: _reconnectDelay,
    );
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () {
      if (_shouldRun && !_disposed) {
        unawaited(_openConnection());
      }
    });
  }

  Future<void> _closeSocketOnly() async {
    await _socketSub?.cancel();
    _socketSub = null;
    final ws = _socket;
    _socket = null;
    _failAllPendingActions(const ImAdapterException('OneBot 连接已重置'));
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> disconnect() async {
    _shouldRun = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    await _closeSocketOnly();
    _emitStatus(
      _status.copyWith(
        state: ImConnectionState.disconnected,
        clearLastError: true,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _shouldRun = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _closeSocketOnly();
    await _inboundController.close();
    await _statusController.close();
  }
}
