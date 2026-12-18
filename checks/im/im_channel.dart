import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/im/im_pacing_scheduler.dart';
import 'package:dear_friend/services/im/onebot_v11_adapter.dart';
import 'package:dear_friend/services/im/qq_official_bot_adapter.dart';
import 'package:dear_friend/services/im/wechat_clawbot_adapter.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:dear_friend/ui/widgets/im_channel_widgets.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeImAdapter implements ImChannelAdapter {
  _FakeImAdapter(this._binding)
      : _status = ImChannelRuntimeStatus(channelId: _binding.id);

  final ImChannelBinding _binding;
  final _inboundCtrl = StreamController<ImInboundMessage>.broadcast();
  final _statusCtrl = StreamController<ImChannelRuntimeStatus>.broadcast();
  ImChannelRuntimeStatus _status;

  final List<({ImReplyTarget target, String text, int sequence})> sent = [];
  final List<bool> typingEvents = [];
  final replyFinished = Completer<void>();
  bool connectCalled = false;
  bool disposed = false;

  @override
  ImChannelBinding get binding => _binding;

  @override
  Stream<ImInboundMessage> get inboundMessages => _inboundCtrl.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => _statusCtrl.stream;

  @override
  ImChannelRuntimeStatus get currentStatus => _status;

  void emitInbound(ImInboundMessage msg) {
    _inboundCtrl.add(msg);
  }

  @override
  Future<void> connect() async {
    connectCalled = true;
    _status = _status.copyWith(
      state: ImConnectionState.connected,
      accountLabel: 'FakeBot',
    );
    _statusCtrl.add(_status);
  }

  @override
  Future<void> disconnect() async {
    _status = _status.copyWith(state: ImConnectionState.disconnected);
    _statusCtrl.add(_status);
  }

  @override
  Future<void> sendText(
    ImReplyTarget target,
    String text, {
    int sequence = 1,
  }) async {
    sent.add((target: target, text: text, sequence: sequence));
  }

  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {
    typingEvents.add(isTyping);
    if (!isTyping && !replyFinished.isCompleted) replyFinished.complete();
  }

  @override
  Future<ImConnectionTestResult> testConnection() async {
    return const ImConnectionTestResult(
      success: true,
      message: 'Fake OK',
      accountLabel: 'FakeBot',
      latencyMs: 12,
    );
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _inboundCtrl.close();
    await _statusCtrl.close();
  }
}

