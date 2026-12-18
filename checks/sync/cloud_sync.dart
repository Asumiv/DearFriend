import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/widgets/cloud_sync_section.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dear_friend/services/sync/cloud_sync_coordinator.dart';
import 'package:http/testing.dart';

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
  Future<void> Function(String path)? afterWrite;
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
    bool ifAbsent = false,
  }) async {
    if (ifAbsent && files.containsKey(relativePath)) {
      throw const CloudSyncTransportException('Already exists', isConflict:true,statusCode:412);
    }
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
    await afterWrite?.call(relativePath);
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
    test('read-only OneDrive preview uses only verified item ID, never provisions the special folder or refreshes credentials',() async {
      final secrets = InMemorySecretStore(), calls = <Uri>[];
      final httpClient = MockClient((r) async { calls.add(r.url); expect(r.method,'GET'); return http.Response('',404); });
      final auth = OneDriveAuthService(secretStore:secrets,client:httpClient);
      await auth.saveTokens(OneDriveTokenSet(accessToken:'synthetic',refreshToken:'fake',expiresAt:DateTime.now().add(const Duration(hours:1))));
      final withoutRoot = OneDriveTransport(authService:auth,clientId:'c',client:httpClient,readOnlyCredentials:true);
      await expectLater(withoutRoot.getFile('manifest.json'),throwsA(isA<CloudSyncTransportException>()));
      expect(calls,isEmpty);
      final known = OneDriveTransport(authService:auth,clientId:'c',client:httpClient,readOnlyCredentials:true,readOnlyRootId:'item-1');
      expect(await known.getFile('manifest.json'),isNull);
      expect(calls.single.path,'/v1.0/me/drive/items/item-1:/manifest.json');
      await auth.saveTokens(OneDriveTokenSet(accessToken:'expired',refreshToken:'fake',expiresAt:DateTime(2001)));
      await expectLater(known.getFile('manifest.json'),throwsA(isA<CloudSyncTransportException>()));
      expect(calls,hasLength(1));
    });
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
      dbA = DatabaseHelper(customPath: '${tempDirA.path}/device.sqlite');
      dbB = DatabaseHelper(customPath: '${tempDirB.path}/device.sqlite');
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


    final date = DateTime.utc(2026, 12, 15, 10).toLocal();
    Persona friend() => Persona(id:'friend',name:'Synthetic',tagline:'',greeting:'',systemPrompt:'',createdAt:date,updatedAt:date);
    ChatMessage msg(String id,String body) => ChatMessage(id:id,personaId:'friend',role:MessageRole.user,content:body,createdAt:date,updatedAt:date);
    const cfg = CloudSyncConfig(backend:CloudSyncBackend.webDav,deviceId:'one',syncImages:false,webDavUrl:'https://example.invalid',webDavUsername:'stub');
    Future<void> prepare(LocalStore store, List<String> ids) async {
      await store.upsertPersona(friend());
      for (final id in ids) { await store.insertMessage(msg(id,'base-$id')); }
    }
    test('three-way review is read-only, pauses auto on edits and deletion, applies independent choices, keeps additions',() async {
      final transport = _InMemoryCloudTransport();
      final a = CloudSyncEngine(store:storeA,imageStore:imagesA), b = CloudSyncEngine(store:storeB,imageStore:imagesB);
      await prepare(storeA,['m1','m2','m3']); await prepare(storeB,['m1','m2','m3']);
      final first = await a.sync(transport:transport,config:cfg);
      final base = cfg.copyWith(lastSnapshotHash:first.snapshotHash,lastSyncedRevision:first.revision,lastRemoteEtag:first.remoteEtag);
      await storeA.insertMessage(msg('m1','cloud-secret-1')); await storeA.insertMessage(msg('m2','cloud-secret-2'));
      await storeA.deleteMessage('m3'); await storeA.insertMessage(msg('new-cloud','cloud-only'));
      await a.sync(transport:transport,config:base);
      await storeB.insertMessage(msg('m1','local-secret-1')); await storeB.insertMessage(msg('m2','local-secret-2'));
      await storeB.insertMessage(msg('m3','edited before seeing delete')); await storeB.insertMessage(msg('new-local','local-only'));
      final before = Map.of(transport.etags);
      final hash = await CloudSyncEngine.computePayloadHash(await storeB.exportSyncSnapshot(deviceId:'two'));
      final plan = await b.preview(transport:transport,config:base);
      expect(plan.conflicts,3);
      expect(plan.differences.singleWhere((r)=>r.key.$2=='m3').cloud.state,SyncValueState.deleted);
      expect(plan.differences.singleWhere((r)=>r.key.$2=='new-local').cloud.state,SyncValueState.missing);
      expect(plan.differences.singleWhere((r)=>r.key.$2=='m1').cloud.detail,contains('cloud-secret-1'));
      await expectLater(b.sync(transport:transport,config:base),throwsA(isA<SyncReviewException>().having((e)=>e.issue,'issue',SyncIssue.conflicts)));
      await expectLater(b.applyReview(plan:plan,choices:{('message','m1'):SyncSide.cloud},transport:transport,config:base),
        throwsA(isA<SyncReviewException>()));
      expect(transport.etags,before);
      expect(await CloudSyncEngine.computePayloadHash(await storeB.exportSyncSnapshot(deviceId:'two')),hash);
      final outcome = await b.applyReview(plan:plan,choices:{
        ('message','m1'):SyncSide.cloud,('message','m2'):SyncSide.local,('message','m3'):SyncSide.cloud,
      },transport:transport,config:base);
      expect(outcome.action,CloudSyncAction.merged);
      final text = {for(final m in await storeB.getAllMessages()) m.id:m.content};
      expect(text,{'m1':'cloud-secret-1','m2':'local-secret-2','new-cloud':'cloud-only','new-local':'local-only'});
      expect((await storeB.getTombstones()).any((t)=>t.entityId=='m3'),isTrue);
    });

    test('rejects local edits, destination changes, absent ETags and stale blobs without blind writes',() async {
      final transport = _InMemoryCloudTransport();
      final a = CloudSyncEngine(store:storeA,imageStore:imagesA), b = CloudSyncEngine(store:storeB,imageStore:imagesB);
      await prepare(storeA,['a']); await prepare(storeB,['b']);
      await a.sync(transport:transport,config:cfg);
      Future<SyncReview> preview() => b.preview(transport:transport,config:cfg);
      Future<CloudSyncOutcome> apply(SyncReview plan,[CloudSyncConfig? config]) => b.applyReview(plan:plan,choices:const {},transport:transport,config:config??cfg);
      final plan = await preview();
      final writes = Map.of(transport.etags);
      await expectLater(apply(plan,cfg.copyWith(webDavUsername:'other')),throwsA(isA<SyncReviewException>()));
      await storeB.insertMessage(msg('late','do not lose'));
      await expectLater(apply(plan),throwsA(isA<SyncReviewException>()));
      expect(transport.etags,writes);
      final valid = await preview();
      final manifest = CloudSyncManifest.fromJsonString(utf8.decode(transport.files['manifest.json']!));
      final bytes = transport.files[manifest.snapshotPath]!;
      transport.files[manifest.snapshotPath] = Uint8List.fromList([0,0]);
      await expectLater(apply(valid),throwsA(isA<SyncReviewException>()));
      transport.files[manifest.snapshotPath] = bytes;
      transport.etags.remove('manifest.json');
      final noTag = await preview();
      await expectLater(apply(noTag),throwsA(isA<SyncReviewException>().having((e)=>e.issue,'reason',SyncIssue.version)));
      expect((await storeB.getAllMessages()).map((m)=>m.id),containsAll(['late','b']));
    });

    test('coordinator blocks competing sync while reading, persists only safe categorical history',() async {
      SharedPreferences.setMockInitialValues({});
      final transport = _InMemoryCloudTransport();
      final a = CloudSyncEngine(store:storeA,imageStore:imagesA);
      await prepare(storeA,['one']); await a.sync(transport:transport,config:cfg);
      await storeB.upsertPersona(friend()); await storeB.insertMessage(msg('one','PRIVATE-SYNTHETIC'));
      final c = CloudSyncCoordinator(store:storeB,imageStore:imagesB,transportFactory:(_,_,_)=>transport);
      addTearDown(c.dispose);
      await c.initialize();
      await c.saveWebDavSettings(preset:WebDavPreset.custom,url:'https://example.invalid',remoteDir:'sync',username:'test-user',password:'FAKE-PASSWORD');
      final prefs = await SharedPreferences.getInstance();
      final saved = {for(final k in prefs.getKeys()) k:prefs.get(k)};
      final p = await c.beginReview();
      expect(p.conflicts,1);
      await c.syncNow(silent:true);
      expect(prefs.getKeys(),saved.keys.toSet());
      for(final item in saved.entries) { expect(prefs.get(item.key),item.value); }
      c.cancelReview(p);
      expect(c.timeline,isEmpty);
      await c.syncNow(silent:true);
      expect(c.diagnostic?.issue,SyncIssue.conflicts);
      final confirm = await c.beginReview();
      await c.applyReview(confirm,{('message','one'):SyncSide.cloud});
      expect(c.timeline.map((e)=>e.operation),['merged','auto']);
      final log = prefs.getStringList('cloud_sync_safe_timeline_v1')!.join();
      for(final secret in ['PRIVATE-SYNTHETIC','base-one','FAKE-PASSWORD','test-user','https://']) {
        expect(log,isNot(contains(secret)));
      }
      expect(SyncLogEntry.decode(c.timeline.last.encode())?.diagnostic?.issue,SyncIssue.conflicts);
    });



    test('staging race is unrestorable; local edit during manifest commit pauses auto even after restart',() async {
      SharedPreferences.setMockInitialValues({});
      final transport = _InMemoryCloudTransport(), a=CloudSyncEngine(store:storeA,imageStore:imagesA), b=CloudSyncEngine(store:storeB,imageStore:imagesB);
      await prepare(storeA,['source']); await a.sync(transport:transport,config:cfg);
      await prepare(storeB,['mine']);
      final initial = await b.preview(transport:transport,config:cfg);
      transport.afterWrite = (path) async {
        if (!path.startsWith('snapshots/snap_blobs/')) return;
        transport.afterWrite=null;
        await storeB.insertMessage(msg('during-stage','safe'));
      };
      await expectLater(b.applyReview(plan:initial,choices:const {},transport:transport,config:cfg),throwsA(isA<SyncReviewException>()));
      expect(await b.listHistory(transport),hasLength(1));
      expect(transport.files.keys.where((p)=>p.startsWith('snapshots/snap_blobs/')),hasLength(1));
      CloudSyncCoordinator coordinator() => CloudSyncCoordinator(store:storeB,imageStore:imagesB,transportFactory:(_,_,_)=>transport);
      final c=coordinator(); addTearDown(c.dispose); await c.initialize();
      await c.saveWebDavSettings(preset:WebDavPreset.custom,url:'https://example.invalid',remoteDir:'/sync',username:'test');
      final next=await c.beginReview();
      transport.afterWrite=(path) async {
        if (path!='manifest.json') return;
        transport.afterWrite=null;
        await storeB.insertMessage(msg('during-commit','preserved'));
      };
      await expectLater(c.applyReview(next,{}),throwsA(isA<SyncPublishedException>()));
      expect(c.timeline.first.revision,2);
      expect(c.diagnostic?.issue,SyncIssue.published);
      expect((await storeB.getAllMessages()).map((m)=>m.id),contains('during-commit'));
      final fresh=coordinator(); addTearDown(fresh.dispose); await fresh.initialize();
      final before=Map.of(transport.etags);
      await fresh.syncNow(silent:true); expect(transport.etags,before);
      final preview=await fresh.beginReview();
      expect(preview.differences.map((r)=>r.key.$2),contains('during-commit'));
      fresh.cancelReview(preview);
    });

    test('retaining a contested parent retains selectable child history; chosen versions beat offline LWW copies',() async {
      final transport=_InMemoryCloudTransport(),a=CloudSyncEngine(store:storeA,imageStore:imagesA),b=CloudSyncEngine(store:storeB,imageStore:imagesB);
      await prepare(storeA,['m']); await prepare(storeB,['m']);
      final first=await a.sync(transport:transport,config:cfg);
      final shared=cfg.copyWith(lastSyncedRevision:1,lastSnapshotHash:first.snapshotHash);
      await storeA.deletePersona('friend'); await a.sync(transport:transport,config:shared);
      await storeB.upsertPersona(friend().copyWith(name:'keep friend',updatedAt:DateTime.now()));
      final losing=await storeA.exportSyncSnapshot(deviceId:'old');
      final plan=await b.preview(transport:transport,config:shared);
      expect(plan.differences.where((r)=>r.conflict).map((r)=>r.key.$2),containsAll(['friend','m']));
      final choices={for(final r in plan.differences.where((r)=>r.conflict)) r.key:SyncSide.local};
      await b.applyReview(plan:plan,choices:choices,transport:transport,config:shared);
      final winner=await storeB.exportSyncSnapshot(deviceId:'here');
      final later=CloudSyncEngine.mergeSnapshots(local:losing,remote:winner,deviceId:'legacy',now:DateTime.now());
      expect(later.personas.single.name,'keep friend');
      expect(later.messages.single.content,'base-m');
    });

    test('test/save on a different account or URL does not reuse saved WebDAV credentials',() async {
      SharedPreferences.setMockInitialValues({});
      final transport=_InMemoryCloudTransport();
      final used=<String>[];
      final c=CloudSyncCoordinator(store:storeA,imageStore:imagesA,transportFactory:(_,password,_){used.add(password);return transport;});
      addTearDown(c.dispose); await c.initialize();
      await c.saveWebDavSettings(preset:WebDavPreset.custom,url:'https://first.invalid',remoteDir:'/sync',username:'alice',password:'SYNTHETIC-OLD');
      await c.testConnection(webDavUrl:'https://second.invalid',webDavUsername:'alice');
      await c.testConnection(webDavUrl:'https://first.invalid',webDavUsername:'bob');
      expect(used,['','']);
      await c.saveWebDavSettings(preset:WebDavPreset.custom,url:'https://second.invalid',remoteDir:'/sync',username:'alice');
      await c.testConnection(); expect(used.last,''); expect(c.hasWebDavPassword,isFalse);
    });
    testWidgets('Settings preview, cancel, choose a cloud message and apply from the modal', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final transport = _InMemoryCloudTransport();
      late CloudSyncCoordinator coordinator;
      late AppState state;
      await tester.runAsync(() async {
        await prepare(storeA,['x']);
        await CloudSyncEngine(store:storeA,imageStore:imagesA).sync(transport:transport,config:cfg);
        await storeB.upsertPersona(friend()); await storeB.insertMessage(msg('x','local test edit'));
        coordinator = CloudSyncCoordinator(store:storeB,imageStore:imagesB,transportFactory:(_,_,_)=>transport);
        await coordinator.initialize();
        await coordinator.saveWebDavSettings(preset:WebDavPreset.custom,url:'https://example.invalid',remoteDir:'/Demo',username:'test');
        state = AppState(store:storeB,chatService:OpenAiChatService(client:MockClient((_) async=>http.Response('{}',200))),
          cloudSyncCoordinator:coordinator,imageStore:imagesB);
      });
      addTearDown(() { state.dispose(); coordinator.dispose(); });
      tester.view.physicalSize = const Size(1100,1460);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value:state,child:AppL10nScope(l10n:AppL10n.en,
        child:MaterialApp(theme:AppTheme.build(Brightness.light),home:const Scaffold(body:SingleChildScrollView(child:CloudSyncSection()))))));
      Future<void> waitFor(bool Function() ready) async {
        for (int i=0;i<100;i++) {
          await tester.pump(const Duration(milliseconds:40));
          await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:12)));
          if (ready()) { await tester.pump(const Duration(milliseconds:300)); return; }
        }
        fail('Timed out waiting for sync UI');
      }
      final apply = find.byKey(const ValueKey('apply-sync-review'));
      Future<void> open() async {
        final preview = find.text('Preview sync');
        await tester.ensureVisible(preview.first); await tester.tap(preview.first);
        await waitFor(()=>apply.evaluate().isNotEmpty);
      }
      await open();
      expect(tester.widget<FilledButton>(apply).onPressed,isNull);
      await tester.tap(find.text('Cancel').last); await tester.pumpAndSettle();
      expect(coordinator.timeline,isEmpty);
      final before = Map.of(transport.etags);
      await open();
      final choose = find.widgetWithText(ChoiceChip,'Keep Cloud');
      await tester.ensureVisible(choose); await tester.tap(choose); await tester.pump();
      expect(tester.widget<FilledButton>(apply).onPressed,isNotNull);
      await tester.ensureVisible(apply); await tester.tap(apply);
      await waitFor(()=>coordinator.timeline.isNotEmpty && !coordinator.isSyncing);
      expect(transport.etags,isNot(before));
      expect((await tester.runAsync(()=>storeB.getAllMessages()))!.single.content,'base-x');
      await tester.tap(find.text('Sync timeline').first); await tester.pumpAndSettle();
      expect(find.textContaining(' · v2'),findsOneWidget);
      expect(tester.takeException(),isNull);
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
