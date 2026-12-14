import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_info.dart';
import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../services/app_update_service.dart';
import 'clade_ui.dart';

/// Opens an external HTTPS URL, falling back to copying it to clipboard with a
/// toast if the host OS cannot launch a browser.
Future<void> openExternalUpdateUrl(
  BuildContext context,
  String url, {
  Future<bool> Function(String url)? urlLauncher,
}) async {
  final launcher = urlLauncher ?? AppUpdateService.openExternalUrl;
  final opened = await launcher(url);
  if (opened || !context.mounted) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return;
  showCladeToast(context, context.l10n.openLinkFailToast);
}

/// Presents DearFriend's Clade-styled update available modal with release notes
/// and a direct button to open the GitHub Releases page.
Future<void> showUpdateAvailableModal(
  BuildContext context, {
  required String currentVersionDisplay,
  required UpdateCheckResult result,
  Future<bool> Function(String url)? urlLauncher,
}) async {
  final l10n = context.l10n;
  final notes = (result.releaseNotes != null &&
          result.releaseNotes!.trim().isNotEmpty)
      ? result.releaseNotes!.trim()
      : l10n.updateModalDefaultNotes;

  await showCladeModal<void>(
    context: context,
    title: l10n.updateModalTitle(result.displayLatestVersion),
    subtitle: l10n.updateModalSub(
      currentVersionDisplay,
      result.displayLatestVersion,
    ),
    maxWidth: 480,
    bodyBuilder: (ctx) {
      final warm = ctx.warm;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(
          child: SelectableText(
            notes,
            style: TextStyle(
              color: warm.body,
              fontSize: 13.5,
              height: 1.55,
            ),
          ),
        ),
      );
    },
    actionsBuilder: (ctx) => [
      TextButton(
        onPressed: () => Navigator.pop(ctx),
        child: Text(ctx.l10n.close),
      ),
      FilledButton.icon(
        onPressed: () {
          Navigator.pop(ctx);
          unawaited(
            openExternalUpdateUrl(
              context,
              result.releaseUrl,
              urlLauncher: urlLauncher,
            ),
          );
        },
        icon: const Icon(Icons.open_in_new_rounded, size: 15),
        label: Text(ctx.l10n.goToDownload),
      ),
    ],
  );
}

/// Settings About workspace block:
/// 1. App identity & version card with "Check updates" action.
/// 2. Warm amber GitHub Star callout banner with dismiss control.
/// 3. Repository URL & Releases card for direct access and copying.
class AboutSection extends StatefulWidget {
  const AboutSection({
    super.key,
    this.isCompact = false,
    this.updateService,
    this.versionLoader,
    this.urlLauncher,
  });

  final bool isCompact;
  final AppUpdateService? updateService;
  final Future<AppVersionInfo> Function()? versionLoader;
  final Future<bool> Function(String url)? urlLauncher;

  @override
  State<AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<AboutSection> {
  AppUpdateService? _localUpdateService;
  bool _ownsLocalUpdateService = false;

  AppVersionInfo _localVersionInfo = AppInfo.fallback;
  bool _localCheckingUpdate = false;
  UpdateCheckResult? _localLatestUpdate;
  bool _starBannerDismissed = false;
  bool _versionInitStarted = false;

  bool get _hasExplicitOverrides =>
      widget.updateService != null || widget.versionLoader != null;

  AppState? _maybeAppState(BuildContext context, {required bool listen}) {
    if (_hasExplicitOverrides) return null;
    try {
      return Provider.of<AppState>(context, listen: listen);
    } on ProviderNotFoundException {
      return null;
    }
  }

  AppUpdateService _ensureLocalUpdateService() {
    final existing = _localUpdateService;
    if (existing != null) return existing;
    final injected = widget.updateService;
    if (injected != null) {
      _localUpdateService = injected;
      _ownsLocalUpdateService = false;
      return injected;
    }
    final created = AppUpdateService();
    _localUpdateService = created;
    _ownsLocalUpdateService = true;
    return created;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_versionInitStarted) return;
    _versionInitStarted = true;
    final appState = _maybeAppState(context, listen: false);
    if (appState != null) {
      unawaited(appState.ensureAppVersionLoaded());
    } else {
      unawaited(_loadLocalVersion());
    }
  }

