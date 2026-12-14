import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../app/app_info.dart';

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);

  final String message;

  @override
  String toString() => message;
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.hasUpdate,
    required this.releaseUrl,
    this.latestVersion,
    this.releaseTag,
    this.releaseNotes,
  });

  final String currentVersion;
  final bool hasUpdate;
  final String releaseUrl;
  final String? latestVersion;
  final String? releaseTag;
  final String? releaseNotes;

  String get displayLatestVersion {
    final raw = (latestVersion ?? releaseTag ?? '').trim();
    if (raw.isEmpty) return '';
    return raw.startsWith('v') || raw.startsWith('V') ? raw : 'v$raw';
  }
}

/// Checks GitHub Releases for newer DearFriend versions and launches external
/// HTTPS links safely across Windows, macOS, and Android.
class AppUpdateService {
  AppUpdateService({
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  /// Parses a semantic version like `1.2.1`, `v1.2.1+5`, or `v1.3.0-beta.1`.
  /// Returns `null` for non-semver tags such as `build-20261214-1200`.
  static _SemVer? _parseSemVer(String raw) {
    final cleaned = raw.trim().split('+').first.trim();
    final match = RegExp(
      r'^[vV]?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?$',
    ).firstMatch(cleaned);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3) ?? '0');
    if (major == null || minor == null || patch == null) return null;
    final prerelease = match.group(4)?.trim();
    return _SemVer(
      major: major,
      minor: minor,
      patch: patch,
      prerelease: (prerelease != null && prerelease.isNotEmpty)
          ? prerelease
          : null,
    );
  }

  /// Compares two semantic version strings.
  ///
  /// Returns negative if [a] < [b], `0` if equal (or if either cannot be parsed
  /// as semver), and positive if [a] > [b].
  static int compareVersions(String a, String b) {
    final va = _parseSemVer(a);
    final vb = _parseSemVer(b);
    if (va == null || vb == null) return 0;

    if (va.major != vb.major) return va.major.compareTo(vb.major);
    if (va.minor != vb.minor) return va.minor.compareTo(vb.minor);
    if (va.patch != vb.patch) return va.patch.compareTo(vb.patch);

    // Stable release ranks higher than a prerelease of the same core version.
    if (va.prerelease == null && vb.prerelease == null) return 0;
    if (va.prerelease == null) return 1;
    if (vb.prerelease == null) return -1;

    final aParts = va.prerelease!.split('.');
    final bParts = vb.prerelease!.split('.');
    final len = aParts.length > bParts.length ? aParts.length : bParts.length;
    for (var i = 0; i < len; i++) {
      if (i >= aParts.length) return -1;
      if (i >= bParts.length) return 1;
      final aInt = int.tryParse(aParts[i]);
      final bInt = int.tryParse(bParts[i]);
      final cmp = (aInt != null && bInt != null)
          ? aInt.compareTo(bInt)
          : aParts[i].compareTo(bParts[i]);
      if (cmp != 0) return cmp;
    }
    return 0;
  }

  /// Queries GitHub's latest release endpoint for [AppInfo.repoOwner]/[AppInfo.repoName].
  Future<UpdateCheckResult> checkForUpdate({
    required String currentVersion,
  }) async {
    final uri = Uri.parse(AppInfo.latestReleaseApiUrl);
    late final http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: <String, String>{
              'Accept': 'application/vnd.github+json',
              'User-Agent': '${AppInfo.appName}/$currentVersion',
            },
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const UpdateCheckException('Request timed out');
    } catch (e) {
      throw UpdateCheckException(e.toString());
    }

    // 404 simply means the repository has no published releases yet.
    if (response.statusCode == 404) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        hasUpdate: false,
        releaseUrl: AppInfo.releasesUrl,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw UpdateCheckException('HTTP ${response.statusCode}');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw const UpdateCheckException('Invalid response format');
    }

    if (decoded is! Map<String, dynamic>) {
      throw const UpdateCheckException('Invalid response format');
    }

    final rawTag = (decoded['tag_name'] as String?)?.trim() ?? '';
    final rawHtmlUrl = (decoded['html_url'] as String?)?.trim() ?? '';
    final rawBody = (decoded['body'] as String?)?.trim();

    final parsedHtmlUri = Uri.tryParse(rawHtmlUrl);
    final safeReleaseUrl = (parsedHtmlUri != null &&
            parsedHtmlUri.scheme == 'https' &&
            parsedHtmlUri.host.isNotEmpty)
        ? parsedHtmlUri.toString()
        : AppInfo.releasesUrl;

    final parsedLatest = _parseSemVer(rawTag);
    final hasUpdate = parsedLatest != null &&
        compareVersions(rawTag, currentVersion) > 0;

    return UpdateCheckResult(
      currentVersion: currentVersion,
      hasUpdate: hasUpdate,
      latestVersion: parsedLatest?.normalized,
      releaseTag: rawTag.isNotEmpty ? rawTag : null,
      releaseUrl: safeReleaseUrl,
      releaseNotes: (rawBody != null && rawBody.isNotEmpty) ? rawBody : null,
    );
  }

  /// Opens an HTTPS URL in the host OS's external browser.
  static Future<bool> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return false;
    }
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}

class _SemVer {
  const _SemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease,
  });

  final int major;
  final int minor;
  final int patch;
  final String? prerelease;

  String get normalized => prerelease == null
      ? '$major.$minor.$patch'
      : '$major.$minor.$patch-$prerelease';
}
