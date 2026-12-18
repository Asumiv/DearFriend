import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/onedrive_auth_service.dart';
import 'package:dear_friend/services/sync/onedrive_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _clock = DateTime.utc(2026, 12, 17, 12);
const _bodySecret = 'synthetic-raw-body-private-value';
const _authSecret = 'synthetic-fake-access-token';
const _innerSecret = 'synthetic-preauthenticated-upload-query';
const _remoteId = 'synthetic-private-drive-id';

class _FaultyTransport implements CloudSyncTransport {
  final files = <String, Uint8List>{};
  final etags = <String, String>{};
  final attempted = <SyncRequestPhase>[];
  final removed = <String>[];
  SyncRequestPhase? reject;
  var _tag = 0;

  void _attempt(SyncRequestPhase phase, CloudSyncRequestStep step) {
    attempted.add(phase);
    if (reject == phase) {
      throw CloudSyncTransportException(
        _bodySecret,
        statusCode: 400,
        step: step,
        graphError: SafeGraphError.invalidRequest,
      );
    }
  }

  @override
  String get backendDisplayName => 'Synthetic cloud';

  @override
  Future<CloudAccountInfo> testConnection() async =>
      throw StateError('Sync engine should not contact real sign-in');

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {}

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    _attempt(
      relativePath == CloudSyncEngine.manifestPath
          ? SyncRequestPhase.readManifest
          : SyncRequestPhase.readSnapshot,
      CloudSyncRequestStep.metadata,
    );
    final data = files[relativePath];
    return data == null
        ? null
        : RemoteObject(
            bytes: Uint8List.fromList(data),
            eTag: etags[relativePath],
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
    _attempt(
      relativePath == CloudSyncEngine.manifestPath
          ? SyncRequestPhase.publishManifest
          : SyncRequestPhase.stageSnapshot,
      CloudSyncRequestStep.upload,
    );
    if (ifMatchETag != null) expect(etags[relativePath], ifMatchETag);
    if (ifAbsent) expect(files.containsKey(relativePath), isFalse);
    files[relativePath] = Uint8List.fromList(bytes);
    return etags[relativePath] = '"synth-${++_tag}"';
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    removed.add(relativePath);
    files.remove(relativePath);
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    _attempt(SyncRequestPhase.listHistory, CloudSyncRequestStep.directoryList);
    return const [];
  }
}

Future<SyncDiagnostic> _diagnose(Future<Object?> request) async {
  try {
    await request;
  } on Exception catch (e) {
    return SyncDiagnostic.from(e);
  }
  throw StateError('Expected a diagnostic for a synthetic request failure');
}

Future<OneDriveTransport> _graph(
  http.Client client, {
  bool readOnly = true,
}) async {
  final auth = OneDriveAuthService(
    secretStore: InMemorySecretStore(),
    client: client,
    clock: () => _clock,
  );
  await auth.saveTokens(
    OneDriveTokenSet(
      accessToken: _authSecret,
      refreshToken: 'synthetic-fake-refresh-token',
      expiresAt: _clock.add(const Duration(hours: 1)),
    ),
  );
  final transport = OneDriveTransport(
    authService: auth,
    clientId: 'synthetic-client',
    client: client,
    readOnlyCredentials: readOnly,
    readOnlyRootId: readOnly ? _remoteId : null,
  );
  addTearDown(transport.dispose);
  return transport;
}

String _graphBody(String code) => jsonEncode({
  'error': {
    'code': code,
    'message': '$_bodySecret Bearer $_authSecret',
    'innerError': {
      'code': 'accessDenied',
      'uploadUrl': 'https://synthetic.invalid/u?token=$_innerSecret',
      'request-id': _remoteId,
    },
  },
});

void _expectNoSensitiveText(Object? output) {
  for (final secret in [_bodySecret, _authSecret, _innerSecret, _remoteId]) {
    expect('$output', isNot(contains(secret)));
  }
}