  @override
  void dispose() {
    if (_ownsLocalUpdateService) {
      _localUpdateService?.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLocalVersion() async {
    final loader = widget.versionLoader ?? AppInfo.loadVersion;
    final info = await loader();
    if (!mounted) return;
    setState(() => _localVersionInfo = info);
  }

  Future<void> _openUrl(String url) async {
    await openExternalUpdateUrl(context, url, urlLauncher: widget.urlLauncher);
  }

  Future<void> _copyRepoUrl() async {
    await Clipboard.setData(const ClipboardData(text: AppInfo.repoUrl));
    if (!mounted) return;
    showCladeToast(context, context.l10n.copiedToClipboard);
  }

  Future<void> _checkForUpdates() async {
    final appState = _maybeAppState(context, listen: false);
    if (appState != null) {
      if (appState.isCheckingUpdate) return;
      try {
        final result = await appState.checkForUpdates(silent: false);
        if (!mounted || result == null) return;
        if (result.hasUpdate) {
          appState.markUpdatePrompted(result);
          await _showUpdateModal(result, appState.appVersion.displayVersion);
        } else {
          showCladeToast(
            context,
            context.l10n.alreadyLatestToast(appState.appVersion.displayVersion),
          );
        }
      } catch (_) {
        if (!mounted) return;
        showCladeToast(
          context,
          context.l10n.checkUpdateFailToast,
          isError: true,
        );
      }
      return;
    }

    if (_localCheckingUpdate) return;
    setState(() => _localCheckingUpdate = true);

    try {
      final result = await _ensureLocalUpdateService().checkForUpdate(
        currentVersion: _localVersionInfo.version,
      );
      if (!mounted) return;
      setState(() {
        _localCheckingUpdate = false;
        _localLatestUpdate = result;
      });

      if (result.hasUpdate) {
        await _showUpdateModal(result, _localVersionInfo.displayVersion);
      } else {
        showCladeToast(
          context,
          context.l10n.alreadyLatestToast(_localVersionInfo.displayVersion),
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _localCheckingUpdate = false);
      showCladeToast(
        context,
        context.l10n.checkUpdateFailToast,
        isError: true,
      );
    }
  }

  Future<void> _showUpdateModal(
    UpdateCheckResult result,
    String currentVersionDisplay,
  ) async {
    await showUpdateAvailableModal(
      context,
      currentVersionDisplay: currentVersionDisplay,
      result: result,
      urlLauncher: widget.urlLauncher,
    );
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final appState = _maybeAppState(context, listen: true);
    final versionInfo = appState?.appVersion ?? _localVersionInfo;
    final checkingUpdate = appState?.isCheckingUpdate ?? _localCheckingUpdate;
    final latestUpdate = appState?.latestUpdate ?? _localLatestUpdate;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. App identity & version card
        _AboutVersionCard(
          versionDisplay: versionInfo.displayVersion,
          checkingUpdate: checkingUpdate,
          latestUpdate: latestUpdate,
          onCheckUpdate: _checkForUpdates,
          onTapUpdateBadge: latestUpdate != null && latestUpdate.hasUpdate
              ? () => _showUpdateModal(latestUpdate, versionInfo.displayVersion)
              : null,
        ),

        // 2. Warm amber GitHub Star banner (dismissible)
        AnimatedSize(
          duration: CladeMotion.base,
          curve: CladeMotion.editorial,
          alignment: Alignment.topCenter,
          child: _starBannerDismissed
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _GitHubStarBanner(
                    onStarTap: () => _openUrl(AppInfo.repoUrl),
                    onDismiss: () =>
                        setState(() => _starBannerDismissed = true),
                  ),
                ),
        ),

        const SizedBox(height: 12),

        // 3. Repository address & Releases card
        CladeSetCard(
          children: [
            CladeSetRow(
              leading: _GitHubIcon(size: 19, color: warm.primary),
              title: l10n.aboutRepoTitle,
              subtitle: AppInfo.repoUrl,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CladeCircleButton(
                    icon: Icons.copy_rounded,
                    size: 30,
                    iconSize: 14,
                    tooltip: l10n.copyRepoUrlTooltip,
                    onTap: _copyRepoUrl,
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.open_in_new_rounded,
                    size: 16,
                    color: warm.mutedSoft,
                  ),
                ],
              ),
              onTap: () => _openUrl(AppInfo.repoUrl),
            ),
            CladeSetRow(
              leading: Icon(
                Icons.new_releases_outlined,
                size: 19,
                color: warm.primary,
              ),
              title: l10n.aboutReleasesTitle,
              subtitle: l10n.aboutReleasesSub,
              trailing: Icon(
                Icons.open_in_new_rounded,
                size: 16,
                color: warm.mutedSoft,
              ),
              onTap: () => _openUrl(AppInfo.releasesUrl),
            ),
          ],
        ),
      ],
    );
  }
}

