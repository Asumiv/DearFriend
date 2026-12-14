import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/proactive_checkin_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/services/sync/sync_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StreamClient extends http.BaseClient {
  _StreamClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest req) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('P1-1: Streaming notifier throttling & activeContextUsage memoization', () {
    test('multi-chunk SSE stream does not trigger global AppState rebuild per chunk',
        () async {
      SharedPreferences.setMockInitialValues({});
      final streamCtrl = StreamController<List<int>>();

      final client = _StreamClient((_) async {
        Future<void>.microtask(() async {
          for (var i = 0; i < 12; i++) {
            streamCtrl.add(
              utf8.encode(
                'data: {"choices":[{"delta":{"content":"字$i"}}]}\n\n',
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          streamCtrl.add(utf8.encode('data: [DONE]\n\n'));
          await streamCtrl.close();
        });
        return http.StreamedResponse(streamCtrl.stream, 200);
      });

      final store = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final now = DateTime(2026, 12, 14, 22, 0);
      final appState = AppState(
        store: store,
        chatService: OpenAiChatService(client: client),
        defaultMessageDebounceEnabled: false,
        clock: () => now,
      );
      await appState.initialize();

      const provider = ApiProviderConfig(
        id: 'p-p1',
        name: 'Mock',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test',
        model: 'gpt-4o-mini',
      );
      await appState.saveProvider(provider);
      await appState.setDefaultProvider(provider.id);
      await appState.savePersona(
        appState.activePersona!.copyWith(humanizedPacing: false),
      );

      // Verify activeContextUsage is memoized across repeated reads.
      final usage1 = appState.activeContextUsage;
      final usage2 = appState.activeContextUsage;
      expect(usage1, isNotNull);
      expect(identical(usage1, usage2), isTrue);

      var globalNotifyWhileStreaming = 0;
      appState.addListener(() {
        if (appState.isGenerating && appState.streamingContent.isNotEmpty) {
          globalNotifyWhileStreaming++;
        }
      });

      await appState.sendMessage('hello');

      // Only the very first non-empty token should emit a global notify; the
      // remaining 11 chunks must stay scoped to streamingContentNotifier.
      expect(globalNotifyWhileStreaming, 1);
      expect(appState.messages.last.content, contains('字0'));
      expect(appState.messages.last.content, contains('字11'));

      // After new messages arrive, activeContextUsage cache invalidates.
      final usageAfter = appState.activeContextUsage;
      expect(identical(usage1, usageAfter), isFalse);

      appState.dispose();
    });
  });

  group('P1-2: SyncCrypto isolate offload, iteration cap & gzip bomb guard', () {
    test('rejects envelopes declaring excessive PBKDF2 iterations and enforces gunzip cap',
        () async {
      final encrypted = await SyncCrypto.encryptBytes(
        plainBytes: utf8.encode('hello isolate e2ee'),
        passphrase: 'strong-passphrase',
        iterations: 2000,
      );
      final decrypted = await SyncCrypto.decryptBytes(
        encryptedBytes: encrypted,
        passphrase: 'strong-passphrase',
      );
      expect(utf8.decode(decrypted), 'hello isolate e2ee');

      // Tamper header iterations to 2,000,000 (> maxPbkdf2Iterations).
      final tampered = Uint8List.fromList(encrypted);
      final bd = ByteData.sublistView(tampered, 8, 12);
      bd.setUint32(0, 2000000, Endian.big);

      await expectLater(
        SyncCrypto.decryptBytes(
          encryptedBytes: tampered,
          passphrase: 'strong-passphrase',
        ),
        throwsA(isA<SyncCryptoException>()),
      );

      // Build a highly compressible payload and ensure gunzipBounded rejects
      // when decompressed size exceeds the configured cap.
      final repetitive = Uint8List.fromList(List<int>.filled(16 * 1024, 0x41));
      final compressed = gzip.encode(repetitive);
      expect(
        () => SyncCrypto.gunzipBounded(compressed, maxBytes: 1024),
        throwsA(isA<SyncCryptoException>()),
      );
    });
  });

  group('P1-3: PromptBuilder trims before image resolution & async image encoding', () {
    test('buildRequestMessagesAsync skips resolving images from dropped turns',
        () async {
      final now = DateTime(2026, 12, 14, 22, 0);
      final persona = Persona(
        id: 'p-img',
        name: '小岚',
        tagline: '朋友',
        systemPrompt: '你是温和的朋友',
        greeting: '你好',
        createdAt: now,
        updatedAt: now,
      );

      final longFiller = List<String>.filled(120, '这是一段用来占满上下文窗口的历史聊天内容').join('，');
      final history = <ChatMessage>[
        ChatMessage(
          id: 'm1',
          personaId: persona.id,
          role: MessageRole.user,
          content: '旧图：$longFiller',
          imagePaths: const ['chat_images/p-img/dropped.jpg'],
          createdAt: now.subtract(const Duration(minutes: 10)),
        ),
        ChatMessage(
          id: 'm2',
          personaId: persona.id,
          role: MessageRole.assistant,
          content: '收到旧图：$longFiller',
          createdAt: now.subtract(const Duration(minutes: 9)),
        ),
        ChatMessage(
          id: 'm3',
          personaId: persona.id,
          role: MessageRole.user,
          content: '新图在这',
          imagePaths: const ['chat_images/p-img/kept.jpg'],
          createdAt: now.subtract(const Duration(minutes: 1)),
        ),
        ChatMessage(
          id: 'm4',
          personaId: persona.id,
          role: MessageRole.assistant,
          content: '好看',
          createdAt: now,
        ),
      ];

      final resolvedPaths = <String>[];
      final payload = await PromptBuilder.buildRequestMessagesAsync(
        persona: persona,
        memories: const [],
        history: history,
        contextLimit: 20,
        contextTokenLimit: 2048,
        maxOutputTokens: 512,
        now: now,
        imageDataUrlResolver: (path) async {
          resolvedPaths.add(path);
          return 'data:image/jpeg;base64,AAAA';
        },
      );

      expect(payload, isNotEmpty);
      expect(resolvedPaths, ['chat_images/p-img/kept.jpg']);
      expect(resolvedPaths, isNot(contains('chat_images/p-img/dropped.jpg')));
    });

    test('ChatImageStore.encodeAsDataUrl encodes >32KB images asynchronously via isolate',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('df_p1_img_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final imageStore = ChatImageStore(customRootDir: tempDir);
      // Valid JPEG SOI + payload > 32KB + EOI.
      final fakeJpeg = Uint8List(40 * 1024);
      fakeJpeg[0] = 0xFF;
      fakeJpeg[1] = 0xD8;
      fakeJpeg[2] = 0xFF;
      fakeJpeg[fakeJpeg.length - 2] = 0xFF;
      fakeJpeg[fakeJpeg.length - 1] = 0xD9;

      final storedPath = await imageStore.saveImageBytes(
        personaId: 'p1',
        bytes: fakeJpeg,
        originalFileName: 'photo.jpg',
      );
      final dataUrl = await imageStore.encodeAsDataUrl(storedPath);
      expect(dataUrl, isNotNull);
      expect(dataUrl, startsWith('data:image/jpeg;base64,'));
    });
  });

  group('P1-4: SQLite v7 -> v8 migration, WAL mode & lightweight proactive stats', () {
    test('upgrades v7 database to v8 with partial group_id index and preserves rows',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('df_p1_db_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final dbPath = p.join(tempDir.path, 'v7_upgrade.db');
      final rawDb = await openDatabase(
        dbPath,
        version: 7,
        onCreate: (db, version) async {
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
              image_paths TEXT NOT NULL DEFAULT '',
              updated_at INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.insert('personas', {
            'id': 'p-v7',
            'name': '旧友',
            'created_at': 1000,
            'updated_at': 1000,
          });
          await db.insert('messages', {
            'id': 'm-v7',
            'persona_id': 'p-v7',
            'role': 'user',
            'content': 'hello from v7',
            'created_at': 2000,
            'group_id': 'grp-1',
            'updated_at': 2000,
          });
        },
      );
      await rawDb.close();

      final helper = DatabaseHelper(customPath: dbPath);
      final store = LocalStore(helper, secretStore: InMemorySecretStore());
      final db = await helper.database;

      final indexes = await db.rawQuery("PRAGMA index_list('messages')");
      expect(
        indexes.map((r) => r['name']),
        contains('idx_messages_persona_group'),
      );

      final msgs = await store.getMessages('p-v7');
      expect(msgs, hasLength(1));
      expect(msgs.single.content, 'hello from v7');

      final stats = await store.getProactiveMessageStats('p-v7');
      expect(stats.hasUserMessage, isTrue);
      expect(
        stats.lastValidMessageAt,
        DateTime.fromMillisecondsSinceEpoch(2000),
      );
      expect(stats.lastValidMessageIsProactive, isFalse);

      final persona = (await store.getPersona('p-v7'))!;
      expect(
        ProactiveCheckinService.shouldTriggerAutoCheckinFromStats(
          persona: persona,
          hasUserMessage: stats.hasUserMessage,
          lastValidMessageAt: stats.lastValidMessageAt,
          lastValidMessageIsProactive: stats.lastValidMessageIsProactive,
          now: DateTime.fromMillisecondsSinceEpoch(2000)
              .add(const Duration(hours: 9)),
        ),
        isTrue,
      );

      await helper.close();
    });
  });
}