void main() {
  group('ImPacingScheduler & ImSecretSanitizer', () {
    final now = DateTime(2026, 12, 14, 14, 0);

    test('caps QQ Official passive replies to 4 bubbles without dropping text', () {
      final binding = ImChannelBinding(
        id: 'ch-1',
        personaId: 'p-1',
        type: ImChannelType.qqOfficial,
        pacingMode: ImPacingMode.followPersona,
        minReplyIntervalMs: 1500,
        createdAt: now,
        updatedAt: now,
      );

      final planned = ImPacingScheduler.planSegments(
        '第一句 ||| 第二句 ||| 第三句 ||| 第四句 ||| 第五句 ||| 第六句',
        personaHumanizedPacing: true,
        binding: binding,
        random: Random(7),
      );

      expect(planned.length, 4);
      expect(planned.map((e) => e.sequence).toList(), [1, 2, 3, 4]);
      expect(planned[0].text, '第一句');
      expect(planned[3].text, '第四句\n第五句\n第六句');
      expect(planned[0].delay.inMilliseconds, inInclusiveRange(400, 1400));
      expect(planned[1].delay.inMilliseconds, greaterThanOrEqualTo(1500));
    });

    test('followPersona respects a lower target without padding short replies', () {
      final binding = ImChannelBinding(
        id: 'ch-paced', personaId: 'p-1', type: ImChannelType.qqOfficial,
        pacingMode: ImPacingMode.followPersona, createdAt: now, updatedAt: now,
      );
      Iterable<String> plan(String reply) => ImPacingScheduler.planSegments(
        reply, personaHumanizedPacing: true, binding: binding, pacingTarget: 2,
      ).map((segment) => segment.text);

      expect(plan('第一句 ||| 第二句 ||| 第三句'), ['第一句', '第二句\n第三句']);
      expect(plan('好呀'), ['好呀']);
    });

    test('singleMessage mode merges ||| segments into a single clean message', () {
      final binding = ImChannelBinding(
        id: 'ch-2',
        personaId: 'p-1',
        type: ImChannelType.oneBotV11,
        pacingMode: ImPacingMode.singleMessage,
        minReplyIntervalMs: 1800,
        createdAt: now,
        updatedAt: now,
      );

      final planned = ImPacingScheduler.planSegments(
        '刚到家 ||| 准备做饭',
        personaHumanizedPacing: true,
        binding: binding,
        random: Random(1),
      );

      expect(planned.length, 1);
      expect(planned.first.text, '刚到家\n准备做饭');
      expect(planned.first.text, isNot(contains('|||')));
    });

    test('redacts secrets, Bearer tokens, and QQBot auth tokens', () {
      final cleaned = ImSecretSanitizer.redact(
        'Auth failed: Authorization: Bearer top_secret_xyz and QQBot tok_999 (secret=mySuperSecret123)',
        secrets: const ['mySuperSecret123'],
      );
      expect(cleaned, isNot(contains('top_secret_xyz')));
      expect(cleaned, isNot(contains('tok_999')));
      expect(cleaned, isNot(contains('mySuperSecret123')));
    });
  });

  group('OneBotV11Adapter live WebSocket protocol', () {
    late HttpServer server;
    late int port;
    String? capturedAuthHeader;
    final sentActions = <Map<String, dynamic>>[];
    WebSocket? serverSocket;

    setUp(() async {
      capturedAuthHeader = null;
      sentActions.clear();
      serverSocket = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      unawaited(
        Future(() async {
          await for (final req in server) {
            capturedAuthHeader = req.headers.value('authorization');
            final ws = await WebSocketTransformer.upgrade(req);
            serverSocket = ws;
            ws.listen((raw) {
              if (raw is! String) return;
              final decoded = jsonDecode(raw) as Map<String, dynamic>;
              sentActions.add(decoded);
              final action = decoded['action']?.toString();
              final echo = decoded['echo'];
              if (action == 'get_login_info') {
                ws.add(
                  jsonEncode({
                    'status': 'ok',
                    'retcode': 0,
                    'data': {'user_id': 10001, 'nickname': 'NapCat小号'},
                    'echo': echo,
                  }),
                );
              } else if (action == 'send_private_msg') {
                ws.add(
                  jsonEncode({
                    'status': 'ok',
                    'retcode': 0,
                    'data': {'message_id': 555},
                    'echo': echo,
                  }),
                );
              }
            });
          }
        }),
      );
    });

    tearDown(() async {
      try {
        await serverSocket?.close();
      } catch (_) {}
      await server.close(force: true);
    });

    test('authenticates with Bearer token, tests connection, enforces whitelist, deduplicates, and sends private msg', () async {
      final now = DateTime.now();
      final bindingNoWhitelist = ImChannelBinding(
        id: 'ob-1',
        personaId: 'p-1',
        type: ImChannelType.oneBotV11,
        enabled: true,
        endpointUrl: 'ws://127.0.0.1:$port',
        secret: 'my-ob-token-888',
        allowedSenderIdsRaw: '',
        createdAt: now,
        updatedAt: now,
      );

      // 1. Test connection validates Bearer header and parses login info.
      final testAdapter = OneBotV11Adapter(bindingNoWhitelist);
      final testRes = await testAdapter.testConnection();
      expect(testRes.success, isTrue);
      expect(testRes.accountLabel, 'NapCat小号 (10001)');
      expect(capturedAuthHeader, 'Bearer my-ob-token-888');
      await testAdapter.dispose();

      // 2. Empty whitelist blocks inbound messages as a safety guard, while
      // recording lastSeenSenderId for easy copying.
      final guarded = OneBotV11Adapter(bindingNoWhitelist);
      final guardedMsgs = <ImInboundMessage>[];
      final guardedSub = guarded.inboundMessages.listen(guardedMsgs.add);
      await guarded.connect();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      serverSocket!.add(
        jsonEncode({
          'post_type': 'message',
          'message_type': 'private',
          'self_id': 10001,
          'user_id': 88888,
          'message_id': 101,
          'message': [
            {'type': 'text', 'data': {'text': '陌生人消息'}},
          ],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(guardedMsgs, isEmpty);
      expect(guarded.currentStatus.lastSeenSenderId, '88888');
      await guardedSub.cancel();
      await guarded.dispose();

      // 3. With explicit whitelist: blocks non-whitelisted, accepts whitelisted
      // array & CQ messages, deduplicates repeated message_id, and sends reply.
      final bindingAllowed = bindingNoWhitelist.copyWith(
        allowedSenderIdsRaw: '88888',
      );
      final live = OneBotV11Adapter(bindingAllowed);
      final received = <ImInboundMessage>[];
      final liveSub = live.inboundMessages.listen(received.add);
      await live.connect();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // Non-whitelisted sender -> ignored
      serverSocket!.add(
        jsonEncode({
          'post_type': 'message',
          'message_type': 'private',
          'self_id': 10001,
          'user_id': 99999,
          'message_id': 201,
          'message': '不该回复',
        }),
      );
      // Whitelisted array message -> accepted
      serverSocket!.add(
        jsonEncode({
          'post_type': 'message',
          'message_type': 'private',
          'self_id': 10001,
          'user_id': 88888,
          'message_id': 202,
          'message': [
            {'type': 'face', 'data': {'id': '1'}},
            {'type': 'text', 'data': {'text': '在吗肥鱼'}},
          ],
        }),
      );
      // Duplicate message_id -> deduplicated
      serverSocket!.add(
        jsonEncode({
          'post_type': 'message',
          'message_type': 'private',
          'self_id': 10001,
          'user_id': 88888,
          'message_id': 202,
          'message': '在吗肥鱼',
        }),
      );
      // Whitelisted CQ string message -> cleaned & unescaped
      serverSocket!.add(
        jsonEncode({
          'post_type': 'message',
          'message_type': 'private',
          'self_id': 10001,
          'user_id': 88888,
          'message_id': 203,
          'message': '[CQ:face,id=12]你好&#91;测试&#93;&amp;ok',
        }),
      );

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(received.length, 2);
      expect(received[0].text, '在吗肥鱼');
      expect(received[1].text, '你好[测试]&ok');

      // Send reply back over WS
      await live.sendText(received[0].target, '肥鱼一直在呢');
      final sendCall = sentActions.lastWhere(
        (e) => e['action'] == 'send_private_msg',
      );
      expect((sendCall['params'] as Map)['user_id'], 88888);
      final segs = (sendCall['params'] as Map)['message'] as List;
      expect((segs.first as Map)['type'], 'text');
      expect(((segs.first as Map)['data'] as Map)['text'], '肥鱼一直在呢');

      await liveSub.cancel();
      await live.dispose();
    });

    test('auto-disables channel in AppState and SQLite after 5 consecutive connection failures', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();

      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
      var attempts = 0;

      final manager = ImChannelManager(
        adapterFactory: (binding) => OneBotV11Adapter(
          binding,
          initialReconnectDelay: const Duration(milliseconds: 5),
          webSocketConnector: (url, {headers}) async {
            attempts++;
            throw const SocketException('远程计算机拒绝网络连接');
          },
        ),
      );

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(),
        imChannelManager: manager,
      );

      try {
        await state.initialize();
        final personaId = state.personas.first.id;
        final now = DateTime.now();
        await state.saveImChannel(
          ImChannelBinding(
            id: 'ob-fail-5',
            personaId: personaId,
            type: ImChannelType.oneBotV11,
            enabled: true,
            endpointUrl: 'ws://127.0.0.1:39999',
            createdAt: now,
            updatedAt: now,
          ),
        );

        // Wait for 5 fast backoff attempts (~5+10+20+40ms) to finish.
        await Future<void>.delayed(const Duration(milliseconds: 280));

        expect(attempts, 5);
        final inMemory = state.imChannels.singleWhere((c) => c.id == 'ob-fail-5');
        expect(inMemory.enabled, isFalse);

        final persisted = await store.getImChannels();
        expect(persisted.single.enabled, isFalse);

        final status = state.imChannelStatus('ob-fail-5');
        expect(status.autoDisabled, isTrue);
        expect(status.lastError, contains('连续连接失败 5 次'));
      } finally {
        state.dispose();
        await dbHelper.close();
      }
    });
  });

  group('QqOfficialBotAdapter HTTP + WebSocket gateway', () {
    late HttpServer wsServer;
    late int wsPort;
    Map<String, dynamic>? capturedIdentify;
    WebSocket? gatewaySocket;

    setUp(() async {
      capturedIdentify = null;
      gatewaySocket = null;
      wsServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      wsPort = wsServer.port;
      unawaited(
        Future(() async {
          await for (final req in wsServer) {
            final ws = await WebSocketTransformer.upgrade(req);
            gatewaySocket = ws;
            // Send Hello (op 10)
            ws.add(
              jsonEncode({
                'op': 10,
                'd': {'heartbeat_interval': 30000},
              }),
            );
            ws.listen((raw) {
              if (raw is! String) return;
              final pkt = jsonDecode(raw) as Map<String, dynamic>;
              if (pkt['op'] == 2) {
                capturedIdentify = pkt;
                ws.add(
                  jsonEncode({
                    'op': 0,
                    's': 1,
                    't': 'READY',
                    'd': {
                      'session_id': 'sess-abc',
                      'user': {'username': '大肥鱼官方Bot'},
                    },
                  }),
                );
              }
            });
          }
        }),
      );
    });

    tearDown(() async {
      try {
        await gatewaySocket?.close();
      } catch (_) {}
      await wsServer.close(force: true);
    });

    test('completes getAppAccessToken -> gateway -> Identify -> C2C inbound -> passive reply with msg_seq', () async {
      final postedReplies = <Map<String, dynamic>>[];
      String? replyAuthHeader;

      final mockHttp = MockClient((request) async {
        if (request.url.path.endsWith('/getAppAccessToken')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['appId'], '10203040');
          expect(body['clientSecret'], 'super-secret-qq');
          return http.Response(
            jsonEncode({'access_token': 'qq_tok_live_123', 'expires_in': '7200'}),
            200,
          );
        }
        if (request.url.path == '/gateway') {
          expect(request.headers['Authorization'], 'QQBot qq_tok_live_123');
          return http.Response(
            jsonEncode({'url': 'ws://127.0.0.1:$wsPort/ws'}),
            200,
          );
        }
        if (request.url.path == '/v2/users/openid-user-1/messages') {
          replyAuthHeader = request.headers['Authorization'];
          postedReplies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(jsonEncode({'id': 'reply-ok'}), 200);
        }
        return http.Response('not found', 404);
      });

      final now = DateTime.now();
      final binding = ImChannelBinding(
        id: 'qq-off-1',
        personaId: 'p-1',
        type: ImChannelType.qqOfficial,
        enabled: true,
        appId: '10203040',
        secret: 'super-secret-qq',
        createdAt: now,
        updatedAt: now,
      );

      final adapter = QqOfficialBotAdapter(
        binding,
        httpClient: mockHttp,
        tokenEndpoint: 'https://mock.qq.test/getAppAccessToken',
        apiBaseOverride: 'https://mock.qq.test',
      );

      final testRes = await adapter.testConnection();
      expect(testRes.success, isTrue);

      final received = <ImInboundMessage>[];
      final sub = adapter.inboundMessages.listen(received.add);
      await adapter.connect();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(capturedIdentify, isNotNull);
      final identifyData = capturedIdentify!['d'] as Map<String, dynamic>;
      expect(identifyData['intents'], QqOfficialBotAdapter.intentGroupAndC2cEvent);
      expect(identifyData['token'], 'QQBot qq_tok_live_123');
      expect(adapter.currentStatus.state, ImConnectionState.connected);
      expect(adapter.currentStatus.accountLabel, '大肥鱼官方Bot');

      // Push C2C message + duplicate msg_id
      final c2cEvent = jsonEncode({
        'op': 0,
        's': 2,
        't': 'C2C_MESSAGE_CREATE',
        'd': {
          'id': 'qq-msg-001',
          'content': '今天午饭吃什么呀',
          'author': {'user_openid': 'openid-user-1'},
        },
      });
      gatewaySocket!.add(c2cEvent);
      gatewaySocket!.add(c2cEvent);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(received.length, 1);
      expect(received.single.text, '今天午饭吃什么呀');
      expect(received.single.target.senderId, 'openid-user-1');
      expect(received.single.target.replyToMessageId, 'qq-msg-001');

      // Send two paced passive replies with incrementing msg_seq
      await adapter.sendText(received.single.target, '吃白饭配煎蛋！', sequence: 1);
      await adapter.sendText(received.single.target, '你那边忙完没？', sequence: 2);

      expect(replyAuthHeader, 'QQBot qq_tok_live_123');
      expect(postedReplies.length, 2);
      expect(postedReplies[0]['msg_id'], 'qq-msg-001');
      expect(postedReplies[0]['msg_seq'], 1);
      expect(postedReplies[1]['msg_seq'], 2);

      await sub.cancel();
      await adapter.dispose();
    });
  });

  group('WechatClawBotLoginClient & WechatClawBotAdapter (iLink protocol)', () {
    test('completes QR code fetch and status state transitions (wait -> scaned -> confirmed)', () async {
      var pollCount = 0;
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/ilink/bot/get_bot_qrcode') {
          expect(request.url.queryParameters['bot_type'], '3');
          return http.Response(
            jsonEncode({
              'qrcode': 'qr-token-001',
              'qrcode_img_content': 'https://liteapp.weixin.qq.com/q/demo123',
            }),
            200,
          );
        }
        if (request.url.path == '/ilink/bot/get_qrcode_status') {
          expect(request.headers['iLink-App-ClientVersion'], '1');
          expect(request.url.queryParameters['qrcode'], 'qr-token-001');
          pollCount++;
          if (pollCount == 1) {
            return http.Response(jsonEncode({'status': 'wait'}), 200);
          }
          if (pollCount == 2) {
            return http.Response(jsonEncode({'status': 'scaned'}), 200);
          }
          return http.Response(
            jsonEncode({
              'status': 'confirmed',
              'bot_token': 'ilink_bot_tok_xyz',
              'ilink_bot_id': 'bot_wx_99',
              'baseurl': 'https://ilinkai.weixin.qq.com',
              'ilink_user_id': 'o9cq_user@im.wechat',
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final login = WechatClawBotLoginClient(client: mockHttp);
      final qr = await login.fetchLoginQrCode();
      expect(qr.qrcode, 'qr-token-001');
      expect(qr.qrcodeImgContent, 'https://liteapp.weixin.qq.com/q/demo123');

      final s1 = await login.pollLoginQrStatus(qrcode: qr.qrcode);
      expect(s1.state, WechatQrLoginState.wait);

      final s2 = await login.pollLoginQrStatus(qrcode: qr.qrcode);
      expect(s2.state, WechatQrLoginState.scanned);

      final s3 = await login.pollLoginQrStatus(qrcode: qr.qrcode);
      expect(s3.state, WechatQrLoginState.confirmed);
      expect(s3.botToken, 'ilink_bot_tok_xyz');
      expect(s3.botId, 'bot_wx_99');
      expect(s3.userId, 'o9cq_user@im.wechat');
    });

    test('long-polls getupdates with cursor, deduplicates, caches typing_ticket, and sends message with context_token', () async {
      var getUpdatesCalls = 0;
      var getConfigCalls = 0;
      final typingStatuses = <int>[];
      Map<String, dynamic>? sentPayload;
      String? secondPollBuf;

      final mockHttp = MockClient((request) async {
        expect(request.headers['AuthorizationType'], 'ilink_bot_token');
        expect(request.headers['Authorization'], 'Bearer wx-secret-tok');
        final uinRaw = request.headers['X-WECHAT-UIN'];
        expect(uinRaw, isNotNull);
        expect(int.tryParse(utf8.decode(base64Decode(uinRaw!))), isNotNull);

        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect((body['base_info'] as Map)['channel_version'], isNotEmpty);

        if (request.url.path == '/ilink/bot/getupdates') {
          getUpdatesCalls++;
          if (getUpdatesCalls == 1) {
            // Deliberately omit `; charset=utf-8` in Content-Type to match
            // Tencent iLink server responses and guard against Latin-1 mojibake.
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'ret': 0,
                  'errcode': 0,
                  'get_updates_buf': 'cursor-2',
                  'msgs': [
                    // Bot echo -> must be ignored
                    {
                      'message_id': 'echo-1',
                      'from_user_id': 'bot_1',
                      'message_type': 2,
                      'item_list': [
                        {'type': 1, 'text_item': {'text': '我是机器人'}},
                      ],
                    },
                    // Valid user message with Chinese text
                    {
                      'message_id': 'wx-msg-1',
                      'from_user_id': 'o9cq_owner@im.wechat',
                      'message_type': 1,
                      'message_state': 2,
                      'context_token': 'ctx-wx-777',
                      'item_list': [
                        {'type': 1, 'text_item': {'text': '下午好呀，微信上能收到吗'}},
                      ],
                    },
                    // Duplicate message_id -> deduplicated
                    {
                      'message_id': 'wx-msg-1',
                      'from_user_id': 'o9cq_owner@im.wechat',
                      'message_type': 1,
                      'context_token': 'ctx-wx-777',
                      'item_list': [
                        {'type': 1, 'text_item': {'text': '下午好呀，微信上能收到吗'}},
                      ],
                    },
                  ],
                }),
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          secondPollBuf = body['get_updates_buf'] as String?;
          // Trigger session-expired (-14) on 2nd poll to cleanly stop loop
          return http.Response(
            jsonEncode({'ret': -14, 'errcode': -14, 'errmsg': 'session expired'}),
            200,
          );
        }

        if (request.url.path == '/ilink/bot/getconfig') {
          getConfigCalls++;
          return http.Response(
            jsonEncode({'ret': 0, 'typing_ticket': 'ticket-abc'}),
            200,
          );
        }

        if (request.url.path == '/ilink/bot/sendtyping') {
          expect(body['typing_ticket'], 'ticket-abc');
          typingStatuses.add((body['status'] as num).toInt());
          return http.Response(jsonEncode({'ret': 0}), 200);
        }

        if (request.url.path == '/ilink/bot/sendmessage') {
          sentPayload = body;
          return http.Response(jsonEncode({'ret': 0}), 200);
        }

        return http.Response('not found', 404);
      });

      final now = DateTime.now();
      final binding = ImChannelBinding(
        id: 'wx-1',
        personaId: 'p-1',
        type: ImChannelType.wechatClawBot,
        enabled: true,
        appId: 'bot_wx_99',
        endpointUrl: 'https://ilinkai.weixin.qq.com',
        secret: 'wx-secret-tok',
        allowedSenderIdsRaw: 'o9cq_owner@im.wechat',
        createdAt: now,
        updatedAt: now,
      );

      final adapter = WechatClawBotAdapter(
        binding,
        httpClient: mockHttp,
        random: Random(42),
      );

      final testRes = await adapter.testConnection();
      expect(testRes.success, isTrue);

      final received = <ImInboundMessage>[];
      final sub = adapter.inboundMessages.listen(received.add);
      await adapter.connect();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(received.length, 1);
      expect(received.single.text, '下午好呀，微信上能收到吗');
      expect(received.single.target.senderId, 'o9cq_owner@im.wechat');
      expect(received.single.target.contextToken, 'ctx-wx-777');
      expect(secondPollBuf, 'cursor-2');
      // After -14, adapter transitions cleanly to error state and stops polling.
      expect(adapter.currentStatus.state, ImConnectionState.error);
      expect(adapter.currentStatus.lastError, isNot(contains('wx-secret-tok')));

      // Typing ticket is fetched once and cached for both start (1) & stop (2).
      final configCallsBeforeTyping = getConfigCalls;
      await adapter.sendTyping(received.single.target, isTyping: true);
      await adapter.sendTyping(received.single.target, isTyping: false);
      expect(getConfigCalls - configCallsBeforeTyping, 1);
      expect(typingStatuses, [1, 2]);

      // Send reply verifies full iLink sendmessage schema.
      await adapter.sendText(received.single.target, '收到啦，在微信里也能聊！');
      expect(sentPayload, isNotNull);
      final msgObj = sentPayload!['msg'] as Map<String, dynamic>;
      expect(msgObj['to_user_id'], 'o9cq_owner@im.wechat');
      expect(msgObj['message_type'], 2);
      expect(msgObj['message_state'], 2);
      expect(msgObj['context_token'], 'ctx-wx-777');
      final items = msgObj['item_list'] as List;
      expect((items.first as Map)['type'], 1);
      expect(((items.first as Map)['text_item'] as Map)['text'], '收到啦，在微信里也能聊！');

      await sub.cancel();
      await adapter.dispose();
    });
  });

  group('SQLite v2 -> v3 migration & SecretStore isolation', () {
    test('upgrades a real v2 database losslessly and isolates IM channel secrets', () async {
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('df_im_mig_');
      final dbPath = p.join(tempDir.path, 'legacy_v2.db');

      // Create an authentic v2 schema database first.
      final legacyDb = await openDatabase(
        dbPath,
        version: 2,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE api_providers (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              base_url TEXT NOT NULL,
              api_key TEXT NOT NULL DEFAULT '',
              model TEXT NOT NULL,
              temperature REAL NOT NULL DEFAULT 0.85,
              max_tokens INTEGER NOT NULL DEFAULT 2048,
              context_message_limit INTEGER NOT NULL DEFAULT 60,
              context_token_limit INTEGER NOT NULL DEFAULT 32000,
              created_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE personas (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              tagline TEXT NOT NULL DEFAULT '',
              system_prompt TEXT NOT NULL DEFAULT '',
              greeting TEXT NOT NULL DEFAULT '',
              avatar_emoji TEXT NOT NULL DEFAULT '🌿',
              avatar_color INTEGER NOT NULL DEFAULT 12873038,
              avatar_image_path TEXT,
              user_nickname TEXT NOT NULL DEFAULT '',
              humanized_pacing INTEGER NOT NULL DEFAULT 1,
              provider_id TEXT,
              conversation_summary TEXT NOT NULL DEFAULT '',
              turns_since_memory_extract INTEGER NOT NULL DEFAULT 0,
              compressed_until_message_id TEXT,
              compressed_until_time INTEGER,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE messages (
              id TEXT PRIMARY KEY,
              persona_id TEXT NOT NULL,
              role TEXT NOT NULL,
              content TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              group_id TEXT,
              is_error INTEGER NOT NULL DEFAULT 0,
              FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE TABLE memories (
              id TEXT PRIMARY KEY,
              persona_id TEXT NOT NULL,
              content TEXT NOT NULL,
              category TEXT NOT NULL DEFAULT '其他',
              enabled INTEGER NOT NULL DEFAULT 1,
              created_at INTEGER NOT NULL,
              FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE TABLE context_summaries (
              id TEXT PRIMARY KEY,
              persona_id TEXT NOT NULL,
              summary TEXT NOT NULL,
              from_message_id TEXT,
              to_message_id TEXT,
              from_created_at INTEGER NOT NULL,
              to_created_at INTEGER NOT NULL,
              message_count INTEGER NOT NULL DEFAULT 0,
              estimated_tokens INTEGER NOT NULL DEFAULT 0,
              level INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
            )
          ''');
          final ts = DateTime(2026, 12, 1).millisecondsSinceEpoch;
          await db.insert('personas', {
            'id': 'p-legacy',
            'name': '老朋友',
            'created_at': ts,
            'updated_at': ts,
          });
          await db.insert('messages', {
            'id': 'm-legacy',
            'persona_id': 'p-legacy',
            'role': 'user',
            'content': '升级前的消息',
            'created_at': ts,
          });
        },
      );
      await legacyDb.close();

      // Open with current v3 DatabaseHelper & LocalStore.
      final helper = DatabaseHelper(customPath: dbPath);
      final secrets = InMemorySecretStore();
      final store = LocalStore(helper, secretStore: secrets);

      try {
        final msgs = await store.getMessages('p-legacy');
        expect(msgs.length, 1);
        expect(msgs.single.content, '升级前的消息');
        expect(msgs.single.source, isNull);

        // Save IM channel with secret and verify zero plaintext in SQLite.
        final now = DateTime.now();
        final channel = ImChannelBinding(
          id: 'ch-sec-1',
          personaId: 'p-legacy',
          type: ImChannelType.qqOfficial,
          displayName: '官方通道',
          enabled: true,
          appId: '112233',
          secret: 'ultra-secret-app-key',
          createdAt: now,
          updatedAt: now,
        );
        await store.upsertImChannel(channel);

        final db = await helper.database;
        final rawRows = await db.query('im_channels', where: 'id = ?', whereArgs: ['ch-sec-1']);
        expect(rawRows.length, 1);
        expect(rawRows.single.values.join('|'), isNot(contains('ultra-secret-app-key')));
        expect(secrets.debugSnapshot['dearfriend_im_secret_ch-sec-1'], 'ultra-secret-app-key');

        final loaded = await store.getImChannels();
        expect(loaded.single.secret, 'ultra-secret-app-key');

        // Deleting persona cascades DB row AND cleans SecretStore entry.
        await store.deletePersona('p-legacy');
        expect(await store.getImChannels(), isEmpty);
        expect(secrets.debugSnapshot.containsKey('dearfriend_im_secret_ch-sec-1'), isFalse);
      } finally {
        await helper.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('AppState end-to-end QQ merge & UI smoke tests', () {
    test('merges incoming QQ chat into persona main history, paces capped replies, and tracks turns', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();

      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final secrets = InMemorySecretStore();
      final store = LocalStore(dbHelper, secretStore: secrets);

      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': '收到啦\n我看到了 ||| 刚在发呆 ||| 今天累不累 ||| 晚上早点歇着 ||| 记得吃晚饭',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final createdAdapters = <String, _FakeImAdapter>{};
      final manager = ImChannelManager(
        adapterFactory: (binding) {
          final adapter = _FakeImAdapter(binding);
          createdAdapters[binding.id] = adapter;
          return adapter;
        },
        delayFn: (_) async {},
      );

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockHttp),
        imChannelManager: manager,
        pickPacingTarget: () => 4,
      );

      try {
        await state.initialize();
        await state.saveProvider(
          const ApiProviderConfig(
            id: 'api-1',
            name: 'MockLLM',
            baseUrl: 'https://api.example.com/v1',
            apiKey: 'sk-mock',
            model: 'mock-chat',
          ),
        );

        // Bind channel to the second (currently inactive) persona.
        final inactivePersona = state.personas.firstWhere(
          (p) => p.id != state.activePersonaId,
        );
        final now = DateTime.now();
        final channel = ImChannelBinding(
          id: 'ch-live-1',
          personaId: inactivePersona.id,
          type: ImChannelType.qqOfficial,
          displayName: '苏夏官方 QQ',
          enabled: true,
          appId: '10086',
          secret: 'sec-10086',
          createdAt: now,
          updatedAt: now,
        );
        await state.saveImChannel(channel);

        final fakeAdapter = createdAdapters['ch-live-1']!;
        expect(fakeAdapter.connectCalled, isTrue);
        expect(state.hasOnlineImChannelForPersona(inactivePersona.id), isTrue);

        // Emit an inbound QQ private message.
        fakeAdapter.emitInbound(
          ImInboundMessage(
            channelId: channel.id,
            personaId: inactivePersona.id,
            channelType: ImChannelType.qqOfficial,
            messageId: 'qq-in-1',
            text: '我下班啦！',
            target: const ImReplyTarget(
              senderId: 'owner-openid',
              replyToMessageId: 'qq-in-1',
            ),
            receivedAt: DateTime.now(),
          ),
        );

        // The final typing-off signal follows the async save and turn update.
        await fakeAdapter.replyFinished.future.timeout(const Duration(seconds: 5));

        // QQ Official passive cap = 4 bubbles, tail merged with newline.
        expect(fakeAdapter.sent.length, 4);
        expect(fakeAdapter.sent.map((e) => e.sequence).toList(), [1, 2, 3, 4]);
        expect(fakeAdapter.sent[0].text, '收到啦 我看到了');
        expect(fakeAdapter.sent[3].text, '晚上早点歇着\n记得吃晚饭');
        // Native typing indicator turns on during reply & turns off at the end.
        expect(fakeAdapter.typingEvents.first, isTrue);
        expect(fakeAdapter.typingEvents.last, isFalse);

        // Switching to that persona in UI reveals merged QQ history with source tag.
        await state.selectPersona(inactivePersona.id);
        final qqMsgs = state.messages
            .where((m) => m.source == ImChannelType.qqOfficial.messageSource)
            .toList();
        expect(qqMsgs.length, 5); // 1 user + 4 assistant bubbles
        expect(qqMsgs.first.role, MessageRole.user);
        expect(qqMsgs.first.content, '我下班啦！');
        expect(
          qqMsgs.skip(1).map((m) => m.content),
          fakeAdapter.sent.map((reply) => reply.text),
        );
        expect(
          (await store.getMessages(inactivePersona.id))
              .where((m) => m.source == ImChannelType.qqOfficial.messageSource &&
                  m.role == MessageRole.assistant)
              .map((m) => m.content),
          fakeAdapter.sent.map((reply) => reply.text),
        );

        final updatedPersona = await store.getPersona(inactivePersona.id);
        expect(updatedPersona!.turnsSinceMemoryExtract, 1);
      } finally {
        state.dispose();
        await dbHelper.close();
      }
    });

    testWidgets('renders External IM Channels section, opens modal, and shows QQ badge on synced MessageBubble', (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();

      late DatabaseHelper dbHelper;
      late AppState state;

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
        );
        await state.initialize();
      });

      tester.view.physicalSize = const Size(1200, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const Scaffold(body: SettingsView()),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('外部消息通道'), findsOneWidget);
      expect(find.text('外部通道'), findsOneWidget);

      // Tap Add channel button and verify the modal opens with both channel types.
      await tester.ensureVisible(find.text('添加通道'));
      await tester.tap(find.text('添加通道'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('添加外部消息通道'), findsOneWidget);
      expect(find.text('QQ 官方'), findsOneWidget);
      expect(find.text('OneBot v11'), findsOneWidget);
      expect(find.text('微信 ClawBot'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Verify MessageBubble shows QQ and WeChat source chips appropriately.
      final persona = state.personas.first;
      final syncedQqMsg = ChatMessage(
        id: 'msg-qq-1',
        personaId: persona.id,
        role: MessageRole.assistant,
        content: '在 QQ 上也陪着你呀',
        createdAt: DateTime(2026, 12, 14, 15, 30),
        source: ImChannelType.qqOfficial.messageSource,
      );
      final syncedWxMsg = ChatMessage(
        id: 'msg-wx-1',
        personaId: persona.id,
        role: MessageRole.assistant,
        content: '在微信上也能无缝续聊',
        createdAt: DateTime(2026, 12, 14, 15, 31),
        source: ImChannelType.wechatClawBot.messageSource,
      );

      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.zhHans,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: Column(
                children: [
                  MessageBubble(message: syncedQqMsg, persona: persona),
                  MessageBubble(message: syncedWxMsg, persona: persona),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('QQ'), findsWidgets);
      expect(find.text('微信'), findsWidgets);
      expect(find.text('在 QQ 上也陪着你呀'), findsOneWidget);
      expect(find.text('在微信上也能无缝续聊'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Verify WeChat ClawBot QR modal flow renders QR and transitions to bound.
      final mockQrHttp = MockClient((request) async {
        if (request.url.path == '/ilink/bot/get_bot_qrcode') {
          return http.Response(
            jsonEncode({
              'qrcode': 'qr-ui-1',
              'qrcode_img_content': 'https://liteapp.weixin.qq.com/q/ui_test',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'status': 'confirmed',
            'bot_token': 'ui-bot-tok',
            'ilink_bot_id': 'wx_bot_ui',
            'ilink_user_id': 'u_ui@im.wechat',
          }),
          200,
        );
      });
      final loginClient = WechatClawBotLoginClient(client: mockQrHttp);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showImChannelEditorModal(
                        ctx,
                        wechatLoginClient: loginClient,
                      ),
                      child: const Text('OPEN_MODAL'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_MODAL'));
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('微信 ClawBot'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('生成微信扫码二维码'), findsOneWidget);

      await tester.tap(find.text('生成微信扫码二维码'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('已完成微信 ClawBot 授权'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      state.dispose();
      await tester.runAsync(() => dbHelper.close());
    });
  });
}