class _AboutVersionCard extends StatelessWidget {
  const _AboutVersionCard({
    required this.versionDisplay,
    required this.checkingUpdate,
    required this.latestUpdate,
    required this.onCheckUpdate,
    this.onTapUpdateBadge,
  });

  final String versionDisplay;
  final bool checkingUpdate;
  final UpdateCheckResult? latestUpdate;
  final VoidCallback onCheckUpdate;
  final VoidCallback? onTapUpdateBadge;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;

    final appIcon = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: warm.surfaceCard,
        borderRadius: BorderRadius.circular(CladeRadius.tile),
        border: Border.all(color: warm.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/icon/app_icon.png',
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Icon(
          Icons.auto_awesome_rounded,
          size: 22,
          color: warm.primary,
        ),
      ),
    );

    final identityBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          AppInfo.appName,
          style: TextStyle(
            color: warm.ink,
            fontSize: 16.5,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              l10n.aboutVersionLabel(versionDisplay),
              style: CladeFonts.mono(
                context,
                size: 12.5,
                color: warm.muted,
              ),
            ),
            if (latestUpdate != null && latestUpdate!.hasUpdate)
              CladePillBadge(
                label: l10n.updateAvailableBadge(
                  latestUpdate!.displayLatestVersion,
                ),
                accent: true,
                mono: true,
                onTap: onTapUpdateBadge,
              ),
          ],
        ),
      ],
    );

    final checkButton = OutlinedButton.icon(
      onPressed: checkingUpdate ? null : onCheckUpdate,
      icon: checkingUpdate
          ? SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: warm.primary,
              ),
            )
          : const Icon(Icons.refresh_rounded, size: 16),
      label: Text(checkingUpdate ? l10n.checkingUpdates : l10n.checkUpdates),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: warm.surfaceSoft,
        borderRadius: BorderRadius.circular(CladeRadius.card),
        border: Border.all(color: warm.hairline),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackVertically = constraints.maxWidth < 400;
          if (stackVertically) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    appIcon,
                    const SizedBox(width: 14),
                    Expanded(child: identityBlock),
                  ],
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: checkButton,
                ),
              ],
            );
          }

          return Row(
            children: [
              appIcon,
              const SizedBox(width: 14),
              Expanded(child: identityBlock),
              const SizedBox(width: 14),
              checkButton,
            ],
          );
        },
      ),
    );
  }
}

class _GitHubStarBanner extends StatelessWidget {
  const _GitHubStarBanner({
    required this.onStarTap,
    required this.onDismiss,
  });

  final VoidCallback onStarTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;

    final starButton = OutlinedButton.icon(
      onPressed: onStarTap,
      icon: _GitHubIcon(size: 16, color: warm.ink),
      label: Text(l10n.goStarOnGithub),
    );

    final dismissButton = _BannerDismissButton(
      tooltip: l10n.dismissStarBannerTooltip,
      onTap: onDismiss,
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      decoration: BoxDecoration(
        color: warm.warningWash,
        borderRadius: BorderRadius.circular(CladeRadius.card),
        border: Border.all(color: warm.amber.withValues(alpha: 0.34)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackVertically = constraints.maxWidth < 480;
          if (stackVertically) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.star_rounded,
                        size: 20,
                        color: warm.amber,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.githubStarPrompt,
                        style: TextStyle(
                          color: warm.bodyStrong,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.45,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    dismissButton,
                  ],
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(left: 30),
                  child: starButton,
                ),
              ],
            );
          }

          return Row(
            children: [
              Icon(Icons.star_rounded, size: 21, color: warm.amber),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l10n.githubStarPrompt,
                  style: TextStyle(
                    color: warm.bodyStrong,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    height: 1.45,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              starButton,
              const SizedBox(width: 6),
              dismissButton,
            ],
          );
        },
      ),
    );
  }
}

