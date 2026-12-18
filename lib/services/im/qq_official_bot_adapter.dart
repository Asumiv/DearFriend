import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../data/models/im_channel_binding.dart';
import 'im_channel_adapter.dart';

/// Native Dart adapter for Tencent QQ Official Bot API v2 over WebSocket
/// Gateway (`getAppAccessToken` -> `/gateway` -> `C2C_MESSAGE_CREATE` ->
/// `POST /v2/users/{openid}/messages`).
class QqOfficialBotAdapter implements ImChannelAdapter {
  QqOfficialBotAdapter(
    this._binding, {
    http.Client? httpClient,
    ImWebSocketConnector? webSocketConnector,
    String? tokenEndpoint,
    String? apiBaseOverride,
    Duration initialReconnectDelay = const Duration(seconds: 2),
    this.maxConsecutiveFailures = ImChannelAdapter.defaultMaxConsecutiveFailures,
  })  : _http = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null,
        _wsConnector = webSocketConnector ?? WebSocket.connect,
        _tokenEndpoint = tokenEndpoint ?? defaultTokenEndpoint,
        _customApiBase = apiBaseOverride,
        _reconnectDelay = initialReconnectDelay,
        _status = ImChannelRuntimeStatus(channelId: _binding.id);

  static const String defaultTokenEndpoint =
      'https://bots.qq.com/app/getAppAccessToken';
  static const String productionApiBase = 'https://api.sgroup.qq.com';
  static const String sandboxApiBase = 'https://sandbox.api.sgroup.qq.com';

  /// `GROUP_AND_C2C_EVENT` intent bit (`1 << 25`).
  static const int intentGroupAndC2cEvent = 1 << 25;

  final ImChannelBinding _binding;
  final http.Client _http;
  final bool _ownsHttpClient;
  final ImWebSocketConnector _wsConnector;
  final String _tokenEndpoint;
  final String? _customApiBase;
  final Duration _reconnectDelay;
  final int maxConsecutiveFailures;

  final _inboundController = StreamController<ImInboundMessage>.broadcast();
  final _statusController = StreamController<ImChannelRuntimeStatus>.broadcast();
  final _dedup = BoundedIdCache(maxEntries: 256);

  ImChannelRuntimeStatus _status;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;

  bool _shouldRun = false;
  bool _disposed = false;
  int _connectEpoch = 0;
  int _reconnectAttempt = 0;
  int _consecutiveFailures = 0;
  bool _gatewayReady = false;
  bool _awaitingHeartbeatAck = false;

  String? _accessToken;
  DateTime? _accessTokenExpiresAt;
  String? _sessionId;
  int? _lastSeq;

  String get _apiBase {
    final override = _customApiBase;
    if (override != null && override.isNotEmpty) {
      return override.replaceAll(RegExp(r'/+$'), '');
    }
    return _binding.sandbox ? sandboxApiBase : productionApiBase;
  }

  Iterable<String> get _knownSecrets => [
        _binding.secret,
        ?_accessToken,
      ];

  @override
  ImChannelBinding get binding => _binding;

  @override
  Stream<ImInboundMessage> get inboundMessages => _inboundController.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => _statusController.stream;

  @override
  ImChannelRuntimeStatus get currentStatus => _status;

