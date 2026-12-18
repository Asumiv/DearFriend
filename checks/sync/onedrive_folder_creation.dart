import 'dart:convert';
import 'dart:typed_data';

import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/onedrive_auth_service.dart';
import 'package:dear_friend/services/sync/onedrive_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _appRoot = '/v1.0/me/drive/special/approot';
const _snapshots = '$_appRoot:/snapshots';
const _blobs = '$_snapshots/snap_blobs';
const _relativeBlob = 'snapshots/snap_blobs/synthetic.json.gz';
const _blobPut = '$_blobs/synthetic.json.gz:/content';
const _manifestPut = '$_appRoot:/manifest.json:/content';
const _rootId = 'root!10';
const _snapshotsId = 'snapshots!20';
const _blobsId = 'blobs!30';
const _token = 'synthetic-token-not-real';
const _bodySecret = 'synthetic-provider-body';
const _conflictBehavior = '@microsoft.graph.conflictBehavior';

String _children(String opaqueParentId) =>
    '/v1.0/me/drive/items/$opaqueParentId/children';

typedef _Exchange = ({String method, String path, http.Response response});
_Exchange _get(String path, http.Response response) =>
    (method: 'GET', path: path, response: response);
_Exchange _post(String path, http.Response response) =>
    (method: 'POST', path: path, response: response);
_Exchange _put(String path, http.Response response) =>
    (method: 'PUT', path: path, response: response);

http.Response _gone() => http.Response('', 404);
http.Response _race() => http.Response('', 409);
http.Response _folder(String id, {int status = 200}) =>
    _json({'id': id, 'folder': <String, Object>{}}, status);
http.Response _etag() => _json({'eTag': '"staged"'});
http.Response _bad() => _json({
  'error': {'code': 'invalidRequest', 'message': _bodySecret},
}, 400);
http.Response _json(Map<String, Object> payload, [int status = 200]) =>
    http.Response(
      jsonEncode(payload),
      status,
      headers: {'content-type': 'application/json'},
    );

class _GraphScript {
  _GraphScript(this.expected);
  final List<_Exchange> expected;
  final requests = <http.Request>[];

  Future<OneDriveTransport> open() async {
    final client = MockClient((request) async {
      final index = requests.length;
      requests.add(request);
      // Emulate the original Graph rejection for any misaddressed request,
      // including POST via an approot alias or ":/child:/children".
      if (index >= expected.length) return _bad();
      final desired = expected[index];
      return request.url.host == 'graph.microsoft.com' &&
              request.method == desired.method &&
              request.url.path == desired.path
          ? desired.response
          : _bad();
    });
    final clock = DateTime.utc(2026, 12, 17);
    final auth = OneDriveAuthService(
      secretStore: InMemorySecretStore(),
      client: client,
      clock: () => clock,
    );
    await auth.saveTokens(
      OneDriveTokenSet(
        accessToken: _token,
        refreshToken: 'synthetic-refresh',
        expiresAt: clock.add(const Duration(hours: 1)),
      ),
    );
    final transport = OneDriveTransport(
      authService: auth,
      clientId: 'synthetic-app',
      client: client,
    );
    addTearDown(() {
      transport.dispose();
      client.close();
    });
    return transport;
  }

  void verify() {
    expect(
      requests.map((r) => '${r.method} ${r.url.path}'),
      expected.map((r) => '${r.method} ${r.path}'),
    );
    for (final req in requests) {
      expect(req.url.scheme, 'https');
      expect(req.url.host, 'graph.microsoft.com');
      expect(req.headers['Authorization'], 'Bearer $_token');
    }
  }

  Iterable<http.Request> get creates =>
      requests.where((r) => r.method == 'POST');
}

