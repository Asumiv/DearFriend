import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/clipboard_image_service.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/im/onebot_v11_adapter.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/proactive_checkin_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/services/token_estimator.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/widgets/chat_composer.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Valid 1x1 transparent PNG bytes for deterministic image tests.
final Uint8List _samplePngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  ),
);

class _TestImAdapter implements ImChannelAdapter {
  _TestImAdapter(this._binding)
      : _status = ImChannelRuntimeStatus(channelId: _binding.id);

  final ImChannelBinding _binding;
  final _inboundCtrl = StreamController<ImInboundMessage>.broadcast();
  final _statusCtrl = StreamController<ImChannelRuntimeStatus>.broadcast();
  ImChannelRuntimeStatus _status;

  final List<({ImReplyTarget target, String text, int sequence})> sent = [];
  final List<bool> typingEvents = [];

  @override
  ImChannelBinding get binding => _binding;

  @override
  Stream<ImInboundMessage> get inboundMessages => _inboundCtrl.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => _statusCtrl.stream;

  @override
  ImChannelRuntimeStatus get currentStatus => _status;

  void emitInbound(ImInboundMessage msg) => _inboundCtrl.add(msg);

  @override
  Future<void> connect() async {
    _status = _status.copyWith(
      state: ImConnectionState.connected,
      accountLabel: 'TestBot',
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
  }

  @override
  Future<ImConnectionTestResult> testConnection() async {
    return const ImConnectionTestResult(success: true, message: 'OK');
  }

  @override
  Future<void> dispose() async {
    await _inboundCtrl.close();
    await _statusCtrl.close();
  }
}

void main() {
  group('Feature 1: Consecutive message debounce coalescing', () {
    test('coalesces rapid in-app user messages into a single LLM request', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final capturedUserTurns = <String>[];
      final mockHttp = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final msgs = body['messages'] as List<dynamic>;
        final last = msgs.last as Map<String, dynamic>;
        capturedUserTurns.add(last['content'].toString());
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '三条都看完啦，慢慢说！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockHttp),
        defaultMessageDebounceEnabled: true,
        debounceDelayOverride: const Duration(milliseconds: 90),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.setAutoCompressEnabled(false);
      await state.saveProvider(
        const ApiProviderConfig(
          id: 'p-1',
          name: 'Test',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'test-model',
        ),
      );

      // Turn off humanized pacing so reply finishes immediately after API call.
      await state.toggleHumanizedPacingForActive();

      await state.sendMessage('刚下班');
      expect(state.isWaitingDebounce, isTrue);
      expect(state.pendingDebounceCount, 1);

      await Future<void>.delayed(const Duration(milliseconds: 35));
      await state.sendMessage('累死了');
      expect(state.pendingDebounceCount, 2);

      await Future<void>.delayed(const Duration(milliseconds: 35));
      await state.sendMessage('今天遇到个超离谱的事');
      expect(state.pendingDebounceCount, 3);

      // Not sent yet while within debounce window.
      expect(capturedUserTurns, isEmpty);

      // Wait for debounce timer to fire and complete generation.
      await state.pendingDebounceFuture;

      expect(state.isWaitingDebounce, isFalse);
      expect(capturedUserTurns.length, 1);
      expect(capturedUserTurns.single, '刚下班\n累死了\n今天遇到个超离谱的事');

      // All 3 separate user bubbles remain persisted in UI history, followed by 1 assistant reply.
      final userBubbles =
          state.messages.where((m) => m.role == MessageRole.user).toList();
      expect(userBubbles.length, 3);
      expect(state.messages.last.role, MessageRole.assistant);
      expect(state.messages.last.content, '三条都看完啦，慢慢说！');

      state.dispose();
      await dbHelper.close();
    });

    test('flushPendingDebounce immediately sends without waiting for timer', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      var apiCalls = 0;
      final mockHttp = MockClient((request) async {
        apiCalls++;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '立刻收到！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockHttp),
        defaultMessageDebounceEnabled: true,
        debounceDelayOverride: const Duration(seconds: 10),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.saveProvider(
        const ApiProviderConfig(
          id: 'p-1',
          name: 'Test',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'test-model',
        ),
      );
      await state.toggleHumanizedPacingForActive();

      await state.sendMessage('急事！');
      expect(state.isWaitingDebounce, isTrue);
      expect(apiCalls, 0);

      await state.flushPendingDebounce();
      expect(state.isWaitingDebounce, isFalse);
      expect(apiCalls, 1);
      expect(state.messages.last.content, '立刻收到！');

      state.dispose();
      await dbHelper.close();
    });

    test('coalesces rapid external IM messages into one LLM call using latest context_token', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final capturedPrompts = <String>[];
      final mockHttp = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final msgs = body['messages'] as List<dynamic>;
        capturedPrompts.add((msgs.last as Map)['content'].toString());
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '微信连发三条都看到啦！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      _TestImAdapter? createdAdapter;
      final imManager = ImChannelManager(
        adapterFactory: (binding) {
          createdAdapter = _TestImAdapter(binding);
          return createdAdapter!;
        },
        delayFn: (_) async {},
      );

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockHttp),
        imChannelManager: imManager,
        defaultMessageDebounceEnabled: true,
        debounceDelayOverride: const Duration(milliseconds: 90),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.setAutoCompressEnabled(false);
      await state.saveProvider(
        const ApiProviderConfig(
          id: 'p-1',
          name: 'Test',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'test-model',
        ),
      );

      final persona = state.activePersona!;
      final now = DateTime.now();
      await state.saveImChannel(
        ImChannelBinding(
          id: 'ch-wx-1',
          personaId: persona.id,
          type: ImChannelType.wechatClawBot,
          enabled: true,
          appId: 'bot_1',
          secret: 'tok_1',
          allowedSenderIdsRaw: 'user_1',
          pacingMode: ImPacingMode.singleMessage,
          createdAt: now,
          updatedAt: now,
        ),
      );

      expect(createdAdapter, isNotNull);
      createdAdapter!.emitInbound(
        ImInboundMessage(
          channelId: 'ch-wx-1',
          personaId: persona.id,
          channelType: ImChannelType.wechatClawBot,
          messageId: 'm-1',
          text: '在吗',
          target: const ImReplyTarget(senderId: 'user_1', contextToken: 'ctx-1'),
          receivedAt: now,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      createdAdapter!.emitInbound(
        ImInboundMessage(
          channelId: 'ch-wx-1',
          personaId: persona.id,
          channelType: ImChannelType.wechatClawBot,
          messageId: 'm-2',
          text: '刚吃完饭',
          target: const ImReplyTarget(senderId: 'user_1', contextToken: 'ctx-2'),
          receivedAt: now.add(const Duration(milliseconds: 30)),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      createdAdapter!.emitInbound(
        ImInboundMessage(
          channelId: 'ch-wx-1',
          personaId: persona.id,
          channelType: ImChannelType.wechatClawBot,
          messageId: 'm-3',
          text: '给你讲个好玩的',
          target: const ImReplyTarget(senderId: 'user_1', contextToken: 'ctx-3'),
          receivedAt: now.add(const Duration(milliseconds: 60)),
        ),
      );

      // Wait for debounce window + reply delivery.
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(capturedPrompts.length, 1);
      expect(capturedPrompts.single, '在吗\n刚吃完饭\n给你讲个好玩的');
      expect(createdAdapter!.sent.length, 1);
      expect(createdAdapter!.sent.single.target.contextToken, 'ctx-3');
      expect(createdAdapter!.sent.single.text, '微信连发三条都看到啦！');

      state.dispose();
      await dbHelper.close();
    });

    testWidgets('shows debounce waiting bar and Reply Now button in HomeScreen', (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      late DatabaseHelper dbHelper;
      late AppState state;

      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '马上回复你！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(client: mockHttp),
          defaultMessageDebounceEnabled: true,
          debounceDelayOverride: const Duration(seconds: 20),
        );
        await state.initialize();
        await state.setAutoMemorySettings(enabled: false, interval: 10);
        await state.saveProvider(
          const ApiProviderConfig(
            id: 'p-1',
            name: 'Test',
            baseUrl: 'https://api.example.com/v1',
            apiKey: 'sk-test',
            model: 'test-model',
          ),
        );
        await state.toggleHumanizedPacingForActive();
      });

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      await tester.runAsync(() => state.sendMessage('第一句'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('立即回复'), findsOneWidget);

      await tester.runAsync(() => state.flushPendingDebounce());
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('立即回复'), findsNothing);
      expect(find.text('马上回复你！'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      // The viewport can start a read receipt during the preceding frame.
      // Let the real SQLite worker and the widget test's fake-zone future
      // finish together before closing that database connection.
      var readSettled = false;
      unawaited(state.chatUnreadSettled.then<void>((_) => readSettled = true));
      for (var i = 0; i < 100 && !readSettled; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(readSettled, isTrue);
      state.dispose();
      await tester.runAsync(() => dbHelper.close());
    });
  });

  group('Feature 2: Image sharing & multimodal vision chat', () {
    test('ChatImageStore saves, sniffs MIME, blocks traversal, encodes data URLs, and cleans up', () async {
      final tempDir = await Directory.systemTemp.createTemp('df_img_store_');
      final store = ChatImageStore(customRootDir: tempDir);
      try {
        await store.ensureRootDir();
        final relPath = await store.saveImageBytes(
          personaId: 'persona-1',
          bytes: _samplePngBytes,
          originalFileName: 'dinner.png',
        );
        expect(relPath, startsWith('chat_images/persona-1/'));
        expect(relPath, endsWith('.png'));

        final file = store.resolveFileSync(relPath);
        expect(file, isNotNull);
        expect(file!.existsSync(), isTrue);

        // Path traversal must be rejected cleanly.
        expect(store.resolveFileSync('../outside.png'), isNull);

        final dataUrl = store.encodeAsDataUrlSync(relPath);
        expect(dataUrl, startsWith('data:image/png;base64,'));

        // Unsupported payload throws FormatException.
        expect(
          () => store.saveImageBytes(
            personaId: 'persona-1',
            bytes: Uint8List.fromList([1, 2, 3, 4]),
            originalFileName: 'not_an_image.txt',
          ),
          throwsFormatException,
        );

        await store.deleteImage(relPath);
        expect(file.existsSync(), isFalse);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('SQLite v3 -> v4 migration adds image_paths losslessly and round-trips in BackupBundle', () async {
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('df_v3_v4_mig_');
      final dbPath = p.join(tempDir.path, 'legacy_v3.db');

      try {
        final legacyDb = await openDatabase(
          dbPath,
          version: 3,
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
                source TEXT,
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
            await db.execute('''
              CREATE TABLE im_channels (
                id TEXT PRIMARY KEY,
                persona_id TEXT NOT NULL,
                channel_type TEXT NOT NULL,
                display_name TEXT NOT NULL DEFAULT '',
                enabled INTEGER NOT NULL DEFAULT 0,
                app_id TEXT NOT NULL DEFAULT '',
                endpoint_url TEXT NOT NULL DEFAULT '',
                allowed_sender_ids TEXT NOT NULL DEFAULT '',
                sandbox INTEGER NOT NULL DEFAULT 0,
                allow_group_at INTEGER NOT NULL DEFAULT 0,
                pacing_mode TEXT NOT NULL DEFAULT 'follow_persona',
                min_reply_interval_ms INTEGER NOT NULL DEFAULT 1500,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
              )
            ''');
            final ts = DateTime(2026, 12, 10).millisecondsSinceEpoch;
            await db.insert('personas', {
              'id': 'p-v3',
              'name': '旧版朋友',
              'created_at': ts,
              'updated_at': ts,
            });
            await db.insert('messages', {
              'id': 'm-v3',
              'persona_id': 'p-v3',
              'role': 'user',
              'content': '升级前的老消息',
              'created_at': ts,
            });
          },
        );
        await legacyDb.close();

        final helper = DatabaseHelper(customPath: dbPath);
        final store = LocalStore(helper, secretStore: InMemorySecretStore());
        try {
          final loadedOld = await store.getMessages('p-v3');
          expect(loadedOld.length, 1);
          expect(loadedOld.single.imagePaths, isEmpty);

          await store.insertMessage(
            ChatMessage(
              id: 'm-v4-img',
              personaId: 'p-v3',
              role: MessageRole.user,
              content: '看我拍的晚霞',
              imagePaths: const ['chat_images/p-v3/sunset.png'],
              createdAt: DateTime(2026, 12, 14, 18, 0),
            ),
          );

          final backup = await store.exportBackup();
          final restored = BackupBundle.fromJsonString(backup.toPrettyJson());
          final imgMsg =
              restored.messages.firstWhere((m) => m.id == 'm-v4-img');
          expect(imgMsg.imagePaths, ['chat_images/p-v3/sunset.png']);
        } finally {
          await helper.close();
        }
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('PromptBuilder merges image+text bursts, caps vision images, keeps plain text as strings, and estimates tokens', () {
      final now = DateTime(2026, 12, 14, 19, 0);
      final persona = Persona(
        id: 'p1',
        name: '大肥鱼',
        tagline: '',
        systemPrompt: '你是朋友。',
        greeting: '',
        humanizedPacing: false,
        createdAt: now,
        updatedAt: now,
      );

      final history = [
        ChatMessage(
          id: '1',
          personaId: 'p1',
          role: MessageRole.user,
          content: '第一张老图',
          imagePaths: const ['img/old.png'],
          createdAt: now,
        ),
        ChatMessage(
          id: '2',
          personaId: 'p1',
          role: MessageRole.assistant,
          content: '好看！',
          createdAt: now.add(const Duration(minutes: 1)),
        ),
        // Consecutive user bubbles: photo first, caption second -> merged into ONE multimodal turn!
        ChatMessage(
          id: '3',
          personaId: 'p1',
          role: MessageRole.user,
          content: '',
          imagePaths: const ['img/new.png'],
          createdAt: now.add(const Duration(minutes: 2)),
        ),
        ChatMessage(
          id: '4',
          personaId: 'p1',
          role: MessageRole.user,
          content: '这是今晚做的面',
          createdAt: now.add(const Duration(minutes: 2, seconds: 2)),
        ),
      ];

      final payload = PromptBuilder.buildRequestMessages(
        persona: persona,
        memories: const [],
        history: history,
        contextLimit: 20,
        now: now.add(const Duration(minutes: 3)),
        imageDataUrlResolver: (path) => 'data:image/png;base64,FAKE_$path',
        maxVisionImages: 1,
      );

      expect(payload.length, 4); // system + old turn + assistant + merged new turn
      // Older image beyond maxVisionImages=1 gracefully degrades to plain text with [图片].
      expect(payload[1]['content'], isA<String>());
      expect(payload[1]['content'], contains('第一张老图'));
      expect(payload[1]['content'], contains('[图片]'));

      // Plain assistant text stays a plain String (never array).
      expect(payload[2]['content'], '好看！');

      // Newest merged user turn is multimodal array with caption + image_url!
      final latestContent = payload[3]['content'] as List<dynamic>;
      expect(latestContent.length, 2);
      expect((latestContent[0] as Map)['text'], '这是今晚做的面');
      expect(
        ((latestContent[1] as Map)['image_url'] as Map)['url'],
        'data:image/png;base64,FAKE_img/new.png',
      );

      // TokenEstimator counts image tokens cleanly.
      expect(
        TokenEstimator.estimateMessage(payload[3]),
        greaterThanOrEqualTo(TokenEstimator.estimatedTokensPerImage),
      );
    });

    test('AppState sends multimodal images, shows friendly hint on vision-unsupported models, and cleans up files on delete', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('df_state_img_');
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
      final imageStore = ChatImageStore(customRootDir: tempDir);

      try {
        var failVision = false;
        Map<String, dynamic>? capturedLastMsg;
        final mockHttp = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final msgs = body['messages'] as List<dynamic>;
          capturedLastMsg = msgs.last as Map<String, dynamic>;

          if (failVision) {
            return http.Response(
              jsonEncode({
                'error': {
                  'message': 'This model does not support image_url inputs.',
                },
              }),
              400,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '哇，这碗面看起来好香！'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final state = AppState(
          store: store,
          chatService: OpenAiChatService(client: mockHttp),
          imageStore: imageStore,
        );
        await state.initialize();
        await state.setAutoMemorySettings(enabled: false, interval: 10);
        await state.saveProvider(
          const ApiProviderConfig(
            id: 'p-vision',
            name: 'Vision',
            baseUrl: 'https://api.example.com/v1',
            apiKey: 'sk-test',
            model: 'gpt-4o',
          ),
        );
        await state.toggleHumanizedPacingForActive();

        await state.sendMessage(
          '给你看晚饭',
          images: [
            PendingChatImage(bytes: _samplePngBytes, fileName: 'noodle.png'),
          ],
        );

        expect(capturedLastMsg, isNotNull);
        final parts = capturedLastMsg!['content'] as List<dynamic>;
        expect((parts[0] as Map)['text'], '给你看晚饭');
        expect(
          ((parts[1] as Map)['image_url'] as Map)['url'].toString(),
          startsWith('data:image/png;base64,'),
        );
        expect(state.messages.last.content, '哇，这碗面看起来好香！');

        final userImgMsg = state.messages.firstWhere((m) => m.hasImages);
        final storedFile = state.resolveChatImageFile(userImgMsg.imagePaths.single);
        expect(storedFile, isNotNull);
        expect(storedFile!.existsSync(), isTrue);

        // Verify vision-unsupported error produces helpful Chinese guidance.
        failVision = true;
        await state.sendMessage(
          '',
          images: [
            PendingChatImage(bytes: _samplePngBytes, fileName: 'second.png'),
          ],
        );
        expect(state.messages.last.isError, isTrue);
        expect(state.messages.last.content, contains('不支持识图'));

        // Deleting a message deletes its managed image file on disk.
        await state.deleteMessage(userImgMsg);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(storedFile.existsSync(), isFalse);

        state.dispose();
        await dbHelper.close();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('OneBotV11Adapter extracts image URLs and AppState forwards inbound QQ photos to vision LLM', () async {
      // 1. Unit check segment array + CQ string extraction.
      expect(
        OneBotV11Adapter.extractImageUrls(
          rawMessage: [
            {'type': 'text', 'data': {'text': '看猫'}},
            {
              'type': 'image',
              'data': {'url': 'https://cdn.example.com/cat.png'},
            },
          ],
        ),
        ['https://cdn.example.com/cat.png'],
      );
      expect(
        OneBotV11Adapter.extractImageUrls(
          rawMessage: '[CQ:image,file=abc.png,url=https://cdn.example.com/a.png?x=1&amp;y=2] 哈哈',
        ),
        ['https://cdn.example.com/a.png?x=1&y=2'],
      );

      // 2. End-to-end inbound IM image download + multimodal LLM call.
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('df_im_img_');
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
      final imageStore = ChatImageStore(customRootDir: tempDir);

      try {
        Map<String, dynamic>? capturedLastMsg;
        final mockHttp = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          capturedLastMsg = (body['messages'] as List).last as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'QQ 里发的小猫太可爱了！'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        _TestImAdapter? createdAdapter;
        final imManager = ImChannelManager(
          adapterFactory: (binding) {
            createdAdapter = _TestImAdapter(binding);
            return createdAdapter!;
          },
          delayFn: (_) async {},
        );

        final state = AppState(
          store: store,
          chatService: OpenAiChatService(client: mockHttp),
          imChannelManager: imManager,
          imageStore: imageStore,
          remoteImageDownloader: (_) async => _samplePngBytes,
        );
        await state.initialize();
        await state.setAutoMemorySettings(enabled: false, interval: 10);
        await state.saveProvider(
          const ApiProviderConfig(
            id: 'p-1',
            name: 'Vision',
            baseUrl: 'https://api.example.com/v1',
            apiKey: 'sk-test',
            model: 'gpt-4o',
          ),
        );

        final persona = state.activePersona!;
        final now = DateTime.now();
        await state.saveImChannel(
          ImChannelBinding(
            id: 'ch-ob-img',
            personaId: persona.id,
            type: ImChannelType.oneBotV11,
            enabled: true,
            endpointUrl: 'ws://127.0.0.1:3001',
            allowedSenderIdsRaw: '123456',
            pacingMode: ImPacingMode.singleMessage,
            createdAt: now,
            updatedAt: now,
          ),
        );

        createdAdapter!.emitInbound(
          ImInboundMessage(
            channelId: 'ch-ob-img',
            personaId: persona.id,
            channelType: ImChannelType.oneBotV11,
            messageId: 'ob-1',
            text: '',
            imageUrls: const ['https://cdn.example.com/cat.png'],
            target: const ImReplyTarget(senderId: '123456'),
            receivedAt: now,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(capturedLastMsg, isNotNull);
        expect(capturedLastMsg!['content'], isA<List<dynamic>>());
        expect(createdAdapter!.sent.length, 1);
        expect(createdAdapter!.sent.single.text, 'QQ 里发的小猫太可爱了！');

        state.dispose();
        await dbHelper.close();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    testWidgets('MessageBubble renders attached image and opens fullscreen lightbox on tap', (tester) async {
      late Directory tempDir;
      late ChatImageStore imageStore;
      late String relPath;

      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('df_bubble_img_');
        imageStore = ChatImageStore(customRootDir: tempDir);
        await imageStore.ensureRootDir();
        relPath = await imageStore.saveImageBytes(
          personaId: 'p1',
          bytes: _samplePngBytes,
          originalFileName: 'photo.png',
        );
      });
      addTearDown(() async {
        await tester.runAsync(() => tempDir.delete(recursive: true));
      });

      final now = DateTime(2026, 12, 14, 19, 30);
      final persona = Persona(
        id: 'p1',
        name: '大肥鱼',
        tagline: '',
        systemPrompt: '',
        greeting: '',
        createdAt: now,
        updatedAt: now,
      );
      final msg = ChatMessage(
        id: 'm1',
        personaId: 'p1',
        role: MessageRole.user,
        content: '看看这张图',
        imagePaths: [relPath],
        createdAt: now,
      );

      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.zhHans,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: MessageBubble(
                message: msg,
                persona: persona,
                imageFileResolver: imageStore.resolveFileSync,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('看看这张图'), findsOneWidget);

      // Tap image to open fullscreen lightbox.
      await tester.tap(find.byType(Image));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(InteractiveViewer), findsOneWidget);

      // Close lightbox via close icon button.
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(InteractiveViewer), findsNothing);
    });

    testWidgets('ChatComposer icon-only image button and Ctrl+V image/text paste', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      List<PendingChatImage> clipboardImages = [
        PendingChatImage(bytes: _samplePngBytes, fileName: 'pasted.png'),
      ];
      ClipboardImageService.debugReaderOverride = () async => clipboardImages;
      addTearDown(() => ClipboardImageService.debugReaderOverride = null);

      String? sentText;
      List<PendingChatImage> sentImages = const [];

      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.zhHans,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                personaName: '大肥鱼',
                isGenerating: false,
                onDispatch: (text, images, _, accept) async {
                  sentText = text;
                  sentImages = images;
                  accept();
                },
                onStop: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Icon-only image button without text label.
      expect(find.byIcon(Icons.image_outlined), findsOneWidget);
      expect(find.text('图片'), findsNothing);

      // Focus input and press Ctrl+V to paste clipboard image.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 200));

      // Thumbnail preview should now appear in composer.
      expect(find.byType(Image), findsOneWidget);

      // Press Enter to submit image-only message.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      // The shortcut hands the image to dispatch without advancing a timer.
      expect(sentText, '');
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;
      expect(sentImages.length, 1);
      expect(sentImages.single.fileName, 'pasted.png');
    });
  });

  group('Feature 3: Proactive check-ins & commitment reminders', () {
    test('ProactiveCheckinService enforces quiet hours, anti-spam double-text guard, and does not expose unapproved events', () {
      // Overnight quiet hours 23:00 -> 08:00
      expect(
        ProactiveCheckinService.isInQuietHours(
          now: DateTime(2026, 12, 14, 23, 30),
          enabled: true,
          startHour: 23,
          endHour: 8,
        ),
        isTrue,
      );
      expect(
        ProactiveCheckinService.isInQuietHours(
          now: DateTime(2026, 12, 15, 2, 15),
          enabled: true,
          startHour: 23,
          endHour: 8,
        ),
        isTrue,
      );
      expect(
        ProactiveCheckinService.isInQuietHours(
          now: DateTime(2026, 12, 15, 8, 0),
          enabled: true,
          startHour: 23,
          endHour: 8,
        ),
        isFalse,
      );
      // Same-day quiet hours 13:00 -> 15:00
      expect(
        ProactiveCheckinService.isInQuietHours(
          now: DateTime(2026, 12, 14, 14, 0),
          enabled: true,
          startHour: 13,
          endHour: 15,
        ),
        isTrue,
      );

      final t0 = DateTime(2026, 12, 13, 10, 0);
      final persona = Persona(
        id: 'p1',
        name: '大肥鱼',
        tagline: '',
        systemPrompt: '你是蓝色小鲸鱼娘。',
        greeting: '你好呀',
        proactiveEnabled: true,
        proactiveIdleHours: 12,
        createdAt: t0,
        updatedAt: t0,
      );

      // Greeting-only history must not trigger proactive messages.
      expect(
        ProactiveCheckinService.shouldTriggerAutoCheckin(
          persona: persona,
          history: [
            ChatMessage(
              id: 'g1',
              personaId: 'p1',
              role: MessageRole.assistant,
              content: '你好呀',
              createdAt: t0,
            ),
          ],
          now: t0.add(const Duration(hours: 20)),
        ),
        isFalse,
      );

      // Real conversation past 12h triggers cleanly.
      final history = [
        ChatMessage(
          id: 'u1',
          personaId: 'p1',
          role: MessageRole.user,
          content: '周末记得提醒我去看牙医',
          createdAt: t0,
        ),
        ChatMessage(
          id: 'a1',
          personaId: 'p1',
          role: MessageRole.assistant,
          content: '好嘞，记下来啦！',
          createdAt: t0.add(const Duration(minutes: 1)),
        ),
      ];
      expect(
        ProactiveCheckinService.shouldTriggerAutoCheckin(
          persona: persona,
          history: history,
          now: t0.add(const Duration(hours: 11)),
        ),
        isFalse,
      );
      expect(
        ProactiveCheckinService.shouldTriggerAutoCheckin(
          persona: persona,
          history: history,
          now: t0.add(const Duration(hours: 13)),
        ),
        isTrue,
      );

      // Never double-text if latest message is already proactive.
      expect(
        ProactiveCheckinService.shouldTriggerAutoCheckin(
          persona: persona,
          history: [
            ...history,
            ChatMessage(
              id: 'pro-1',
              personaId: 'p1',
              role: MessageRole.assistant,
              content: '今天牙医看得怎么样啦？',
              source: ChatMessage.proactiveSource,
              createdAt: t0.add(const Duration(hours: 13)),
            ),
          ],
          now: t0.add(const Duration(hours: 40)),
        ),
        isFalse,
      );

      // A generic greeting must not reveal even the rolling chat summary.
      final payload = ProactiveCheckinService.buildProactivePayload(
        persona: persona.copyWith(conversationSummary: '周末要去看牙医'),
        lastInteractionAt: t0,
        contextLimit: 10,
        now: t0.add(const Duration(hours: 13)),
      );
      expect(payload.first['content'].toString(), isNot(contains('周末要去看牙医')));
      expect(payload.any((m) => m['role'] == 'user' &&
          m['content'].toString().contains('周末要去看牙医')), isFalse);
    });

    test('AppState runs proactive cycle outside quiet hours, tracks unread dot, pushes to WeChat/QQ Official, and avoids double-texting', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final capturedBodies = <String>[];
      final mockHttp = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final msgs = body['messages'] as List<dynamic>;
        capturedBodies.add(msgs.where((m) => m['role'] == 'user')
            .map((m) => m['content'].toString()).join('\n'));
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '好久没动静啦 ||| 周末看牙医还顺利吗？'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final adaptersById = <String, _TestImAdapter>{};
      final imManager = ImChannelManager(
        adapterFactory: (binding) {
          final adapter = _TestImAdapter(binding);
          adaptersById[binding.id] = adapter;
          return adapter;
        },
        delayFn: (_) async {},
      );

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockHttp),
        imChannelManager: imManager,
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.saveProvider(
        const ApiProviderConfig(
          id: 'p-1',
          name: 'Test',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'test-model',
        ),
      );

      // Enable proactive check-in on the second persona (not currently active) to test unread indicator too!
      final targetPersona = state.personas.last;
      final oldTime = DateTime(2026, 12, 13, 9, 0);
      await store.clearMessages(targetPersona.id);
      await state.savePersona(
        targetPersona.copyWith(
          proactiveEnabled: true,
          proactiveIdleHours: 12,
        ),
      );
      await store.insertMessage(
        ChatMessage(
          id: 'old-u1',
          personaId: targetPersona.id,
          role: MessageRole.user,
          content: '明天要去体检',
          createdAt: oldTime,
        ),
      );
      await store.upsertMemory(
        MemoryItem(
          id: 'm-commit',
          personaId: targetPersona.id,
          content: '约好周末去体检',
          category: '约定',
          createdAt: oldTime,
        ),
      );

      // Bind an online WeChat ClawBot with a saved context_token + a QQ Official channel (which should be skipped).
      await state.saveImChannel(
        ImChannelBinding(
          id: 'ch-wx-pro',
          personaId: targetPersona.id,
          type: ImChannelType.wechatClawBot,
          enabled: true,
          appId: 'wx_bot',
          secret: 'wx_tok',
          allowedSenderIdsRaw: 'o9_owner@im.wechat',
          lastSenderId: 'o9_owner@im.wechat',
          lastContextToken: 'ctx-saved-123',
          createdAt: oldTime,
          updatedAt: oldTime,
        ),
      );
      await state.saveImChannel(
        ImChannelBinding(
          id: 'ch-qq-pro',
          personaId: targetPersona.id,
          type: ImChannelType.qqOfficial,
          enabled: true,
          appId: 'qq_bot',
          secret: 'qq_sec',
          lastSenderId: 'qq_openid_1',
          createdAt: oldTime,
          updatedAt: oldTime,
        ),
      );

      // 1. During quiet hours (23:30) -> must NOT trigger.
      final quietCount = await state.runProactiveCheckCycle(
        now: DateTime(2026, 12, 14, 23, 30),
      );
      expect(quietCount, 0);
      expect(capturedBodies, isEmpty);

      // 2. Outside quiet hours (10:00 next day, >24h idle) -> triggers once!
      final daytime = DateTime(2026, 12, 14, 10, 0);
      final sentCount = await state.runProactiveCheckCycle(now: daytime);
      expect(sentCount, 1);
      expect(capturedBodies.length, 1);
      expect(capturedBodies.single, isNot(contains('约好周末去体检')));

      // Non-active persona gains unread badge, cleared upon selecting it.
      expect(state.hasUnreadProactive(targetPersona.id), isTrue);
      await state.selectPersona(targetPersona.id);
      expect(state.hasUnreadProactive(targetPersona.id), isFalse);

      // Saved messages have proactive source and capped to 2 bubbles.
      final proactiveMsgs =
          state.messages.where((m) => m.isProactive).toList();
      expect(proactiveMsgs.length, 2);
      expect(proactiveMsgs.first.isFromExternalIm, isFalse);

      // Both channels preserve the persona's two proactive bubbles.
      expect(adaptersById['ch-wx-pro']!.sent.length, 2);
      expect(
        adaptersById['ch-wx-pro']!.sent.first.target.contextToken,
        'ctx-saved-123',
      );
      final qqSent = adaptersById['ch-qq-pro']!.sent;
      expect(qqSent.map((m) => m.text), ['好久没动静啦', '周末看牙医还顺利吗？']);
      expect(qqSent.map((m) => m.sequence), [1, 2]);
      expect(qqSent.map((m) => m.target.senderId), everyElement('qq_openid_1'));

      // 3. Running again 48h later without user reply -> anti-spam blocks!
      final secondCount = await state.runProactiveCheckCycle(
        now: daytime.add(const Duration(hours: 48)),
      );
      expect(secondCount, 0);

      state.dispose();
      await dbHelper.close();
    });

    testWidgets('MessageBubble displays proactive check-in badge instead of QQ badge', (tester) async {
      final now = DateTime(2026, 12, 14, 10, 0);
      final persona = Persona(
        id: 'p1',
        name: '大肥鱼',
        tagline: '',
        systemPrompt: '',
        greeting: '',
        createdAt: now,
        updatedAt: now,
      );
      final msg = ChatMessage(
        id: 'pro-msg-1',
        personaId: 'p1',
        role: MessageRole.assistant,
        content: '中午记得好好吃饭呀！',
        source: ChatMessage.proactiveSource,
        createdAt: now,
      );

      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.zhHans,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: MessageBubble(
                message: msg,
                persona: persona,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('主动问候'), findsWidgets);
      expect(find.text('QQ'), findsNothing);
      expect(find.text('中午记得好好吃饭呀！'), findsOneWidget);
    });
  });
}
