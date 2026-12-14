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
/// HTTPS links safely across Windows, macOS, Android, and iOS.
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
  ///
  /// Falls back to GitHub's public web release endpoint when the unauthenticated
  /// REST API hits IP rate limits (HTTP 403/429), 5xx errors, or transient
  /// non-timeout connection failures.
  Future<UpdateCheckResult> checkForUpdate({
    required String currentVersion,
  }) async {
    final uri = Uri.parse(AppInfo.latestReleaseApiUrl);
    http.Response? response;
    Object? apiError;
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
      apiError = e;
    }

    if (response == null) {
      return _checkViaWebFallback(
        currentVersion: currentVersion,
        primaryError: UpdateCheckException(apiError.toString()),
      );
    }

    // 404 simply means the repository has no published releases yet.
    if (response.statusCode == 404) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        hasUpdate: false,
        releaseUrl: AppInfo.releasesUrl,
      );
    }

    if (response.statusCode == 403 ||
        response.statusCode == 429 ||
        response.statusCode >= 500) {
      return _checkViaWebFallback(
        currentVersion: currentVersion,
        primaryError: UpdateCheckException('HTTP ${response.statusCode}'),
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw UpdateCheckException('HTTP ${response.statusCode}');
    }

    final Object? decoded;
    try {
      final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);
      decoded = jsonDecode(bodyText);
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

    return _buildResult(
      currentVersion: currentVersion,
      rawTag: rawTag,
      releaseUrl: safeReleaseUrl,
      releaseNotes: (rawBody != null && rawBody.isNotEmpty) ? rawBody : null,
    );
  }

  /// Fallback update check via `github.com/<owner>/<repo>/releases/latest`,
  /// which does not consume `api.github.com`'s 60 req/hr unauthenticated quota.
  Future<UpdateCheckResult> _checkViaWebFallback({
    required String currentVersion,
    required UpdateCheckException primaryError,
  }) async {
    final latestWebUri = Uri.parse(AppInfo.latestReleaseWebUrl);
    final request = http.Request('GET', latestWebUri)
      ..followRedirects = false
      ..headers['Accept'] = 'application/json'
      ..headers['User-Agent'] = '${AppInfo.appName}/$currentVersion';

    late final http.Response response;
    try {
      final streamed = await _client.send(request).timeout(timeout);
      response = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      throw primaryError;
    } catch (_) {
      throw primaryError;
    }

    if (response.statusCode == 404) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        hasUpdate: false,
        releaseUrl: AppInfo.releasesUrl,
      );
    }

    String? rawTag;
    String safeReleaseUrl = AppInfo.releasesUrl;

    if (response.statusCode >= 300 && response.statusCode < 400) {
      final location =
          _headerIgnoreCase(response.headers, 'location')?.trim() ?? '';
      if (location.isEmpty) {
        throw primaryError;
      }
      final resolved = latestWebUri.resolve(location);
      if (resolved.scheme != 'https' ||
          resolved.host.toLowerCase() != 'github.com') {
        throw primaryError;
      }

      final extractedTag = _extractReleaseTagFromUri(resolved);
      if (extractedTag == null) {
        if (_isReleasesIndexUri(resolved)) {
          return UpdateCheckResult(
            currentVersion: currentVersion,
            hasUpdate: false,
            releaseUrl: AppInfo.releasesUrl,
          );
        }
        throw primaryError;
      }
      rawTag = extractedTag;
      safeReleaseUrl = Uri(
        scheme: resolved.scheme,
        host: resolved.host,
        pathSegments: resolved.pathSegments,
      ).toString();
    } else if (response.statusCode >= 200 && response.statusCode < 300) {
      final Object? decoded;
      try {
        final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);
        decoded = jsonDecode(bodyText);
      } catch (_) {
        throw primaryError;
      }
      if (decoded is! Map<String, dynamic>) {
        throw primaryError;
      }
      final parsedTag = (decoded['tag_name'] as String?)?.trim() ?? '';
      if (parsedTag.isEmpty) {
        return UpdateCheckResult(
          currentVersion: currentVersion,
          hasUpdate: false,
          releaseUrl: AppInfo.releasesUrl,
        );
      }
      rawTag = parsedTag;
      safeReleaseUrl = _resolveWebReleaseUrl(
        decoded: decoded,
        tag: parsedTag,
        baseUri: latestWebUri,
      );
    } else {
      throw primaryError;
    }

    final initialResult = _buildResult(
      currentVersion: currentVersion,
      rawTag: rawTag,
      releaseUrl: safeReleaseUrl,
      releaseNotes: null,
    );

    if (!initialResult.hasUpdate) {
      return initialResult;
    }

    final atomNotes = await _fetchReleaseNotesFromAtom(
      tag: rawTag,
      currentVersion: currentVersion,
    );
    if (atomNotes == null) {
      return initialResult;
    }

    return UpdateCheckResult(
      currentVersion: initialResult.currentVersion,
      hasUpdate: initialResult.hasUpdate,
      latestVersion: initialResult.latestVersion,
      releaseTag: initialResult.releaseTag,
      releaseUrl: initialResult.releaseUrl,
      releaseNotes: atomNotes,
    );
  }

  UpdateCheckResult _buildResult({
    required String currentVersion,
    required String rawTag,
    required String releaseUrl,
    required String? releaseNotes,
  }) {
    final parsedLatest = _parseSemVer(rawTag);
    final hasUpdate =
        parsedLatest != null && compareVersions(rawTag, currentVersion) > 0;

    return UpdateCheckResult(
      currentVersion: currentVersion,
      hasUpdate: hasUpdate,
      latestVersion: parsedLatest?.normalized,
      releaseTag: rawTag.isNotEmpty ? rawTag : null,
      releaseUrl: releaseUrl,
      releaseNotes: releaseNotes,
    );
  }

  /// Best-effort fetch of plain-text release notes from GitHub's public Atom
  /// feed when the REST API was rate-limited. Never throws.
  Future<String?> _fetchReleaseNotesFromAtom({
    required String tag,
    required String currentVersion,
  }) async {
    try {
      final atomUri = Uri.parse(AppInfo.releasesAtomUrl);
      final atomTimeout = timeout < const Duration(seconds: 5)
          ? timeout
          : const Duration(seconds: 5);
      final response = await _client
          .get(
            atomUri,
            headers: <String, String>{
              'Accept': 'application/atom+xml, application/xml, text/xml',
              'User-Agent': '${AppInfo.appName}/$currentVersion',
            },
          )
          .timeout(atomTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final xml = utf8.decode(response.bodyBytes, allowMalformed: true);
      return extractReleaseNotesFromAtom(xml, tag: tag);
    } catch (_) {
      return null;
    }
  }

  static String? _headerIgnoreCase(Map<String, String> headers, String name) {
    final direct = headers[name];
    if (direct != null) return direct;
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) {
        return entry.value;
      }
    }
    return null;
  }

  static String _resolveWebReleaseUrl({
    required Map<String, dynamic> decoded,
    required String tag,
    required Uri baseUri,
  }) {
    final rawHtmlUrl = (decoded['html_url'] as String?)?.trim() ?? '';
    final parsedHtmlUri = Uri.tryParse(rawHtmlUrl);
    if (parsedHtmlUri != null &&
        parsedHtmlUri.scheme == 'https' &&
        parsedHtmlUri.host.isNotEmpty) {
      return parsedHtmlUri.toString();
    }

    final rawUpdateUrl = (decoded['update_url'] as String?)?.trim() ?? '';
    if (rawUpdateUrl.isNotEmpty) {
      final resolved = baseUri.resolve(rawUpdateUrl);
      if (resolved.scheme == 'https' &&
          resolved.host.toLowerCase() == 'github.com') {
        return resolved.toString();
      }
    }

    return '${AppInfo.releasesUrl}/tag/${Uri.encodeComponent(tag)}';
  }

  static String? _extractReleaseTagFromUri(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final releasesIdx = segments.indexOf('releases');
    if (releasesIdx < 0 || releasesIdx + 2 >= segments.length) {
      return null;
    }
    if (segments[releasesIdx + 1] != 'tag') {
      return null;
    }
    final tag = segments.sublist(releasesIdx + 2).join('/').trim();
    return tag.isEmpty ? null : tag;
  }

  static bool _isReleasesIndexUri(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    return segments.length >= 3 && segments.last == 'releases';
  }

  /// Extracts readable plain-text release notes for [tag] from a GitHub
  /// `releases.atom` feed.
  static String? extractReleaseNotesFromAtom(
    String atomXml, {
    required String tag,
  }) {
    final targetTag = tag.trim();
    if (targetTag.isEmpty) return null;

    final entryRegex = RegExp(
      r'<entry\b[^>]*>(.*?)</entry>',
      caseSensitive: false,
      dotAll: true,
    );
    final linkHrefRegex = RegExp(
      r'<link\b[^>]*\bhref="([^"]+)"',
      caseSensitive: false,
    );
    final idRegex = RegExp(
      r'<id\b[^>]*>(.*?)</id>',
      caseSensitive: false,
      dotAll: true,
    );
    final contentRegex = RegExp(
      r'<content\b[^>]*>(.*?)</content>',
      caseSensitive: false,
      dotAll: true,
    );

    for (final match in entryRegex.allMatches(atomXml)) {
      final entry = match.group(1) ?? '';
      var matchedTag = false;

      for (final linkMatch in linkHrefRegex.allMatches(entry)) {
        final href = _unescapeXmlEntities(linkMatch.group(1) ?? '').trim();
        final uri = Uri.tryParse(href);
        if (uri != null && _extractReleaseTagFromUri(uri) == targetTag) {
          matchedTag = true;
          break;
        }
      }

      if (!matchedTag) {
        final idMatch = idRegex.firstMatch(entry);
        final idText = _unescapeXmlEntities(idMatch?.group(1) ?? '').trim();
        if (idText.endsWith('/$targetTag')) {
          matchedTag = true;
        }
      }

      if (!matchedTag) continue;

      final contentMatch = contentRegex.firstMatch(entry);
      final rawContent = contentMatch?.group(1);
      if (rawContent == null || rawContent.trim().isEmpty) return null;

      final decodedHtml = _unescapeXmlEntities(rawContent);
      final plainText = _htmlToPlainText(decodedHtml);
      return plainText.isEmpty ? null : plainText;
    }

    return null;
  }

  static String _unescapeXmlEntities(String input) {
    return input.replaceAllMapped(
      RegExp(r'&(?:lt|gt|quot|apos|#39|amp);'),
      (m) => switch (m.group(0)) {
        '&lt;' => '<',
        '&gt;' => '>',
        '&quot;' => '"',
        '&apos;' || '&#39;' => "'",
        '&amp;' => '&',
        _ => m.group(0)!,
      },
    );
  }

  static String _htmlToPlainText(String html) {
    var text = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    text = text.replaceAll(RegExp(r'>[ \t]*\n+[ \t]*<'), '><');
    text = text.replaceAll(
      RegExp(r'<(?:ul|ol)\b[^>]*>', caseSensitive: false),
      '\n',
    );
    text = text.replaceAll(
      RegExp(r'<li\b[^>]*>', caseSensitive: false),
      '- ',
    );
    text = text.replaceAll(
      RegExp(r'</li>', caseSensitive: false),
      '\n',
    );
    text = text.replaceAll(
      RegExp(r'<(?:br|hr)\b[^>]*/?>', caseSensitive: false),
      '\n',
    );
    text = text.replaceAll(
      RegExp(
        r'</(?:p|div|h[1-6]|ul|ol|blockquote|pre|tr)>',
        caseSensitive: false,
      ),
      '\n\n',
    );
    text = text.replaceAll(RegExp(r'<[^>]+>'), '');
    text = text.replaceAllMapped(
      RegExp(r'&(?:#x([0-9a-fA-F]+)|#(\d+)|(amp|lt|gt|quot|apos|nbsp));'),
      (m) {
        final hex = m.group(1);
        if (hex != null) {
          final code = int.tryParse(hex, radix: 16);
          if (code != null && code > 0 && code <= 0x10FFFF) {
            return String.fromCharCode(code);
          }
        }
        final dec = m.group(2);
        if (dec != null) {
          final code = int.tryParse(dec);
          if (code != null && code > 0 && code <= 0x10FFFF) {
            return String.fromCharCode(code);
          }
        }
        return switch (m.group(3)) {
          'amp' => '&',
          'lt' => '<',
          'gt' => '>',
          'quot' => '"',
          'apos' => "'",
          'nbsp' => ' ',
          _ => m.group(0)!,
        };
      },
    );

    final lines = text
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .toList();

    final buffer = StringBuffer();
    var previousBlank = true;
    for (final line in lines) {
      if (line.isEmpty) {
        if (!previousBlank) {
          buffer.writeln();
          previousBlank = true;
        }
      } else {
        buffer.writeln(line);
        previousBlank = false;
      }
    }
    return buffer.toString().trim();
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