  void _emitStatus(ImChannelRuntimeStatus next) {
    _status = next;
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  String _sanitize(Object err) =>
      ImSecretSanitizer.redact(err, secrets: _knownSecrets);

  Future<String> _ensureAccessToken({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _accessToken != null &&
        _accessTokenExpiresAt != null &&
        now.isBefore(
          _accessTokenExpiresAt!.subtract(const Duration(seconds: 120)),
        )) {
      return _accessToken!;
    }

    final appId = _binding.appId.trim();
    final secret = _binding.secret.trim();
    if (appId.isEmpty || secret.isEmpty) {
      throw const ImAdapterException('请先填写 QQ 机器人的 AppID 和 AppSecret');
    }

    http.Response resp;
    try {
      resp = await _http
          .post(
            Uri.parse(_tokenEndpoint),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'appId': appId,
              'clientSecret': secret,
            }),
          )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const ImAdapterException('获取 QQ AccessToken 超时');
    } catch (e) {
      throw ImAdapterException('获取 QQ AccessToken 失败：${_sanitize(e)}');
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImAdapterException(
        '获取 QQ AccessToken 失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
    if (decoded is! Map<String, dynamic>) {
      throw const ImAdapterException('QQ 鉴权返回格式无效');
    }
    final token = (decoded['access_token'] as String? ?? '').trim();
    if (token.isEmpty) {
      final msg = decoded['message']?.toString() ?? '凭据无效或权限未开启';
      throw ImAdapterException('QQ 鉴权失败：${_sanitize(msg)}');
    }

    final expiresSec =
        int.tryParse((decoded['expires_in'] ?? '7200').toString()) ?? 7200;
    _accessToken = token;
    _accessTokenExpiresAt = now.add(Duration(seconds: expiresSec));
    return token;
  }

  Future<String> _fetchGatewayUrl(String token) async {
    http.Response resp;
    try {
      resp = await _http
          .get(
            Uri.parse('$_apiBase/gateway'),
            headers: {
              'Authorization': 'QQBot $token',
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const ImAdapterException('获取 QQ 网关地址超时');
    } catch (e) {
      throw ImAdapterException('获取 QQ 网关地址失败：${_sanitize(e)}');
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImAdapterException(
        '获取 QQ 网关失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
    if (decoded is! Map<String, dynamic>) {
      throw const ImAdapterException('QQ 网关返回格式无效');
    }
    final url = (decoded['url'] as String? ?? '').trim();
    if (url.isEmpty) {
      throw const ImAdapterException('QQ 网关未返回有效 WebSocket 地址');
    }
    return url;
  }

  @override
  Future<void> connect() async {
    if (_disposed) return;
    _shouldRun = true;
    _reconnectAttempt = 0;
    _consecutiveFailures = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _openGateway(attemptResume: false);
  }

  Future<void> _openGateway({required bool attemptResume}) async {
    if (!_shouldRun || _disposed) return;
    final epoch = ++_connectEpoch;
    await _closeSocketOnly();
    if (epoch != _connectEpoch || !_shouldRun || _disposed) return;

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
      final token = await _ensureAccessToken();
      if (epoch != _connectEpoch || !_shouldRun || _disposed) return;
      final gatewayUrl = await _fetchGatewayUrl(token);
      if (epoch != _connectEpoch || !_shouldRun || _disposed) return;

      final ws = await _wsConnector(gatewayUrl).timeout(
        const Duration(seconds: 15),
      );
      if (epoch != _connectEpoch || !_shouldRun || _disposed) {
        await ws.close();
        return;
      }

      _socket = ws;
      _gatewayReady = false;
      _awaitingHeartbeatAck = false;
      _socketSub = ws.listen(
        (raw) {
          if (epoch != _connectEpoch) return;
          _handleGatewayFrame(raw, attemptResume: attemptResume);
        },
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
    } catch (e) {
      if (epoch != _connectEpoch || !_shouldRun || _disposed) return;
      _recordFailureAndMaybeReconnect(_sanitize(e), attemptResume: false);
    }
  }

  void _recordFailureAndMaybeReconnect(
    String sanitized, {
    required bool attemptResume,
  }) {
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
    _scheduleReconnect(attemptResume: attemptResume);
  }

  void _handleGatewayFrame(dynamic raw, {required bool attemptResume}) {
    if (_disposed || !_shouldRun) return;
    if (raw is! String) return;

    Map<String, dynamic> packet;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return;
      packet = parsed;
    } catch (_) {
      return;
    }

    final op = (packet['op'] as num?)?.toInt();
    final seq = (packet['s'] as num?)?.toInt();
    if (seq != null) {
      _lastSeq = seq;
    }

    switch (op) {
      case 10: // Hello
        final d = packet['d'];
        final intervalMs = (d is Map ? (d['heartbeat_interval'] as num?) : null)
                ?.toInt() ??
            41250;
        _startHeartbeat(Duration(milliseconds: intervalMs.clamp(5000, 120000)));
        unawaited(_sendHandshake(attemptResume: attemptResume));
      case 1: // Server requests immediate heartbeat
        _sendHeartbeat();
      case 11: // Heartbeat ACK
        _awaitingHeartbeatAck = false;
      case 7: // Server requests reconnect
        unawaited(_reconnectNow(attemptResume: true));
      case 9: // Invalid session
        _sessionId = null;
        _lastSeq = null;
        _gatewayReady = false;
        unawaited(_closeSocketOnly());
        _recordFailureAndMaybeReconnect(
          'QQ 网关会话无效（op=9），请检查 AppID / AppSecret 或沙箱配置',
          attemptResume: false,
        );
      case 0: // Dispatch event
        final eventType = packet['t']?.toString() ?? '';
        final d = packet['d'];
        if (d is Map) {
          _handleDispatch(eventType, Map<String, dynamic>.from(d));
        }
    }
  }

  Future<void> _sendHandshake({required bool attemptResume}) async {
    final ws = _socket;
    if (ws == null || !_shouldRun || _disposed) return;

    try {
      final token = await _ensureAccessToken();
      if (_socket != ws || !_shouldRun || _disposed) return;

      if (attemptResume && _sessionId != null && _lastSeq != null) {
        ws.add(
          jsonEncode({
            'op': 6,
            'd': {
              'token': 'QQBot $token',
              'session_id': _sessionId,
              'seq': _lastSeq,
            },
          }),
        );
      } else {
        ws.add(
          jsonEncode({
            'op': 2,
            'd': {
              'token': 'QQBot $token',
              'intents': intentGroupAndC2cEvent,
              'shard': [0, 1],
              'properties': {
                r'$os': Platform.operatingSystem,
                r'$browser': 'DearFriend',
                r'$device': 'DearFriend',
              },
            },
          }),
        );
      }
    } catch (e) {
      _handleSocketClosed(errorMessage: _sanitize(e));
    }
  }

  void _startHeartbeat(Duration interval) {
    _heartbeatTimer?.cancel();
    _awaitingHeartbeatAck = false;
    _heartbeatTimer = Timer.periodic(interval, (_) {
      if (_awaitingHeartbeatAck) {
        unawaited(_reconnectNow(attemptResume: true));
        return;
      }
      _sendHeartbeat();
    });
  }

  void _sendHeartbeat() {
    final ws = _socket;
    if (ws == null || ws.readyState != WebSocket.open) return;
    try {
      _awaitingHeartbeatAck = true;
      ws.add(jsonEncode({'op': 1, 'd': _lastSeq}));
    } catch (_) {
      // Socket error/done callbacks will trigger reconnect.
    }
  }

  void _handleDispatch(String eventType, Map<String, dynamic> d) {
    switch (eventType) {
      case 'READY':
        _gatewayReady = true;
        _reconnectAttempt = 0;
        _consecutiveFailures = 0;
        _sessionId = d['session_id']?.toString();
        final user = d['user'];
        final username = user is Map ? user['username']?.toString() : null;
        _emitStatus(
          _status.copyWith(
            state: ImConnectionState.connected,
            accountLabel: (username != null && username.trim().isNotEmpty)
                ? username.trim()
                : _binding.appId.trim(),
            clearLastError: true,
            autoDisabled: false,
          ),
        );
      case 'RESUMED':
        _gatewayReady = true;
        _reconnectAttempt = 0;
        _consecutiveFailures = 0;
        _emitStatus(
          _status.copyWith(
            state: ImConnectionState.connected,
            clearLastError: true,
            autoDisabled: false,
          ),
        );
      case 'C2C_MESSAGE_CREATE':
        _handleC2cMessage(d);
      case 'GROUP_AT_MESSAGE_CREATE':
        if (_binding.allowGroupAt) {
          _handleGroupAtMessage(d);
        }
    }
  }

  void _handleC2cMessage(Map<String, dynamic> d) {
    final msgId = (d['id'] ?? '').toString().trim();
    if (_dedup.checkAndRemember(msgId)) return;

    final author = d['author'];
    final openId = author is Map
        ? (author['user_openid'] ?? author['id'] ?? '').toString().trim()
        : '';
    if (openId.isEmpty) return;

    final content = (d['content'] ?? '').toString().trim();
    final now = DateTime.now();
    _emitStatus(
      _status.copyWith(
        lastSeenSenderId: openId,
        lastActiveAt: now,
      ),
    );

    if (content.isEmpty) return;

    final allowed = _binding.allowedSenderIds;
    if (allowed.isNotEmpty && !allowed.contains(openId)) {
      return;
    }

    if (!_inboundController.isClosed) {
      _inboundController.add(
        ImInboundMessage(
          channelId: _binding.id,
          personaId: _binding.personaId,
          channelType: ImChannelType.qqOfficial,
          messageId: msgId,
          text: content,
          target: ImReplyTarget(
            senderId: openId,
            replyToMessageId: msgId,
          ),
          receivedAt: now,
        ),
      );
    }
  }

  void _handleGroupAtMessage(Map<String, dynamic> d) {
    final msgId = (d['id'] ?? '').toString().trim();
    if (_dedup.checkAndRemember(msgId)) return;

    final groupOpenId = (d['group_openid'] ?? '').toString().trim();
    final author = d['author'];
    final memberOpenId = author is Map
        ? (author['member_openid'] ?? author['id'] ?? '').toString().trim()
        : '';
    if (groupOpenId.isEmpty || memberOpenId.isEmpty) return;

    final content = (d['content'] ?? '').toString().trim();
    final now = DateTime.now();
    _emitStatus(
      _status.copyWith(
        lastSeenSenderId: memberOpenId,
        lastActiveAt: now,
      ),
    );

    if (content.isEmpty) return;

    final allowed = _binding.allowedSenderIds;
    if (allowed.isNotEmpty &&
        !allowed.contains(memberOpenId) &&
        !allowed.contains(groupOpenId)) {
      return;
    }

    if (!_inboundController.isClosed) {
      _inboundController.add(
        ImInboundMessage(
          channelId: _binding.id,
          personaId: _binding.personaId,
          channelType: ImChannelType.qqOfficial,
          messageId: msgId,
          text: content,
          target: ImReplyTarget(
            senderId: memberOpenId,
            groupId: groupOpenId,
            replyToMessageId: msgId,
          ),
          receivedAt: now,
        ),
      );
    }
  }

  Future<void> _reconnectNow({required bool attemptResume}) async {
    await _closeSocketOnly();
    if (!_shouldRun || _disposed) return;
    _scheduleReconnect(attemptResume: attemptResume);
  }

  void _handleSocketClosed({String? errorMessage}) {
    final wasReady = _gatewayReady;
    _gatewayReady = false;
    _awaitingHeartbeatAck = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _socketSub = null;
    _socket = null;

    if (!_shouldRun || _disposed) {
      _emitStatus(_status.copyWith(state: ImConnectionState.disconnected));
      return;
    }

    if (!wasReady) {
      _recordFailureAndMaybeReconnect(
        errorMessage ?? 'QQ 网关在鉴权完成前断开连接',
        attemptResume: false,
      );
      return;
    }

    _emitStatus(
      _status.copyWith(
        state: ImConnectionState.reconnecting,
        lastError: errorMessage,
      ),
    );
    _scheduleReconnect(attemptResume: _sessionId != null);
  }

  void _scheduleReconnect({required bool attemptResume}) {
    if (!_shouldRun || _disposed) return;
    _reconnectTimer?.cancel();
    final delay = computeBackoffDelay(
      attempt: _reconnectAttempt,
      baseDelay: _reconnectDelay,
    );
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () {
      if (_shouldRun && !_disposed) {
        unawaited(_openGateway(attemptResume: attemptResume));
      }
    });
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

    final token = await _ensureAccessToken();
    final path = target.isGroup
        ? '$_apiBase/v2/groups/${Uri.encodeComponent(target.groupId!)}/messages'
        : '$_apiBase/v2/users/${Uri.encodeComponent(target.senderId)}/messages';

    final body = <String, dynamic>{
      'content': text,
      'msg_type': 0,
      if (target.replyToMessageId != null &&
          target.replyToMessageId!.isNotEmpty)
        'msg_id': target.replyToMessageId,
      'msg_seq': sequence,
    };

    http.Response resp;
    try {
      resp = await _http
          .post(
            Uri.parse(path),
            headers: {
              'Authorization': 'QQBot $token',
              'Content-Type': 'application/json; charset=utf-8',
              'Accept': 'application/json',
            },
            body: utf8.encode(jsonEncode(body)),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const ImAdapterException('发送 QQ 官方消息超时');
    } catch (e) {
      throw ImAdapterException('发送 QQ 官方消息失败：${_sanitize(e)}');
    }

    if (resp.statusCode == 401) {
      // Retry once with freshly fetched access_token.
      final freshToken = await _ensureAccessToken(forceRefresh: true);
      try {
        resp = await _http
            .post(
              Uri.parse(path),
              headers: {
                'Authorization': 'QQBot $freshToken',
                'Content-Type': 'application/json; charset=utf-8',
                'Accept': 'application/json',
              },
              body: utf8.encode(jsonEncode(body)),
            )
            .timeout(const Duration(seconds: 20));
      } on TimeoutException {
        throw const ImAdapterException('发送 QQ 官方消息超时');
      } catch (e) {
        throw ImAdapterException('发送 QQ 官方消息失败：${_sanitize(e)}');
      }
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      var detail = 'HTTP ${resp.statusCode}';
      try {
        final decoded = jsonDecode(
          utf8.decode(resp.bodyBytes, allowMalformed: true),
        );
        if (decoded is Map && decoded['message'] != null) {
          detail = '${resp.statusCode}: ${decoded['message']}';
        }
      } catch (_) {}
      throw ImAdapterException(
        'QQ 官方接口返回错误（${_sanitize(detail)}）',
        statusCode: resp.statusCode,
      );
    }

    _emitStatus(_status.copyWith(lastActiveAt: DateTime.now()));
  }

  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {
    // QQ Official Bot v2 does not expose a typing-indicator API.
  }

  @override
  Future<ImConnectionTestResult> testConnection() async {
    final sw = Stopwatch()..start();
    try {
      final token = await _ensureAccessToken(forceRefresh: true);
      await _fetchGatewayUrl(token);
      sw.stop();
      return ImConnectionTestResult(
        success: true,
        message: '鉴权与网关连接正常',
        accountLabel: _binding.appId.trim(),
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return ImConnectionTestResult(
        success: false,
        message: _sanitize(e),
        latencyMs: sw.elapsedMilliseconds,
      );
    }
  }

  Future<void> _closeSocketOnly() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    await _socketSub?.cancel();
    _socketSub = null;
    final ws = _socket;
    _socket = null;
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
    if (_ownsHttpClient) {
      _http.close();
    }
    await _inboundController.close();
    await _statusController.close();
  }
}
