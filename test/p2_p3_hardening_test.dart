import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/onebot_v11_adapter.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/onedrive_auth_service.dart';
import 'package:dear_friend/services/sync/webdav_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

class _MemorySyncTransport implements CloudSyncTransport {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Map<String, String> etags = <String, String>{};
  int _seq = 0;

  @override
  String get backendDisplayName => 'MemSync';

  @override
  Future<CloudAccountInfo> testConnection() async =>
      const CloudAccountInfo(displayName: 'MemSync');

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {}

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    final data = files[relativePath];
    if (data == null) return null;
    return RemoteObject(
      bytes: Uint8List.fromList(data),
      eTag: etags[relativePath],
      lastModified: DateTime.now(),
    );
  }

  @override
  Future<String?> putFile(
    String relativePath,
    Uint8List bytes, {
    String? contentType,
    String? ifMatchETag,
    bool ifAbsent = false,
  }) async {
    if (ifAbsent && files.containsKey(relativePath)) {
      throw const CloudSyncTransportException('Already exists', isConflict:true,statusCode:412);
    }
    files[relativePath] = Uint8List.fromList(bytes);
    final e = '"e-${++_seq}"';
    etags[relativePath] = e;
    return e;
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    files.remove(relativePath);
    etags.remove(relativePath);
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final prefix = relativeDirPath.isEmpty ? '' : '$relativeDirPath/';
    return files.entries
        .where((e) => e.key.startsWith(prefix))
        .map(
          (e) => RemoteFileEntry(
            name: e.key.substring(prefix.length),
            relativePath: e.key,
            isDirectory: false,
            sizeBytes: e.value.length,
            eTag: etags[e.key],
            lastModified: DateTime.now(),
          ),
        )
        .toList();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SQLite v6 -> v7 -> v8 migration', () {
    test('backfills updated_at, creates sync_tombstones and partial group index losslessly',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('df_v6_mig_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final dbPath = p.join(tempDir.path, 'legacy_v6.db');
      final raw = await openDatabase(
        dbPath,
        version: 6,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE api_providers (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              base_url TEXT NOT NULL,
              api_key TEXT NOT NULL DEFAULT '',
              model TEXT NOT NULL,
              protocol TEXT NOT NULL DEFAULT 'openai',
              temperature REAL NOT NULL DEFAULT 0.85,
              max_tokens INTEGER NOT NULL DEFAULT 2048,
              context_message_limit INTEGER NOT NULL DEFAULT 40,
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
          await db.insert('personas', {
            'id': 'p6',
            'name': '老朋友',
            'created_at': 1000,
            'updated_at': 1000,
          });
          await db.insert('messages', {
            'id': 'm6',
            'persona_id': 'p6',
            'role': 'user',
            'content': 'v6 message',
            'created_at': 5555,
          });
          await db.insert('memories', {
            'id': 'mem6',
            'persona_id': 'p6',
            'content': 'v6 memory',
            'created_at': 6666,
          });
        },
      );
      await raw.close();

      final helper = DatabaseHelper(customPath: dbPath);
      final db = await helper.database;

      final msgRow = (await db.query('messages', where: 'id = ?', whereArgs: ['m6'])).single;
      expect(msgRow['updated_at'], 5555);
      final memRow = (await db.query('memories', where: 'id = ?', whereArgs: ['mem6'])).single;
      expect(memRow['updated_at'], 6666);

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      expect(tables.map((r) => r['name']), contains('sync_tombstones'));

      final indexes = await db.rawQuery("PRAGMA index_list('messages')");
      expect(
        indexes.map((r) => r['name']),
        contains('idx_messages_persona_group'),
      );

      await helper.close();
    });
  });

  group('ChatImageStore avatar deletion & orphan pruning', () {
    test('deletes managed avatars and prunes unreferenced orphan files safely',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('df_gc_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final imageStore = ChatImageStore(customRootDir: tempDir);
      final keepImg = await imageStore.saveImageBytes(
        personaId: 'p1',
        bytes: _tinyPng,
        originalFileName: 'keep.png',
      );
      final orphanImg = await imageStore.saveImageBytes(
        personaId: 'p1',
        bytes: _tinyPng,
        originalFileName: 'orphan.png',
      );
      final keepAvatar = await imageStore.saveAvatarBytes(
        bytes: _tinyPng,
        originalFileName: 'keep_av.png',
      );
      final deleteTargetAvatar = await imageStore.saveAvatarBytes(
        bytes: _tinyPng,
        originalFileName: 'del_av.png',
      );
      final orphanAvatar = await imageStore.saveAvatarBytes(
        bytes: _tinyPng,
        originalFileName: 'orphan_av.png',
      );

      await imageStore.deleteAvatar(deleteTargetAvatar);
      expect(await imageStore.resolveFile(deleteTargetAvatar).then((f) => f!.exists()), isFalse);

      final pruned = await imageStore.pruneOrphanFiles(
        referencedImagePaths: {keepImg},
        referencedAvatarPaths: {keepAvatar},
        minAge: Duration.zero,
      );

      expect(pruned, 2);
      expect(await imageStore.resolveFile(keepImg).then((f) => f!.exists()), isTrue);
      expect(await imageStore.resolveFile(keepAvatar).then((f) => f!.exists()), isTrue);
      expect(await imageStore.resolveFile(orphanImg).then((f) => f!.exists()), isFalse);
      expect(await imageStore.resolveFile(orphanAvatar).then((f) => f!.exists()), isFalse);
    });
  });

  group('Cloud sync integrity, avatar sync, WebDAV XML & OneDrive single-flight', () {
    test('WebDavTransport unescapes XML entities in a single pass with numeric entities',
        () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/DearFriend/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/DearFriend/manifest.json</d:href>
    <d:propstat>
      <d:prop>
        <d:getetag>&amp;quot;v1&#39;&#x20;ok&quot;</d:getetag>
        <d:getcontentlength>42</d:getcontentlength>
      </d:prop>
    </d:propstat>
  </d:response>
</d:multistatus>''';

      final entries = WebDavTransport.parsePropfindXml(
        xml: xml,
        requestUriPath: '/dav/DearFriend/',
        relativeDirPath: '',
      );
      expect(entries, hasLength(1));
      expect(entries.single.eTag, "&quot;v1' ok\"");
    });

    test('CloudSyncEngine verifies snapshotSha256, syncs custom avatars, and preserves new device custom persona',
        () async {
      final dirA = await Directory.systemTemp.createTemp('df_p2_sync_a_');
      final dirB = await Directory.systemTemp.createTemp('df_p2_sync_b_');
      addTearDown(() async {
        if (await dirA.exists()) await dirA.delete(recursive: true);
        if (await dirB.exists()) await dirB.delete(recursive: true);
      });

      final dbA = DatabaseHelper(customPath:'${dirA.path}/device.sqlite');
      final dbB = DatabaseHelper(customPath:'${dirB.path}/device.sqlite');
      addTearDown(() async { await dbA.close(); await dbB.close(); });
      final storeA = LocalStore(
        dbA,
        secretStore: InMemorySecretStore(),
      );
      final storeB = LocalStore(
        dbB,
        secretStore: InMemorySecretStore(),
      );
      final imgA = ChatImageStore(customRootDir: dirA);
      final imgB = ChatImageStore(customRootDir: dirB);
      final transport = _MemorySyncTransport();
      final t0 = DateTime(2026, 7, 1, 10, 0);

      final avatarPath = await imgA.saveAvatarBytes(
        bytes: _tinyPng,
        originalFileName: 'av.png',
      );
      await storeA.upsertPersona(
        Persona(
          id: 'p-remote',
          name: '远端好友',
          tagline: 'hi',
          systemPrompt: 'prompt',
          greeting: 'hello',
          avatarImagePath: avatarPath,
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      final engineA = CloudSyncEngine(store: storeA, imageStore: imgA, clock: () => t0);
      await engineA.sync(
        transport: transport,
        config: const CloudSyncConfig(
          backend: CloudSyncBackend.webDav,
          deviceId: 'dev-a',
        ),
      );

      // Device B has a user-created custom persona without user messages yet.
      await storeB.upsertPersona(
        Persona(
          id: 'p-local-custom',
          name: '本地新建角色',
          tagline: 'custom',
          systemPrompt: 'custom prompt',
          greeting: 'hi',
          createdAt: t0.add(const Duration(seconds: 2)),
          updatedAt: t0.add(const Duration(seconds: 2)),
        ),
      );

      final engineB = CloudSyncEngine(
        store: storeB,
        imageStore: imgB,
        clock: () => t0.add(const Duration(seconds: 5)),
      );
      await engineB.sync(
        transport: transport,
        config: const CloudSyncConfig(
          backend: CloudSyncBackend.webDav,
          deviceId: 'dev-b',
        ),
      );

      // Both remote and newly created local custom persona must survive merge.
      final personasB = await storeB.getPersonas();
      expect(
        personasB.map((e) => e.id).toSet(),
        containsAll(['p-remote', 'p-local-custom']),
      );
      // Custom avatar from device A was synced to device B.
      final syncedAvatar = await imgB.resolveFile(avatarPath);
      expect(syncedAvatar != null && await syncedAvatar.exists(), isTrue);

      // Tamper remote snapshot bytes without updating manifest.snapshotSha256.
      final manifest = CloudSyncManifest.fromJsonString(
        utf8.decode(transport.files[CloudSyncEngine.manifestPath]!),
      );
      final tampered = Uint8List.fromList(transport.files[manifest.snapshotPath]!);
      tampered[tampered.length - 1] ^= 0xFF;
      transport.files[manifest.snapshotPath] = tampered;

      await expectLater(
        engineA.sync(
          transport: transport,
          config: const CloudSyncConfig(
            backend: CloudSyncBackend.webDav,
            deviceId: 'dev-a',
            lastSyncedRevision: 1,
          ),
        ),
        throwsA(
          isA<CloudSyncTransportException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
    });

    test('OneDriveAuthService coalesces concurrent token refreshes into a single HTTP call',
        () async {
      final secrets = InMemorySecretStore();
      await secrets.write(
        'dearfriend_onedrive_tokens_v1',
        jsonEncode({
          'accessToken': 'expired-token',
          'refreshToken': 'refresh-1',
          'expiresAtMs':
              DateTime.now().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
        }),
      );

      var refreshHits = 0;
      final client = MockClient((req) async {
        refreshHits++;
        await Future<void>.delayed(const Duration(milliseconds: 40));
        return http.Response(
          jsonEncode({
            'access_token': 'fresh-access-token',
            'refresh_token': 'refresh-2',
            'expires_in': 3600,
          }),
          200,
        );
      });

      final auth = OneDriveAuthService(secretStore: secrets, client: client);
      final tokens = await Future.wait([
        auth.getValidAccessToken(clientId: 'cid-1'),
        auth.getValidAccessToken(clientId: 'cid-1'),
        auth.getValidAccessToken(clientId: 'cid-1'),
      ]);

      expect(refreshHits, 1);
      expect(tokens, everyElement('fresh-access-token'));
    });
  });

  group('Model bounds, URL scheme validation, backup import count & IM circuit breaker', () {
    test('ApiProviderConfig clamps bounds and rejects non-http schemes; BackupBundle throws FormatException',
        () async {
      final cfg = ApiProviderConfig.fromJson({
        'id': 'p1',
        'name': 'Test',
        'baseUrl': 'file:///etc/passwd',
        'model': 'm',
        'temperature': double.nan,
        'maxTokens': 99999999,
        'contextMessageLimit': -50,
        'contextTokenLimit': 999999999,
      });

      expect(cfg.hasValidBaseUrl, isFalse);
      expect(cfg.temperature, 0.85);
      expect(cfg.maxTokens, 131072);
      expect(cfg.contextMessageLimit, 0);
      expect(cfg.contextTokenLimit, 2000000);

      final chat = OpenAiChatService(
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      await expectLater(
        chat.completeChat(
          provider: cfg,
          messages: const [
            {'role': 'user', 'content': 'hi'},
          ],
        ),
        throwsA(isA<OpenAiApiException>()),
      );

      expect(
        () => BackupBundle.fromJson({'personas': 'not-a-list'}),
        throwsFormatException,
      );

      // LocalStore.importBackup reports actual inserted message count (excluding orphans).
      final store = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final now = DateTime.now();
      final result = await store.importBackup(
        BackupBundle(
          exportedAt: now,
          personas: [
            Persona(
              id: 'p-valid',
              name: 'A',
              tagline: '',
              systemPrompt: '',
              greeting: '',
              createdAt: now,
              updatedAt: now,
            ),
          ],
          messages: [
            ChatMessage(
              id: 'm-ok',
              personaId: 'p-valid',
              role: MessageRole.user,
              content: 'ok',
              createdAt: now,
            ),
            ChatMessage(
              id: 'm-orphan',
              personaId: 'p-missing',
              role: MessageRole.user,
              content: 'orphan',
              createdAt: now,
            ),
          ],
          memories: const [],
        ),
      );
      expect(result.messagesCount, 1);
    });

    test('BoundedIdCache evicts FIFO in O(1), ImSecretSanitizer redacts JSON secrets, and OneBot trips breaker on immediate disconnect',
        () async {
      final cache = BoundedIdCache(maxEntries: 2);
      expect(cache.checkAndRemember('a'), isFalse);
      expect(cache.checkAndRemember('b'), isFalse);
      expect(cache.checkAndRemember('a'), isTrue);
      expect(cache.checkAndRemember('c'), isFalse); // evicts 'a'
      expect(cache.checkAndRemember('a'), isFalse);

      final safe = ImSecretSanitizer.redact(
        '{"clientSecret":"sec-999","bot_token":"bt-888"}',
      );
      expect(safe, isNot(contains('sec-999')));
      expect(safe, isNot(contains('bt-888')));

      // Start an ephemeral local WS server that immediately closes after handshake.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final ws = await WebSocketTransformer.upgrade(req);
        await ws.close(1008, 'bad token');
      });

      final now = DateTime.now();
      final binding = ImChannelBinding(
        id: 'ob-breaker',
        personaId: 'p1',
        type: ImChannelType.oneBotV11,
        enabled: true,
        endpointUrl: 'ws://127.0.0.1:${server.port}',
        secret: 'wrong-token',
        allowedSenderIdsRaw: '12345',
        createdAt: now,
        updatedAt: now,
      );

      final autoDisabled = Completer<ImChannelRuntimeStatus>();
      final adapter = OneBotV11Adapter(
        binding,
        initialReconnectDelay: const Duration(milliseconds: 10),
        maxConsecutiveFailures: 3,
      );
      final sub = adapter.statusStream.listen((s) {
        if (s.autoDisabled && !autoDisabled.isCompleted) {
          autoDisabled.complete(s);
        }
      });

      await adapter.connect();
      final finalStatus = await autoDisabled.future.timeout(
        const Duration(seconds: 4),
      );
      expect(finalStatus.autoDisabled, isTrue);

      await sub.cancel();
      await adapter.dispose();
    });
  });
}
