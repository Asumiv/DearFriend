import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/onedrive_auth_service.dart';
import 'package:dear_friend/services/sync/onedrive_transport.dart';
import 'package:dear_friend/services/sync/sync_crypto.dart';
import 'package:dear_friend/services/sync/webdav_transport.dart';

class _InMemoryCloudTransport implements CloudSyncTransport {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Map<String, String> etags = <String, String>{};
  int _etagSeq = 0;
  int failNextManifestPutWithConflictCount = 0;

  @override
  String get backendDisplayName => 'MemoryMock';

  @override
  Future<CloudAccountInfo> testConnection() async =>
      const CloudAccountInfo(displayName: 'MockCloud');

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {}

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    final bytes = files[relativePath];
    if (bytes == null) return null;
    return RemoteObject(
      bytes: Uint8List.fromList(bytes),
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
  }) async {
    if (relativePath == CloudSyncEngine.manifestPath &&
        failNextManifestPutWithConflictCount > 0) {
      failNextManifestPutWithConflictCount--;
      throw const CloudSyncTransportException(
        'Precondition Failed',
        statusCode: 412,
        isConflict: true,
      );
    }
    if (ifMatchETag != null &&
        etags[relativePath] != null &&
        etags[relativePath] != ifMatchETag) {
      throw const CloudSyncTransportException(
        'ETag mismatch',
        statusCode: 412,
        isConflict: true,
      );
    }
    files[relativePath] = Uint8List.fromList(bytes);
    final newEtag = '"etag-${++_etagSeq}"';
    etags[relativePath] = newEtag;
    return newEtag;
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    files.remove(relativePath);
    etags.remove(relativePath);
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final prefix = relativeDirPath.isEmpty ? '' : '$relativeDirPath/';
    final out = <RemoteFileEntry>[];
    for (final entry in files.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final rest = entry.key.substring(prefix.length);
      if (rest.contains('/')) continue;
      out.add(
        RemoteFileEntry(
          name: rest,
          relativePath: entry.key,
          sizeBytes: entry.value.length,
          eTag: etags[entry.key],
          lastModified: DateTime.now(),
        ),
      );
    }
    return out;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    DatabaseHelper.ensurePlatformInitialized();
  });

  group('SyncCrypto', () {
    test('encrypts and decrypts payloads with AES-256-GCM and rejects wrong passphrase', () async {
      final original = utf8.encode('{"hello":"大肥鱼","messages":[1,2,3]}');
      final encrypted = await SyncCrypto.encryptBytes(
        plainBytes: original,
        passphrase: 'correct-horse-battery',
        iterations: 2000,
      );

      expect(SyncCrypto.isEncryptedEnvelope(encrypted), isTrue);
      expect(encrypted, isNot(equals(original)));

      final decrypted = await SyncCrypto.decryptBytes(
        encryptedBytes: encrypted,
        passphrase: 'correct-horse-battery',
      );
      expect(decrypted, equals(original));

      await expectLater(
        () => SyncCrypto.decryptBytes(
          encryptedBytes: encrypted,
          passphrase: 'wrong-passphrase',
        ),
        throwsA(
          isA<SyncCryptoException>()
              .having((e) => e.isWrongPassphrase, 'isWrongPassphrase', isTrue),
        ),
      );
    });

    test('computes valid RFC 7636 S256 PKCE code challenge', () async {
      // RFC 7636 Appendix B test vector
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      final challenge = await SyncCrypto.pkceCodeChallengeS256(verifier);
      expect(challenge, 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });
  });

  group('WebDavTransport', () {
    test('parses namespace-varied PROPFIND 207 XML cleanly', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/DearFriend/snapshots/history/</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype><D:collection/></D:resourcetype>
      </D:prop>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/DearFriend/snapshots/history/snap_20261214_120000_r2.dfenc</D:href>
    <D:propstat>
      <D:prop>
        <D:getcontentlength>4096</D:getcontentlength>
        <D:getetag>"abc-123"</D:getetag>
        <D:getlastmodified>Mon, 14 Dec 2026 12:00:00 GMT</D:getlastmodified>
      </D:prop>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final entries = WebDavTransport.parsePropfindXml(
        xml: xml,
        requestUriPath: '/dav/DearFriend/snapshots/history/',
        relativeDirPath: 'snapshots/history',
      );
      expect(entries, hasLength(1));
      expect(entries.first.name, 'snap_20261214_120000_r2.dfenc');
      expect(entries.first.sizeBytes, 4096);
      expect(entries.first.eTag, '"abc-123"');
      expect(entries.first.isDirectory, isFalse);
    });

    test('handles MKCOL, PUT with Basic Auth, GET, and 412 conflict', () async {
      final calls = <String>[];
      final mockClient = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        expect(req.headers['Authorization'], startsWith('Basic '));

        if (req.method == 'MKCOL') {
          return http.Response('', 201);
        }
        if (req.method == 'PUT' && req.headers['If-Match'] == '"stale"') {
          return http.Response('', 412);
        }
        if (req.method == 'PUT') {
          return http.Response('', 201, headers: {'etag': '"v2"'});
        }
        if (req.method == 'GET') {
          return http.Response.bytes(
            utf8.encode('hello-webdav'),
            200,
            headers: {'etag': '"v2"'},
          );
        }
        return http.Response('', 404);
      });

      final transport = WebDavTransport(
        baseUrl: 'https://nas.local:5006/dav',
        remoteDir: '/DearFriend',
        username: 'alice',
        password: 'secret-password',
        client: mockClient,
      );

      final etag = await transport.putFile(
        'manifest.json',
        Uint8List.fromList(utf8.encode('{}')),
      );
      expect(etag, '"v2"');
      expect(calls, contains('MKCOL /dav/DearFriend/'));
      expect(calls, contains('PUT /dav/DearFriend/manifest.json'));

      final obj = await transport.getFile('manifest.json');
      expect(utf8.decode(obj!.bytes), 'hello-webdav');
      expect(obj.eTag, '"v2"');

      await expectLater(
        () => transport.putFile(
          'manifest.json',
          Uint8List.fromList(utf8.encode('{}')),
          ifMatchETag: '"stale"',
        ),
        throwsA(
          isA<CloudSyncTransportException>()
              .having((e) => e.isConflict, 'isConflict', isTrue),
        ),
      );
    });
  });

  group('OneDriveAuthService & OneDriveTransport', () {
    test('refreshes expired token automatically and retries on 401', () async {
      final secrets = InMemorySecretStore();
      var tokenRefreshCount = 0;
      var graphCallCount = 0;

      final mockClient = MockClient((req) async {
        if (req.url.host == 'login.microsoftonline.com') {
          tokenRefreshCount++;
          return http.Response(
            jsonEncode({
              'access_token': 'fresh-access-token-$tokenRefreshCount',
              'refresh_token': 'fresh-refresh-token',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (req.url.host == 'graph.microsoft.com') {
          graphCallCount++;
          if (graphCallCount == 1) {
            return http.Response('Unauthorized', 401);
          }
          expect(
            req.headers['Authorization'],
            'Bearer fresh-access-token-2',
          );
          if (req.method == 'PUT') {
            return http.Response(jsonEncode({'eTag': '"od-etag-1"'}), 200);
          }
        }
        return http.Response('Not Found', 404);
      });

      final auth = OneDriveAuthService(
        secretStore: secrets,
        client: mockClient,
      );
      await auth.saveTokens(
        OneDriveTokenSet(
          accessToken: 'expired-token',
          refreshToken: 'initial-refresh-token',
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      );

      final transport = OneDriveTransport(
        authService: auth,
        clientId: 'test-client-id',
        client: mockClient,
      );

      final etag = await transport.putFile(
        'manifest.json',
        Uint8List.fromList(utf8.encode('{"ok":true}')),
      );
      expect(etag, '"od-etag-1"');
      expect(tokenRefreshCount, 2); // initial expired refresh + 401 force refresh
      expect(graphCallCount, 2);
    });
  });

  group('CloudSyncEngine end-to-end multi-device sync', () {
    late Directory tempDirA;
    late Directory tempDirB;
    late DatabaseHelper dbA;
    late DatabaseHelper dbB;
    late LocalStore storeA;
    late LocalStore storeB;
    late ChatImageStore imagesA;
    late ChatImageStore imagesB;

    setUp(() async {
      tempDirA = await Directory.systemTemp.createTemp('df_sync_a_');
      tempDirB = await Directory.systemTemp.createTemp('df_sync_b_');
      dbA = DatabaseHelper(customPath: inMemoryDatabasePath);
      dbB = DatabaseHelper(customPath: inMemoryDatabasePath);
      storeA = LocalStore(dbA, secretStore: InMemorySecretStore());
      storeB = LocalStore(dbB, secretStore: InMemorySecretStore());
      imagesA = ChatImageStore(customRootDir: tempDirA);
      imagesB = ChatImageStore(customRootDir: tempDirB);
    });

    tearDown(() async {
      await dbA.close();
      await dbB.close();
      if (await tempDirA.exists()) await tempDirA.delete(recursive: true);
      if (await tempDirB.exists()) await tempDirB.delete(recursive: true);
    });

    test('pushes encrypted snapshot + incremental images, pulls to fresh device without duplicate greeting, and propagates deletions via tombstones', () async {
      final cloud = _InMemoryCloudTransport();
      final t0 = DateTime(2026, 12, 14, 10, 0, 0);
      final engineA = CloudSyncEngine(
        store: storeA,
        imageStore: imagesA,
        clock: () => t0,
        e2eeIterations: 1500,
      );
      final engineB = CloudSyncEngine(
        store: storeB,
        imageStore: imagesB,
        clock: () => t0.add(const Duration(minutes: 5)),
        e2eeIterations: 1500,
      );

      // Device A creates a persona, a message with an image, and a memory.
      final persona = Persona(
        id: 'persona-1',
        name: '大肥鱼',
        tagline: '蓝鲸鱼',
        systemPrompt: 'prompt',
        greeting: 'hi',
        createdAt: t0,
        updatedAt: t0,
      );
      await storeA.upsertPersona(persona);

      // Minimal valid 1x1 PNG header bytes
      final fakePng = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      ]);
      final savedImgRel = await imagesA.saveImageBytes(
        personaId: persona.id,
        bytes: fakePng,
        originalFileName: 'pic.png',
      );

      await storeA.insertMessage(
        ChatMessage(
          id: 'msg-a1',
          personaId: persona.id,
          role: MessageRole.user,
          content: '今天吃白饭',
          createdAt: t0,
          updatedAt: t0,
          imagePaths: [savedImgRel],
        ),
      );
      await storeA.upsertMemory(
        MemoryItem(
          id: 'mem-a1',
          personaId: persona.id,
          content: '喜欢白饭',
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      const passphrase = 'super-secret-e2ee-key';
      var cfgA = const CloudSyncConfig(
        backend: CloudSyncBackend.oneDrive,
        e2eeEnabled: true,
        syncImages: true,
        deviceId: 'dev-a',
        deviceName: 'Windows A',
        hasLocalChanges: true,
      );

      // 1. Device A pushes encrypted snapshot + encrypted image.
      final outA1 = await engineA.sync(
        transport: cloud,
        config: cfgA,
        e2eePassphrase: passphrase,
      );
      expect(outA1.action, CloudSyncAction.pushed);
      expect(outA1.revision, 1);
      expect(outA1.uploadedImages, 1);
      final manifestAfterA1 = CloudSyncManifest.fromJsonString(
        utf8.decode(cloud.files[CloudSyncEngine.manifestPath]!),
      );
      expect(manifestAfterA1.snapshotPath, startsWith('snapshots/snap_'));
      expect(manifestAfterA1.snapshotPath, endsWith('.dfenc'));
      expect(cloud.files.containsKey(manifestAfterA1.snapshotPath), isTrue);
      expect(
        SyncCrypto.isEncryptedEnvelope(
          cloud.files[manifestAfterA1.snapshotPath]!,
        ),
        isTrue,
      );

      cfgA = cfgA.copyWith(
        lastSyncedRevision: outA1.revision,
        lastRemoteEtag: outA1.remoteEtag,
        lastSnapshotHash: outA1.snapshotHash,
        hasLocalChanges: false,
      );

      // 2. Device B is freshly seeded (with default greeting) and pulls from cloud.
      await storeB.seedDefaultsIfEmpty();
      var cfgB = const CloudSyncConfig(
        backend: CloudSyncBackend.oneDrive,
        e2eeEnabled: true,
        syncImages: true,
        deviceId: 'dev-b',
        deviceName: 'Android B',
      );

      final outB1 = await engineB.sync(
        transport: cloud,
        config: cfgB,
        e2eePassphrase: passphrase,
      );
      expect(outB1.action, CloudSyncAction.pulled);
      expect(outB1.downloadedImages, 1);

      final msgsB = await storeB.getAllMessages();
      expect(msgsB.map((m) => m.id), ['msg-a1']);
      final downloadedImg = await imagesB.resolveFile(savedImgRel);
      expect(downloadedImg != null && await downloadedImg.exists(), isTrue);
      expect(await downloadedImg!.readAsBytes(), equals(fakePng));

      cfgB = cfgB.copyWith(
        lastSyncedRevision: outB1.revision,
        lastRemoteEtag: outB1.remoteEtag,
        lastSnapshotHash: outB1.snapshotHash,
        hasLocalChanges: false,
      );

      // Attach a local IM channel on Device B to verify sync never cascade-deletes it.
      await storeB.upsertImChannel(
        ImChannelBinding(
          id: 'im-ch-1',
          personaId: persona.id,
          type: ImChannelType.qqOfficial,
          displayName: 'Local Bot',
          secret: 'bot-secret',
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      // 3. Concurrent edits: Device A deletes memory `mem-a1` and adds `msg-a2`;
      //    Device B adds `msg-b2`.
      await storeA.deleteMemory('mem-a1');
      await storeA.insertMessage(
        ChatMessage(
          id: 'msg-a2',
          personaId: persona.id,
          role: MessageRole.assistant,
          content: '我也想吃',
          createdAt: t0.add(const Duration(minutes: 1)),
          updatedAt: t0.add(const Duration(minutes: 1)),
        ),
      );
      cfgA = cfgA.copyWith(hasLocalChanges: true);
      final outA2 = await engineA.sync(
        transport: cloud,
        config: cfgA,
        e2eePassphrase: passphrase,
      );
      expect(outA2.action, CloudSyncAction.pushed);
      expect(outA2.revision, 2);
      expect(outA2.uploadedImages, 0); // Image already on cloud, not re-uploaded!

      await storeB.insertMessage(
        ChatMessage(
          id: 'msg-b2',
          personaId: persona.id,
          role: MessageRole.user,
          content: '手机端发来的消息',
          createdAt: t0.add(const Duration(minutes: 2)),
          updatedAt: t0.add(const Duration(minutes: 2)),
        ),
      );
      cfgB = cfgB.copyWith(hasLocalChanges: true);

      // Simulate one 412 conflict on Device B to ensure automatic retry works.
      cloud.failNextManifestPutWithConflictCount = 1;
      final outB2 = await engineB.sync(
        transport: cloud,
        config: cfgB,
        e2eePassphrase: passphrase,
      );
      expect(outB2.action, CloudSyncAction.merged);
      expect(outB2.revision, 3);

      // Verify both sides' messages merged, `mem-a1` stayed deleted (no resurrection),
      // and Device B's local IM channel survived intact!
      final mergedMsgsB = await storeB.getAllMessages();
      expect(mergedMsgsB.map((m) => m.id), ['msg-a1', 'msg-a2', 'msg-b2']);
      expect(await storeB.getAllMemories(), isEmpty);
      final channelsB = await storeB.getImChannels();
      expect(channelsB, hasLength(1));
      expect(channelsB.first.id, 'im-ch-1');

      // 4. Verify cloud history rollback works.
      final history = await engineB.listHistory(cloud);
      expect(history.length, greaterThanOrEqualTo(2));
      final rev1Entry = history.firstWhere((e) => e.name.contains('_r1_'));
      final rollbackOut = await engineB.restoreHistorySnapshot(
        transport: cloud,
        config: cfgB.copyWith(lastSyncedRevision: outB2.revision),
        historyRelativePath: rev1Entry.relativePath,
        e2eePassphrase: passphrase,
      );
      expect(rollbackOut.action, CloudSyncAction.restoredHistory);
      expect(rollbackOut.revision, 4);
      expect((await storeB.getAllMessages()).map((m) => m.id), ['msg-a1']);
      expect((await storeB.getAllMemories()).map((m) => m.id), ['mem-a1']);
    });
  });
}
