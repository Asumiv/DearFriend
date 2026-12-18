import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/context_summary_chunk.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/context_compressor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/services/token_estimator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('TokenEstimator', () {
    test('estimates mixed Chinese/English text and formats compact counts', () {
      expect(TokenEstimator.estimateText(''), 0);
      expect(TokenEstimator.estimateText('你好世界'), greaterThanOrEqualTo(3));
      expect(TokenEstimator.estimateText('Hello world!'), greaterThanOrEqualTo(3));
      expect(TokenEstimator.formatCompact(850), '850');
      expect(TokenEstimator.formatCompact(12400), '12.4k');
      expect(TokenEstimator.formatCompact(32000), '32k');
      expect(TokenEstimator.formatCompact(128000), '128k');
    });
  });

  group('PromptBuilder three-tier assembly & token budgeting', () {
    for (final limit in [0, 1, 512, 1024, 1535, 1536, 2048]) {
      for (final turnCount in [2, 4]) {
        test('budget $limit with $turnCount logical turns', () async {
          final now = DateTime(2026, 12, 17, 12);
          final persona = Persona(
            id: 'budget',
            name: 'Friend',
            tagline: '',
            systemPrompt: 'Be kind.',
            greeting: '',
            humanizedPacing: false,
            createdAt: now,
            updatedAt: now,
          );
          final history = [
            for (var i = 0; i < turnCount; i++)
              ChatMessage(
                id: 'budget-$i',
                personaId: persona.id,
                role: i.isEven ? MessageRole.assistant : MessageRole.user,
                content: i == turnCount - 1 ? 'current question' : 'old ' * 2000,
                createdAt: now.add(Duration(seconds: i)),
              ),
          ];
          final config = ApiProviderConfig.fromJson({
            'id': 'provider',
            'contextTokenLimit': limit,
          });
          expect(config.contextTokenLimit, limit);
          expect(config.toDbMap()['context_token_limit'], limit);

          final usage = PromptBuilder.inspectContextUsage(
            persona: persona,
            memories: const [],
            history: history,
            contextLimit: 0,
            contextTokenLimit: config.contextTokenLimit,
            now: now,
          );
          expect(usage.tokenLimit, limit);
          final result = PromptBuilder.buildRequestMessagesAsync(
            persona: persona,
            memories: const [],
            history: history,
            contextLimit: 0,
            contextTokenLimit: config.contextTokenLimit,
            now: now,
          );
          if (limit == 1) {
            expect(usage.inputBudget, 0);
            await expectLater(result, throwsA(isA<ContextBudgetExceeded>()));
          } else {
            final payload = await result;
            expect(payload.last['content'], 'current question');
            expect(TokenEstimator.estimateMessages(payload), usage.estimatedTokens);
            if (limit == 0) {
              expect(payload, hasLength(turnCount + 1));
            } else {
              expect(usage.estimatedTokens, lessThanOrEqualTo(usage.inputBudget));
              expect(payload.length, lessThan(turnCount + 1));
            }
          }
        });
      }
    }

    test('a budget failure keeps the current message and clears generation', () async {
      SharedPreferences.setMockInitialValues({});
      final db = DatabaseHelper(customPath: inMemoryDatabasePath);
      addTearDown(db.close);
      final store = LocalStore(db, secretStore: InMemorySecretStore());
      var requests = 0;
      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        })),
      );
      addTearDown(state.dispose);
      await state.initialize();
      await state.setMessageDebounceSettings(enabled: false, delayMs: 0);
      await state.saveProvider(const ApiProviderConfig(
        id: 'tiny',
        name: 'Tiny',
        baseUrl: 'https://example.com/v1',
        apiKey: '',
        model: 'example',
        contextTokenLimit: 512,
      ));

      final oversized = 'message ' * 1500;
      await state.sendMessage('${oversized}end');
      final messages = await store.getMessages(state.activePersona!.id);
      expect(requests, 0);
      expect(state.isGenerating, isFalse);
      expect(messages.last.isError, isTrue);
      expect(messages.last.content, contains('342'));
      expect(messages[messages.length - 2].content, '${oversized}end');
    });

    test('skips messages before watermark, injects summary chunks, and falls back to timestamp when watermark message is deleted', () {
      final base = DateTime(2026, 12, 13, 18, 0);
      final persona = Persona(
        id: 'p1',
        name: '大肥鱼',
        tagline: '',
        systemPrompt: '你是朋友。',
        greeting: '',
        humanizedPacing: false,
        compressedUntilMessageId: 'm2',
        compressedUntilTime: base.add(const Duration(minutes: 2)),
        createdAt: base,
        updatedAt: base,
      );

      final chunks = [
        ContextSummaryChunk(
          id: 'c1',
          personaId: 'p1',
          summary: '两人聊了周末去海边看日出的计划。',
          fromMessageId: 'm1',
          toMessageId: 'm2',
          fromCreatedAt: base,
          toCreatedAt: base.add(const Duration(minutes: 2)),
          messageCount: 2,
          estimatedTokens: 20,
          level: 0,
          createdAt: base.add(const Duration(minutes: 3)),
        ),
      ];

      final history = [
        ChatMessage(id: 'm1', personaId: 'p1', role: MessageRole.user, content: '旧消息一', createdAt: base),
        ChatMessage(id: 'm2', personaId: 'p1', role: MessageRole.assistant, content: '旧消息二', createdAt: base.add(const Duration(minutes: 2))),
        ChatMessage(id: 'm3', personaId: 'p1', role: MessageRole.user, content: '新消息三', createdAt: base.add(const Duration(minutes: 5))),
        ChatMessage(id: 'm4', personaId: 'p1', role: MessageRole.assistant, content: '新消息四', createdAt: base.add(const Duration(minutes: 6))),
      ];

      final payload = PromptBuilder.buildRequestMessages(
        persona: persona,
        memories: const [],
        history: history,
        contextLimit: 0, // unlimited turns
        contextSummaries: chunks,
        contextTokenLimit: 32000,
        now: base.add(const Duration(minutes: 10)),
      );

      expect(payload.first['role'], 'system');
      expect(payload.first['content'], isNot(contains('周末去海边看日出')));
      expect(payload[1]['role'], 'user');
      expect(payload[1]['content'], contains('周末去海边看日出'));
      expect(payload.length, 4); // system + background data + m3 + m4
      expect(payload[2]['content'], '新消息三');
      expect(payload[3]['content'], '新消息四');

      // Now delete m2 (the exact watermark ID): timestamp fallback must still exclude m1!
      final withoutM2 = history.where((m) => m.id != 'm2').toList();
      final payloadFallback = PromptBuilder.buildRequestMessages(
        persona: persona,
        memories: const [],
        history: withoutM2,
        contextLimit: 0,
        contextSummaries: chunks,
        now: base.add(const Duration(minutes: 10)),
      );
      expect(payloadFallback.length, 4);
      expect(payloadFallback[2]['content'], '新消息三');
    });

    test('trims oldest turns to respect contextTokenLimit while keeping latest 2 turns', () {
      final base = DateTime(2026, 12, 13, 18, 0);
      final persona = Persona(
        id: 'p1',
        name: '林深',
        tagline: '',
        systemPrompt: '你是温和的朋友。',
        greeting: '',
        humanizedPacing: false,
        createdAt: base,
        updatedAt: base,
      );

      final longText = '这是一段用于测试上下文令牌预算裁剪的长文本内容。' * 40;
      final history = <ChatMessage>[
        for (var i = 0; i < 12; i++)
          ChatMessage(
            id: 'm$i',
            personaId: 'p1',
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            content: '第$i轮：$longText',
            createdAt: base.add(Duration(minutes: i)),
          ),
      ];

      final usage = PromptBuilder.inspectContextUsage(
        persona: persona,
        memories: const [],
        history: history,
        contextLimit: 0,
        contextTokenLimit: 2400,
        maxOutputTokens: 512,
        now: base.add(const Duration(hours: 1)),
      );

      expect(usage.rawTurnCount, 12);
      expect(usage.includedTurnCount, lessThan(12));
      expect(usage.includedTurnCount, greaterThanOrEqualTo(2));
      expect(usage.droppedTurnCount, 12 - usage.includedTurnCount);
    });
  });

  group('ContextCompressor parsing & overflow detection', () {
    test('parses JSON with deduplicated memories and falls back cleanly on plain text', () {
      final compressor = ContextCompressor(OpenAiChatService());
      final existing = [
        MemoryItem(
          id: 'e1',
          personaId: 'p1',
          content: '喜欢在晚上写代码',
          category: '习惯',
          createdAt: DateTime(2026, 1, 1),
        ),
      ];

      const jsonRaw = '''
<think>整理一下这段对话</think>
```json
{
  "summary": "两人聊了近期工作压力，决定这周末去郊外徒步放松。",
  "memories": [
    {"category": "其他", "content": "喜欢在晚上写代码。"},
    {"category": "约定", "content": "计划周末去郊外徒步"}
  ]
}
```
''';
      final parsed = compressor.parseCompressionResponse(
        raw: jsonRaw,
        personaId: 'p1',
        existingMemories: existing,
      );
      expect(parsed.parsedJson, isTrue);
      expect(parsed.summary, contains('郊外徒步'));
      expect(parsed.newMemories.length, 1);
      expect(parsed.newMemories.first.category, '约定');

      final fallback = compressor.parseCompressionResponse(
        raw: '直接返回了一段没有包 JSON 的剧情摘要。',
        personaId: 'p1',
        existingMemories: existing,
      );
      expect(fallback.parsedJson, isFalse);
      expect(fallback.summary, '直接返回了一段没有包 JSON 的剧情摘要。');
    });

    test('detects provider context length exceeded errors accurately', () {
      expect(
        ContextCompressor.isContextLengthExceededError(
          const OpenAiApiException(
            "This model's maximum context length is 32768 tokens (context_length_exceeded)",
            statusCode: 400,
          ),
        ),
        isTrue,
      );
      expect(
        ContextCompressor.isContextLengthExceededError(
          const OpenAiApiException('Request too large', statusCode: 413),
        ),
        isTrue,
      );
      expect(
        ContextCompressor.isContextLengthExceededError(
          const OpenAiApiException('Invalid API Key', statusCode: 401),
        ),
        isFalse,
      );
    });
  });

  group('SQLite v1 -> v2 migration & BackupBundle v2', () {
    test('losslessly upgrades v1 database to v2 and round-trips context summaries in backups', () async {
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('dear_friend_v1_test_');
      final dbPath = p.join(tempDir.path, 'legacy.db');

      try {
        // 1. Create a legacy v1 database manually.
        final legacyDb = await openDatabase(
          dbPath,
          version: 1,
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
                context_message_limit INTEGER NOT NULL DEFAULT 30,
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
          },
        );
        final nowMs = DateTime(2026, 12, 10).millisecondsSinceEpoch;
        await legacyDb.insert('api_providers', {
          'id': 'prov-legacy',
          'name': 'Legacy API',
          'base_url': 'https://api.example.com/v1',
          'api_key': '',
          'model': 'gpt-4o-mini',
          'temperature': 0.8,
          'max_tokens': 2048,
          'context_message_limit': 50,
          'created_at': nowMs,
        });
        await legacyDb.insert('personas', {
          'id': 'p-legacy',
          'name': '旧好友',
          'created_at': nowMs,
          'updated_at': nowMs,
        });
        await legacyDb.close();

        // 2. Reopen via DatabaseHelper (v2) and verify migration!
        final helper = DatabaseHelper(customPath: dbPath);
        final store = LocalStore(helper, secretStore: InMemorySecretStore());
        final providers = await store.getProviders();
        expect(providers.length, 1);
        expect(providers.first.contextMessageLimit, 50);
        expect(
          providers.first.contextTokenLimit,
          ApiProviderConfig.defaultContextTokenLimit,
        );

        final chunk = ContextSummaryChunk(
          id: 'chunk-1',
          personaId: 'p-legacy',
          summary: '迁移后写入的第一段压缩记录。',
          fromMessageId: 'm1',
          toMessageId: 'm8',
          fromCreatedAt: DateTime(2026, 12, 10, 10, 0),
          toCreatedAt: DateTime(2026, 12, 10, 11, 0),
          messageCount: 8,
          estimatedTokens: 16,
          level: 0,
          createdAt: DateTime(2026, 12, 10, 11, 1),
        );
        await store.upsertContextSummary(chunk);

        final backup = await store.exportBackup(includeProviders: true);
        expect(backup.schemaVersion, 2);
        expect(backup.contextSummaries.length, 1);

        final roundTripped = BackupBundle.fromJsonString(backup.toPrettyJson());
        expect(roundTripped.contextSummaries.length, 1);
        expect(
          roundTripped.contextSummaries.first.summary,
          '迁移后写入的第一段压缩记录。',
        );

        await helper.close();
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('AppState end-to-end compression, archiving & overflow recovery', () {
    test('compresses older turns via dedicated model, archives when >6 chunks, preserves full raw history, and rolls back on delete/reset', () async {
      SharedPreferences.setMockInitialValues({});
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final seenModels = <String>[];
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        seenModels.add(body['model'] as String);
        final messages = body['messages'] as List<dynamic>;
        final sysText = (messages.first as Map)['content'] as String;

        if (sysText.contains('归档助手')) {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({'summary': '【二级归档】合并了早期多段剧情记录。'}),
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }

        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'summary': '两人讨论了最近的项目进展和周末安排。',
                    'memories': [
                      {
                        'category': '偏好', 'content': '周末喜欢去书店看书',
                        'sourceId': 'msg-0', 'sourceQuote': '周末喜欢去书店看书',
                      },
                    ],
                  }),
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockClient),
      );
      await state.initialize();

      const mainProvider = ApiProviderConfig(
        id: 'prov-main',
        name: 'Main',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-main',
        model: 'main-chat-model',
        contextMessageLimit: 100,
        contextTokenLimit: 64000,
      );
      const fastProvider = ApiProviderConfig(
        id: 'prov-fast',
        name: 'Fast Compressor',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-fast',
        model: 'fast-mini-model',
      );
      await state.saveProvider(mainProvider);
      await state.saveProvider(fastProvider);
      await state.setCompressProviderId(fastProvider.id);

      final persona = state.activePersona!;
      final base = DateTime(2026, 12, 13, 12, 0);
      // Seed 14 alternating turns (28 messages)
      for (var i = 0; i < 14; i++) {
        await store.insertMessage(
          ChatMessage(
            id: 'msg-$i',
            personaId: persona.id,
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            content: i == 0 ? '周末喜欢去书店看书' : '对话第 $i 条消息内容',
            createdAt: base.add(Duration(minutes: i + 1)),
          ),
        );
      }
      // Also pre-seed 6 older summary chunks to test level-2 auto-archiving on the 7th!
      for (var c = 0; c < 6; c++) {
        await store.upsertContextSummary(
          ContextSummaryChunk(
            id: 'old-chunk-$c',
            personaId: persona.id,
            summary: '早期片段 $c',
            fromMessageId: 'old-$c',
            toMessageId: 'old-$c-end',
            fromCreatedAt: base.subtract(Duration(hours: 10 - c)),
            toCreatedAt: base.subtract(Duration(hours: 9 - c)),
            messageCount: 10,
            estimatedTokens: 15,
            level: 0,
            createdAt: base.subtract(Duration(hours: 9 - c)),
          ),
        );
      }

      // Reload state for active persona
      await state.selectPersona(state.personas.last.id);
      await state.selectPersona(persona.id);
      final totalMessagesBefore = state.messages.length;

      final outcome = await state.compressContextNow(silent: false);
      expect(outcome.didCompress, isTrue);
      expect(outcome.newMemoriesCount, 1);
      expect(outcome.archivedOldChunks, isTrue);

      // Dedicated compression model must have been used!
      expect(seenModels, isNotEmpty);
      expect(seenModels.every((m) => m == 'fast-mini-model'), isTrue);

      // Full original chat messages remain untouched!
      expect(state.messages.length, totalMessagesBefore);
      expect(state.activePersona!.compressedUntilMessageId, isNotNull);

      // 6 old + 1 new = 7 chunks -> oldest 4 archived into 1 => 4 chunks total!
      expect(state.contextSummaries.length, 4);
      expect(state.contextSummaries.any((c) => c.level == 1), isTrue);

      // Deleting the latest chunk rolls back watermark to previous tail.
      final latestChunk = state.contextSummaries.last;
      await state.deleteContextSummaryChunk(latestChunk.id);
      expect(state.contextSummaries.length, 3);
      expect(
        state.activePersona!.compressedUntilMessageId,
        state.contextSummaries.last.toMessageId,
      );

      // Reset clears chunks & watermark while keeping all raw messages.
      await state.resetContextCompression();
      expect(state.contextSummaries, isEmpty);
      expect(state.activePersona!.compressedUntilMessageId, isNull);
      expect(state.messages.length, totalMessagesBefore);

      state.dispose();
      await dbHelper.close();
    });

    test('automatically runs emergency compression and retries once on context_length_exceeded', () async {
      SharedPreferences.setMockInitialValues({});
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      var chatAttempt = 0;
      var compressionCalls = 0;
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final messages = body['messages'] as List<dynamic>;
        final sysText = (messages.first as Map)['content'] as String;

        if (sysText.contains('上下文压缩助手')) {
          compressionCalls++;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({'summary': '紧急压缩：保留了此前聊过的关键前情。'}),
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }

        chatAttempt++;
        if (chatAttempt == 1) {
          return http.Response(
            jsonEncode({
              'error': {
                'message':
                    'This model maximum context length is 8192 tokens (context_length_exceeded)',
              },
            }),
            400,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }

        // Second attempt must include the newly compressed summary!
        expect(sysText, isNot(contains('紧急压缩：保留了此前聊过的关键前情')));
        expect(messages.any((m) => m['role'] == 'user' &&
            (m['content'] as String).contains('紧急压缩：保留了此前聊过的关键前情')), isTrue);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '压缩后成功恢复回复啦！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockClient),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.setAutoCompressEnabled(false);

      await state.saveProvider(
        const ApiProviderConfig(
          id: 'prov-1',
          name: 'Test',
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'test-model',
          contextMessageLimit: 0,
          contextTokenLimit: 0,
        ),
      );

      final persona = state.activePersona!;
      final base = DateTime(2026, 12, 13, 14, 0);
      for (var i = 0; i < 10; i++) {
        await store.insertMessage(
          ChatMessage(
            id: 'hist-$i',
            personaId: persona.id,
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            content: '历史消息 $i',
            createdAt: base.add(Duration(minutes: i + 1)),
          ),
        );
      }
      await state.selectPersona(state.personas.last.id);
      await state.selectPersona(persona.id);

      await state.sendMessage('最新的一句话');

      expect(chatAttempt, 2);
      expect(compressionCalls, 1);
      expect(state.contextSummaries.length, 1);
      expect(state.messages.last.isError, isFalse);
      expect(state.messages.last.content, '压缩后成功恢复回复啦！');

      state.dispose();
      await dbHelper.close();
    });

    test('in-app chat replies use persona/default provider instead of dedicated compression provider', () async {
      SharedPreferences.setMockInitialValues({});
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final chatModelsUsed = <String>[];
      final memoryModelsUsed = <String>[];
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final model = body['model'] as String;
        final messages = body['messages'] as List<dynamic>;
        final sysText = (messages.first as Map)['content'] as String;

        if (sysText.contains('记忆整理助手')) {
          memoryModelsUsed.add(model);
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({'memories': [], 'summary': '简短摘要'}),
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }

        chatModelsUsed.add(model);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '主模型正常回复！'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final state = AppState(
        store: store,
        chatService: OpenAiChatService(client: mockClient),
      );
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      await state.setAutoCompressEnabled(false);

      const mainProvider = ApiProviderConfig(
        id: 'prov-main',
        name: 'Main Chat',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-main',
        model: 'main-chat-model',
      );
      const compressProvider = ApiProviderConfig(
        id: 'prov-compress',
        name: 'Fast Compress',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-compress',
        model: 'fast-compress-model',
      );
      await state.saveProvider(mainProvider);
      await state.saveProvider(compressProvider);
      await state.setDefaultProvider(mainProvider.id);
      await state.setCompressProviderId(compressProvider.id);

      await state.sendMessage('你好呀');
      expect(chatModelsUsed, ['main-chat-model']);
      expect(state.messages.last.content, '主模型正常回复！');

      await state.extractMemoriesNow(silent: false);
      expect(memoryModelsUsed, ['fast-compress-model']);

      state.dispose();
      await dbHelper.close();
    });
  });
}
