import 'dart:convert';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/sync_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _now = DateTime(2026, 12, 18, 9);
const _owner = 'fixture-persona';
const _scope = (
  channelType: 'qq_official',
  channelId: 'fixture-binding',
  groupId: 'fixture-group',
  senderId: 'fixture-member',
);
const _config = CloudSyncConfig(
  backend: CloudSyncBackend.webDav,
  deviceId: 'fixture-device',
  syncImages: false,
);
const _fact = 'fixture member fact';
const _citation = 'fixture source text';
const _asset = 'fixture/picture.png';

Persona _persona() => Persona(
  id: _owner,
  name: 'Fixture',
  tagline: '',
  systemPrompt: '',
  greeting: '',
  createdAt: _now,
  updatedAt: _now,
);

ChatMessage _message({bool scoped = true}) => ChatMessage(
  id: scoped ? 'fixture-scoped' : 'fixture-private',
  personaId: _owner,
  role: MessageRole.user,
  content: scoped ? _citation : 'fixture private text',
  source: scoped ? 'qq_official' : null,
  imagePaths: scoped ? const [_asset] : const [],
  qqMember: scoped ? _scope : null,
  createdAt: _now,
);

MemoryItem _memory() => MemoryItem(
  id: 'fixture-fact',
  personaId: _owner,
  content: _fact,
  createdAt: _now,
  pinned: true,
  source: MemorySource(_message().id, _now, _citation),
  qqMember: _scope,
);

// Deployed 24f60b0 parser gates before any writes. Neither history restore
// nor backup import checked numeric versions. Assert the types they expect.
int _v21ManifestVersion(Map<String, dynamic> json) =>
    (json['formatVersion'] as num?)?.toInt() ?? 1;

void _v21ReadBackup(Map<String, dynamic> json) {
  for (final key in ['personas', 'messages', 'memories']) {
    final raw = json[key];
    if (raw == null) continue;
    if (raw is! List) throw FormatException('Expected list: $key');
    for (final row in raw) {
      if (row is! Map) throw FormatException('Expected object: $key');
    }
  }
}

void _v21ReadHistoryPayload(Map<String, dynamic> json) {
  final messagesRaw = json['messages'] as List<dynamic>? ?? const [];
  final memoriesRaw = json['memories'] as List<dynamic>? ?? const [];
  expect(messagesRaw, isA<List>());
  expect(memoriesRaw, isA<List>());
}

class _Cloud implements CloudSyncTransport {
  final files = <String, RemoteObject>{};
  Future<void> Function(String path)? afterRead;
  int _sequence = 0;
  int published = 0;
  int rejected = 0;

  @override
  String get backendDisplayName => 'Fixture';

  @override
  Future<CloudAccountInfo> testConnection() async =>
      const CloudAccountInfo(displayName: 'Fixture');

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {}

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    final object = files[relativePath];
    await afterRead?.call(relativePath);
    return object;
  }

  @override
  Future<String> putFile(
    String relativePath,
    Uint8List bytes, {
    String? contentType,
    String? ifMatchETag,
    bool ifAbsent = false,
  }) async {
    final previous = files[relativePath];
    if (ifAbsent && previous != null ||
        ifMatchETag != null && ifMatchETag != previous?.eTag) {
      rejected++;
      throw const CloudSyncTransportException(
        'Precondition Failed',
        statusCode: 412,
        isConflict: true,
      );
    }
    _sequence++;
    final etag = '"fixture-$_sequence"';
    files[relativePath] = RemoteObject(
      bytes: Uint8List.fromList(bytes),
      eTag: etag,
    );
    if (relativePath == CloudSyncEngine.manifestPath) published++;
    return etag;
  }

  @override
  Future<void> deleteFile(String relativePath) async =>
      files.remove(relativePath);

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final prefix = '$relativeDirPath/';
    return [
      for (final path in files.keys)
        if (path.startsWith(prefix) &&
            !path.substring(prefix.length).contains('/'))
          RemoteFileEntry(
            name: path.substring(prefix.length),
            relativePath: path,
          ),
    ];
  }

  Map<String, dynamic> get rawHead =>
      jsonDecode(utf8.decode(files[CloudSyncEngine.manifestPath]!.bytes))
          as Map<String, dynamic>;

  CloudSyncManifest get head => CloudSyncManifest.fromJson(rawHead);

  Future<void> updateHead(Map<String, dynamic> raw) => putFile(
    CloudSyncEngine.manifestPath,
    Uint8List.fromList(utf8.encode(jsonEncode(raw))),
    ifMatchETag: files[CloudSyncEngine.manifestPath]?.eTag,
  );

  Future<Map<String, dynamic>> readPayload(String path) async => jsonDecode(
    utf8.decode(
      await SyncCrypto.decodePayload(
        wireBytes: files[path]!.bytes,
        passphrase: null,
      ),
    ),
  ) as Map<String, dynamic>;
}