SyncDiagnostic _checkTimeline(SyncDiagnostic diagnostic) {
  final encoded = SyncLogEntry(
    _clock,
    CloudSyncBackend.oneDrive,
    'manual',
    7,
    diagnostic,
  ).encode();
  _expectNoSensitiveText(encoded);
  final restored = SyncLogEntry.decode(encoded)!;
  expect(restored.backend, CloudSyncBackend.oneDrive);
  expect(restored.revision, 7);
  expect(restored.operation, 'manual');
  return restored.diagnostic!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('engine request diagnostics', () {
    late LocalStore store;
    late CloudSyncEngine engine;
    late _FaultyTransport transport;
    late Uint8List baselineManifest;
    late String baselineHash;
    const config = CloudSyncConfig(
      backend: CloudSyncBackend.oneDrive,
      deviceId: 'synthetic-local',
      syncImages: false,
    );

    setUp(() async {
      final db = DatabaseHelper(customPath: inMemoryDatabasePath);
      final root = await Directory.systemTemp.createTemp(
        'df_request_diagnostic_',
      );
      addTearDown(() async {
        await db.close();
        await root.delete(recursive: true);
      });
      store = LocalStore(db, secretStore: InMemorySecretStore());
      engine = CloudSyncEngine(
        store: store,
        imageStore: ChatImageStore(customRootDir: root),
        clock: () => _clock,
      );
      transport = _FaultyTransport();
      await store.upsertPersona(
        Persona(
          id: 'p',
          name: 'Synthetic',
          tagline: '',
          systemPrompt: '',
          greeting: '',
          createdAt: _clock,
          updatedAt: _clock,
        ),
      );
      final initial = await engine.sync(transport: transport, config: config);
      expect(initial.revision, 1);
      baselineHash = initial.snapshotHash!;
      baselineManifest = Uint8List.fromList(
        transport.files[CloudSyncEngine.manifestPath]!,
      );
      await store.insertMessage(
        ChatMessage(
          id: 'local-edit',
          personaId: 'p',
          role: MessageRole.user,
          content: 'Keep independent local data',
          createdAt: _clock,
        ),
      );
      transport.attempted.clear();
    });

    for (final phase in [
      SyncRequestPhase.readManifest,
      SyncRequestPhase.readSnapshot,
      SyncRequestPhase.listHistory,
      SyncRequestPhase.stageSnapshot,
      SyncRequestPhase.publishManifest,
    ]) {
      test(
        '400 at ${phase.name} identifies request without retry or rollback',
        () async {
          transport.reject = phase;
          final priorPaths = transport.files.keys.toSet();
          final diagnose = await _diagnose(
            phase == SyncRequestPhase.listHistory
                ? engine.listHistory(transport)
                : engine.sync(transport: transport, config: config),
          );
          expect(diagnose.issue, SyncIssue.requestRejected);
          expect(diagnose.status, 400);
          expect(diagnose.phase, phase);
          expect(diagnose.graphError, SafeGraphError.invalidRequest);
          expect(diagnose.step, switch (phase) {
            SyncRequestPhase.listHistory => CloudSyncRequestStep.directoryList,
            SyncRequestPhase.stageSnapshot ||
            SyncRequestPhase.publishManifest => CloudSyncRequestStep.upload,
            _ => CloudSyncRequestStep.metadata,
          });
          final persisted = _checkTimeline(diagnose);
          expect(persisted.phase, phase);
          expect(persisted.step, diagnose.step);
          expect(persisted.graphError, diagnose.graphError);

          final attempts = transport.attempted;
          expect(attempts.where((op) => op == phase), hasLength(1));
          expect(attempts.last, phase);
          expect(transport.removed, isEmpty);
          expect(
            transport.files[CloudSyncEngine.manifestPath],
            baselineManifest,
          );
          expect((await store.getMessages('p')).map((m) => m.id), [
            'local-edit',
          ]);
          final added = transport.files.keys.toSet().difference(priorPaths);
          if (phase == SyncRequestPhase.publishManifest) {
            // Existing behavior: preserve the uncommitted blob after a
            // non-conflict HTTP rejection. Never prune another writer's data.
            expect(added, hasLength(1));
            expect(added.single, startsWith('snapshots/snap_blobs/'));
            expect(
              attempts.where((op) => op == SyncRequestPhase.stageSnapshot),
              hasLength(1),
            );
          } else {
            expect(added, isEmpty);
            expect(
              attempts.where((op) => op == SyncRequestPhase.publishManifest),
              isEmpty,
            );
          }
        },
      );
    }

    test(
      'mocked OneDrive stages legacy r47 update before conditional r48 publish',
      () async {
        const appRoot = '/v1.0/me/drive/special/approot:/';
        const legacySnapshot = 'snapshots/snap_legacy_r47.json.gz';
        final manifest =
            jsonDecode(utf8.decode(baselineManifest)) as Map<String, dynamic>;
        final remoteBytes = transport.files[manifest['snapshotPath']]!;
        manifest['revision'] = 47;
        manifest['snapshotPath'] = legacySnapshot;
        manifest['committedSnapshots'] = <String>[legacySnapshot];
        final remote = <String, Uint8List>{
          'manifest.json': Uint8List.fromList(
            utf8.encode(jsonEncode(manifest)),
          ),
          legacySnapshot: remoteBytes,
        };
        final changes = <String>[];
        var folderExists = false;
        final client = MockClient((r) async {
          final path = r.url.path;
          expect(r.url.host, 'graph.microsoft.com');
          if (r.method == 'POST') {
            if (path != '/v1.0/me/drive/items/snapshots-id/children') {
              return http.Response(_graphBody('invalidRequest'), 400);
            }
            expect(jsonDecode(r.body), {
              'name': 'snap_blobs',
              'folder': <String, dynamic>{},
              '@microsoft.graph.conflictBehavior': 'fail',
            });
            folderExists = true;
            changes.add('create');
            return http.Response(
              jsonEncode({'folder': {}, 'id': 'blobs-id'}),
              201,
            );
          }
          expect(path, startsWith(appRoot));
          final tail = path.substring(appRoot.length);
          const suffix = ':/content';
          final isContent = tail.endsWith(suffix);
          final file = isContent
              ? tail.substring(0, tail.length - suffix.length)
              : tail;
          if (r.method == 'GET') {
            if (file == 'snapshots') {
              return http.Response(
                jsonEncode({'folder': {}, 'id': 'snapshots-id'}),
                200,
              );
            }
            if (file == 'snapshots/snap_blobs') {
              return folderExists
                  ? http.Response(
                      jsonEncode({'folder': {}, 'id': 'blobs-id'}),
                      200,
                    )
                  : http.Response('', 404);
            }
            final data = remote[file];
            if (data == null) return http.Response('', 404);
            return isContent
                ? http.Response.bytes(data, 200)
                : http.Response(jsonEncode({'eTag': '"r47"'}), 200);
          }
          expect(r.method, 'PUT');
          expect(isContent, isTrue);
          if (file == 'manifest.json') {
            expect(r.headers['If-Match'], '"r47"');
            final proposed = CloudSyncManifest.fromJsonString(r.body);
            expect(proposed.revision, 48);
            expect(remote.containsKey(proposed.snapshotPath), isTrue);
            expect(proposed.committedSnapshots, contains(legacySnapshot));
            changes.add('publish');
          } else {
            expect(folderExists, isTrue);
            expect(file, startsWith('snapshots/snap_blobs/'));
            changes.add('stage');
          }
          remote[file] = r.bodyBytes;
          return http.Response(jsonEncode({'eTag': '"r48"'}), 200);
        });
        addTearDown(client.close);
        final graph = await _graph(client, readOnly: false);
        final outcome = await engine.sync(
          transport: graph,
          config: config.copyWith(
            lastSyncedRevision: 47,
            lastSnapshotHash: baselineHash,
            lastRemoteEtag: '"r47"',
            hasLocalChanges: true,
          ),
        );
        expect(changes, ['create', 'stage', 'publish']);
        expect(outcome.revision, 48);
        expect(outcome.remoteEtag, '"r48"');
        expect(remote[legacySnapshot], remoteBytes);
        expect((await store.getMessages('p')).single.id, 'local-edit');
      },
    );
  });

  group('Graph responses', () {
    for (final (code, expected) in <(String, SafeGraphError?)>[
      ('InvalidArgument', SafeGraphError.invalidArgument),
      ('raw-code-$_bodySecret', null),
    ]) {
      test('metadata 400 keeps only allowlisted code: $expected', () async {
        var calls = 0;
        final client = MockClient((r) async {
          calls++;
          expect(r.method, 'GET');
          expect(r.url.host, 'graph.microsoft.com');
          expect(r.url.path, endsWith('/manifest.json'));
          return http.Response(
            _graphBody(code),
            400,
            headers: {'request-id': _remoteId},
          );
        });
        addTearDown(client.close);
        final transport = await _graph(client);
        CloudSyncTransportException? thrown;
        try {
          await transport.getFile('manifest.json');
        } on CloudSyncTransportException catch (e) {
          thrown = e;
        }
        expect(thrown, isNotNull);
        final error = thrown!;
        expect(error.statusCode, 400);
        expect(error.isAuthError, isFalse);
        expect(error.isConflict, isFalse);
        expect(error.step, CloudSyncRequestStep.metadata);
        expect(error.graphError, expected);
        _expectNoSensitiveText(error);
        final restored = _checkTimeline(SyncDiagnostic.from(error));
        expect(restored.issue, SyncIssue.requestRejected);
        expect(restored.step, CloudSyncRequestStep.metadata);
        expect(restored.graphError, expected);
        expect(calls, 1);
      });
    }

    test(
      'Graph download 400 is distinct from successful metadata lookup',
      () async {
        final calls = <String>[];
        final client = MockClient((r) async {
          expect(r.method, 'GET');
          expect(r.url.host, 'graph.microsoft.com');
          calls.add(r.url.path);
          if (calls.length == 1) {
            return http.Response(jsonEncode({'eTag': '"etag"'}), 200);
          }
          return http.Response(_graphBody('badRequest'), 400);
        });
        addTearDown(client.close);
        final transport = await _graph(client);
        final error = await _diagnose(transport.getFile('manifest.json'));
        expect(calls, hasLength(2));
        expect(calls.last, endsWith(':/content'));
        expect(error.step, CloudSyncRequestStep.download);
        expect(error.graphError, SafeGraphError.badRequest);
      },
    );

    test(
      'manifest PUT 400 does not retry or remove write preconditions',
      () async {
        final calls = <http.Request>[];
        final client = MockClient((r) async {
          calls.add(r);
          return http.Response(_graphBody('invalidRequest'), 400);
        });
        addTearDown(client.close);
        final transport = await _graph(client, readOnly: false);
        final diagnostic = await _diagnose(
          transport.putFile(
            'manifest.json',
            Uint8List.fromList(utf8.encode('{}')),
            ifAbsent: true,
          ),
        );
        expect(diagnostic.step, CloudSyncRequestStep.upload);
        expect(diagnostic.graphError, SafeGraphError.invalidRequest);
        final only = calls.single;
        expect(only.method, 'PUT');
        expect(only.headers['If-None-Match'], '*');
        expect(
          only.url.queryParameters['@microsoft.graph.conflictBehavior'],
          'fail',
        );
      },
    );
  });

  test('legacy six-field logs decode and existing auth/transient classifications hold', () {
    final legacy = SyncLogEntry.decode(
      jsonEncode([
        _clock.millisecondsSinceEpoch,
        'oneDrive',
        'auto',
        4,
        'network',
        503,
      ]),
    )!;
    expect(legacy.operation, 'auto');
    expect(legacy.diagnostic?.issue, SyncIssue.network);
    expect(legacy.diagnostic?.status, 503);
    expect(legacy.diagnostic?.phase, isNull);
    expect(legacy.diagnostic?.step, isNull);
    expect(legacy.diagnostic?.graphError, isNull);
    final previouslyUnclassified400 = SyncLogEntry.decode(
      jsonEncode([
        _clock.millisecondsSinceEpoch,
        'oneDrive',
        'manual',
        5,
        'network',
        400,
      ]),
    )!.diagnostic!;
    expect(previouslyUnclassified400.issue, SyncIssue.requestRejected);
    expect(previouslyUnclassified400.phase, isNull);
    final untrusted = SyncLogEntry.decode(
      jsonEncode([
        _clock.millisecondsSinceEpoch,
        'oneDrive',
        'manual',
        5,
        'requestRejected',
        400,
        _bodySecret,
        _authSecret,
        _innerSecret,
      ]),
    )!;
    expect(untrusted.diagnostic?.phase, isNull);
    expect(untrusted.diagnostic?.step, isNull);
    expect(untrusted.diagnostic?.graphError, isNull);
    _expectNoSensitiveText(untrusted.encode());

    for (final code in [400, 401, 403]) {
      final error = CloudSyncTransportException(
        _bodySecret,
        statusCode: code,
        isAuthError: true,
      );
      expect(SyncDiagnostic.from(error).issue, SyncIssue.authentication);
    }
    for (final code in [408, 429, 500, 503]) {
      final error = CloudSyncTransportException(_bodySecret, statusCode: code);
      expect(SyncDiagnostic.from(error).issue, SyncIssue.network);
    }
    final conflict = CloudSyncTransportException(
      _bodySecret,
      statusCode: 412,
      isConflict: true,
    );
    expect(SyncDiagnostic.from(conflict).issue, SyncIssue.stale);
  });
}