final _payload = Uint8List.fromList(utf8.encode('synthetic snapshot'));
void _expectCreatedFolder(http.Request req, String label) {
  expect(jsonDecode(req.body), {
    'name': label,
    'folder': <String, Object>{},
    _conflictBehavior: 'fail',
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'first missing child resolves AppFolder and creates by parent item ID',
    () async {
      final graph = _GraphScript([
        _get(_snapshots, _gone()),
        _get(_appRoot, _folder(_rootId)),
        _post(_children(_rootId), _folder(_snapshotsId, status: 201)),
      ]);
      final transport = await graph.open();
      await transport.ensureDirectory('snapshots');
      graph.verify();
      expect(graph.requests[1].url.queryParameters['\$select'], 'id,folder');
      _expectCreatedFolder(graph.creates.single, 'snapshots');
    },
  );

  for (final parentExists in [false, true]) {
    test(
      'nested missing snapshot folder uses opaque parent ID, existing=$parentExists',
      () async {
        final graph = _GraphScript([
          _get(_snapshots, parentExists ? _folder(_snapshotsId) : _gone()),
          if (!parentExists) ...[
            _get(_appRoot, _folder(_rootId)),
            _post(_children(_rootId), _folder(_snapshotsId, status: 201)),
          ],
          _get(_blobs, _gone()),
          _post(_children(_snapshotsId), _folder(_blobsId, status: 201)),
          _put(_blobPut, _etag()),
        ]);
        final transport = await graph.open();
        final etag = await transport.putFile(
          _relativeBlob,
          _payload,
          contentType: 'application/octet-stream',
        );
        expect(etag, '"staged"');
        graph.verify();
        expect(graph.creates.length, parentExists ? 1 : 2);
        _expectCreatedFolder(graph.creates.last, 'snap_blobs');
        expect(graph.requests.last.bodyBytes, _payload);
        expect(
          graph.requests.last.headers['Content-Type'],
          'application/octet-stream',
        );
      },
    );
  }

  test('existing folders use the exact old child probes and avoid root/create calls', () async {
    final graph = _GraphScript([
      _get(_snapshots, _folder(_snapshotsId)),
      _get(_blobs, _folder(_blobsId)),
      _put(_blobPut, _etag()),
      _put(_blobPut, _etag()),
    ]);
    final transport = await graph.open();
    await transport.putFile(_relativeBlob, _payload);
    await transport.putFile(_relativeBlob, _payload);
    graph.verify();
    expect(graph.creates, isEmpty);
  });

  for (final facets in [
    <String, Object>{'id': _snapshotsId, 'folder': <String, Object>{}},
    <String, Object>{'id': _snapshotsId, 'file': <String, Object>{}},
    <String, Object>{'folder': <String, Object>{}},
  ]) {
    final isRealFolder =
        facets.containsKey('folder') && facets.containsKey('id');
    test(
      '409 re-probes exact child once and accepts only real folders: $facets',
      () async {
        final graph = _GraphScript([
          _get(_snapshots, _gone()),
          _get(_appRoot, _folder(_rootId)),
          _post(_children(_rootId), _race()),
          _get(_snapshots, _json(facets)),
          if (isRealFolder) ...[
            _get(_blobs, _gone()),
            _post(_children(_snapshotsId), _folder(_blobsId, status: 201)),
            _put(_blobPut, _etag()),
          ],
        ]);
        final transport = await graph.open();
        if (isRealFolder) {
          expect(await transport.putFile(_relativeBlob, _payload), '"staged"');
        } else {
          await expectLater(
            transport.putFile(_relativeBlob, _payload),
            throwsA(isA<CloudSyncTransportException>()),
          );
        }
        graph.verify();
        _expectCreatedFolder(graph.creates.first, 'snapshots');
        expect(
          graph.creates.where((r) => r.url.path == _children(_rootId)),
          hasLength(1),
        );
        if (isRealFolder) {
          _expectCreatedFolder(graph.creates.last, 'snap_blobs');
        }
      },
    );
  }

  test(
    'true 400 creating a nested folder is surfaced without retry or upload',
    () async {
      final graph = _GraphScript([
        _get(_snapshots, _folder(_snapshotsId)),
        _get(_blobs, _gone()),
        _post(_children(_snapshotsId), _bad()),
      ]);
      final transport = await graph.open();
      await expectLater(
        transport.putFile(_relativeBlob, _payload),
        throwsA(
          isA<CloudSyncTransportException>()
              .having((e) => e.statusCode, 'status', 400)
              .having((e) => e.step, 'step', CloudSyncRequestStep.folderCreate)
              .having(
                (e) => e.graphError,
                'safe code',
                SafeGraphError.invalidRequest,
              )
              .having(
                (e) => e.toString(),
                'private body',
                isNot(contains(_bodySecret)),
              ),
        ),
      );
      graph.verify();
      _expectCreatedFolder(graph.creates.single, 'snap_blobs');
      expect(graph.requests.where((r) => r.method == 'PUT'), isEmpty);
    },
  );

  for (final ifAbsent in [false, true]) {
    test(
      'manifest preconditions and 412 conflict unchanged: ifAbsent=$ifAbsent',
      () async {
        final graph = _GraphScript([
          _put(_manifestPut, http.Response('', 412)),
        ]);
        final transport = await graph.open();
        await expectLater(
          transport.putFile(
            'manifest.json',
            _payload,
            ifAbsent: ifAbsent,
            ifMatchETag: ifAbsent ? null : '"previous"',
          ),
          throwsA(
            isA<CloudSyncTransportException>().having(
              (e) => e.isConflict,
              'conflict',
              isTrue,
            ),
          ),
        );
        graph.verify();
        final put = graph.requests.single;
        expect(put.headers['If-Match'], ifAbsent ? isNull : '"previous"');
        expect(put.headers['If-None-Match'], ifAbsent ? '*' : isNull);
        expect(
          put.url.queryParameters[_conflictBehavior],
          ifAbsent ? 'fail' : isNull,
        );
      },
    );
  }
}