Future<({LocalStore store, CloudSyncEngine engine})> _open() async {
  final db = DatabaseHelper(customPath: inMemoryDatabasePath);
  addTearDown(db.close);
  final store = LocalStore(db, secretStore: InMemorySecretStore());
  await store.upsertPersona(_persona());
  return (
    store: store,
    engine: CloudSyncEngine(
      store: store,
      imageStore: ChatImageStore(),
      clock: () => _now,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DatabaseHelper.ensurePlatformInitialized);

  test(
    'scoped backups fail deployed old list parsing and restore privately',
    () {
      final private = _message(scoped: false);
      final bundle = BackupBundle(
        exportedAt: _now,
        personas: [_persona()],
        messages: [_message(), private],
        memories: [_memory()],
      );
      final json = bundle.toJson();
      expect(json['schemaVersion'], BackupBundle.scopedSchemaVersion);
      expect(() => _v21ReadBackup(json), throwsFormatException);
      final envelope = json['memories'] as Map;
      final wireFact = (envelope['records'] as List).single as Map;
      expect(wireFact['content'], '');
      expect(wireFact['source'], isNull);
      expect(wireFact['enabled'], false);
      expect((wireFact['qqBody'] as Map)['content'], _fact);

      final restored = BackupBundle.fromJsonString(bundle.toPrettyJson());
      expect(restored.messages.first.qqMember, _scope);
      expect(restored.messages.first.content, _citation);
      expect(restored.messages.first.imagePaths, [_asset]);
      expect(restored.messages.last.toJson(), private.toJson());
      expect(restored.memories.single.qqMember, _scope);
      expect(restored.memories.single.content, _fact);
      expect(restored.memories.single.source?.text, _citation);
      expect(restored.memories.single.enabled, isTrue);
      expect(restored.memories.single.pinned, isTrue);
      expect(
        () => BackupBundle.fromJson({...json, 'messages': []}),
        throwsFormatException,
      );

      final old = BackupBundle(
        exportedAt: _now,
        personas: [_persona()],
        messages: [private],
        memories: [],
      ).toJson();
      expect(old['schemaVersion'], 2);
      _v21ReadBackup(old);
      expect(
        BackupBundle.fromJson(old).messages.single.toJson(),
        private.toJson(),
      );
      expect(
        BackupBundle.fromJson({...old, 'schemaVersion': 1})
            .messages
            .single
            .content,
        private.content,
      );
    },
  );

  test(
    'quarantined legacy facts cannot become usable after edit, merge or backup',
    () {
      final legacy = MemoryItem(
        id: 'legacy-memory',
        personaId: _owner,
        content: _fact,
        source: MemorySource('fixture-source', _now, _citation),
        createdAt: _now,
        qqLegacyUnsafe: true,
      );
      final newer = MemoryItem(
        id: legacy.id,
        personaId: _owner,
        content: 'fixture edited content',
        createdAt: _now,
        updatedAt: _now.add(const Duration(seconds: 1)),
      );
      expect(legacy.copyWith(qqLegacyUnsafe: false).isUsableAt(_now), isFalse);
      final merged = MemoryItem.mergeVersions(newer, legacy);
      expect(merged.qqLegacyUnsafe, isTrue);
      expect(merged.content, newer.content);
      expect(merged.isUsableAt(_now), isFalse);
      final json = BackupBundle(
        exportedAt: _now,
        personas: [_persona()],
        messages: [],
        memories: [legacy],
      ).toJson();
      expect(() => _v21ReadBackup(json), throwsFormatException);
      final restored = BackupBundle.fromJson(json).memories.single;
      expect(restored.qqLegacyUnsafe, isTrue);
      expect(restored.content, _fact);
      expect(restored.source?.text, _citation);
      expect(restored.isUsableAt(_now), isFalse);
    },
  );

  test('prerelease v1 content migrates at the same semantic hash', () async {
    final (:store, :engine) = await _open();
    await store.insertMessage(_message(), trackUnread: false);
    await store.upsertMemory(_memory());
    final local = await store.exportSyncSnapshot(deviceId: _config.deviceId);
    final localHash = await CloudSyncEngine.computePayloadHash(local);

    // Pre-release a25edea had flat memory metadata on its legacy transport.
    final old = <String, dynamic>{
      ...local.toJson(),
      'schemaVersion': 1,
      'messages': local.messages.map((m) => m.toJson()).toList(),
      'memories': [
        for (final fact in local.memories)
          {
            ...fact.toJson(),
            ...(fact.toJson()['qqBody'] as Map<String, dynamic>),
            'enabled': false,
            'qqEnabled': fact.enabled,
          }..remove('qqBody'),
      ],
    };
    final cloud = _Cloud();
    const path = 'snapshots/snap_20261218_090000_r1_fixture.json.gz';
    final encoded = await SyncCrypto.encodePayload(
      utf8Bytes: utf8.encode(jsonEncode(old)),
      encrypt: false,
    );
    await cloud.putFile(path, encoded);
    await cloud.updateHead(
      CloudSyncManifest(
        revision: 1,
        updatedAt: _now,
        deviceId: 'old-device',
        deviceName: 'Old',
        encrypted: false,
        snapshotPath: path,
        snapshotSha256: await SyncCrypto.sha256Hex(encoded),
      ).toJson(),
    );
    expect(_v21ManifestVersion(cloud.rawHead), 1);
    _v21ReadHistoryPayload(old);
    expect(
      await CloudSyncEngine.computePayloadHash(
        CloudSyncSnapshotPayload.fromJson(old),
      ),
      localHash,
    );

    final result = await engine.sync(
      transport: cloud,
      config: _config.copyWith(
        lastSyncedRevision: 1,
        lastSnapshotHash: localHash,
      ),
    );
    expect(result.revision, 2);
    expect(result.snapshotHash, localHash);
    expect(result.dataChangedLocally, isFalse);
    expect(cloud.published, 2); // fixture + one migration
    expect(() => _v21ManifestVersion(cloud.rawHead), throwsA(isA<TypeError>()));
    final raw = await cloud.readPayload(cloud.head.snapshotPath);
    expect(() => _v21ReadHistoryPayload(raw), throwsA(isA<TypeError>()));
    expect(
      CloudSyncSnapshotPayload.fromJson(raw).memories.single.qqMember,
      _scope,
    );
  });

  test(
    'history rejects corrupt or cross-parent data before publishing',
    () async {
      final (:store, :engine) = await _open();
      final cloud = _Cloud();
      await store.insertMessage(_message(scoped: false), trackUnread: false);
      final initial = await engine.sync(transport: cloud, config: _config);
      final archived = cloud.head.snapshotPath;
      final good = await cloud.readPayload(archived);
      final records = good['messages'] as List;
      final row = Map<String, dynamic>.from(records.single as Map);

      await store.insertMessage(_message(), trackUnread: false);
      await engine.sync(
        transport: cloud,
        config: _config.copyWith(
          lastSyncedRevision: initial.revision,
          lastSnapshotHash: initial.snapshotHash,
        ),
      );
      final before = cloud.head;
      final commits = cloud.published;
      Future<void> stage(String path, Map<String, dynamic> json) async {
        final bytes = await SyncCrypto.encodePayload(
          utf8Bytes: utf8.encode(jsonEncode(json)),
          encrypt: false,
        );
        await cloud.putFile(path, bytes);
      }

      Future<void> reject(String path, SyncIssue issue) async {
        await expectLater(
          engine.restoreHistorySnapshot(
            transport: cloud,
            config: _config,
            historyRelativePath: path,
          ),
          throwsA(
            isA<SyncReviewException>().having((e) => e.issue, 'issue', issue),
          ),
        );
        expect(cloud.published, commits);
        expect(cloud.head.snapshotPath, before.snapshotPath);
        expect((await store.getMessages(_owner)).length, 2);
      }

      // Even a valid-for-parsing payload cannot replace the bytes identified
      // by an immutable historical name (not merely the currently active head).
      await stage(archived, {
        ...good,
        'messages': [
          {...row, 'content': 'fixture corrupted checkpoint'},
        ],
      });
      await reject(archived, SyncIssue.snapshot);

      // Legacy names do not carry a filename digest; they still need valid
      // unique IDs and an extant parent to make a coherent restore.
      const duplicate = 'snapshots/snap_20261218_090001_r3_duplicate.json.gz';
      await stage(duplicate, {
        ...good,
        'messages': [row, row],
      });
      await reject(duplicate, SyncIssue.snapshot);
      const orphan = 'snapshots/snap_20261218_090002_r4_orphan.json.gz';
      await stage(orphan, {
        ...good,
        'messages': [
          {...row, 'personaId': 'fixture-missing-parent'},
        ],
      });
      await reject(orphan, SyncIssue.dependencies);

      const legacy = 'snapshots/snap_20261218_090003_r5_valid.json.gz';
      await stage(legacy, good);
      await engine.restoreHistorySnapshot(
        transport: cloud,
        config: _config,
        historyRelativePath: legacy,
      );
      expect(cloud.published, commits + 1);
      expect(cloud.head.requiresScopedClient, isTrue);
      expect((await store.getMessages(_owner)).single.id, row['id']);
    },
  );

  test(
    'history rollback stays protected and rejects an unseen concurrent commit',
    () async {
      final (:store, :engine) = await _open();
      final cloud = _Cloud();
      await store.insertMessage(_message(scoped: false), trackUnread: false);
      final initial = await engine.sync(transport: cloud, config: _config);
      final initialPath = cloud.head.snapshotPath;
      expect(_v21ManifestVersion(cloud.rawHead), 1);
      _v21ReadHistoryPayload(await cloud.readPayload(initialPath));

      await store.insertMessage(_message(), trackUnread: false);
      await store.upsertMemory(_memory());
      final current = await engine.sync(
        transport: cloud,
        config: _config.copyWith(
          lastSyncedRevision: initial.revision,
          lastSnapshotHash: initial.snapshotHash,
        ),
      );
      expect(current.revision, 2);
      expect(cloud.head.requiresScopedClient, isTrue);

      cloud.afterRead = (path) async {
        if (path != initialPath) return;
        cloud.afterRead = null;
        await cloud.updateHead({...cloud.rawHead, 'revision': 3});
      };
      await expectLater(
        engine.restoreHistorySnapshot(
          transport: cloud,
          config: _config,
          historyRelativePath: initialPath,
        ),
        throwsA(
          isA<CloudSyncTransportException>().having(
            (e) => e.statusCode,
            'HTTP status',
            412,
          ),
        ),
      );
      expect(cloud.rejected, 1);
      expect(cloud.head.revision, 3);
      expect((await store.getMessages(_owner)).length, 2);

      final rolled = await engine.restoreHistorySnapshot(
        transport: cloud,
        config: _config,
        historyRelativePath: initialPath,
      );
      expect(rolled.revision, 4);
      expect(
        () => _v21ManifestVersion(cloud.rawHead),
        throwsA(isA<TypeError>()),
      );
      final protected = await cloud.readPayload(cloud.head.snapshotPath);
      expect(
        () => _v21ReadHistoryPayload(protected),
        throwsA(isA<TypeError>()),
      );
      final decoded = CloudSyncSnapshotPayload.fromJson(protected);
      expect(decoded.isProtectedQqFormat, isTrue);
      expect(decoded.hasProtectedQqData, isFalse);
      expect(decoded.messages.single.content, _message(scoped: false).content);
    },
  );
}
