import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../data/models/cloud_sync_models.dart';
import '../../data/repositories/secret_store.dart';
import 'cloud_sync_transport.dart';
import 'sync_crypto.dart';

/// Persisted OAuth 2.0 tokens for Microsoft OneDrive.
/// Stored exclusively in [SecretStore] as JSON.
class OneDriveTokenSet {
  const OneDriveTokenSet({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.scope = '',
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String scope;

  bool isExpiredOrExpiringSoon({
    DateTime? now,
    Duration buffer = const Duration(minutes: 5),
  }) {
    final current = now ?? DateTime.now();
    return current.isAfter(expiresAt.subtract(buffer));
  }

  Map<String, dynamic> toJson() {
    return {
      'accessToken': accessToken,
      'refreshToken': refreshToken,
      'expiresAt': expiresAt.toUtc().toIso8601String(),
      'scope': scope,
    };
  }

  factory OneDriveTokenSet.fromJson(Map<String, dynamic> json) {
    return OneDriveTokenSet(
      accessToken: json['accessToken'] as String? ?? '',
      refreshToken: json['refreshToken'] as String? ?? '',
      expiresAt: json['expiresAt'] != null
          ? DateTime.tryParse(json['expiresAt'] as String)?.toLocal() ??
              DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.fromMillisecondsSinceEpoch(0),
      scope: json['scope'] as String? ?? '',
    );
  }
}

/// Active OAuth 2.0 Device Code login challenge returned by Microsoft Entra ID.
class OneDriveDeviceCodeSession {
  const OneDriveDeviceCodeSession({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
    required this.intervalSeconds,
    this.message = '',
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final DateTime expiresAt;
  final int intervalSeconds;
  final String message;

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class OneDriveSignInResult {
  const OneDriveSignInResult({
    required this.tokens,
    required this.account,
  });

  final OneDriveTokenSet tokens;
  final CloudAccountInfo account;
}

/// Handles Microsoft OneDrive OAuth 2.0 Public Client sign-in (PKCE browser
/// loopback for desktop and Device Code flow for Android / fallback) as well
/// as silent refresh token renewal.
class OneDriveAuthService {
  OneDriveAuthService({
    required this.secretStore,
    http.Client? client,
    this.urlLauncher,
    this.clock = DateTime.now,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  /// Optional build-time default Microsoft Entra ID Application (client) ID:
  /// pass `--dart-define=ONEDRIVE_CLIENT_ID=<your-guid>` when building.
  static const String builtInClientId = String.fromEnvironment(
    'ONEDRIVE_CLIENT_ID',
    defaultValue: '',
  );

  static const String _tokenSecretKey = 'dearfriend_onedrive_tokens_v1';
  static const String _authorityBase =
      'https://login.microsoftonline.com/common/oauth2/v2.0';
  static const String _graphBase = 'https://graph.microsoft.com/v1.0';

  /// Minimal-privilege AppFolder scopes: DearFriend can only access
  /// `OneDrive/Apps/DearFriend` and cannot see other files in the user's drive.
  static const List<String> scopes = <String>[
    'Files.ReadWrite.AppFolder',
    'offline_access',
    'User.Read',
  ];

  final SecretStore secretStore;
  final http.Client _client;
  final bool _ownsClient;
  final Future<bool> Function(Uri uri)? urlLauncher;
  final DateTime Function() clock;

  SecretStore get _secretStore => secretStore;

  HttpServer? _activeCallbackServer;
  int _deviceCodeEpoch = 0;
  Future<String>? _refreshInFlight;

  void dispose() {
    cancelPendingSignIn();
    if (_ownsClient) {
      _client.close();
    }
  }

  /// Resolves the effective client ID (user custom override > build-time ID).
  static String resolveClientId(String customClientId) {
    final custom = customClientId.trim();
    if (custom.isNotEmpty) return custom;
    return builtInClientId.trim();
  }

  void cancelPendingSignIn() {
    _deviceCodeEpoch++;
    final server = _activeCallbackServer;
    _activeCallbackServer = null;
    if (server != null) {
      unawaited(server.close(force: true));
    }
  }

  Future<OneDriveTokenSet?> loadTokens() async {
    final raw = await _secretStore.read(_tokenSecretKey);
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final tokens = OneDriveTokenSet.fromJson(decoded);
      if (tokens.accessToken.isEmpty && tokens.refreshToken.isEmpty) {
        return null;
      }
      return tokens;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveTokens(OneDriveTokenSet tokens) async {
    await _secretStore.write(_tokenSecretKey, jsonEncode(tokens.toJson()));
  }

  Future<void> signOut() async {
    cancelPendingSignIn();
    await _secretStore.delete(_tokenSecretKey);
  }

  /// Returns a valid access token, transparently refreshing via `refresh_token`
  /// when expiring soon or when [forceRefresh] is true.
  Future<String> getValidAccessToken({
    required String clientId,
    bool forceRefresh = false,
  }) async {
    final effectiveClientId = resolveClientId(clientId);
    if (effectiveClientId.isEmpty) {
      throw const CloudSyncTransportException(
        '尚未配置 Microsoft Azure Client ID，请在 OneDrive 高级设置中填写',
        isAuthError: true,
      );
    }

    final stored = await loadTokens();
    if (stored == null) {
      throw const CloudSyncTransportException(
        '尚未登录 OneDrive 账号，请先完成授权登录',
        isAuthError: true,
      );
    }

    if (!forceRefresh &&
        stored.accessToken.isNotEmpty &&
        !stored.isExpiredOrExpiringSoon(now: clock())) {
      return stored.accessToken;
    }

    if (stored.refreshToken.isEmpty) {
      throw const CloudSyncTransportException(
        'OneDrive 登录凭据已过期，请重新登录',
        isAuthError: true,
      );
    }

    // Coalesce concurrent token refreshes so rotating refresh_tokens are never
    // consumed twice simultaneously.
    final inFlight = _refreshInFlight;
    if (inFlight != null) {
      return inFlight;
    }

    final refreshFuture = () async {
      final refreshed = await refreshAccessToken(
        clientId: effectiveClientId,
        refreshToken: stored.refreshToken,
      );
      await saveTokens(refreshed);
      return refreshed.accessToken;
    }();
    _refreshInFlight = refreshFuture;
    try {
      return await refreshFuture;
    } finally {
      if (identical(_refreshInFlight, refreshFuture)) {
        _refreshInFlight = null;
      }
    }
  }

  /// Refreshes an expired access token using the stored `refresh_token`.
  Future<OneDriveTokenSet> refreshAccessToken({
    required String clientId,
    required String refreshToken,
  }) async {
    final resp = await _postForm(
      Uri.parse('$_authorityBase/token'),
      {
        'client_id': clientId.trim(),
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
        'scope': scopes.join(' '),
      },
    );

    final decoded = _decodeJsonMap(resp.bodyBytes);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final errCode = decoded['error']?.toString() ?? '';
      final desc = decoded['error_description']?.toString() ?? '';
      throw CloudSyncTransportException(
        errCode == 'invalid_grant'
            ? 'OneDrive 登录已失效或被撤销，请重新登录'
            : '刷新 OneDrive 登录凭据失败（${errCode.isNotEmpty ? errCode : 'HTTP ${resp.statusCode}'}）${desc.isNotEmpty ? '：$desc' : ''}',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }

    return _parseTokenResponse(decoded, fallbackRefreshToken: refreshToken);
  }

  /// Desktop-friendly OAuth 2.0 Authorization Code + PKCE sign-in using an
  /// ephemeral local loopback HTTP server (`http://localhost:<port>/callback`).
  Future<OneDriveSignInResult> signInWithBrowser({
    required String clientId,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final effectiveClientId = resolveClientId(clientId);
    if (effectiveClientId.isEmpty) {
      throw const CloudSyncTransportException(
        '请先配置 Microsoft Azure Client ID 再登录 OneDrive',
        isAuthError: true,
      );
    }

    cancelPendingSignIn();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _activeCallbackServer = server;

    final redirectUri = 'http://localhost:${server.port}';
    final codeVerifier = SyncCrypto.generatePkceVerifier();
    final codeChallenge = await SyncCrypto.pkceCodeChallengeS256(codeVerifier);
    final state = SyncCrypto.generateStateToken();

    final authUri = Uri.parse('$_authorityBase/authorize').replace(
      queryParameters: {
        'client_id': effectiveClientId,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'response_mode': 'query',
        'scope': scopes.join(' '),
        'state': state,
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
        'prompt': 'select_account',
      },
    );

    final completer = Completer<String>();
    final sub = server.listen(
      (HttpRequest req) async {
        try {
          if (req.uri.path == '/favicon.ico') {
            req.response.statusCode = HttpStatus.noContent;
            await req.response.close();
            return;
          }
          if (req.uri.path.isNotEmpty &&
              req.uri.path != '/' &&
              req.uri.path != '/callback') {
            req.response
              ..statusCode = HttpStatus.notFound
              ..write('Not Found');
            await req.response.close();
            return;
          }

          final returnedState = req.uri.queryParameters['state'];
          final error = req.uri.queryParameters['error'];
          final errorDesc = req.uri.queryParameters['error_description'];
          final code = req.uri.queryParameters['code'];

          if (error != null && error.isNotEmpty) {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.html
              ..write(_buildCallbackHtml(
                success: false,
                title: 'OneDrive 授权未完成',
                subtitle: errorDesc ?? error,
              ));
            await req.response.close();
            if (!completer.isCompleted) {
              completer.completeError(
                CloudSyncTransportException(
                  'OneDrive 授权被取消或失败：${errorDesc ?? error}',
                  isAuthError: true,
                ),
              );
            }
            return;
          }

          if (returnedState != state || code == null || code.isEmpty) {
            req.response
              ..statusCode = HttpStatus.badRequest
              ..headers.contentType = ContentType.html
              ..write(_buildCallbackHtml(
                success: false,
                title: '授权校验失败',
                subtitle: 'State 不匹配或缺少授权码，请回到 DearFriend 重试。',
              ));
            await req.response.close();
            if (!completer.isCompleted) {
              completer.completeError(
                const CloudSyncTransportException(
                  'OneDrive 授权回调校验失败，请重试',
                  isAuthError: true,
                ),
              );
            }
            return;
          }

          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(_buildCallbackHtml(
              success: true,
              title: 'OneDrive 登录成功',
              subtitle: '现在可以关闭此浏览器页面并返回 DearFriend。',
            ));
          await req.response.close();
          if (!completer.isCompleted) {
            completer.complete(code);
          }
        } catch (e) {
          if (!completer.isCompleted) {
            completer.completeError(e);
          }
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            const CloudSyncTransportException('已取消 OneDrive 登录'),
          );
        }
      },
    );

    try {
      final launched = urlLauncher != null
          ? await urlLauncher!(authUri)
          : await launchUrl(authUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        throw const CloudSyncTransportException(
          '无法自动打开系统浏览器，请改用「设备码登录」',
        );
      }

      final code = await completer.future.timeout(
        timeout,
        onTimeout: () => throw const CloudSyncTransportException(
          '等待浏览器授权超时，请重试或改用设备码登录',
        ),
      );

      final tokens = await _exchangeAuthCode(
        clientId: effectiveClientId,
        code: code,
        redirectUri: redirectUri,
        codeVerifier: codeVerifier,
      );
      await saveTokens(tokens);
      final account = await fetchAccountProfile(tokens.accessToken);
      return OneDriveSignInResult(tokens: tokens, account: account);
    } finally {
      await sub.cancel();
      if (_activeCallbackServer == server) {
        _activeCallbackServer = null;
      }
      await server.close(force: true);
    }
  }

  /// Starts a Microsoft OAuth 2.0 Device Code login session (recommended for
  /// Android and as a reliable fallback on desktop).
  Future<OneDriveDeviceCodeSession> startDeviceCodeFlow({
    required String clientId,
  }) async {
    final effectiveClientId = resolveClientId(clientId);
    if (effectiveClientId.isEmpty) {
      throw const CloudSyncTransportException(
        '请先配置 Microsoft Azure Client ID 再登录 OneDrive',
        isAuthError: true,
      );
    }
    _deviceCodeEpoch++;

    final resp = await _postForm(
      Uri.parse('$_authorityBase/devicecode'),
      {
        'client_id': effectiveClientId,
        'scope': scopes.join(' '),
      },
    );
    final decoded = _decodeJsonMap(resp.bodyBytes);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final desc = decoded['error_description']?.toString() ??
          decoded['error']?.toString() ??
          'HTTP ${resp.statusCode}';
      throw CloudSyncTransportException(
        '获取 OneDrive 设备码失败：$desc',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }

    final deviceCode = (decoded['device_code'] as String? ?? '').trim();
    final userCode = (decoded['user_code'] as String? ?? '').trim();
    final rawVerificationUri =
        (decoded['verification_uri'] as String? ?? 'https://microsoft.com/devicelogin')
            .trim();
    final verificationUri = _sanitizeMicrosoftVerificationUri(rawVerificationUri);
    final expiresIn = (decoded['expires_in'] as num?)?.toInt() ?? 900;
    final interval = (decoded['interval'] as num?)?.toInt() ?? 5;
    final message = (decoded['message'] as String? ?? '').trim();

    if (deviceCode.isEmpty || userCode.isEmpty) {
      throw const CloudSyncTransportException('微软认证服务未返回有效的设备验证码');
    }

    return OneDriveDeviceCodeSession(
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: verificationUri,
      expiresAt: clock().add(Duration(seconds: expiresIn)),
      intervalSeconds: interval.clamp(2, 30),
      message: message,
    );
  }

  /// Polls Microsoft's token endpoint until the user authorizes [session],
  /// cancels, or the device code expires.
  Future<OneDriveSignInResult> pollDeviceCodeSignIn({
    required String clientId,
    required OneDriveDeviceCodeSession session,
  }) async {
    final effectiveClientId = resolveClientId(clientId);
    final epoch = _deviceCodeEpoch;
    var intervalSec = session.intervalSeconds;

    while (epoch == _deviceCodeEpoch && !clock().isAfter(session.expiresAt)) {
      await Future<void>.delayed(Duration(seconds: intervalSec));
      if (epoch != _deviceCodeEpoch) {
        throw const CloudSyncTransportException('已取消 OneDrive 登录');
      }

      final resp = await _postForm(
        Uri.parse('$_authorityBase/token'),
        {
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          'client_id': effectiveClientId,
          'device_code': session.deviceCode,
        },
      );
      final decoded = _decodeJsonMap(resp.bodyBytes);

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final tokens = _parseTokenResponse(decoded);
        await saveTokens(tokens);
        final account = await fetchAccountProfile(tokens.accessToken);
        return OneDriveSignInResult(tokens: tokens, account: account);
      }

      final err = (decoded['error'] as String? ?? '').trim();
      if (err == 'authorization_pending') {
        continue;
      }
      if (err == 'slow_down') {
        intervalSec = (intervalSec + 5).clamp(5, 60);
        continue;
      }
      if (err == 'authorization_declined') {
        throw const CloudSyncTransportException(
          '你已拒绝 OneDrive 授权请求',
          isAuthError: true,
        );
      }
      if (err == 'expired_token') {
        throw const CloudSyncTransportException(
          '设备验证码已过期，请重新获取',
          isAuthError: true,
        );
      }

      final desc = decoded['error_description']?.toString() ?? err;
      throw CloudSyncTransportException(
        'OneDrive 登录失败：$desc',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }

    if (epoch != _deviceCodeEpoch) {
      throw const CloudSyncTransportException('已取消 OneDrive 登录');
    }
    throw const CloudSyncTransportException('设备验证码已过期，请重新获取');
  }

  /// Fetches the signed-in Microsoft account profile and OneDrive quota summary.
  Future<CloudAccountInfo> fetchAccountProfile(String accessToken) async {
    String displayName = 'OneDrive';
    String email = '';
    String accountId = '';
    String storageSummary = '';

    try {
      final meResp = await _client.get(
        Uri.parse('$_graphBase/me?\$select=id,displayName,mail,userPrincipalName'),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 15));

      if (meResp.statusCode >= 200 && meResp.statusCode < 300) {
        final me = _decodeJsonMap(meResp.bodyBytes);
        displayName = (me['displayName'] as String? ?? '').trim();
        email = ((me['mail'] as String?) ??
                (me['userPrincipalName'] as String?) ??
                '')
            .trim();
        accountId = (me['id'] as String? ?? '').trim();
      }
    } catch (_) {
      // Fallback to /me/drive owner info below.
    }

    try {
      final driveResp = await _client.get(
        Uri.parse('$_graphBase/me/drive?\$select=id,owner,quota'),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 15));

      if (driveResp.statusCode >= 200 && driveResp.statusCode < 300) {
        final drive = _decodeJsonMap(driveResp.bodyBytes);
        if (displayName.isEmpty || displayName == 'OneDrive') {
          final owner = drive['owner'];
          if (owner is Map && owner['user'] is Map) {
            final user = owner['user'] as Map;
            final ownerName = (user['displayName'] as String? ?? '').trim();
            if (ownerName.isNotEmpty) displayName = ownerName;
            if (accountId.isEmpty) {
              accountId = (user['id'] as String? ?? '').trim();
            }
          }
        }
        if (accountId.isEmpty) {
          accountId = (drive['id'] as String? ?? '').trim();
        }
        final quota = drive['quota'];
        if (quota is Map) {
          final used = (quota['used'] as num?)?.toInt();
          final total = (quota['total'] as num?)?.toInt();
          if (used != null && total != null && total > 0) {
            storageSummary =
                '${_formatBytes(used)} / ${_formatBytes(total)}';
          }
        }
      }
    } catch (_) {}

    if (displayName.isEmpty) {
      displayName = email.isNotEmpty ? email : 'OneDrive';
    }

    return CloudAccountInfo(
      displayName: displayName,
      email: email,
      accountId: accountId,
      storageSummary: storageSummary,
    );
  }

  Future<OneDriveTokenSet> _exchangeAuthCode({
    required String clientId,
    required String code,
    required String redirectUri,
    required String codeVerifier,
  }) async {
    final resp = await _postForm(
      Uri.parse('$_authorityBase/token'),
      {
        'client_id': clientId,
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirectUri,
        'code_verifier': codeVerifier,
        'scope': scopes.join(' '),
      },
    );
    final decoded = _decodeJsonMap(resp.bodyBytes);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final desc = decoded['error_description']?.toString() ??
          decoded['error']?.toString() ??
          'HTTP ${resp.statusCode}';
      throw CloudSyncTransportException(
        '换取 OneDrive 访问令牌失败：$desc',
        statusCode: resp.statusCode,
        isAuthError: true,
      );
    }
    return _parseTokenResponse(decoded);
  }

  OneDriveTokenSet _parseTokenResponse(
    Map<String, dynamic> decoded, {
    String fallbackRefreshToken = '',
  }) {
    final accessToken = (decoded['access_token'] as String? ?? '').trim();
    final refreshToken = (decoded['refresh_token'] as String? ?? '').trim();
    final expiresIn = (decoded['expires_in'] as num?)?.toInt() ?? 3600;
    final scope = (decoded['scope'] as String? ?? '').trim();

    if (accessToken.isEmpty) {
      throw const CloudSyncTransportException(
        '微软认证服务未返回有效 access_token',
        isAuthError: true,
      );
    }

    return OneDriveTokenSet(
      accessToken: accessToken,
      refreshToken:
          refreshToken.isNotEmpty ? refreshToken : fallbackRefreshToken,
      expiresAt: clock().add(Duration(seconds: expiresIn)),
      scope: scope,
    );
  }

  Future<http.Response> _postForm(
    Uri uri,
    Map<String, String> fields,
  ) async {
    try {
      return await _client
          .post(
            uri,
            headers: const {
              'Content-Type': 'application/x-www-form-urlencoded',
              'Accept': 'application/json',
            },
            body: fields,
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const CloudSyncTransportException('连接微软登录服务超时，请检查网络');
    } catch (e) {
      throw CloudSyncTransportException(
        '请求微软登录服务失败：${CloudSyncTransport.redactError(e)}',
      );
    }
  }

  static Map<String, dynamic> _decodeJsonMap(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return const <String, dynamic>{};
  }

  static String _formatBytes(int bytes) {
    const kb = 1024.0;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  static String _sanitizeMicrosoftVerificationUri(String raw) {
    const fallback = 'https://microsoft.com/devicelogin';
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      return fallback;
    }
    final host = uri.host.toLowerCase();
    final allowed = host == 'microsoft.com' ||
        host.endsWith('.microsoft.com') ||
        host == 'microsoftonline.com' ||
        host.endsWith('.microsoftonline.com') ||
        host == 'live.com' ||
        host.endsWith('.live.com');
    return allowed ? uri.toString() : fallback;
  }

  static String _buildCallbackHtml({
    required bool success,
    required String title,
    required String subtitle,
  }) {
    const escape = HtmlEscape();
    final safeTitle = escape.convert(title);
    final safeSubtitle = escape.convert(subtitle);
    final accent = success ? '#5E7C63' : '#B84A39';
    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>DearFriend · $safeTitle</title>
<style>
  body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; background:#F6F3EC; color:#23211E; display:flex; align-items:center; justify-content:center; min-height:100vh; }
  .card { background:#FFFFFF; border:1px solid #E6E0D4; border-radius:16px; padding:28px 32px; max-width:420px; box-shadow:0 10px 30px rgba(35,33,30,0.06); text-align:center; }
  h1 { margin:0 0 10px; font-size:20px; color:$accent; }
  p { margin:0; font-size:14px; line-height:1.6; color:#5A554E; }
</style>
</head>
<body>
  <div class="card">
    <h1>$safeTitle</h1>
    <p>$safeSubtitle</p>
  </div>
</body>
</html>''';
  }
}