class _BannerDismissButton extends StatefulWidget {
  const _BannerDismissButton({
    required this.tooltip,
    required this.onTap,
  });

  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_BannerDismissButton> createState() => _BannerDismissButtonState();
}

class _BannerDismissButtonState extends State<_BannerDismissButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, hoverT, _) {
              final bg = warm.surfaceSoft.withValues(alpha: 0.7 * hoverT);
              final fg = Color.lerp(warm.muted, warm.ink, hoverT)!;
              return Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(CladeRadius.control),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.close_rounded, size: 16, color: fg),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Crisp vector GitHub mark rendered via [CustomPainter] with zero extra assets.
class _GitHubIcon extends StatelessWidget {
  const _GitHubIcon({
    this.size = 16,
    this.color,
  });

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? IconTheme.of(context).color ?? context.warm.ink;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _GitHubMarkPainter(effectiveColor),
      ),
    );
  }
}

class _GitHubMarkPainter extends CustomPainter {
  const _GitHubMarkPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Official GitHub Octocat mark on a 24x24 viewBox.
    final scaleX = size.width / 24.0;
    final scaleY = size.height / 24.0;
    canvas.save();
    canvas.scale(scaleX, scaleY);

    final path = Path()
      ..moveTo(12, 1.5)
      ..cubicTo(6.2, 1.5, 1.5, 6.2, 1.5, 12.0)
      ..cubicTo(1.5, 16.64, 4.51, 20.57, 8.68, 21.96)
      ..cubicTo(9.2, 22.06, 9.4, 21.73, 9.4, 21.46)
      ..cubicTo(9.4, 21.21, 9.39, 20.38, 9.39, 19.5)
      ..cubicTo(6.47, 20.13, 5.85, 18.26, 5.85, 18.26)
      ..cubicTo(5.37, 17.05, 4.68, 16.73, 4.68, 16.73)
      ..cubicTo(3.73, 16.08, 4.75, 16.09, 4.75, 16.09)
      ..cubicTo(5.81, 16.16, 6.36, 17.18, 6.36, 17.18)
      ..cubicTo(7.3, 18.79, 8.83, 18.32, 9.43, 18.06)
      ..cubicTo(9.52, 17.38, 9.79, 16.92, 10.1, 16.66)
      ..cubicTo(7.76, 16.39, 5.31, 15.49, 5.31, 11.46)
      ..cubicTo(5.31, 10.31, 5.72, 9.37, 6.4, 8.64)
      ..cubicTo(6.29, 8.37, 5.93, 7.29, 6.5, 5.83)
      ..cubicTo(6.5, 5.83, 7.38, 5.55, 9.39, 6.91)
      ..cubicTo(10.23, 6.68, 11.13, 6.56, 12.02, 6.56)
      ..cubicTo(12.91, 6.56, 13.81, 6.68, 14.65, 6.91)
      ..cubicTo(16.66, 5.55, 17.54, 5.83, 17.54, 5.83)
      ..cubicTo(18.11, 7.29, 17.75, 8.37, 17.64, 8.64)
      ..cubicTo(18.32, 9.37, 18.73, 10.31, 18.73, 11.46)
      ..cubicTo(18.73, 15.5, 16.27, 16.39, 13.93, 16.65)
      ..cubicTo(14.31, 16.98, 14.64, 17.62, 14.64, 18.61)
      ..cubicTo(14.64, 20.03, 14.63, 21.17, 14.63, 21.46)
      ..cubicTo(14.63, 21.74, 14.82, 22.07, 15.35, 21.96)
      ..cubicTo(19.51, 20.57, 22.5, 16.64, 22.5, 12.0)
      ..cubicTo(22.5, 6.2, 17.8, 1.5, 12, 1.5)
      ..close();

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GitHubMarkPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
