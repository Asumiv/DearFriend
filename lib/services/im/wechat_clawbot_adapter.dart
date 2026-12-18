import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../data/models/im_channel_binding.dart';
import 'im_channel_adapter.dart';

/// QR code payload returned by `GET /ilink/bot/get_bot_qrcode`.
class WechatQrCodeData {
  const WechatQrCodeData({
    required this.qrcode,
    required this.qrcodeImgContent,
  });

  final String qrcode;
  final String qrcodeImgContent;
}

enum WechatQrLoginState {
  wait,
  scanned,
  confirmed,
  expired,
}

/// Polling snapshot returned by `GET /ilink/bot/get_qrcode_status`.
class WechatQrStatusResult {
  const WechatQrStatusResult({
    required this.state,
    this.botToken,
    this.botId,
    this.baseUrl,
    this.userId,
    this.rawMessage,
  });

  final WechatQrLoginState state;
  final String? botToken;
  final String? botId;
  final String? baseUrl;
  final String? userId;
  final String? rawMessage;
}

/// Stateless QR-code authorization helper for Tencent WeChat ClawBot (iLink).
class WechatClawBotLoginClient {
  WechatClawBotLoginClient({http.Client? client})
      : _client = client ?? http.Client(),
        _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;

  static String normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return WechatClawBotAdapter.defaultBaseUrl;
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  Future<WechatQrCodeData> fetchLoginQrCode({
    String baseUrl = WechatClawBotAdapter.defaultBaseUrl,
  }) async {
    final base = normalizeBaseUrl(baseUrl);
    final uri = Uri.parse(
      '$base/ilink/bot/get_bot_qrcode?bot_type=${WechatClawBotAdapter.defaultBotType}',
    );
    http.Response resp;
    try {
      resp = await _client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const ImAdapterException('获取微信 ClawBot 二维码超时，请检查网络连接');
    } catch (e) {
      throw ImAdapterException('获取微信 ClawBot 二维码失败：${ImSecretSanitizer.redact(e)}');
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImAdapterException(
        '获取微信二维码失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
    if (decoded is! Map<String, dynamic>) {
      throw const ImAdapterException('微信二维码接口返回格式无效');
    }

    final qrcode = (decoded['qrcode'] as String? ?? '').trim();
    final content = (decoded['qrcode_img_content'] as String? ?? '').trim();
    if (qrcode.isEmpty || content.isEmpty) {
      final msg = decoded['errmsg']?.toString() ?? decoded['message']?.toString();
      throw ImAdapterException(
        msg != null && msg.isNotEmpty
            ? '获取二维码失败：${ImSecretSanitizer.redact(msg)}'
            : '未返回有效的二维码数据',
      );
    }

    return WechatQrCodeData(qrcode: qrcode, qrcodeImgContent: content);
  }

  Future<WechatQrStatusResult> pollLoginQrStatus({
    required String qrcode,
    String baseUrl = WechatClawBotAdapter.defaultBaseUrl,
  }) async {
    final base = normalizeBaseUrl(baseUrl);
    final uri = Uri.parse(
      '$base/ilink/bot/get_qrcode_status?qrcode=${Uri.encodeQueryComponent(qrcode)}',
    );
    http.Response resp;
    try {
      resp = await _client
          .get(
            uri,
            headers: const {
              'Accept': 'application/json',
              'iLink-App-ClientVersion': '1',
            },
          )
          .timeout(const Duration(seconds: 40));
    } on TimeoutException {
      return const WechatQrStatusResult(state: WechatQrLoginState.wait);
    } catch (e) {
      throw ImAdapterException('查询微信扫码状态失败：${ImSecretSanitizer.redact(e)}');
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImAdapterException(
        '查询扫码状态失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
    if (decoded is! Map<String, dynamic>) {
      throw const ImAdapterException('微信扫码状态返回格式无效');
    }

    final statusRaw = (decoded['status'] as String? ?? 'wait').trim().toLowerCase();
    final state = switch (statusRaw) {
      'scaned' || 'scanned' => WechatQrLoginState.scanned,
      'confirmed' => WechatQrLoginState.confirmed,
      'expired' => WechatQrLoginState.expired,
      _ => WechatQrLoginState.wait,
    };

    String? pickNonEmpty(String key) {
      final v = decoded[key]?.toString().trim();
      return (v != null && v.isNotEmpty) ? v : null;
    }

    return WechatQrStatusResult(
      state: state,
      botToken: pickNonEmpty('bot_token'),
      botId: pickNonEmpty('ilink_bot_id'),
      baseUrl: pickNonEmpty('baseurl'),
      userId: pickNonEmpty('ilink_user_id'),
      rawMessage: pickNonEmpty('errmsg') ?? pickNonEmpty('message'),
    );
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

/// Native Dart adapter for Tencent WeChat ClawBot via the official HTTP/JSON
/// iLink protocol (`ilinkai.weixin.qq.com`).
///
/// Supports:
/// - 35s HTTP long-polling (`POST /ilink/bot/getupdates`) with cursor tracking
/// - 1v1 private replies (`POST /ilink/bot/sendmessage`) bound by `context_token`
/// - Native WeChat "typing..." indicator (`getconfig` + `sendtyping`)
class WechatClawBotAdapter implements ImChannelAdapter {
  WechatClawBotAdapter(
    this._binding, {
    http.Client? httpClient,
    math.Random? random,
    Duration initialReconnectDelay = const Duration(seconds: 2),
    this.maxConsecutiveFailures = ImChannelAdapter.defaultMaxConsecutiveFailures,
  })  : _injectedHttp = httpClient,
        _rng = random ?? math.Random.secure(),
        _reconnectDelay = initialReconnectDelay,
        _status = ImChannelRuntimeStatus(channelId: _binding.id);

  static const String defaultBaseUrl = 'https://ilinkai.weixin.qq.com';
  static const String defaultChannelVersion = '1.0.2';
  static const String defaultBotType = '3';
  static const int sessionExpiredErrorCode = -14;

  final ImChannelBinding _binding;
  final http.Client? _injectedHttp;
  final math.Random _rng;
  final Duration _reconnectDelay;
  final int maxConsecutiveFailures;
  final _uuid = const Uuid();

  final _inboundController = StreamController<ImInboundMessage>.broadcast();
  final _statusController = StreamController<ImChannelRuntimeStatus>.broadcast();
  final _dedup = BoundedIdCache(maxEntries: 256);

  static const int _maxCachedPeers = 256;

  /// Cached `typing_ticket` per user (valid for ~20-24h; refreshed after 18h).
  final Map<String, ({String ticket, DateTime expiresAt})> _typingTickets = {};

  /// Last seen `context_token` per user as fallback when replying.
  final Map<String, String> _contextTokens = {};

  ImChannelRuntimeStatus _status;
  http.Client? _pollClient;
  http.Client? _actionClient;
  Completer<void>? _backoffCancelCompleter;

  void _rememberContextToken(String userId, String token) {
    _contextTokens.remove(userId);
    _contextTokens[userId] = token;
    while (_contextTokens.length > _maxCachedPeers) {
      _contextTokens.remove(_contextTokens.keys.first);
    }
  }

  void _rememberTypingTicket(String userId, String ticket, DateTime expiresAt) {
    _typingTickets.remove(userId);
    _typingTickets[userId] = (ticket: ticket, expiresAt: expiresAt);
    while (_typingTickets.length > _maxCachedPeers) {
      _typingTickets.remove(_typingTickets.keys.first);
    }
  }

  Future<void> _cancellableDelay(Duration duration) async {
    final cancel = Completer<void>();
    _backoffCancelCompleter = cancel;
    final timer = Timer(duration, () {
      if (!cancel.isCompleted) cancel.complete();
    });
    try {
      await cancel.future;
    } finally {
      timer.cancel();
      if (identical(_backoffCancelCompleter, cancel)) {
        _backoffCancelCompleter = null;
      }
    }
  }

  void _cancelBackoff() {
    final c = _backoffCancelCompleter;
    _backoffCancelCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  bool _shouldRun = false;
  bool _disposed = false;
  int _loopEpoch = 0;
  int _errorAttempt = 0;
  int _consecutiveFailures = 0;
  String _updatesBuf = '';
  int _longPollingTimeoutMs = 35000;

  String get _baseUrl =>
      WechatClawBotLoginClient.normalizeBaseUrl(_binding.endpointUrl);

  http.Client get _effectiveActionClient {
    if (_injectedHttp != null) return _injectedHttp;
    return _actionClient ??= http.Client();
  }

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

  Map<String, String> _buildHeaders() {
    // Per iLink spec: base64(String(random_uint32)) per request.
    final high = _rng.nextInt(0x10000);
    final low = _rng.nextInt(0x10000);
    final uint32 = (high << 16) | low;
    final uinHeader = base64Encode(utf8.encode(uint32.toString()));
    return {
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'AuthorizationType': 'ilink_bot_token',
      'Authorization': 'Bearer ${_binding.secret.trim()}',
      'X-WECHAT-UIN': uinHeader,
    };
  }

  Map<String, dynamic> get _baseInfo => const {
        'channel_version': defaultChannelVersion,
      };

  /// Extracts readable text from an iLink message `item_list` array.
  static String extractPlainText(dynamic rawItemList) {
    if (rawItemList is! List) return '';
    final textParts = <String>[];
    final voiceFallbackParts = <String>[];

    for (final item in rawItemList) {
      if (item is! Map) continue;
      final type = (item['type'] as num?)?.toInt();
      if (type == 1) {
        final textItem = item['text_item'];
        if (textItem is Map && textItem['text'] != null) {
          final text = textItem['text'].toString();
          if (text.trim().isNotEmpty) textParts.add(text);
        }
      } else if (type == 3) {
        final voiceItem = item['voice_item'];
        if (voiceItem is Map && voiceItem['text'] != null) {
          final text = voiceItem['text'].toString();
          if (text.trim().isNotEmpty) voiceFallbackParts.add(text);
        }
      }
    }

    if (textParts.isNotEmpty) return textParts.join('\n').trim();
    if (voiceFallbackParts.isNotEmpty) return voiceFallbackParts.join('\n').trim();
    return '';
  }

  @override
  Future<void> connect() async {
    if (_disposed) return;
    if (_binding.secret.trim().isEmpty) {
      _emitStatus(
        _status.copyWith(
          state: ImConnectionState.error,
          lastError: '尚未扫码绑定微信 ClawBot，请先完成扫码授权',
          autoDisabled: true,
        ),
      );
      return;
    }

    _shouldRun = true;
    _errorAttempt = 0;
    _consecutiveFailures = 0;
    final epoch = ++_loopEpoch;
    _closePollClient();
    if (_injectedHttp == null) {
      _pollClient = http.Client();
    }

    _emitStatus(
      _status.copyWith(
        state: ImConnectionState.connecting,
        accountLabel: _binding.appId.trim().isNotEmpty
            ? _binding.appId.trim()
            : 'ClawBot',
        clearLastError: true,
        autoDisabled: false,
      ),
    );

    unawaited(_pollLoop(epoch));
  }

  Future<void> _pollLoop(int epoch) async {
    while (_shouldRun && !_disposed && epoch == _loopEpoch) {
      final client = _injectedHttp ?? _pollClient;
      if (client == null) break;

      try {
        final timeoutMs = math.max(45000, _longPollingTimeoutMs + 10000);
        final resp = await client
            .post(
              Uri.parse('$_baseUrl/ilink/bot/getupdates'),
              headers: _buildHeaders(),
              body: utf8.encode(
                jsonEncode({
                  'get_updates_buf': _updatesBuf,
                  'base_info': _baseInfo,
                }),
              ),
            )
            .timeout(Duration(milliseconds: timeoutMs));

        if (!_shouldRun || _disposed || epoch != _loopEpoch) break;

        if (resp.statusCode == 401 || resp.statusCode == 403) {
          _shouldRun = false;
          _emitStatus(
            _status.copyWith(
              state: ImConnectionState.error,
              lastError: '微信 ClawBot 授权已失效，已自动关闭，请重新扫码绑定',
              autoDisabled: true,
            ),
          );
          break;
        }

        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          throw ImAdapterException(
            '微信长轮询接口返回 HTTP ${resp.statusCode}',
            statusCode: resp.statusCode,
          );
        }

        final decoded = jsonDecode(
          utf8.decode(resp.bodyBytes, allowMalformed: true),
        );
        if (decoded is! Map<String, dynamic>) {
          throw const ImAdapterException('微信长轮询返回格式无效');
        }

        final ret = (decoded['ret'] as num?)?.toInt() ?? 0;
        final errcode = (decoded['errcode'] as num?)?.toInt() ?? 0;
        if (errcode == sessionExpiredErrorCode ||
            ret == sessionExpiredErrorCode) {
          _shouldRun = false;
          _emitStatus(
            _status.copyWith(
              state: ImConnectionState.error,
              lastError: '微信 ClawBot 会话已过期（-14），已自动关闭，请重新扫码授权',
              autoDisabled: true,
            ),
          );
          break;
        }
        if (ret != 0 || errcode != 0) {
          final errmsg = decoded['errmsg']?.toString() ?? '未知错误';
          throw ImAdapterException(
            '微信接口返回错误（ret=$ret, errcode=$errcode）：${_sanitize(errmsg)}',
          );
        }

        _errorAttempt = 0;
        _consecutiveFailures = 0;

        final nextBuf = decoded['get_updates_buf']?.toString();
        if (nextBuf != null && nextBuf.isNotEmpty) {
          _updatesBuf = nextBuf;
        }
        final serverTimeout = (decoded['longpolling_timeout_ms'] as num?)?.toInt();
        if (serverTimeout != null && serverTimeout >= 5000) {
          _longPollingTimeoutMs = serverTimeout.clamp(5000, 90000);
        }

        if (!_status.isOnline || _status.lastError != null) {
          _emitStatus(
            _status.copyWith(
              state: ImConnectionState.connected,
              accountLabel: _binding.appId.trim().isNotEmpty
                  ? _binding.appId.trim()
                  : 'ClawBot',
              clearLastError: true,
            ),
          );
        }

        final msgs = decoded['msgs'];
        if (msgs is List) {
          for (final rawMsg in msgs) {
            if (rawMsg is Map) {
              _handleInboundPacket(Map<String, dynamic>.from(rawMsg));
            }
          }
        }
      } on TimeoutException {
        // Normal long-polling expiry with no new messages; keep alive cleanly.
        if (!_shouldRun || _disposed || epoch != _loopEpoch) break;
        if (!_status.isOnline) {
          _emitStatus(
            _status.copyWith(
              state: ImConnectionState.connected,
              clearLastError: true,
            ),
          );
        }
      } catch (e) {
        if (!_shouldRun || _disposed || epoch != _loopEpoch) break;
        _consecutiveFailures++;
        final sanitized = _sanitize(e);
        if (_consecutiveFailures >= maxConsecutiveFailures) {
          _shouldRun = false;
          _emitStatus(
            _status.copyWith(
              state: ImConnectionState.error,
              lastError:
                  '连续连接失败 $maxConsecutiveFailures 次，已自动关闭：$sanitized',
              autoDisabled: true,
            ),
          );
          break;
        }
        _emitStatus(
          _status.copyWith(
            state: ImConnectionState.reconnecting,
            lastError:
                '$sanitized（重试 $_consecutiveFailures/$maxConsecutiveFailures）',
            autoDisabled: false,
          ),
        );
        final delay = computeBackoffDelay(
          attempt: _errorAttempt,
          baseDelay: _reconnectDelay,
        );
        _errorAttempt++;
        await _cancellableDelay(delay);
      }
    }
  }

  void _handleInboundPacket(Map<String, dynamic> msg) {
    // Only process incoming user messages (message_type == 1; 2 == bot echo).
    final msgType = (msg['message_type'] as num?)?.toInt();
    if (msgType != null && msgType != 1) return;

    final fromUserId = (msg['from_user_id'] ?? '').toString().trim();
    if (fromUserId.isEmpty) return;

    final text = extractPlainText(msg['item_list']);
    final createTimeMs = (msg['create_time_ms'] as num?)?.toInt();
    final rawId = (msg['message_id'] ?? msg['seq'] ?? msg['client_id'] ?? '')
        .toString()
        .trim();
    final dedupKey = rawId.isNotEmpty
        ? rawId
        : '$fromUserId:${createTimeMs ?? 0}:${text.hashCode}';
    if (_dedup.checkAndRemember(dedupKey)) return;

    final contextToken = (msg['context_token'] ?? '').toString().trim();

    final now = DateTime.now();
    _emitStatus(
      _status.copyWith(
        lastSeenSenderId: fromUserId,
        lastActiveAt: now,
      ),
    );

    final allowed = _binding.allowedSenderIds;
    if (allowed.isNotEmpty && !allowed.contains(fromUserId)) {
      return;
    }

    if (contextToken.isNotEmpty) {
      _rememberContextToken(fromUserId, contextToken);
    }

    if (text.isEmpty) return;

    if (!_inboundController.isClosed) {
      _inboundController.add(
        ImInboundMessage(
          channelId: _binding.id,
          personaId: _binding.personaId,
          channelType: ImChannelType.wechatClawBot,
          messageId: dedupKey,
          text: text,
          target: ImReplyTarget(
            senderId: fromUserId,
            replyToMessageId: dedupKey,
            contextToken: contextToken.isNotEmpty
                ? contextToken
                : _contextTokens[fromUserId],
          ),
          receivedAt: createTimeMs != null
              ? DateTime.fromMillisecondsSinceEpoch(createTimeMs)
              : now,
        ),
      );
    }
  }

  Future<String?> _ensureTypingTicket(ImReplyTarget target) async {
    final userId = target.senderId.trim();
    if (userId.isEmpty) return null;

    final cached = _typingTickets[userId];
    final now = DateTime.now();
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.ticket;
    }

    final contextToken = (target.contextToken ?? _contextTokens[userId] ?? '').trim();
    try {
      final resp = await _effectiveActionClient
          .post(
            Uri.parse('$_baseUrl/ilink/bot/getconfig'),
            headers: _buildHeaders(),
            body: utf8.encode(
              jsonEncode({
                'ilink_user_id': userId,
                if (contextToken.isNotEmpty) 'context_token': contextToken,
                'base_info': _baseInfo,
              }),
            ),
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final decoded = jsonDecode(
        utf8.decode(resp.bodyBytes, allowMalformed: true),
      );
      if (decoded is! Map<String, dynamic>) return null;
      final ticket = (decoded['typing_ticket'] as String? ?? '').trim();
      if (ticket.isEmpty) return null;

      _rememberTypingTicket(
        userId,
        ticket,
        now.add(const Duration(hours: 18)),
      );
      return ticket;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {
    if (_disposed || _binding.secret.trim().isEmpty) return;
    final userId = target.senderId.trim();
    if (userId.isEmpty) return;

    final ticket = await _ensureTypingTicket(target);
    if (ticket == null || ticket.isEmpty || _disposed) return;

    try {
      await _effectiveActionClient
          .post(
            Uri.parse('$_baseUrl/ilink/bot/sendtyping'),
            headers: _buildHeaders(),
            body: utf8.encode(
              jsonEncode({
                'ilink_user_id': userId,
                'to_user_id': userId,
                'typing_ticket': ticket,
                'status': isTyping ? 1 : 2,
                'base_info': _baseInfo,
              }),
            ),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Typing status is best-effort and must never disrupt message replies.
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

    final userId = target.senderId.trim();
    final contextToken =
        (target.contextToken ?? _contextTokens[userId] ?? '').trim();
    if (contextToken.isEmpty) {
      throw const ImAdapterException('缺少微信会话 context_token，请先在微信端发送一条消息');
    }

    final body = {
      'msg': {
        'from_user_id': '',
        'to_user_id': userId,
        'client_id': 'df-${_uuid.v4()}',
        'message_type': 2,
        'message_state': 2,
        'context_token': contextToken,
        'item_list': [
          {
            'type': 1,
            'text_item': {'text': text},
          },
        ],
      },
      'base_info': _baseInfo,
    };

    http.Response resp;
    try {
      resp = await _effectiveActionClient
          .post(
            Uri.parse('$_baseUrl/ilink/bot/sendmessage'),
            headers: _buildHeaders(),
            body: utf8.encode(jsonEncode(body)),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const ImAdapterException('发送微信 ClawBot 消息超时');
    } catch (e) {
      throw ImAdapterException('发送微信 ClawBot 消息失败：${_sanitize(e)}');
    }

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      _shouldRun = false;
      _loopEpoch++;
      _cancelBackoff();
      _closePollClient();
      _emitStatus(
        _status.copyWith(
          state: ImConnectionState.error,
          lastError: '微信 ClawBot 凭证已失效（HTTP ${resp.statusCode}），请重新扫码授权',
          autoDisabled: true,
        ),
      );
      throw ImAdapterException(
        '微信 ClawBot 凭证已失效（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImAdapterException(
        '微信 ClawBot 发送失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final respBody = utf8.decode(resp.bodyBytes, allowMalformed: true).trim();
    if (respBody.isNotEmpty) {
      try {
        final decoded = jsonDecode(respBody);
        if (decoded is Map<String, dynamic>) {
          final ret = (decoded['ret'] as num?)?.toInt() ?? 0;
          final errcode = (decoded['errcode'] as num?)?.toInt() ?? 0;
          if (ret == -14 || errcode == -14) {
            _shouldRun = false;
            _loopEpoch++;
            _cancelBackoff();
            _closePollClient();
            _emitStatus(
              _status.copyWith(
                state: ImConnectionState.error,
                lastError: '微信 ClawBot 登录会话已过期（-14），请重新扫码登录',
                autoDisabled: true,
              ),
            );
            throw const ImAdapterException('微信 ClawBot 登录会话已过期（-14）');
          }
          if (ret != 0 || errcode != 0) {
            final msg = decoded['errmsg']?.toString() ?? '发送被拒绝';
            throw ImAdapterException(
              '微信 ClawBot 返回错误（ret=$ret, errcode=$errcode）：${_sanitize(msg)}',
            );
          }
        }
      } catch (e) {
        if (e is ImAdapterException) rethrow;
      }
    }

    _emitStatus(_status.copyWith(lastActiveAt: DateTime.now()));
  }

  @override
  Future<ImConnectionTestResult> testConnection() async {
    final sw = Stopwatch()..start();
    if (_binding.secret.trim().isEmpty) {
      return const ImConnectionTestResult(
        success: false,
        message: '尚未扫码获取 Bot Token，请先点击上方生成二维码并扫码授权',
      );
    }

    final probeUserId = _binding.allowedSenderIds.isNotEmpty
        ? _binding.allowedSenderIds.first
        : (_status.lastSeenSenderId ?? '');

    try {
      final resp = await _effectiveActionClient
          .post(
            Uri.parse('$_baseUrl/ilink/bot/getconfig'),
            headers: _buildHeaders(),
            body: utf8.encode(
              jsonEncode({
                'ilink_user_id': probeUserId,
                'base_info': _baseInfo,
              }),
            ),
          )
          .timeout(const Duration(seconds: 12));
      sw.stop();

      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return ImConnectionTestResult(
          success: false,
          message: 'Bot Token 无效或已过期，请重新扫码授权',
          latencyMs: sw.elapsedMilliseconds,
        );
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return ImConnectionTestResult(
          success: false,
          message: '微信 iLink 服务返回 HTTP ${resp.statusCode}',
          latencyMs: sw.elapsedMilliseconds,
        );
      }

      final decoded = jsonDecode(
        utf8.decode(resp.bodyBytes, allowMalformed: true),
      );
      if (decoded is Map<String, dynamic>) {
        final ret = (decoded['ret'] as num?)?.toInt() ?? 0;
        final errcode = (decoded['errcode'] as num?)?.toInt() ?? 0;
        if (errcode == sessionExpiredErrorCode ||
            ret == sessionExpiredErrorCode) {
          return ImConnectionTestResult(
            success: false,
            message: '微信 ClawBot 会话已过期（-14），请重新扫码授权',
            latencyMs: sw.elapsedMilliseconds,
          );
        }
        // `ret == 0` with real userId or `ret == -2` (ilink_user_id required
        // when user hasn't messaged yet) both confirm valid auth + reachability.
        if (ret == 0 || (ret == -2 && probeUserId.isEmpty)) {
          return ImConnectionTestResult(
            success: true,
            message: '微信 ClawBot 鉴权与连通性正常',
            accountLabel: _binding.appId.trim().isNotEmpty
                ? _binding.appId.trim()
                : 'ClawBot',
            latencyMs: sw.elapsedMilliseconds,
          );
        }
        final errmsg = decoded['errmsg']?.toString() ?? 'ret=$ret';
        return ImConnectionTestResult(
          success: false,
          message: _sanitize(errmsg),
          latencyMs: sw.elapsedMilliseconds,
        );
      }

      return ImConnectionTestResult(
        success: true,
        message: '微信 ClawBot 连通正常',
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

  void _closePollClient() {
    final c = _pollClient;
    _pollClient = null;
    if (c != null) {
      try {
        c.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> disconnect() async {
    _shouldRun = false;
    _loopEpoch++;
    _errorAttempt = 0;
    _cancelBackoff();
    _closePollClient();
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
    _loopEpoch++;
    _cancelBackoff();
    _closePollClient();
    _typingTickets.clear();
    _contextTokens.clear();
    final act = _actionClient;
    _actionClient = null;
    if (act != null) {
      try {
        act.close();
      } catch (_) {}
    }
    await _inboundController.close();
    await _statusController.close();
  }
}
