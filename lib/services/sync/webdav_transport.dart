import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../data/models/cloud_sync_models.dart';
import 'cloud_sync_transport.dart';

/// Pure-Dart WebDAV transport built directly on `package:http`.
///
/// Compatible with Synology / QNAP NAS, Nextcloud / OwnCloud, Jianguoyun,
/// Alist / OpenList, Caddy and Nginx WebDAV servers.
class WebDavTransport implements CloudSyncTransport {
  WebDavTransport({
    required this.baseUrl,
    required this.remoteDir,
    required this.username,
    required this.password,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 30),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  final String baseUrl;
  final String remoteDir;
  final String username;
  final String password;
  final Duration requestTimeout;
  final http.Client _client;
  final bool _ownsClient;

  final Set<String> _ensuredDirs = <String>{};

  @override
  String get backendDisplayName => 'WebDAV';

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Map<String, String> _baseHeaders({Map<String, String>? extra}) {
    final headers = <String, String>{
      'User-Agent': 'DearFriend-Sync/1.0',
    };
    if (username.trim().isNotEmpty || password.isNotEmpty) {
      final creds = base64Encode(utf8.encode('${username.trim()}:$password'));
      headers['Authorization'] = 'Basic $creds';
    }
    if (extra != null) {
      headers.addAll(extra);
    }
    return headers;
  }

  Uri _resolveUri(String relativePath, {bool isDirectory = false}) {
    final rawBase = baseUrl.trim();
    if (rawBase.isEmpty) {
      throw const CloudSyncTransportException('WebDAV 服务器地址不能为空');
    }
    final parsedBase = Uri.tryParse(rawBase);
    if (parsedBase == null ||
        !(parsedBase.scheme == 'http' || parsedBase.scheme == 'https') ||
        parsedBase.host.isEmpty) {
      throw const CloudSyncTransportException(
        'WebDAV 服务器地址格式无效（需要 http:// 或 https://）',
      );
    }

    final segments = <String>[
      ...parsedBase.pathSegments.where((s) => s.isNotEmpty),
      ..._splitSegments(remoteDir),
      ..._splitSegments(relativePath),
    ];

    final encodedPath = segments.isEmpty
        ? '/'
        : '/${segments.map(Uri.encodeComponent).join('/')}${isDirectory ? '/' : ''}';

    return parsedBase.replace(path: encodedPath, query: null, fragment: null);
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

  Future<http.StreamedResponse> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) async {
    final req = http.Request(method, uri);
    req.headers.addAll(_baseHeaders(extra: headers));
    if (bodyBytes != null) {
      req.bodyBytes = bodyBytes;
    }
    try {
      return await _client.send(req).timeout(requestTimeout);
    } on TimeoutException {
      throw const CloudSyncTransportException('WebDAV 请求超时，请检查网络连接或服务器地址');
    } catch (e) {
      throw CloudSyncTransportException(
        'WebDAV 连接失败：${CloudSyncTransport.redactError(e)}',
      );
    }
  }

  Future<http.Response> _sendAndRead(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) async {
    final streamed = await _send(
      method,
      uri,
      headers: headers,
      bodyBytes: bodyBytes,
    );
    try {
      return await http.Response.fromStream(streamed).timeout(requestTimeout);
    } on TimeoutException {
      throw const CloudSyncTransportException('WebDAV 读取响应超时，请检查网络连接');
    } catch (e) {
      throw CloudSyncTransportException(
        'WebDAV 读取响应失败：${CloudSyncTransport.redactError(e)}',
      );
    }
  }

  void _checkAuthError(http.Response resp) {
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw CloudSyncTransportException(
        'WebDAV 认证失败（HTTP ${resp.statusCode}），请检查用户名、密码或应用专用密码',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }
  }

  @override
  Future<CloudAccountInfo> testConnection() async {
    final rootUri = _resolveUri('', isDirectory: true);
    final probe = await _sendAndRead(
      'PROPFIND',
      rootUri,
      headers: const {'Depth': '0'},
    );
    _checkAuthError(probe);

    if (probe.statusCode == 404 || probe.statusCode == 409) {
      await ensureDirectory('');
    } else if (probe.statusCode < 200 || probe.statusCode >= 300) {
      // Some minimal WebDAV servers disallow PROPFIND without body or return
      // 405; try OPTIONS as a fallback check.
      final opt = await _sendAndRead('OPTIONS', rootUri);
      _checkAuthError(opt);
      if (opt.statusCode < 200 || opt.statusCode >= 300) {
        throw CloudSyncTransportException(
          '无法连接 WebDAV 目录（HTTP ${probe.statusCode}）',
          statusCode: probe.statusCode,
        );
      }
      await ensureDirectory('');
    }

    final host = Uri.tryParse(baseUrl.trim())?.host ?? baseUrl.trim();
    return CloudAccountInfo(
      displayName: username.trim().isNotEmpty ? username.trim() : host,
      email: host,
      accountId: '$host/${_splitSegments(remoteDir).join('/')}',
      storageSummary: 'WebDAV · $host',
    );
  }

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {
    final normalizedKey = _splitSegments(relativeDirPath).join('/');
    if (_ensuredDirs.contains(normalizedKey)) return;

    final parsedBase = Uri.tryParse(baseUrl.trim());
    if (parsedBase == null) {
      throw const CloudSyncTransportException('WebDAV 服务器地址无效');
    }

    final baseSegs = parsedBase.pathSegments.where((s) => s.isNotEmpty).toList();
    final targetSegs = <String>[
      ..._splitSegments(remoteDir),
      ..._splitSegments(relativeDirPath),
    ];

    final acc = <String>[...baseSegs];
    for (final seg in targetSegs) {
      acc.add(seg);
      final encoded = '/${acc.map(Uri.encodeComponent).join('/')}/';
      final dirUri = parsedBase.replace(path: encoded, query: null, fragment: null);
      final resp = await _sendAndRead('MKCOL', dirUri);
      _checkAuthError(resp);
      // 201 Created, 200/204 OK, 405 Method Not Allowed (already exists),
      // 301/302 (directory already exists without trailing slash).
      final ok = resp.statusCode == 201 ||
          resp.statusCode == 200 ||
          resp.statusCode == 204 ||
          resp.statusCode == 405 ||
          resp.statusCode == 301 ||
          resp.statusCode == 302;
      if (!ok) {
        throw CloudSyncTransportException(
          '创建 WebDAV 目录失败（HTTP ${resp.statusCode}）',
          statusCode: resp.statusCode,
        );
      }
    }

    _ensuredDirs.add(normalizedKey);
  }

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    final uri = _resolveUri(relativePath);
    final resp = await _sendAndRead('GET', uri);
    _checkAuthError(resp);
    if (resp.statusCode == 404) {
      return null;
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CloudSyncTransportException(
        '下载 WebDAV 文件失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    DateTime? lastModified;
    final rawLm = resp.headers['last-modified'];
    if (rawLm != null && rawLm.trim().isNotEmpty) {
      try {
        lastModified = HttpDate.parse(rawLm.trim());
      } catch (_) {}
    }

    return RemoteObject(
      bytes: resp.bodyBytes,
      eTag: resp.headers['etag']?.trim(),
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
    final segs = _splitSegments(relativePath);
    if (segs.length > 1) {
      await ensureDirectory(segs.sublist(0, segs.length - 1).join('/'));
    } else {
      await ensureDirectory('');
    }

    final uri = _resolveUri(relativePath);
    final headers = <String, String>{
      'Content-Type': contentType ?? 'application/octet-stream',
    };
    if (ifAbsent) headers['If-None-Match'] = '*';
    if (ifMatchETag != null && ifMatchETag.trim().isNotEmpty) {
      headers['If-Match'] = ifMatchETag.trim();
    }

    final resp = await _sendAndRead(
      'PUT',
      uri,
      headers: headers,
      bodyBytes: bytes,
    );
    _checkAuthError(resp);

    if (resp.statusCode == 412) {
      throw const CloudSyncTransportException(
        '云端数据已被其他设备更新，需要重新合并',
        statusCode: 412,
        isConflict: true,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CloudSyncTransportException(
        '上传 WebDAV 文件失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }
    return resp.headers['etag']?.trim();
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    final uri = _resolveUri(relativePath);
    final resp = await _sendAndRead('DELETE', uri);
    _checkAuthError(resp);
    if (resp.statusCode == 404) return;
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CloudSyncTransportException(
        '删除 WebDAV 文件失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final uri = _resolveUri(relativeDirPath, isDirectory: true);
    const propfindBody = '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:">
  <d:prop>
    <d:resourcetype/>
    <d:getcontentlength/>
    <d:getlastmodified/>
    <d:getetag/>
  </d:prop>
</d:propfind>''';

    final resp = await _sendAndRead(
      'PROPFIND',
      uri,
      headers: const {
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      bodyBytes: utf8.encode(propfindBody),
    );
    _checkAuthError(resp);

    if (resp.statusCode == 404) {
      return const [];
    }
    if (resp.statusCode != 207 &&
        (resp.statusCode < 200 || resp.statusCode >= 300)) {
      throw CloudSyncTransportException(
        '读取 WebDAV 目录失败（HTTP ${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }

    final xml = utf8.decode(resp.bodyBytes, allowMalformed: true);
    return parsePropfindXml(
      xml: xml,
      requestUriPath: uri.path,
      relativeDirPath: _splitSegments(relativeDirPath).join('/'),
    );
  }

  /// Namespace-agnostic parser for WebDAV `207 Multi-Status` XML responses.
  static List<RemoteFileEntry> parsePropfindXml({
    required String xml,
    required String requestUriPath,
    required String relativeDirPath,
  }) {
    final responseRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?response\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_\-]+:)?response>',
      caseSensitive: false,
    );
    final hrefRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?href\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_\-]+:)?href>',
      caseSensitive: false,
    );
    final sizeRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?getcontentlength\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_\-]+:)?getcontentlength>',
      caseSensitive: false,
    );
    final modifiedRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?getlastmodified\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_\-]+:)?getlastmodified>',
      caseSensitive: false,
    );
    final etagRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?getetag\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_\-]+:)?getetag>',
      caseSensitive: false,
    );
    final collectionRegex = RegExp(
      r'<(?:[A-Za-z0-9_\-]+:)?collection\b',
      caseSensitive: false,
    );

    final normalizedReqPath = _normalizeDecodedPath(requestUriPath);
    final results = <RemoteFileEntry>[];

    for (final match in responseRegex.allMatches(xml)) {
      final block = match.group(1) ?? '';
      final rawHref = hrefRegex.firstMatch(block)?.group(1)?.trim();
      if (rawHref == null || rawHref.isEmpty) continue;

      final decodedHref = _unescapeXml(rawHref);
      final hrefUri = Uri.tryParse(decodedHref);
      final itemPath = _normalizeDecodedPath(hrefUri?.path ?? decodedHref);

      // Skip the queried directory itself.
      if (itemPath == normalizedReqPath) continue;

      final segments = itemPath.split('/').where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      final name = segments.last;
      final isDir = collectionRegex.hasMatch(block) || decodedHref.endsWith('/');
      final sizeStr = sizeRegex.firstMatch(block)?.group(1)?.trim() ?? '';
      final sizeBytes = int.tryParse(sizeStr) ?? 0;
      final rawModified =
          modifiedRegex.firstMatch(block)?.group(1)?.trim() ?? '';
      DateTime? lastModified;
      if (rawModified.isNotEmpty) {
        try {
          lastModified = HttpDate.parse(rawModified);
        } catch (_) {
          lastModified = DateTime.tryParse(rawModified);
        }
      }
      final rawEtag = etagRegex.firstMatch(block)?.group(1)?.trim();
      final eTag = rawEtag == null ? null : _unescapeXml(rawEtag);

      final relPath = relativeDirPath.isEmpty
          ? name
          : '$relativeDirPath/$name';

      results.add(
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

    return results;
  }

  static String _normalizeDecodedPath(String rawPath) {
    String decoded;
    try {
      decoded = Uri.decodeFull(rawPath);
    } catch (_) {
      decoded = rawPath;
    }
    var trimmed = decoded.trim();
    while (trimmed.endsWith('/') && trimmed.length > 1) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static final RegExp _xmlEntityPattern = RegExp(
    r'&(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);',
  );

  static String _unescapeXml(String input) {
    return input.replaceAllMapped(_xmlEntityPattern, (m) {
      final token = m.group(1)!;
      switch (token) {
        case 'amp':
          return '&';
        case 'lt':
          return '<';
        case 'gt':
          return '>';
        case 'quot':
          return '"';
        case 'apos':
          return "'";
        default:
          if (token.startsWith('#x') || token.startsWith('#X')) {
            final code = int.tryParse(token.substring(2), radix: 16);
            if (code != null && code > 0 && code <= 0x10FFFF) {
              return String.fromCharCode(code);
            }
          } else if (token.startsWith('#')) {
            final code = int.tryParse(token.substring(1));
            if (code != null && code > 0 && code <= 0x10FFFF) {
              return String.fromCharCode(code);
            }
          }
          return m.group(0)!;
      }
    });
  }
}
