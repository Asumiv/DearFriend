import 'package:package_info_plus/package_info_plus.dart';

/// Resolved runtime version details for DearFriend.
class AppVersionInfo {
  const AppVersionInfo({
    required this.version,
    required this.buildNumber,
  });

  final String version;
  final String buildNumber;

  /// Human-facing version string prefixed with `v` (e.g. `v1.2.1`).
  String get displayVersion =>
      version.startsWith('v') || version.startsWith('V')
          ? version
          : 'v$version';
}

/// Central metadata for DearFriend's About section and release checks.
abstract final class AppInfo {
  static const String appName = 'DearFriend';
  static const String fallbackVersion = '1.5.5';
  static const String fallbackBuildNumber = '12';

  static const String repoOwner = 'Asumiv';
  static const String repoName = 'DearFriend';
  static const String repoUrl = 'https://github.com/$repoOwner/$repoName';
  static const String releasesUrl = '$repoUrl/releases';
  static const String latestReleaseWebUrl = '$releasesUrl/latest';
  static const String releasesAtomUrl = '$releasesUrl.atom';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  static const AppVersionInfo fallback = AppVersionInfo(
    version: fallbackVersion,
    buildNumber: fallbackBuildNumber,
  );

  /// Loads compiled version metadata from the host platform, falling back
  /// gracefully to [fallback] in widget tests or unsupported environments.
  static Future<AppVersionInfo> loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final ver = info.version.trim();
      final build = info.buildNumber.trim();
      return AppVersionInfo(
        version: ver.isNotEmpty ? ver : fallbackVersion,
        buildNumber: build.isNotEmpty ? build : fallbackBuildNumber,
      );
    } catch (_) {
      return fallback;
    }
  }
}
