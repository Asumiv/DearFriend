import 'dart:async';
import 'dart:convert';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/memory_extractor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/pacing_engine.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('ApiProviderConfig URL normalization', () {
    test('handles bare host, trailing slashes, /v1, and full endpoint', () {
      const p1 = ApiProviderConfig(
        id: '1',
        name: 'A',
        baseUrl: 'https://api.deepseek.com',
        apiKey: 'k',
        model: 'deepseek-flash',
      );
      expect(p1.chatCompletionsUrl, 'https://api.deepseek.com/v1/chat/completions');
      expect(p1.modelsUrl, 'https://api.deepseek.com/v1/models');

      const p2 = ApiProviderConfig(
        id: '2',
        name: 'B',
        baseUrl: 'https://proxy.example.com/v1/',
        apiKey: 'k',
        model: 'gpt-4o-mini',
      );
      expect(p2.chatCompletionsUrl, 'https://proxy.example.com/v1/chat/completions');

      const p3 = ApiProviderConfig(
        id: '3',
        name: 'C',
        baseUrl: 'https://proxy.example.com/v1/chat/completions',
        apiKey: 'k',
        model: 'gpt-4o-mini',
      );
      expect(p3.chatCompletionsUrl, 'https://proxy.example.com/v1/chat/completions');
    });
  });

  group('PacingEngine', () {
    test('splits explicit ||| delimiter into bubbles', () {
      final parts = PacingEngine.splitReply('刚下班吗 ||| 今天辛苦啦 ||| 晚饭想吃点啥');
      expect(parts, ['刚下班吗', '今天辛苦啦', '晚饭想吃点啥']);
    });

    test('protects fenced code blocks from being split', () {
      const raw = '看这段代码：\n```dart\nprint("a ||| b");\n```\n很简单吧';
      final parts = PacingEngine.splitReply(raw);
      expect(parts.length, 1);
      expect(parts.first, contains('```dart'));
    });

    test('returns single bubble when disabled', () {
      final parts = PacingEngine.splitReply('第一句 ||| 第二句', enabled: false);
      expect(parts, ['第一句 ||| 第二句']);
    });

    test('computes bounded typing delays', () {
      final d0 = PacingEngine.computeTypingDelay('你好', index: 0);
      final d1 = PacingEngine.computeTypingDelay('这是一段稍微长一点点的聊天回复内容', index: 1);
      expect(d0.inMilliseconds, inInclusiveRange(220, 750));
      expect(d1.inMilliseconds, inInclusiveRange(550, 1900));
    });
  });

  group('PromptBuilder', () {
    test('injects enabled memories only and merges consecutive split bubbles', () {
      final now = DateTime(2026, 12, 13, 20, 0);
      final persona = Persona(
        id: 'p1',
        name: '林深',
        tagline: '',
        systemPrompt: '你是一位温和的朋友。',
        greeting: '嗨',
        userNickname: '阿明',
        humanizedPacing: true,
        conversationSummary: '上次聊到准备去云南旅行。',
        createdAt: now,
        updatedAt: now,
      );

      final memories = [
        MemoryItem(
          id: 'm1',
          personaId: 'p1',
          content: '喜欢喝燕麦拿铁',
          category: '偏好',
          enabled: true,
          createdAt: now,
        ),
        MemoryItem(
          id: 'm2',
          personaId: 'p1',
          content: '已关闭的记忆',
          category: '其他',
          enabled: false,
          createdAt: now,
        ),
      ];

      final history = [
        ChatMessage(
          id: 'c1',
          personaId: 'p1',
          role: MessageRole.user,
          content: '我回来了',
          createdAt: now,
        ),
        ChatMessage(
          id: 'c2',
          personaId: 'p1',
          role: MessageRole.assistant,
          content: '欢迎回来',
          createdAt: now,
        ),
        ChatMessage(
          id: 'c3',
          personaId: 'p1',
          role: MessageRole.assistant,
          content: '今天累不累',
          createdAt: now,
        ),
        ChatMessage(
          id: 'c4',
          personaId: 'p1',
          role: MessageRole.assistant,
          content: '网络报错',
          createdAt: now,
          isError: true,
        ),
      ];

      final req = PromptBuilder.buildRequestMessages(
        persona: persona,
        memories: memories,
        history: history,
        contextLimit: 20,
        now: now,
      );

      expect(req.first['role'], 'system');
      expect(req.first['content'], contains('喜欢喝燕麦拿铁'));
      expect(req.first['content'], isNot(contains('已关闭的记忆')));
      expect(req.first['content'], contains('云南旅行'));
      expect(req.first['content'], contains('阿明'));
      expect(req.first['content'], contains(PromptBuilder.splitDelimiter));

      // User + merged assistant turn (error message skipped)
      expect(req.length, 3);
      expect(req[1]['role'], 'user');
      expect(req[2]['role'], 'assistant');
      expect(req[2]['content'], '欢迎回来 ||| 今天累不累');
    });
  });

  group('MemoryExtractor parsing & dedup', () {
    test('parses fenced JSON, normalizes category, and deduplicates', () {
      final extractor = MemoryExtractor(OpenAiChatService());
      final existing = [
        MemoryItem(
          id: 'e1',
          personaId: 'p1',
          content: '喜欢喝冰美式',
          category: '偏好',
          createdAt: DateTime(2026, 1, 1),
        ),
      ];

      const raw = '''
好的，这是整理结果：
```json
{
  "memories": [
    {"category": "偏好", "content": "喜欢喝冰美式！"},
    {"category": "约定", "content": "周末一起看新上映的电影"},
    {"category": "未知分类", "content": "养了一只橘猫叫年糕"}
  ],
  "summary": "聊了周末计划和家里的橘猫年糕。"
}
```
''';

      final result = extractor.parseExtractionResponse(
        raw: raw,
        personaId: 'p1',
        existingMemories: existing,
      );

      expect(result.newMemories.length, 2);
      expect(result.newMemories[0].category, '约定');
      expect(result.newMemories[0].content, '周末一起看新上映的电影');
      expect(result.newMemories[1].category, '其他');
      expect(result.newMemories[1].content, '养了一只橘猫叫年糕');
      expect(result.updatedSummary, '聊了周末计划和家里的橘猫年糕。');
    });
  });

  group('OpenAiChatService pure-chat contract', () {
    test('sends pure chat payload without tools and streams SSE chunks', () async {
      Map<String, dynamic>? capturedBody;

      final mockClient = MockClient.streaming((request, bodyStream) async {
        final rawBody = await bodyStream.bytesToString();
        capturedBody = jsonDecode(rawBody) as Map<String, dynamic>;

        const sse =
            'data: {"choices":[{"delta":{"content":"你好"}}]}\n\n'
            'data: {"choices":[{"delta":{"content":"呀！"}}]}\n\n'
            'data: [DONE]\n\n';
        return http.StreamedResponse(
          Stream.value(utf8.encode(sse)),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final service = OpenAiChatService(client: mockClient);
      const provider = ApiProviderConfig(
        id: 'p1',
        name: 'Test',
        baseUrl: 'https://api.example.com',
        apiKey: 'sk-test',
        model: 'test-model',
      );

      final chunks = await service
          .streamChatCompletion(
            provider: provider,
            messages: const [
              {'role': 'user', 'content': 'hi'},
            ],
          )
          .toList();

      expect(chunks.join(), '你好呀！');
      expect(capturedBody, isNotNull);
      expect(capturedBody!.containsKey('tools'), isFalse);
      expect(capturedBody!.containsKey('functions'), isFalse);
      expect(capturedBody!['stream'], isTrue);
    });
  });

  group('LocalStore SQLite, SecretStore isolation & Backup round-trip', () {
    late DatabaseHelper dbHelper;
    late InMemorySecretStore secretStore;
    late LocalStore store;

    setUp(() {
      DatabaseHelper.ensurePlatformInitialized();
      dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      secretStore = InMemorySecretStore();
      store = LocalStore(dbHelper, secretStore: secretStore);
    });

    tearDown(() async {
      await dbHelper.close();
    });

    test('never stores plaintext API keys in SQLite and cleans up on delete', () async {
      const api = ApiProviderConfig(
        id: 'api-sec-1',
        name: 'Secure Provider',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-top-secret-key',
        model: 'deepseek-flash',
      );
      await store.upsertProvider(api);

      // Raw SQLite row must NOT contain the plaintext API key.
      final db = await dbHelper.database;
      final rawRows = await db.query('api_providers', where: 'id = ?', whereArgs: ['api-sec-1']);
      expect(rawRows.length, 1);
      expect(rawRows.first['api_key'], '');

      // SecretStore holds the secret, and getProviders() reconstructs it.
      expect(secretStore.debugSnapshot.values, contains('sk-top-secret-key'));
      final loaded = await store.getProviders();
      expect(loaded.single.apiKey, 'sk-top-secret-key');

      // Deleting provider removes secret from SecretStore as well.
      await store.deleteProvider('api-sec-1');
      expect(secretStore.debugSnapshot, isEmpty);
    });

    test('transparently migrates legacy plaintext SQLite API keys into SecretStore', () async {
      final db = await dbHelper.database;
      await db.insert('api_providers', {
        'id': 'legacy-1',
        'name': 'Legacy Provider',
        'base_url': 'https://api.deepseek.com/v1',
        'api_key': 'sk-legacy-plaintext',
        'model': 'deepseek-flash',
        'temperature': 0.85,
        'max_tokens': 2048,
        'context_message_limit': 30,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });

      final loaded = await store.getProviders();
      expect(loaded.single.apiKey, 'sk-legacy-plaintext');

      // Verify legacy plaintext was wiped from SQLite and moved to SecretStore.
      final rawRows = await db.query('api_providers', where: 'id = ?', whereArgs: ['legacy-1']);
      expect(rawRows.first['api_key'], '');
      expect(secretStore.debugSnapshot.values, contains('sk-legacy-plaintext'));
    });

    test('exports without API keys by default and restores securely', () async {
      await store.seedDefaultsIfEmpty();
      const api = ApiProviderConfig(
        id: 'api-1',
        name: 'Secret Provider',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-super-secret',
        model: 'gpt-4o-mini',
      );
      await store.upsertProvider(api);

      final personas = await store.getPersonas();
      expect(personas.length, 2);
      expect(personas.first.name, '大肥鱼');
      expect(personas.first.avatarImagePath, 'assets/avatars/dafeiyu.png');

      final mem = MemoryItem(
        id: 'mem-1',
        personaId: personas.first.id,
        content: '正在开发 DearFriend',
        category: '经历',
        createdAt: DateTime.now(),
      );
      await store.upsertMemory(mem);

      // Export without providers
      final safeBackup = await store.exportBackup(includeProviders: false);
      expect(safeBackup.providers, isEmpty);
      expect(safeBackup.memories.length, 1);

      final rawJson = safeBackup.toPrettyJson();
      expect(rawJson, isNot(contains('sk-super-secret')));

      // Parse back and replace-restore
      final parsed = BackupBundle.fromJsonString(rawJson);
      final importRes = await store.importBackup(
        parsed,
        mode: ImportMode.replace,
        importProviders: false,
      );
      expect(importRes.personasCount, 2);
      expect(importRes.memoriesCount, 1);
      final restoredPersonas = await store.getPersonas();
      expect(
        restoredPersonas.firstWhere((p) => p.name == '大肥鱼').avatarImagePath,
        'assets/avatars/dafeiyu.png',
      );
      // Existing local provider remains untouched when importProviders is false
      expect((await store.getProviders()).single.apiKey, 'sk-super-secret');

      // Importing backup with providers stores key in SecretStore, never SQLite.
      final withKeyBackup = await store.exportBackup(includeProviders: true);
      expect(withKeyBackup.providers.single.apiKey, 'sk-super-secret');
      await store.deleteProvider('api-1');
      await store.importBackup(
        withKeyBackup,
        mode: ImportMode.merge,
        importProviders: true,
      );
      final db = await dbHelper.database;
      final rawRow = (await db.query('api_providers', where: 'id = ?', whereArgs: ['api-1'])).single;
      expect(rawRow['api_key'], '');
      expect((await store.getProviders()).single.apiKey, 'sk-super-secret');
    });
  });

  group('Clade UI workspace smoke tests', () {
    testWidgets('renders desktop workspace tabs, theme toggle, and command palette cleanly',
        (tester) async {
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

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: Consumer<AppState>(
            builder: (context, s, _) => MaterialApp(
              themeMode: s.themeMode,
              theme: AppTheme.build(Brightness.light),
              darkTheme: AppTheme.build(Brightness.dark),
              home: const HomeScreen(),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Verify Clade masthead & default Chat workspace
      expect(find.text('DearFriend'), findsOneWidget);
      expect(find.text('对话'), findsOneWidget);
      expect(find.text('朋友'), findsWidgets);
      expect(find.text('记忆'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);

      // Switch to Friends gallery
      await tester.tap(find.text('朋友').first);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('创建新朋友'), findsOneWidget);

      // Switch to Memory archive
      await tester.tap(find.text('记忆'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('对话前情摘要'), findsOneWidget);

      // Switch to Settings shell
      await tester.tap(find.text('设置'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('API 接口配置'), findsOneWidget);
      expect(find.text('外观主题'), findsWidgets);

      // Open Command Palette via search button
      await tester.tap(find.text('快速跳转…'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('ESC'), findsOneWidget);

      // Close palette & dispose cleanly
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(milliseconds: 250));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      state.dispose();
      await tester.runAsync(() => dbHelper.close());
    });

    testWidgets('renders mobile responsive bottom navigation without overflow',
        (tester) async {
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

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.dark),
            home: const HomeScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('DearFriend'), findsOneWidget);
      expect(find.text('对话'), findsOneWidget);
      expect(find.text('朋友'), findsOneWidget);
      expect(find.text('记忆'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);

      await tester.tap(find.text('朋友'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('新建一位朋友'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      state.dispose();
      await tester.runAsync(() => dbHelper.close());
    });

    testWidgets('switches language live between zh-Hans, zh-Hant, and English in Settings',
        (tester) async {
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

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: Consumer<AppState>(
            builder: (context, s, _) => AppL10nScope(
              l10n: AppL10n.of(s.language),
              child: MaterialApp(
                locale: s.language.locale,
                theme: AppTheme.build(Brightness.light),
                home: const HomeScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Navigate to Settings
      await tester.tap(find.text('设置'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('简体中文'), findsOneWidget);
      expect(find.text('繁體中文'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);

      // Switch to Traditional Chinese
      await tester.ensureVisible(find.text('繁體中文'));
      await tester.tap(find.text('繁體中文'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(state.language, AppLanguage.zhHant);
      expect(find.text('對話'), findsOneWidget);
      expect(find.text('記憶'), findsOneWidget);
      expect(find.text('外觀主題'), findsWidgets);

      // Switch to English
      await tester.ensureVisible(find.text('English'));
      await tester.tap(find.text('English'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(state.language, AppLanguage.en);
      expect(find.text('Chat'), findsOneWidget);
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('Memory'), findsOneWidget);
      expect(find.text('Appearance'), findsWidgets);

      // Verify persistence in SharedPreferences
      final savedCode = await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        return prefs.getString('app_language');
      });
      expect(savedCode, 'en');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      state.dispose();
      await tester.runAsync(() => dbHelper.close());
    });
  });
}
