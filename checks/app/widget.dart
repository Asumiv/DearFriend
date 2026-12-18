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
import 'package:dear_friend/services/desktop_window_service.dart';
import 'package:dear_friend/services/memory_extractor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/pacing_engine.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter/rendering.dart';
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
          content: '我回来了，还想喝燕麦拿铁。',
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
      expect(req.first['content'], isNot(contains('喜欢喝燕麦拿铁')));
      expect(req.first['content'], isNot(contains('云南旅行')));
      expect(req[1]['content'], contains('喜欢喝燕麦拿铁'));
      expect(req[1]['content'], isNot(contains('已关闭的记忆')));
      expect(req[1]['content'], contains('云南旅行'));
      expect(req.first['content'], contains('阿明'));
      expect(req.first['content'], contains(PromptBuilder.splitDelimiter));

      // Background data + user + merged assistant turn (error skipped).
      expect(req.length, 4);
      expect(req[1]['role'], 'user');
      expect(req[2]['role'], 'user');
      expect(req[3]['role'], 'assistant');
      expect(req[3]['content'], '欢迎回来 ||| 今天累不累');
    });

    test('counts contextLimit by merged turns instead of individual split bubbles', () {
      final now = DateTime(2026, 12, 13, 20, 0);
      final persona = Persona(
        id: 'p1',
        name: '林深',
        tagline: '',
        systemPrompt: '你是朋友。',
        greeting: '',
        humanizedPacing: true,
        createdAt: now,
        updatedAt: now,
      );

      final history = [
        ChatMessage(id: '1', personaId: 'p1', role: MessageRole.user, content: '第一句', createdAt: now),
        ChatMessage(id: '2', personaId: 'p1', role: MessageRole.assistant, content: '回复1a', createdAt: now),
        ChatMessage(id: '3', personaId: 'p1', role: MessageRole.assistant, content: '回复1b', createdAt: now),
        ChatMessage(id: '4', personaId: 'p1', role: MessageRole.assistant, content: '回复1c', createdAt: now),
        ChatMessage(id: '5', personaId: 'p1', role: MessageRole.user, content: '第二句', createdAt: now),
      ];

      // contextLimit=3 logical turns should keep all 3 turns (user1, merged assistant1, user2)
      final req = PromptBuilder.buildRequestMessages(
        persona: persona,
        memories: const [],
        history: history,
        contextLimit: 3,
        now: now,
      );

      expect(req.length, 4); // system + 3 logical turns
      expect(req[1]['content'], '第一句');
      expect(req[2]['content'], '回复1a ||| 回复1b ||| 回复1c');
      expect(req[3]['content'], '第二句');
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

      expect(result.parsed, isTrue);
      expect(result.newMemories.length, 2);
      expect(result.newMemories[0].category, '约定');
      expect(result.newMemories[0].content, '周末一起看新上映的电影');
      expect(result.newMemories[1].category, '其他');
      expect(result.newMemories[1].content, '养了一只橘猫叫年糕');
      expect(result.updatedSummary, '聊了周末计划和家里的橘猫年糕。');
    });

    test('strips <think> blocks with braces and flags unparseable responses', () {
      final extractor = MemoryExtractor(OpenAiChatService());
      const rawWithThink = '''
<think>
先思考一下格式 {这里有花括号但不是最终输出}
</think>
{"memories": [{"category": "偏好", "content": "最爱吃芒果"}], "summary": "用户提到喜欢吃芒果。"}
''';

      final ok = extractor.parseExtractionResponse(
        raw: rawWithThink,
        personaId: 'p1',
        existingMemories: const [],
      );
      expect(ok.parsed, isTrue);
      expect(ok.newMemories.single.content, '最爱吃芒果');
      expect(ok.updatedSummary, '用户提到喜欢吃芒果。');

      final invalid = extractor.parseExtractionResponse(
        raw: '抱歉，我无法输出 JSON',
        personaId: 'p1',
        existingMemories: const [],
      );
      expect(invalid.parsed, isFalse);
      expect(invalid.newMemories, isEmpty);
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

    test('upsertPersona never cascades deletes to messages or memories', () async {
      await store.seedDefaultsIfEmpty();
      final personas = await store.getPersonas();
      final persona = personas.first;

      await store.insertMessage(
        ChatMessage(
          id: 'msg-keep-1',
          personaId: persona.id,
          role: MessageRole.user,
          content: '这条聊天记录绝对不能丢',
          createdAt: DateTime.now(),
        ),
      );
      await store.upsertMemory(
        MemoryItem(
          id: 'mem-keep-1',
          personaId: persona.id,
          content: '用户住在北京',
          category: '经历',
          createdAt: DateTime.now(),
        ),
      );

      // Updating the persona row must use UPDATE rather than DELETE+INSERT.
      await store.upsertPersona(
        persona.copyWith(
          conversationSummary: '更新后的摘要',
          turnsSinceMemoryExtract: 3,
          updatedAt: DateTime.now(),
        ),
      );

      final messagesAfter = await store.getMessages(persona.id);
      final memoriesAfter = await store.getMemories(persona.id);
      expect(messagesAfter.any((m) => m.id == 'msg-keep-1'), isTrue);
      expect(memoriesAfter.any((m) => m.id == 'mem-keep-1'), isTrue);

      // Merge-importing a backup containing the same persona must also preserve
      // existing local messages/memories not present in the backup bundle.
      final partialBundle = BackupBundle(
        exportedAt: DateTime.now(),
        personas: [persona.copyWith(tagline: '新签名')],
        messages: const [],
        memories: const [],
      );
      await store.importBackup(partialBundle, mode: ImportMode.merge);
      expect((await store.getMessages(persona.id)).any((m) => m.id == 'msg-keep-1'), isTrue);
      expect((await store.getMemories(persona.id)).any((m) => m.id == 'mem-keep-1'), isTrue);
    });

    test('migrates legacy persona-default-lin to Da Fei Yu once and preserves API binding', () async {
      final now = DateTime.now();
      await store.upsertPersona(
        Persona(
          id: LocalStore.legacyDefaultLinId,
          name: '林深',
          tagline: '旧默认',
          systemPrompt: '你是林深',
          greeting: '嗨',
          providerId: 'api-custom-1',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await store.upsertPersona(
        Persona(
          id: 'persona-default-su',
          name: '苏夏',
          tagline: '',
          systemPrompt: '你是苏夏',
          greeting: '哈喽',
          createdAt: now.subtract(const Duration(seconds: 1)),
          updatedAt: now.subtract(const Duration(seconds: 1)),
        ),
      );

      SharedPreferences.setMockInitialValues({
        'active_persona_id': LocalStore.legacyDefaultLinId,
      });

      final state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();

      expect(state.personas.any((p) => p.id == LocalStore.legacyDefaultLinId), isFalse);
      final dafeiyu = state.personas.firstWhere((p) => p.id == LocalStore.defaultDaFeiYuId);
      expect(dafeiyu.name, '大肥鱼');
      expect(dafeiyu.avatarImagePath, 'assets/avatars/dafeiyu.png');
      expect(dafeiyu.providerId, 'api-custom-1');
      expect(state.activePersonaId, LocalStore.defaultDaFeiYuId);
      expect(state.messages.single.content, dafeiyu.greeting);

      state.dispose();
    });

    test('preserves legacy persona-default-lin with memories while adding Da Fei Yu', () async {
      final now = DateTime.now();
      await store.upsertPersona(
        Persona(
          id: LocalStore.legacyDefaultLinId,
          name: '林深',
          tagline: '有记忆的老朋友',
          systemPrompt: '你是林深',
          greeting: '嗨',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await store.upsertMemory(
        MemoryItem(
          id: 'm-lin-1',
          personaId: LocalStore.legacyDefaultLinId,
          content: '重要记忆',
          createdAt: now,
        ),
      );

      final migrated = await store.migrateLegacyDefaultLinToDaFeiYu();
      expect(migrated, isTrue);
      final personas = await store.getPersonas();
      expect(personas.any((p) => p.id == LocalStore.legacyDefaultLinId), isTrue);
      expect(personas.any((p) => p.id == LocalStore.defaultDaFeiYuId), isTrue);
      expect((await store.getMemories(LocalStore.legacyDefaultLinId)).length, 1);
    });
  });

  group('AppState persona switching, context retention & auto-memory', () {
    late DatabaseHelper dbHelper;
    late LocalStore store;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
    });

    tearDown(() async {
      await dbHelper.close();
    });

    test(
      'preserves chat history across persona switches, retains context, and auto-extracts memory on leave',
      () async {
        final capturedChatPayloads = <List<Map<String, dynamic>>>[];
        var memoryExtractCalls = 0;

        final mockClient = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final msgs = (body['messages'] as List).cast<Map<String, dynamic>>();
          final sysPrompt = (msgs.first['content'] as String? ?? '');

          if (sysPrompt.contains('记忆整理助手')) {
            memoryExtractCalls++;
            final data = jsonDecode(msgs.last['content'] as String) as Map;
            final source = (data['history'] as List).where((m) =>
                m['speaker'] == 'user' && (m['text'] as String).contains('抹茶冰淇淋')).firstOrNull;
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'choices': [
                    {
                      'message': {
                        'content': jsonEncode({
                          'memories': [
                            if (source != null) {
                              'category': '偏好', 'content': '最喜欢吃抹茶冰淇淋',
                              'sourceId': source['id'], 'sourceQuote': '最喜欢吃抹茶冰淇淋',
                            },
                          ],
                          'summary': '用户分享了自己最喜欢吃抹茶冰淇淋。',
                        }),
                      },
                    },
                  ],
                }),
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          capturedChatPayloads.add(msgs);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': '收到啦！ ||| 我记住了～',
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final state = AppState(
          store: store,
          chatService: OpenAiChatService(client: mockClient),
          pickPacingTarget: () => 2,
        );
        await state.initialize();

        await state.saveProvider(
          const ApiProviderConfig(
            id: 'api-test',
            name: 'Mock',
            baseUrl: 'https://api.example.com',
            apiKey: 'sk-mock',
            model: 'mock-model',
          ),
        );

        final personaA = state.personas.firstWhere((p) => p.name == '大肥鱼');
        final personaB = state.personas.firstWhere((p) => p.name == '苏夏');
        expect(state.activePersonaId, personaA.id);

        // 1. Chat with Persona A
        await state.sendMessage('我最喜欢吃抹茶冰淇淋');
        final msgsABeforeSwitch = state.messages.map((m) => m.content).toList();
        expect(msgsABeforeSwitch, contains('我最喜欢吃抹茶冰淇淋'));
        expect(msgsABeforeSwitch, contains('收到啦！'));
        expect(msgsABeforeSwitch, contains('我记住了～'));

        // 2. Switch to Persona B -> should trigger background auto-memory for A
        await state.selectPersona(personaB.id);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(memoryExtractCalls, 1);

        // Chat with Persona B
        await state.sendMessage('苏夏你好呀');
        expect(state.messages.map((m) => m.content), contains('苏夏你好呀'));

        // 3. Switch back to Persona A -> all chat history & auto-extracted memory must be intact!
        await state.selectPersona(personaA.id);
        await Future<void>.delayed(const Duration(milliseconds: 120));

        final msgsAAfterReturn = state.messages.map((m) => m.content).toList();
        expect(msgsAAfterReturn, equals(msgsABeforeSwitch));
        expect(state.memories.any((m) => m.content == '最喜欢吃抹茶冰淇淋'), isTrue);
        expect(state.activePersona!.conversationSummary, '用户分享了自己最喜欢吃抹茶冰淇淋。');

        // 4. Editing Persona A must NOT erase its history, memories, or summary
        await state.savePersona(
          state.activePersona!.copyWith(
            tagline: '编辑后的新简介',
            conversationSummary: '',
          ),
          isNew: false,
        );
        expect(state.messages.length, msgsABeforeSwitch.length);
        expect(state.memories.any((m) => m.content == '最喜欢吃抹茶冰淇淋'), isTrue);
        expect(state.activePersona!.conversationSummary, '用户分享了自己最喜欢吃抹茶冰淇淋。');

        // 5. Continue chatting with Persona A -> payload must carry prior turns + long-term memory + summary
        await state.sendMessage('你还记得我喜欢吃什么吗？');
        final latestPayload = capturedChatPayloads.last;
        final systemContent = latestPayload.first['content'] as String;
        expect(systemContent, isNot(contains('最喜欢吃抹茶冰淇淋')));
        final background = latestPayload.firstWhere((m) => m['role'] == 'user' &&
            (m['content'] as String).contains('dearFriendBackground'))['content'];
        expect(background, contains('最喜欢吃抹茶冰淇淋'));
        expect(background, contains('用户分享了自己最喜欢吃抹茶冰淇淋'));
        expect(
          latestPayload.any((m) =>
              m['role'] == 'user' && (m['content'] as String).contains('我最喜欢吃抹茶冰淇淋')),
          isTrue,
        );
        expect(
          latestPayload.any((m) =>
              m['role'] == 'assistant' &&
              (m['content'] as String).contains('收到啦！ ||| 我记住了～')),
          isTrue,
        );

        state.dispose();
      },
    );

    test('triggers auto-memory automatically once turn interval is reached in same persona', () async {
      var extractCalls = 0;

      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final msgs = (body['messages'] as List).cast<Map<String, dynamic>>();
        final sysPrompt = (msgs.first['content'] as String? ?? '');

        if (sysPrompt.contains('记忆整理助手')) {
          extractCalls++;
          final data = jsonDecode(msgs.last['content'] as String) as Map;
          final source = (data['history'] as List).firstWhere((m) =>
              m['speaker'] == 'user' && (m['text'] as String).contains('打游戏'));
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': jsonEncode({
                        'memories': [
                          {
                            'category': '约定', 'content': '周五晚上一起打游戏',
                            'sourceId': source['id'], 'sourceQuote': '周五晚上一起打游戏',
                          },
                        ],
                        'summary': '约定周五晚上一起打游戏。',
                      }),
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '好呀没问题'},
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockClient),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: true, interval: 2);
      await state.saveProvider(
        const ApiProviderConfig(
          id: 'api-auto',
          name: 'Mock',
          baseUrl: 'https://api.example.com',
          apiKey: 'sk-mock',
          model: 'mock-model',
        ),
      );

      await state.sendMessage('这周忙死了');
      expect(extractCalls, 0);
      expect(state.activePersona!.turnsSinceMemoryExtract, 1);

      await state.sendMessage('周五晚上一起打游戏吧');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(extractCalls, 1);
      expect(state.memories.any((m) => m.content == '周五晚上一起打游戏'), isTrue);
      expect(state.activePersona!.conversationSummary, '约定周五晚上一起打游戏。');
      expect(state.activePersona!.turnsSinceMemoryExtract, 0);

      // Verify persistence survives reloading from SQLite
      final personaId = state.activePersonaId!;
      final storedMsgs = await store.getMessages(personaId);
      final storedMems = await store.getMemories(personaId);
      expect(storedMsgs.any((m) => m.content == '周五晚上一起打游戏吧'), isTrue);
      expect(storedMems.any((m) => m.content == '周五晚上一起打游戏'), isTrue);

      state.dispose();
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

    testWidgets(
      'requires double back press within 2s to exit on Android mobile and closes drawer first',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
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

        var fakeNow = DateTime(2026, 12, 14, 1, 0, 0);
        var exitCalls = 0;

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: HomeScreen(
                nowProvider: () => fakeNow,
                onExitApp: () => exitCalls++,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        Future<void> pressBack() async {
          // Simulate the platform back button through the widget binding.
          // ignore: invalid_use_of_protected_member
          await tester.binding.handlePopRoute();
        }

        // 1. Open drawer, press back -> closes drawer without exiting or showing exit toast
        await tester.tap(find.byIcon(Icons.menu_rounded));
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsOneWidget);

        await pressBack();
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsNothing);
        expect(exitCalls, 0);
        expect(find.text('再按一次返回退出应用'), findsNothing);

        // 2. First back press on root -> shows toast, does not exit
        await pressBack();
        await tester.pump();
        expect(exitCalls, 0);
        expect(find.text('再按一次返回退出应用'), findsOneWidget);

        // 3. Back press after >2s window -> still shows toast, does not exit
        fakeNow = fakeNow.add(const Duration(milliseconds: 2500));
        await pressBack();
        await tester.pump();
        expect(exitCalls, 0);

        // 4. Second back press within 2s window -> exits app
        fakeNow = fakeNow.add(const Duration(milliseconds: 800));
        await pressBack();
        await tester.pump();
        expect(exitCalls, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );

    testWidgets(
      'renders Settings segmented controls cleanly on narrow 360px mobile with large text scale',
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

        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.25),
                ),
                child: child!,
              ),
              home: const HomeScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Navigate to Settings on mobile bottom nav
        await tester.tap(find.text('设置'));
        await tester.pump(const Duration(milliseconds: 500));

        final settingsScrollable = find.byType(Scrollable).last;

        // Scroll to Appearance theme segmented control
        await tester.scrollUntilVisible(
          find.text('跟随系统'),
          180,
          scrollable: settingsScrollable,
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);

        // Verify each theme segment's text stays strictly inside its pill bounds
        for (final label in ['跟随系统', '暖纸浅色', '炭黑暗色']) {
          final textFinder = find.text(label);
          expect(textFinder, findsOneWidget);
          final pillFinder = find.ancestor(
            of: textFinder,
            matching: find.byType(Container),
          ).first;
          final textRect = tester.getRect(textFinder);
          final pillRect = tester.getRect(pillFinder);
          expect(textRect.left, greaterThanOrEqualTo(pillRect.left));
          expect(textRect.right, lessThanOrEqualTo(pillRect.right));
        }

        // Scroll down to auto-memory interval slider and verify zero overflow
        await tester.scrollUntilVisible(
          find.byType(Slider),
          200,
          scrollable: settingsScrollable,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(Slider), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );

    testWidgets(
      'displays full DearFriend masthead title without truncation on mobile',
      variant: TargetPlatformVariant.mobile(),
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
              theme: AppTheme.build(Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        final wordmarkFinder = find.text('DearFriend');
        expect(wordmarkFinder, findsOneWidget);

        // Even under flutter_test's wide Ahem font (~181px), 390px mobile masthead
        // must give DearFriend the full middle slot with zero ellipsis truncation.
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: wordmarkFinder,
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);

        // On a 360px narrow screen, DearFriend still receives >150px for text
        // (well above real serif glyph width, not split 50/50 with a Spacer).
        tester.view.physicalSize = const Size(360, 800);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        final narrowWidth = tester.getSize(wordmarkFinder).width;
        expect(narrowWidth, greaterThan(150));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );

    testWidgets(
      'selecting assistant markdown and user chat text on mobile shows toolbar without ErrorWidget overlay',
      variant: TargetPlatformVariant.mobile(),
      (tester) async {
        final now = DateTime(2026, 12, 14, 11, 57);
        final persona = Persona(
          id: 'p_fish',
          name: '大肥鱼',
          tagline: '',
          systemPrompt: '测试角色',
          greeting: '',
          createdAt: now,
          updatedAt: now,
        );
        final assistantMsg = ChatMessage(
          id: 'm_a1',
          personaId: persona.id,
          role: MessageRole.assistant,
          content: '今天过得怎么样？要是没什么正事，陪肥鱼随便聊两句也行。',
          createdAt: now,
        );
        final userMsg = ChatMessage(
          id: 'm_u1',
          personaId: persona.id,
          role: MessageRole.user,
          content: '刚忙完手头的事情，来聊两句。',
          createdAt: now,
        );

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          AppL10nScope(
            l10n: AppL10n.of(AppLanguage.zhHans),
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    MessageBubble(message: assistantMsg, persona: persona),
                    MessageBubble(message: userMsg, persona: persona),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Long-press assistant markdown text to trigger selection & context menu
        final assistantTextFinder = find.textContaining('今天过得怎么样');
        expect(assistantTextFinder, findsOneWidget);
        await tester.longPress(assistantTextFinder);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
        expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);

        // Long-press user SelectableText bubble as well
        final userTextFinder = find.textContaining('刚忙完手头的事情');
        expect(userTextFinder, findsOneWidget);
        await tester.longPress(userTextFinder);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      },
    );

    testWidgets(
      'desktop masthead nav switches immediately without double-tap lag, glides smoothly, and syncs theme switch',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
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
          await state.setThemeMode(ThemeMode.light);
        });

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: Consumer<AppState>(
              builder: (context, appState, _) {
                return AppL10nScope(
                  l10n: AppL10n.of(appState.language),
                  child: MaterialApp(
                    themeMode: appState.themeMode,
                    theme: AppTheme.build(Brightness.light),
                    darkTheme: AppTheme.build(Brightness.dark),
                    themeAnimationDuration: CladeMotion.themeSwitch,
                    themeAnimationCurve: CladeMotion.editorial,
                    home: const HomeScreen(),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final mastFinder = find.byType(DesktopWindowDragBar);
        final pillFinder = find.byKey(const ValueKey<String>('mast-nav-active-pill'));
        expect(pillFinder, findsOneWidget);

        final chatTabFinder =
            find.descendant(of: mastFinder, matching: find.text('对话'));
        final friendsTabFinder =
            find.descendant(of: mastFinder, matching: find.text('朋友'));
        final settingsTabFinder =
            find.descendant(of: mastFinder, matching: find.text('设置'));

        final chatTextRect = tester.getRect(chatTabFinder);
        final friendsTextRect = tester.getRect(friendsTabFinder);
        final settingsTextRect = tester.getRect(settingsTabFinder);

        final initialPillRect = tester.getRect(pillFinder);
        expect(initialPillRect.left, lessThanOrEqualTo(chatTextRect.left));
        expect(initialPillRect.right, greaterThanOrEqualTo(chatTextRect.right));

        // Tap "设置" and advance only 40ms (far below 300ms kDoubleTapTimeout).
        // Because DesktopWindowDragBar sits behind controls instead of above
        // them, the tap fires immediately and the pill is already gliding.
        await tester.tap(settingsTabFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));

        final midFlightRect = tester.getRect(pillFinder);
        expect(midFlightRect.left, greaterThan(initialPillRect.left));
        expect(midFlightRect.right, lessThan(settingsTextRect.right + 12));

        // Interrupt mid-flight by tapping "朋友" and let it settle cleanly.
        await tester.tap(friendsTabFinder);
        await tester.pump();
        final afterInterruptStartRect = tester.getRect(pillFinder);
        expect(
          afterInterruptStartRect.left,
          closeTo(midFlightRect.left, 0.5),
        );

        await tester.pump(CladeMotion.base);
        await tester.pump(const Duration(milliseconds: 30));

        final settledFriendsPill = tester.getRect(pillFinder);
        expect(settledFriendsPill.left, lessThanOrEqualTo(friendsTextRect.left));
        expect(settledFriendsPill.right, greaterThanOrEqualTo(friendsTextRect.right));

        // Theme switch must stay locked to MaterialApp's themeSwitch duration
        // without double-tween lag on the nav pill.
        await tester.runAsync(() => state.setThemeMode(ThemeMode.dark));
        await tester.pump();
        await tester.pump(CladeMotion.themeSwitch);
        await tester.pump(const Duration(milliseconds: 16));

        final pillBox = tester.widget<DecoratedBox>(pillFinder);
        final decoration = pillBox.decoration as BoxDecoration;
        expect(decoration.color, WarmPalette.dark.surfaceCard);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );

    testWidgets(
      'always shows latest chat messages on open, tab return, persona switch, and chat re-tap',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        DatabaseHelper.ensurePlatformInitialized();
        late DatabaseHelper dbHelper;
        late AppState state;
        late String firstPersonaId;
        late String secondPersonaId;
        late String secondPersonaName;

        await tester.runAsync(() async {
          dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
          final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
          await store.seedDefaultsIfEmpty();
          final personas = await store.getPersonas();
          expect(personas.length, greaterThanOrEqualTo(2));
          firstPersonaId = personas[0].id;
          secondPersonaId = personas[1].id;
          secondPersonaName = personas[1].name;

          final baseTime = DateTime.now().add(const Duration(minutes: 1));
          for (var i = 1; i <= 30; i++) {
            await store.insertMessage(
              ChatMessage(
                id: 'p1-msg-$i',
                personaId: firstPersonaId,
                role: i.isOdd ? MessageRole.user : MessageRole.assistant,
                content: '第一会话消息第$i条，内容略长一点确保列表超出一屏高度',
                createdAt: baseTime.add(Duration(minutes: i)),
              ),
            );
            await store.insertMessage(
              ChatMessage(
                id: 'p2-msg-$i',
                personaId: secondPersonaId,
                role: i.isOdd ? MessageRole.user : MessageRole.assistant,
                content: '第二会话消息第$i条，内容略长一点确保列表超出一屏高度',
                createdAt: baseTime.add(Duration(minutes: i)),
              ),
            );
          }

          state = AppState(
            store: store,
            chatService: OpenAiChatService(),
          );
          await state.initialize();
        });

        tester.view.physicalSize = const Size(1200, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        Finder chatListFinder(String personaId) =>
            find.byKey(ValueKey('chat-stream-$personaId'));

        double chatOffset(String personaId) =>
            tester.widget<ListView>(chatListFinder(personaId)).controller!.offset;

        // 1. Opening chat shows the latest message immediately at offset 0.
        expect(chatOffset(firstPersonaId), 0.0);
        expect(
          find.textContaining('第一会话消息第30条'),
          findsOneWidget,
        );
        expect(find.textContaining('第一会话消息第1条'), findsNothing);

        // 2. Scroll upward into older history, switch to Settings, then return to Chat.
        final firstController =
            tester.widget<ListView>(chatListFinder(firstPersonaId)).controller!;
        firstController.jumpTo(500);
        await tester.pump();
        expect(chatOffset(firstPersonaId), greaterThan(100));

        final mastFinder = find.byType(DesktopWindowDragBar);
        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('设置')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('对话')),
        );
        await tester.pumpAndSettle();

        expect(chatOffset(firstPersonaId), 0.0);
        expect(find.textContaining('第一会话消息第30条'), findsOneWidget);

        // 3. Scroll up again, switch to another persona -> lands on its latest message.
        tester
            .widget<ListView>(chatListFinder(firstPersonaId))
            .controller!
            .jumpTo(450);
        await tester.pump();

        await tester.tap(find.text(secondPersonaName).first);
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (state.messages.isNotEmpty &&
              state.messages.last.personaId == secondPersonaId) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(state.activePersonaId, secondPersonaId);
        expect(state.messages.last.personaId, secondPersonaId);
        expect(state.messages.last.content, contains('第二会话消息第30条'));
        expect(chatOffset(secondPersonaId), 0.0);
        expect(find.textContaining('第二会话消息第30条'), findsOneWidget);

        // 4. Scroll up while already in chat, then tap the Chat tab again -> smoothly returns to latest.
        tester
            .widget<ListView>(chatListFinder(secondPersonaId))
            .controller!
            .jumpTo(450);
        await tester.pump();
        expect(chatOffset(secondPersonaId), greaterThan(100));

        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('对话')),
        );
        await tester.pumpAndSettle();

        expect(chatOffset(secondPersonaId), 0.0);
        expect(find.textContaining('第二会话消息第30条'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );

    testWidgets(
      'keeps visited workspace tabs alive and syncs theme when returning to offstage tab',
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
          await state.setThemeMode(ThemeMode.light);
        });

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: Consumer<AppState>(
              builder: (context, appState, _) {
                return AppL10nScope(
                  l10n: AppL10n.of(appState.language),
                  child: MaterialApp(
                    themeMode: appState.themeMode,
                    theme: AppTheme.build(Brightness.light),
                    darkTheme: AppTheme.build(Brightness.dark),
                    themeAnimationDuration: CladeMotion.themeSwitch,
                    themeAnimationCurve: CladeMotion.editorial,
                    home: const HomeScreen(),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final mastFinder = find.byType(DesktopWindowDragBar);

        // 1. Open Settings, scroll down, and remember the scroll offset.
        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('设置')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final settingsScrollFinder = find.byKey(const ValueKey('settings-content-scroll'));
        tester
            .widget<SingleChildScrollView>(settingsScrollFinder)
            .controller!
            .jumpTo(320);
        await tester.pump();
        expect(
          tester
              .widget<SingleChildScrollView>(settingsScrollFinder)
              .controller!
              .offset,
          closeTo(320, 1.0),
        );

        // 2. Switch to Friends and toggle theme to dark while Settings is offstage.
        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('朋友')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.runAsync(() => state.setThemeMode(ThemeMode.dark));
        await tester.pump();
        await tester.pump(CladeMotion.themeSwitch);
        await tester.pump(const Duration(milliseconds: 20));

        // 3. Return to Settings: scroll offset is preserved AND dark theme is synced.
        await tester.tap(
          find.descendant(of: mastFinder, matching: find.text('设置')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          tester
              .widget<SingleChildScrollView>(settingsScrollFinder)
              .controller!
              .offset,
          closeTo(320, 1.0),
        );
        final settingsCtx = tester.element(find.byType(SettingsView));
        expect(settingsCtx.warm.canvas, WarmPalette.dark.canvas);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        state.dispose();
        await tester.runAsync(() => dbHelper.close());
      },
    );
  });
}
