import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/context_compressor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('ApiProviderConfig protocol URL normalization', () {
    test('normalizes Anthropic base URLs across host, /v1, /messages, and relay', () {
      const bare = ApiProviderConfig(
        id: 'a1',
        name: 'Anthropic',
        baseUrl: 'https://api.anthropic.com',
        apiKey: 'sk-ant-1',
        model: 'claude-sonnet-4-5',
        protocol: ApiProtocol.anthropic,
      );
      expect(bare.normalizedBaseUrl, 'https://api.anthropic.com/v1');
      expect(bare.chatCompletionsUrl, 'https://api.anthropic.com/v1/messages');
      expect(bare.streamChatUrl, 'https://api.anthropic.com/v1/messages');
      expect(bare.modelsUrl, 'https://api.anthropic.com/v1/models');

      const fullEndpoint = ApiProviderConfig(
        id: 'a2',
        name: 'Anthropic Full',
        baseUrl: 'https://api.anthropic.com/v1/messages/',
        apiKey: 'sk-ant-1',
        model: 'claude-sonnet-4-5',
        protocol: ApiProtocol.anthropic,
      );
      expect(fullEndpoint.normalizedBaseUrl, 'https://api.anthropic.com/v1');
      expect(
        fullEndpoint.chatCompletionsUrl,
        'https://api.anthropic.com/v1/messages',
      );

      const relay = ApiProviderConfig(
        id: 'a3',
        name: 'Relay',
        baseUrl: 'https://relay.example.com/anthropic/',
        apiKey: 'k',
        model: 'claude-sonnet-4-5',
        protocol: ApiProtocol.anthropic,
      );
      expect(relay.normalizedBaseUrl, 'https://relay.example.com/anthropic/v1');
      expect(
        relay.chatCompletionsUrl,
        'https://relay.example.com/anthropic/v1/messages',
      );
    });

    test('normalizes Gemini base URLs across host, /v1beta, /v1, /models, and full actions', () {
      const bare = ApiProviderConfig(
        id: 'g1',
        name: 'Gemini',
        baseUrl: 'https://generativelanguage.googleapis.com',
        apiKey: 'AIza-test',
        model: 'gemini-2.5-flash',
        protocol: ApiProtocol.gemini,
      );
      expect(
        bare.normalizedBaseUrl,
        'https://generativelanguage.googleapis.com/v1beta',
      );
      expect(
        bare.chatCompletionsUrl,
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent',
      );
      expect(
        bare.streamChatUrl,
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
      );
      expect(
        bare.modelsUrl,
        'https://generativelanguage.googleapis.com/v1beta/models',
      );

      const v1Stable = ApiProviderConfig(
        id: 'g2',
        name: 'Gemini v1',
        baseUrl: 'https://generativelanguage.googleapis.com/v1/',
        apiKey: 'AIza-test',
        model: 'models/gemini-2.5-pro',
        protocol: ApiProtocol.gemini,
      );
      expect(v1Stable.normalizedBaseUrl, 'https://generativelanguage.googleapis.com/v1');
      expect(v1Stable.normalizedModelId, 'gemini-2.5-pro');
      expect(
        v1Stable.chatCompletionsUrl,
        'https://generativelanguage.googleapis.com/v1/models/gemini-2.5-pro:generateContent',
      );

      const pastedAction = ApiProviderConfig(
        id: 'g3',
        name: 'Gemini Pasted',
        baseUrl:
            'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
        apiKey: 'AIza-test',
        model: 'gemini-2.5-flash',
        protocol: ApiProtocol.gemini,
      );
      expect(
        pastedAction.normalizedBaseUrl,
        'https://generativelanguage.googleapis.com/v1beta',
      );

      const modelsSuffix = ApiProviderConfig(
        id: 'g4',
        name: 'Gemini Models',
        baseUrl: 'https://proxy.example.com/gemini/v1beta/models/',
        apiKey: 'k',
        model: 'gemini-2.5-flash',
        protocol: ApiProtocol.gemini,
      );
      expect(
        modelsSuffix.normalizedBaseUrl,
        'https://proxy.example.com/gemini/v1beta',
      );
    });
  });

  group('Anthropic native protocol', () {
    const anthropicProvider = ApiProviderConfig(
      id: 'anth-1',
      name: 'Claude',
      baseUrl: 'https://api.anthropic.com',
      apiKey: 'sk-ant-secret-123',
      model: 'claude-sonnet-4-5',
      protocol: ApiProtocol.anthropic,
      temperature: 1.4,
      maxTokens: 1024,
    );

    test('converts system prompt, leading assistant greeting, merged turns, images, and clamps temperature', () async {
      late http.Request capturedRequest;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'id': 'msg_01',
            'type': 'message',
            'role': 'assistant',
            'content': [
              {'type': 'thinking', 'thinking': 'internal reasoning should stay hidden'},
              {'type': 'text', 'text': '收到图片啦，'},
              {'type': 'text', 'text': '真好看！'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final reply = await service.completeChat(
        provider: anthropicProvider,
        messages: const [
          {'role': 'system', 'content': '你是大肥鱼。'},
          {'role': 'assistant', 'content': '唔，你总算来啦。'},
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '看这张图'},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:image/png;base64,iVBORw0KGgo=',
                  'detail': 'auto',
                },
              },
            ],
          },
          {'role': 'user', 'content': '顺便帮我看看光线'},
        ],
      );

      expect(reply, '收到图片啦，真好看！');
      expect(capturedRequest.url.toString(), 'https://api.anthropic.com/v1/messages');
      expect(capturedRequest.headers['x-api-key'], 'sk-ant-secret-123');
      expect(capturedRequest.headers['anthropic-version'], '2023-06-01');
      expect(capturedRequest.headers.containsKey('Authorization'), isFalse);

      expect(capturedBody['model'], 'claude-sonnet-4-5');
      expect(capturedBody['system'], '你是大肥鱼。');
      expect(capturedBody['temperature'], 1.0); // clamped from 1.4
      expect(capturedBody['max_tokens'], 1024);
      expect(capturedBody['stream'], isFalse);
      expect(capturedBody.containsKey('tools'), isFalse);

      final msgs = capturedBody['messages'] as List<dynamic>;
      // Leading assistant greeting must be anchored by an initial user turn,
      // and consecutive user turns must be merged into a single turn.
      expect(msgs.length, 3);
      expect(msgs[0]['role'], 'user');
      expect(msgs[1]['role'], 'assistant');
      expect(msgs[1]['content'], '唔，你总算来啦。');
      expect(msgs[2]['role'], 'user');

      final userBlocks = msgs[2]['content'] as List<dynamic>;
      expect(userBlocks.length, 3);
      expect(userBlocks[0], {'type': 'text', 'text': '看这张图'});
      expect(userBlocks[1], {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': 'image/png',
          'data': 'iVBORw0KGgo=',
        },
      });
      expect(userBlocks[2], {'type': 'text', 'text': '顺便帮我看看光线'});
    });

    test('streams text_delta chunks while skipping thinking_delta and handles SSE errors', () async {
      final mockClient = MockClient.streaming((request, bodyStream) async {
        final rawBody = await bodyStream.bytesToString();
        final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
        expect(decoded['stream'], isTrue);
        expect(request.headers['x-api-key'], 'sk-ant-secret-123');
        expect(request.headers['anthropic-version'], '2023-06-01');

        const sse =
            'event: message_start\n'
            'data: {"type":"message_start","message":{"id":"msg_1"}}\n\n'
            'event: content_block_delta\n'
            'data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"secret"}}\n\n'
            'event: content_block_delta\n'
            'data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"早安"}}\n\n'
            'event: content_block_delta\n'
            'data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"呀！"}}\n\n'
            'event: message_stop\n'
            'data: {"type":"message_stop"}\n\n';
        return http.StreamedResponse(
          Stream.value(utf8.encode(sse)),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final chunks = await service
          .streamChatCompletion(
            provider: anthropicProvider,
            messages: const [
              {'role': 'user', 'content': '早'},
            ],
          )
          .toList();
      expect(chunks, ['早安', '呀！']);

      final errorClient = MockClient.streaming((request, bodyStream) async {
        const errSse =
            'event: error\n'
            'data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}\n\n';
        return http.StreamedResponse(
          Stream.value(utf8.encode(errSse)),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final errorService = OpenAiChatService(client: errorClient);
      await expectLater(
        errorService
            .streamChatCompletion(
              provider: anthropicProvider,
              messages: const [
                {'role': 'user', 'content': 'hi'},
              ],
            )
            .toList(),
        throwsA(
          isA<OpenAiApiException>().having(
            (e) => e.message,
            'message',
            contains('Overloaded'),
          ),
        ),
      );
    });

    test('fetches Anthropic models via GET /v1/models with anthropic headers', () async {
      final mockClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.toString(), 'https://api.anthropic.com/v1/models');
        expect(request.headers['x-api-key'], 'sk-ant-secret-123');
        expect(request.headers['anthropic-version'], '2023-06-01');
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'claude-sonnet-4-5', 'type': 'model'},
              {'id': 'claude-haiku-4-5', 'type': 'model'},
            ],
          }),
          200,
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final models = await service.fetchModels(anthropicProvider);
      expect(models, ['claude-haiku-4-5', 'claude-sonnet-4-5']);
    });
  });

  group('Gemini native protocol', () {
    const geminiProvider = ApiProviderConfig(
      id: 'gem-1',
      name: 'Gemini',
      baseUrl: 'https://generativelanguage.googleapis.com',
      apiKey: 'AIzaSySecretKey999',
      model: 'gemini-2.5-flash',
      protocol: ApiProtocol.gemini,
      temperature: 0.9,
      maxTokens: 2048,
    );

    test('sends x-goog-api-key header, converts roles/systemInstruction/inlineData, and skips thought parts', () async {
      late http.Request capturedRequest;
      late Map<String, dynamic> capturedBody;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': 'let me think...', 'thought': true},
                    {'text': '这张猫猫照片好可爱！'},
                  ],
                },
                'finishReason': 'STOP',
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final reply = await service.completeChat(
        provider: geminiProvider,
        messages: const [
          {'role': 'system', 'content': '你是苏夏。'},
          {'role': 'assistant', 'content': '哈喽！'},
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '看我的猫'},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:image/jpeg;base64,/9j/4AAQ',
                  'detail': 'auto',
                },
              },
            ],
          },
          {'role': 'user', 'content': '它叫年糕'},
        ],
      );

      expect(reply, '这张猫猫照片好可爱！');
      expect(
        capturedRequest.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent',
      );
      // Key MUST be in header, never in query string.
      expect(capturedRequest.url.queryParameters.containsKey('key'), isFalse);
      expect(capturedRequest.headers['x-goog-api-key'], 'AIzaSySecretKey999');
      expect(capturedRequest.headers.containsKey('Authorization'), isFalse);

      expect(capturedBody['systemInstruction'], {
        'parts': [
          {'text': '你是苏夏。'},
        ],
      });
      expect(capturedBody['generationConfig'], {
        'temperature': 0.9,
        'maxOutputTokens': 2048,
      });
      expect(capturedBody.containsKey('tools'), isFalse);

      final contents = capturedBody['contents'] as List<dynamic>;
      expect(contents.length, 3);
      expect(contents[0]['role'], 'user');
      expect(contents[1]['role'], 'model');
      expect(contents[1]['parts'], [
        {'text': '哈喽！'},
      ]);
      expect(contents[2]['role'], 'user');
      expect(contents[2]['parts'], [
        {'text': '看我的猫'},
        {
          'inlineData': {
            'mimeType': 'image/jpeg',
            'data': '/9j/4AAQ',
          },
        },
        {'text': '它叫年糕'},
      ]);
    });

    test('streams Gemini SSE chunks while ignoring thought parts and handles JSON array fallback', () async {
      final sseClient = MockClient.streaming((request, bodyStream) async {
        expect(
          request.url.toString(),
          'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
        );
        expect(request.headers['x-goog-api-key'], 'AIzaSySecretKey999');

        const sse =
            'data: {"candidates":[{"content":{"role":"model","parts":[{"text":"thinking","thought":true}]}}]}\n\n'
            'data: {"candidates":[{"content":{"role":"model","parts":[{"text":"晚安"}]}}]}\n\n'
            'data: {"candidates":[{"content":{"role":"model","parts":[{"text":"好梦！"}]}}]}\n\n';
        return http.StreamedResponse(
          Stream.value(utf8.encode(sse)),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final sseService = OpenAiChatService(client: sseClient);
      final chunks = await sseService
          .streamChatCompletion(
            provider: geminiProvider,
            messages: const [
              {'role': 'user', 'content': '晚安'},
            ],
          )
          .toList();
      expect(chunks, ['晚安', '好梦！']);

      // Fallback when a proxy ignores `?alt=sse` and returns a JSON array.
      final arrayClient = MockClient.streaming((request, bodyStream) async {
        final body = jsonEncode([
          {
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': '第一段'},
                  ],
                },
              },
            ],
          },
          {
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': '第二段'},
                  ],
                },
              },
            ],
          },
        ]);
        return http.StreamedResponse(
          Stream.value(utf8.encode(body)),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final arrayService = OpenAiChatService(client: arrayClient);
      final arrayChunks = await arrayService
          .streamChatCompletion(
            provider: geminiProvider,
            messages: const [
              {'role': 'user', 'content': 'hi'},
            ],
          )
          .toList();
      expect(arrayChunks.join(), '第一段第二段');
    });

    test('fetches Gemini models filtering for generateContent and stripping models/ prefix', () async {
      final mockClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://generativelanguage.googleapis.com/v1beta/models',
        );
        expect(request.headers['x-goog-api-key'], 'AIzaSySecretKey999');
        return http.Response(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-2.5-pro',
                'supportedGenerationMethods': ['generateContent', 'countTokens'],
              },
              {
                'name': 'models/text-embedding-004',
                'supportedGenerationMethods': ['embedContent'],
              },
              {
                'name': 'models/gemini-2.5-flash',
                'supportedGenerationMethods': ['generateContent'],
              },
            ],
          }),
          200,
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final models = await service.fetchModels(geminiProvider);
      expect(models, ['gemini-2.5-flash', 'gemini-2.5-pro']);
    });

    test('surfaces Gemini safety blockReason, array error JSON, and redacts API key', () async {
      final blockedClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'promptFeedback': {'blockReason': 'SAFETY'},
          }),
          200,
        );
      });
      final blockedService = OpenAiChatService(client: blockedClient);
      await expectLater(
        blockedService.completeChat(
          provider: geminiProvider,
          messages: const [
            {'role': 'user', 'content': 'test'},
          ],
        ),
        throwsA(
          isA<OpenAiApiException>().having(
            (e) => e.message,
            'message',
            contains('SAFETY'),
          ),
        ),
      );

      final errClient = MockClient((request) async {
        return http.Response(
          jsonEncode([
            {
              'error': {
                'code': 403,
                'message': 'Invalid key AIzaSySecretKey999 rejected',
              },
            },
          ]),
          403,
        );
      });
      final errService = OpenAiChatService(client: errClient);
      await expectLater(
        errService.completeChat(
          provider: geminiProvider,
          messages: const [
            {'role': 'user', 'content': 'test'},
          ],
        ),
        throwsA(
          isA<OpenAiApiException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having(
                (e) => e.message,
                'message',
                isNot(contains('AIzaSySecretKey999')),
              )
              .having((e) => e.message, 'message', contains('***')),
        ),
      );
    });

    test('testConnection succeeds on Gemini thinking response', () async {
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['generationConfig']['maxOutputTokens'], greaterThanOrEqualTo(64));
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': 'User wants OK', 'thought': true},
                    {'text': 'OK'},
                  ],
                },
              },
            ],
          }),
          200,
        );
      });

      final service = OpenAiChatService(client: mockClient);
      final res = await service.testConnection(geminiProvider);
      expect(res.success, isTrue);
      expect(res.message, contains('OK'));
    });
  });

  group('Error classification for Anthropic and Gemini', () {
    test('detects context overflow and vision errors across protocols', () {
      expect(
        ContextCompressor.isContextLengthExceededError(
          const OpenAiApiException(
            'prompt is too long: 210000 tokens > 200000 maximum',
            statusCode: 400,
          ),
        ),
        isTrue,
      );
      expect(
        ContextCompressor.isContextLengthExceededError(
          const OpenAiApiException(
            'The input token count exceeds the maximum number of tokens allowed.',
            statusCode: 400,
          ),
        ),
        isTrue,
      );
      expect(
        ChatImageStore.isVisionUnsupportedError(
          const OpenAiApiException('inlineData is not supported by this model'),
        ),
        isTrue,
      );
      expect(
        ChatImageStore.isVisionUnsupportedError(
          const OpenAiApiException('This model does not accept image blocks'),
        ),
        isTrue,
      );
    });
  });

  group('Database v5 -> v6 migration and Backup round-trip for ApiProtocol', () {
    test('upgrades legacy v5 api_providers losslessly and preserves protocol across SQLite & Backup', () async {
      DatabaseHelper.ensurePlatformInitialized();
      final tempDir = await Directory.systemTemp.createTemp('df_proto_mig_');
      addTearDown(() => tempDir.delete(recursive: true));
      final dbPath = p.join(tempDir.path, 'legacy_v5.db');

      // Seed a v5 database without the `protocol` column.
      final legacyDb = await openDatabase(
        dbPath,
        version: 5,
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
              proactive_enabled INTEGER NOT NULL DEFAULT 1,
              proactive_idle_hours INTEGER NOT NULL DEFAULT 8,
              last_proactive_at INTEGER,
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
              image_paths TEXT NOT NULL DEFAULT ''
            )
          ''');
          await db.execute('''
            CREATE TABLE memories (
              id TEXT PRIMARY KEY,
              persona_id TEXT NOT NULL,
              content TEXT NOT NULL,
              category TEXT NOT NULL DEFAULT '其他',
              enabled INTEGER NOT NULL DEFAULT 1,
              created_at INTEGER NOT NULL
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
              created_at INTEGER NOT NULL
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
              last_sender_id TEXT NOT NULL DEFAULT '',
              last_context_token TEXT NOT NULL DEFAULT '',
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await db.insert('api_providers', {
            'id': 'legacy-openai',
            'name': 'Legacy OpenAI',
            'base_url': 'https://api.openai.com/v1',
            'api_key': '',
            'model': 'gpt-4o-mini',
            'temperature': 0.85,
            'max_tokens': 2048,
            'context_message_limit': 60,
            'context_token_limit': 32000,
            'created_at': DateTime(2026, 1, 1).millisecondsSinceEpoch,
          });
        },
      );
      await legacyDb.close();

      // Re-open with DatabaseHelper (triggers v5 -> v6 migration).
      final helper = DatabaseHelper(customPath: dbPath);
      final secrets = InMemorySecretStore();
      final store = LocalStore(helper, secretStore: secrets);
      addTearDown(helper.close);

      final migrated = await store.getProviders();
      expect(migrated.length, 1);
      expect(migrated.first.id, 'legacy-openai');
      expect(migrated.first.protocol, ApiProtocol.openAi);

      // Add Anthropic and Gemini native providers.
      await store.upsertProvider(
        ApiProviderConfig(
          id: 'anth-1',
          name: 'Claude Native',
          baseUrl: 'https://api.anthropic.com/v1',
          apiKey: 'sk-ant-key',
          model: 'claude-sonnet-4-5',
          protocol: ApiProtocol.anthropic,
          createdAt: DateTime(2026, 1, 2),
        ),
      );
      await store.upsertProvider(
        ApiProviderConfig(
          id: 'gem-1',
          name: 'Gemini Native',
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
          apiKey: 'AIza-key',
          model: 'gemini-2.5-flash',
          protocol: ApiProtocol.gemini,
          createdAt: DateTime(2026, 1, 3),
        ),
      );

      final all = await store.getProviders();
      expect(all.map((e) => e.protocol).toList(), [
        ApiProtocol.openAi,
        ApiProtocol.anthropic,
        ApiProtocol.gemini,
      ]);

      // Verify raw SQLite rows keep api_key empty.
      final db = await helper.database;
      final rawRows = await db.query('api_providers');
      for (final row in rawRows) {
        expect(row['api_key'], '');
      }

      // Backup export & restore preserves protocols.
      final bundle = await store.exportBackup(includeProviders: true);
      final reparsed = BackupBundle.fromJsonString(bundle.toPrettyJson());
      expect(
        reparsed.providers.map((e) => e.protocol).toList(),
        [ApiProtocol.openAi, ApiProtocol.anthropic, ApiProtocol.gemini],
      );

      final targetHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final targetStore = LocalStore(
        targetHelper,
        secretStore: InMemorySecretStore(),
      );
      addTearDown(targetHelper.close);

      await targetStore.importBackup(
        reparsed,
        mode: ImportMode.replace,
        importProviders: true,
      );
      final restored = await targetStore.getProviders();
      expect(restored.map((e) => e.protocol).toList(), [
        ApiProtocol.openAi,
        ApiProtocol.anthropic,
        ApiProtocol.gemini,
      ]);
    });
  });

  group('Settings UI protocol selection', () {
    testWidgets('creates Anthropic and Gemini providers via presets and displays protocol tags', (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      late DatabaseHelper dbHelper;
      late AppState state;

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(store: store, chatService: OpenAiChatService());
        await state.initialize();
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          state.dispose();
          await dbHelper.close();
        });
      });

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      // Open Add Provider modal.
      await tester.tap(find.text('添加接口'));
      await tester.pump(const Duration(milliseconds: 350));

      // Tap Anthropic quick preset.
      await tester.tap(find.text('Anthropic').first);
      await tester.pump(const Duration(milliseconds: 250));
      var textFields = find.byType(TextFormField);
      expect(
        tester.widget<TextFormField>(textFields.at(1)).controller?.text,
        'https://api.anthropic.com/v1',
      );
      expect(
        tester.widget<TextFormField>(textFields.at(3)).controller?.text,
        'claude-sonnet-4-5',
      );

      // Save provider (scroll into view if needed, then await SQLite write).
      await tester.ensureVisible(find.text('保存配置'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(() async {
        await tester.tap(find.text('保存配置'));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump(const Duration(milliseconds: 350));

      expect(state.providers.length, 1);
      expect(state.providers.first.protocol, ApiProtocol.anthropic);
      // Card displays protocol tag.
      expect(find.text('Anthropic'), findsWidgets);

      // Open Add Provider modal again and use segmented control to switch to Gemini.
      await tester.tap(find.text('添加接口'));
      await tester.pump(const Duration(milliseconds: 350));

      await tester.tap(find.text('Gemini').last);
      await tester.pump(const Duration(milliseconds: 250));
      textFields = find.byType(TextFormField);
      expect(
        tester.widget<TextFormField>(textFields.at(1)).controller?.text,
        'https://generativelanguage.googleapis.com/v1beta',
      );

      // Verify a custom relay URL is preserved when switching protocol.
      await tester.enterText(textFields.at(1), 'https://my-relay.example.com/gemini');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Anthropic').last);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        tester.widget<TextFormField>(textFields.at(1)).controller?.text,
        'https://my-relay.example.com/gemini',
      );

      // Switch back to Gemini, fill provider name & model, and save.
      await tester.tap(find.text('Gemini').last);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(textFields.at(0), 'My Gemini');
      await tester.enterText(textFields.at(3), 'gemini-2.5-flash');
      await tester.pump(const Duration(milliseconds: 200));

      await tester.ensureVisible(find.text('保存配置'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(() async {
        await tester.tap(find.text('保存配置'));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump(const Duration(milliseconds: 350));

      expect(state.providers.length, 2);
      expect(state.providers.last.protocol, ApiProtocol.gemini);
      expect(state.providers.last.baseUrl, 'https://my-relay.example.com/gemini');
      expect(state.providers.last.model, 'gemini-2.5-flash');
    });
  });
}
