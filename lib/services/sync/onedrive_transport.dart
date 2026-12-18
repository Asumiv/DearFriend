import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../data/models/cloud_sync_models.dart';
import 'cloud_sync_transport.dart';
import 'onedrive_auth_service.dart';

/// Microsoft Graph API AppFolder (`OneDrive/Apps/DearFriend`) cloud transport.
class OneDriveTransport implements CloudSyncTransport {
  OneDriveTransport({
    required this.authService,
    required this.clientId,
    this.readOnlyCredentials = false,
    this.readOnlyRootId,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 30),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  static const String _graphBase = 'https://graph.microsoft.com/v1.0';
  static const int _simpleUploadLimitBytes = 4 * 1024 * 1024; // 4 MiB
  static const int _uploadChunkSizeBytes = 320 * 1024 * 10; // 3.2 MiB (multiple of 320 KiB)

  final OneDriveAuthService authService;
  final String clientId;
  final bool readOnlyCredentials;
  final String? readOnlyRootId;
  String? verifiedRootId;
  final Duration requestTimeout;
  final _folderIds = <String, String>{};
  final http.Client _client;
  final bool _ownsClient;

  OneDriveAuthService get _authService => authService;

  @override
  String get backendDisplayName => 'OneDrive';

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  static List<String> _splitSegments(String rawPath) {
    final normalized = rawPath.replaceAll('\\', '/').trim();
    if (normalized.isEmpty) return const [];
    final out = <String>[];
    for (final seg in normalized.split('/')) {
      final trimmed = seg.trim();
      if (trimmed.isEmpty || trimmed == '.') continue;
      if (trimmed == '..') {
        throw const CloudSyncTransportException('不允许包含上级目录路径（..）');
      }
      out.add(trimmed);
    }
    return out;
  }

  static String _encodeItemPath(String relativePath) {
    final segs = _splitSegments(relativePath);
    return segs.map(Uri.encodeComponent).join('/');
  }

  Uri _appRootItemUri(String relativePath, {String suffix = ''}) {
    final encoded = _encodeItemPath(relativePath);
    if (readOnlyCredentials && (readOnlyRootId?.isEmpty ?? true)) {
      // Graph may provision a special folder when accessed by alias, even by GET.
      // Resolve and remember its ID only in an explicit connection test.
      throw const CloudSyncTransportException('Test connection before preview',isAuthError:true);
    }
    final root = readOnlyCredentials ? '$_graphBase/me/drive/items/${Uri.encodeComponent(readOnlyRootId!)}'
        : '$_graphBase/me/drive/special/approot';
    if (encoded.isEmpty) {
      return Uri.parse('$root$suffix');
    }
    return Uri.parse('$root:/$encoded${suffix.isEmpty ? '' : ':$suffix'}');
  }

  Future<http.Response> _authorizedRequest(
    Future<http.Response> Function(String accessToken) fn,
  ) async {
    final String initial;
    if (readOnlyCredentials) {
      final saved = await _authService.loadTokens();
      if (saved == null || saved.accessToken.isEmpty || !saved.expiresAt.isAfter(_authService.clock())) {
        throw const CloudSyncTransportException('Test the connection to renew sign-in before preview.', isAuthError:true);
      }
      initial = saved.accessToken;
    } else { initial = await _authService.getValidAccessToken(clientId: clientId); }
    var token = initial;
    http.Response resp;
    try {
      resp = await fn(token).timeout(requestTimeout);
    } on TimeoutException {
      throw const CloudSyncTransportException('OneDrive 请求超时，请检查网络连接');
    } catch (e) {
      if (e is CloudSyncTransportException) rethrow;
      throw CloudSyncTransportException(
        'OneDrive 网络请求失败：${CloudSyncTransport.redactError(e)}',
      );
    }

    if (!readOnlyCredentials && resp.statusCode == 401) {
      token = await _authService.getValidAccessToken(
        clientId: clientId,
        forceRefresh: true,
      );
      try {
        resp = await fn(token).timeout(requestTimeout);
      } on TimeoutException {
        throw const CloudSyncTransportException('OneDrive 请求超时，请检查网络连接');
      } catch (e) {
        if (e is CloudSyncTransportException) rethrow;
        throw CloudSyncTransportException(
          'OneDrive 网络请求失败：${CloudSyncTransport.redactError(e)}',
        );
      }
    }

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw CloudSyncTransportException(
        'OneDrive 权限或登录已失效（HTTP ${resp.statusCode}），请重新登录',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }
    return resp;
  }

  static CloudSyncTransportException _httpFailure(
    http.Response response, String message, CloudSyncRequestStep step,
  ) {
    SafeGraphError? code;
    if (response.statusCode == 400 && response.bodyBytes.length <= 16 * 1024) {
      final error = _decodeJsonMap(response.bodyBytes)['error'];
      final rawCode = error is Map ? error['code'] : null;
      if (rawCode is String) {
        final normalized = rawCode.toLowerCase();
        code = SafeGraphError.values.where(
          (item) => item.name.toLowerCase() == normalized,
        ).firstOrNull;
      }
    }
    // Do not attach the response (including headers or reason phrase) or read
    // any secondary message, URL or inner error for diagnostics.
    return CloudSyncTransportException(message, statusCode: response.statusCode,
        step: step, graphError: code);
  }

  @override
  Future<CloudAccountInfo> testConnection() async {
    // Touching `/me/drive/special/approot` creates `OneDrive/Apps/<AppName>`
    // automatically if it does not exist yet.
    final resp = await _authorizedRequest(
      (token) => _client.get(
        Uri.parse('$_graphBase/me/drive/special/approot?\$select=id,name'),
        headers: {
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        },
      ),
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _httpFailure(
        resp,
        '无法访问 OneDrive 应用文件夹（HTTP ${resp.statusCode}）',
        CloudSyncRequestStep.connect,
      );
    }

    verifiedRootId = _decodeJsonMap(resp.bodyBytes)['id'] as String?;
    final token = await _authService.getValidAccessToken(clientId: clientId);
    return _authService.fetchAccountProfile(token);
  }

  Future<http.Response> _readFolder(Uri uri) => _authorizedRequest(
    (token) => _client.get(
      uri,
      headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'},
    ),
  );

  static String _requireFolderId(http.Response response, CloudSyncRequestStep step) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _httpFailure(response, 'Cannot open OneDrive sync folder', step);
    }
    final item = _decodeJsonMap(response.bodyBytes);
    final id = item['id'];
    if (item['folder'] is! Map || id is! String || id.isEmpty ||
        id.trim() != id || id == '.' || id == '..') {
      // A same-name file or incomplete metadata does not establish the parent.
      throw CloudSyncTransportException('Cannot verify OneDrive sync folder', step: step);
    }
    return id;
  }

  Future<String> _folderRootIdForCreate() async {
    final cached = _folderIds[''];
    if (cached != null) return cached;
    final root = await _readFolder(
      _appRootItemUri('').replace(queryParameters: {r'$select': 'id,folder'}),
    );
    final id = _requireFolderId(root, CloudSyncRequestStep.folderRead);
    _folderIds[''] = id;
    return id;
  }

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {
    if (readOnlyCredentials) {
      throw const CloudSyncTransportException('Cannot create folders in a sync preview');
    }
    final segments = _splitSegments(relativeDirPath);
    var parentPath = '';
    String? parentId;
    for (final name in segments) {
      final path = parentPath.isEmpty ? name : '$parentPath/$name';
      var id = _folderIds[path];
      if (id == null) {
        final uri = _appRootItemUri(path);
        var result = await _readFolder(uri);
        var step = CloudSyncRequestStep.folderRead;
        if (result.statusCode == 404) {
          // The create API operates on an actual parent driveItem. In
          // particular, special/approot:/path:/children can be rejected for
          // nested folders even when those paths work for reads and uploads.
          final resolvedParent = parentId ?? await _folderRootIdForCreate();
          final children = Uri.parse(
            '$_graphBase/me/drive/items/${Uri.encodeComponent(resolvedParent)}/children',
          );
          step = CloudSyncRequestStep.folderCreate;
          result = await _authorizedRequest(
            (token) => _client.post(
              children,
              headers: {
                'Authorization': 'Bearer $token',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({
                'name': name,
                'folder': <String, dynamic>{},
                '@microsoft.graph.conflictBehavior': 'fail',
              }),
            ),
          );
          if (result.statusCode == 409) {
            // Another device may have created it. Only accept the exact
            // requested folder as verified by a new read, never replace it.
            step = CloudSyncRequestStep.folderRead;
            result = await _readFolder(uri);
          }
        }
        id = _requireFolderId(result, step);
        _folderIds[path] = id;
      }
      parentPath = path;
      parentId = id;
    }
  }

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    // 1. Fetch item metadata first so we get an exact eTag & direct downloadUrl.
    final metaUri = _appRootItemUri(relativePath);
    final metaResp = await _authorizedRequest(
      (token) => _client.get(
        metaUri,
        headers: {
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        },
      ),
    );

    if (metaResp.statusCode == 404) {
      return null;
    }
    if (metaResp.statusCode < 200 || metaResp.statusCode >= 300) {
      throw _httpFailure(
        metaResp,
        '读取 OneDrive 文件元数据失败（HTTP ${metaResp.statusCode}）',
        CloudSyncRequestStep.metadata,
      );
    }

    final meta = _decodeJsonMap(metaResp.bodyBytes);
    final eTag = (meta['eTag'] as String?)?.trim();
    final lastModified = meta['lastModifiedDateTime'] != null
        ? DateTime.tryParse(meta['lastModifiedDateTime'] as String)?.toLocal()
        : null;
    final downloadUrl =
        (meta['@microsoft.graph.downloadUrl'] as String?)?.trim();

    http.Response contentResp;
    if (downloadUrl != null && downloadUrl.isNotEmpty) {
      final downloadUri = _validateHttpsUri(downloadUrl, 'OneDrive 下载地址');
      try {
        contentResp = await _client
            .get(downloadUri)
            .timeout(requestTimeout);
      } on TimeoutException {
        throw const CloudSyncTransportException('下载 OneDrive 文件超时');
      } catch (e) {
        throw CloudSyncTransportException(
          '下载 OneDrive 文件失败：${CloudSyncTransport.redactError(e)}',
        );
      }
    } else {
      final contentUri = _appRootItemUri(relativePath, suffix: '/content');
      contentResp = await _authorizedRequest(
        (token) => _client.get(
          contentUri,
          headers: {'Authorization': 'Bearer $token'},
        ),
      );
    }

    if (contentResp.statusCode == 404) {
      return null;
    }
    if (contentResp.statusCode < 200 || contentResp.statusCode >= 300) {
      throw _httpFailure(
        contentResp,
        '下载 OneDrive 文件失败（HTTP ${contentResp.statusCode}）',
        CloudSyncRequestStep.download,
      );
    }

    return RemoteObject(
      bytes: contentResp.bodyBytes,
      eTag: eTag ?? contentResp.headers['etag']?.trim(),
      lastModified: lastModified,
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
    final parents = _splitSegments(relativePath);
    if (parents.length > 1) await ensureDirectory(parents.take(parents.length-1).join('/'));
    if (bytes.length > _simpleUploadLimitBytes) {
      return _putLargeFileViaUploadSession(
        relativePath,
        bytes,
        ifMatchETag: ifMatchETag,
        ifAbsent:ifAbsent,
      );
    }

    final target = _appRootItemUri(relativePath, suffix: '/content');
    final uri = ifAbsent ? target.replace(queryParameters: {'@microsoft.graph.conflictBehavior':'fail'}) : target;
    final resp = await _authorizedRequest(
      (token) => _client.put(
        uri,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': contentType ?? 'application/octet-stream',
          if (ifAbsent) 'If-None-Match':'*',
          if (ifMatchETag != null && ifMatchETag.trim().isNotEmpty)
            'If-Match': ifMatchETag.trim(),
        },
        body: bytes,
      ),
    );

    if (resp.statusCode == 412 || ifAbsent && resp.statusCode == 409) {
      throw const CloudSyncTransportException(
        '云端数据已被其他设备更新，需要重新合并',
        statusCode: 412,
        isConflict: true,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _httpFailure(
        resp,
        '上传文件到 OneDrive 失败（HTTP ${resp.statusCode}）',
        CloudSyncRequestStep.upload,
      );
    }

    final decoded = _decodeJsonMap(resp.bodyBytes);
    return (decoded['eTag'] as String?)?.trim() ?? resp.headers['etag']?.trim();
  }

  Future<String?> _putLargeFileViaUploadSession(
    String relativePath,
    Uint8List bytes, {
    String? ifMatchETag,
    bool ifAbsent = false,
  }) async {
    final sessionUri = _appRootItemUri(
      relativePath,
      suffix: '/createUploadSession',
    );
    final sessionResp = await _authorizedRequest(
      (token) => _client.post(
        sessionUri,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          if (ifAbsent) 'If-None-Match':'*',
          if (ifMatchETag != null && ifMatchETag.trim().isNotEmpty)
            'If-Match': ifMatchETag.trim(),
        },
        body: jsonEncode({
          'item': {
            '@microsoft.graph.conflictBehavior': ifAbsent ? 'fail' : 'replace',
          },
        }),
      ),
    );

    if (sessionResp.statusCode == 412 || ifAbsent && sessionResp.statusCode == 409) {
      throw const CloudSyncTransportException(
        '云端数据已被其他设备更新，需要重新合并',
        statusCode: 412,
        isConflict: true,
      );
    }
    if (sessionResp.statusCode < 200 || sessionResp.statusCode >= 300) {
      throw _httpFailure(
        sessionResp,
        '创建 OneDrive 分片上传会话失败（HTTP ${sessionResp.statusCode}）',
        CloudSyncRequestStep.uploadSession,
      );
    }

    final sessionJson = _decodeJsonMap(sessionResp.bodyBytes);
    final uploadUrl = (sessionJson['uploadUrl'] as String? ?? '').trim();
    if (uploadUrl.isEmpty) {
      throw const CloudSyncTransportException('OneDrive 未返回有效的分片上传地址');
    }
    final uploadUri = _validateHttpsUri(uploadUrl, 'OneDrive 分片上传地址');

    final total = bytes.length;
    var offset = 0;
    String? finalEtag;

    while (offset < total) {
      final end = (offset + _uploadChunkSizeBytes > total)
          ? total
          : offset + _uploadChunkSizeBytes;
      final chunk = Uint8List.sublistView(bytes, offset, end);

      http.Response chunkResp;
      try {
        chunkResp = await _client
            .put(
              uploadUri,
              headers: {
                'Content-Length': '${chunk.length}',
                'Content-Range': 'bytes $offset-${end - 1}/$total',
              },
              body: chunk,
            )
            .timeout(requestTimeout);
      } on TimeoutException {
        throw const CloudSyncTransportException('OneDrive 分片上传超时');
      } catch (e) {
        throw CloudSyncTransportException(
          'OneDrive 分片上传失败：${CloudSyncTransport.redactError(e)}',
        );
      }

      if (chunkResp.statusCode == 412) {
        throw const CloudSyncTransportException(
          '云端数据已被其他设备更新，需要重新合并',
          statusCode: 412,
          isConflict: true,
        );
      }
      if (chunkResp.statusCode < 200 || chunkResp.statusCode >= 300) {
        throw _httpFailure(
          chunkResp,
          'OneDrive 分片上传失败（HTTP ${chunkResp.statusCode}）',
          CloudSyncRequestStep.uploadChunk,
        );
      }

      if (chunkResp.statusCode == 200 || chunkResp.statusCode == 201) {
        final doneJson = _decodeJsonMap(chunkResp.bodyBytes);
        finalEtag = (doneJson['eTag'] as String?)?.trim();
      }
      offset = end;
    }

    return finalEtag;
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    final uri = _appRootItemUri(relativePath);
    final resp = await _authorizedRequest(
      (token) => _client.delete(
        uri,
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    if (resp.statusCode == 404) return;
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _httpFailure(
        resp,
        '删除 OneDrive 文件失败（HTTP ${resp.statusCode}）',
        CloudSyncRequestStep.remove,
      );
    }
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final normDir = _splitSegments(relativeDirPath).join('/');
    Uri? nextUri = _appRootItemUri(
      normDir,
      suffix:
          '/children?\$select=name,size,eTag,lastModifiedDateTime,folder&\$top=200',
    );
    final entries = <RemoteFileEntry>[];
    const maxListPages = 100;
    var pageCount = 0;

    while (nextUri != null) {
      if (++pageCount > maxListPages) {
        throw const CloudSyncTransportException('OneDrive 目录分页次数超限，已中止读取');
      }
      final currentUri = nextUri;
      final resp = await _authorizedRequest(
        (token) => _client.get(
          currentUri,
          headers: {
            'Authorization': 'Bearer $token',
            'Accept': 'application/json',
          },
        ),
      );
      if (resp.statusCode == 404) {
        return const [];
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw _httpFailure(
          resp,
          '读取 OneDrive 目录失败（HTTP ${resp.statusCode}）',
          CloudSyncRequestStep.directoryList,
        );
      }

      final decoded = _decodeJsonMap(resp.bodyBytes);
      final items = (decoded['value'] as List<dynamic>? ?? const []);
      for (final raw in items) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final name = (item['name'] as String? ?? '').trim();
        if (name.isEmpty) continue;
        final isDir = item['folder'] != null;
        final sizeBytes = (item['size'] as num?)?.toInt() ?? 0;
        final eTag = (item['eTag'] as String?)?.trim();
        final lastModified = item['lastModifiedDateTime'] != null
            ? DateTime.tryParse(item['lastModifiedDateTime'] as String)
                ?.toLocal()
            : null;
        final relPath = normDir.isEmpty ? name : '$normDir/$name';
        entries.add(
          RemoteFileEntry(
            name: name,
            relativePath: relPath,
            isDirectory: isDir,
            sizeBytes: sizeBytes,
            eTag: eTag,
            lastModified: lastModified,
          ),
        );
      }

      final nextLink = (decoded['@odata.nextLink'] as String?)?.trim();
      nextUri = (nextLink != null && nextLink.isNotEmpty)
          ? _validateGraphNextLink(nextLink)
          : null;
    }

    return entries;
  }

  static Uri _validateHttpsUri(String raw, String label) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty) {
      throw CloudSyncTransportException('$label 不安全或格式无效（仅允许 HTTPS）');
    }
    return uri;
  }

  static Uri _validateGraphNextLink(String raw) {
    final uri = _validateHttpsUri(raw, 'OneDrive 分页地址');
    if (uri.host.toLowerCase() != 'graph.microsoft.com') {
      throw const CloudSyncTransportException(
        'OneDrive 分页地址指向非受信域名，已拒绝发送访问令牌',
      );
    }
    return uri;
  }

  static Map<String, dynamic> _decodeJsonMap(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return const <String, dynamic>{};
  }
}
