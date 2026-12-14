import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_l10n.dart';
import '../app/theme.dart';

/// Bridges custom frameless desktop title bars with native Windows/macOS window
/// controls via a lightweight `MethodChannel` without external plugin bloat.
class DesktopWindowService {
  DesktopWindowService._() {
    _ensureHandlerRegistered();
    if (isCustomTitleBarSupported) {
      unawaited(syncMaximizedState());
    }
  }

  static final DesktopWindowService instance = DesktopWindowService._();

  static const MethodChannel _channel = MethodChannel('dear_friend/window');

  final ValueNotifier<bool> isMaximized = ValueNotifier<bool>(false);
  bool _handlerRegistered = false;

  void _ensureHandlerRegistered() {
    if (_handlerRegistered || !isCustomTitleBarSupported) return;
    try {
      _channel.setMethodCallHandler(_handleNativeCall);
      _handlerRegistered = true;
    } catch (_) {
      // Safe no-op in pure unit tests without a Flutter binding.
    }
  }

  static bool get isWindowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static bool get isMacOSDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static bool get isCustomTitleBarSupported =>
      isWindowsDesktop || isMacOSDesktop;

  static bool get isSystemTraySupported =>
      isWindowsDesktop || isMacOSDesktop;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onWindowStateChanged' && call.arguments is bool) {
      isMaximized.value = call.arguments as bool;
    }
    return null;
  }

  Future<void> syncMaximizedState() async {
    if (!isCustomTitleBarSupported) return;
    _ensureHandlerRegistered();
    try {
      final res = await _channel.invokeMethod<bool>('isMaximized');
      if (res != null) {
        isMaximized.value = res;
      }
    } catch (_) {
      // Safe no-op in unit/widget tests or unsupported environments.
    }
  }

  Future<void> startDrag() async {
    if (!isCustomTitleBarSupported) return;
    try {
      await _channel.invokeMethod<void>('startDrag');
    } catch (_) {}
  }

  Future<void> minimize() async {
    if (!isCustomTitleBarSupported) return;
    try {
      await _channel.invokeMethod<void>('minimize');
    } catch (_) {}
  }

  Future<void> toggleMaximize() async {
    if (!isCustomTitleBarSupported) return;
    try {
      final res = await _channel.invokeMethod<bool>('toggleMaximize');
      if (res != null) {
        isMaximized.value = res;
      }
    } catch (_) {}
  }

  Future<void> close() async {
    if (!isCustomTitleBarSupported) return;
    try {
      await _channel.invokeMethod<void>('close');
    } catch (_) {}
  }

  Future<void> configureTray({
    required bool minimizeToTrayOnClose,
    required String showLabel,
    required String quitLabel,
    String tooltip = 'DearFriend',
  }) async {
    if (!isSystemTraySupported) return;
    _ensureHandlerRegistered();
    try {
      await _channel.invokeMethod<void>('configureTray', <String, Object>{
        'minimizeToTrayOnClose': minimizeToTrayOnClose,
        'showLabel': showLabel,
        'quitLabel': quitLabel,
        'tooltip': tooltip,
      });
    } catch (_) {
      // Safe no-op in unit/widget tests or unsupported environments.
    }
  }

  Future<void> showNotification({
    required String title,
    required String body,
  }) async {
    if (!isSystemTraySupported) return;
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty || cleanBody.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('showNotification', <String, Object>{
        'title': cleanTitle,
        'body': cleanBody,
      });
    } catch (_) {
      // Safe no-op in tests or environments without tray notification support.
    }
  }

  Future<void> quit() async {
    if (!isSystemTraySupported) return;
    try {
      await _channel.invokeMethod<void>('quit');
    } catch (_) {}
  }
}

/// Wraps a top header bar so empty space can drag the desktop window and
/// double-clicking toggles maximize/restore without delaying child taps.
///
/// Visual styling ([height], [decoration]) must be passed here rather than on
/// an opaque [Container]/[DecoratedBox] inside [child]; otherwise the top
/// layer's hit-testing intercepts pointer events before they reach the drag
/// detector underneath.
class DesktopWindowDragBar extends StatelessWidget {
  const DesktopWindowDragBar({
    super.key,
    required this.child,
    this.height,
    this.padding,
    this.decoration,
  });

  final Widget child;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final Decoration? decoration;

  @override
  Widget build(BuildContext context) {
    if (!DesktopWindowService.isCustomTitleBarSupported) {
      if (height == null && padding == null && decoration == null) {
        return child;
      }
      return Container(
        height: height,
        padding: padding,
        decoration: decoration,
        child: child,
      );
    }

    final content = padding != null
        ? Padding(padding: padding!, child: child)
        : child;

    // Keep the drag/double-tap detector above the bar's background decoration
    // but underneath [child]: interactive controls (tabs, buttons) win
    // hit-testing first and never enter the gesture arena against
    // [DoubleTapGestureRecognizer], avoiding the 300ms double-tap
    // disambiguation lag on every click, while empty header space still hits
    // the drag/double-tap surface.
    final stack = Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => DesktopWindowService.instance.startDrag(),
            onDoubleTap: () => DesktopWindowService.instance.toggleMaximize(),
          ),
        ),
        content,
      ],
    );

    if (height == null && decoration == null) {
      return stack;
    }
    return Container(
      height: height,
      decoration: decoration,
      child: stack,
    );
  }
}

/// Minimal Clade-styled Windows window controls (minimize, maximize/restore,
/// close) designed to sit flush on the right edge of the 52px masthead.
class DesktopWindowControls extends StatelessWidget {
  const DesktopWindowControls({super.key});

  @override
  Widget build(BuildContext context) {
    if (!DesktopWindowService.isWindowsDesktop) {
      return const SizedBox.shrink();
    }

    final warm = context.warm;
    final l10n = context.l10n;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 1,
          height: 18,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: warm.hairline,
        ),
        _WindowCaptionButton(
          icon: Icons.remove_rounded,
          tooltip: l10n.windowMinimizeTooltip,
          onTap: () => DesktopWindowService.instance.minimize(),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: DesktopWindowService.instance.isMaximized,
          builder: (context, maximized, _) {
            return _WindowCaptionButton(
              icon: maximized
                  ? Icons.filter_none_rounded
                  : Icons.crop_square_rounded,
              iconSize: maximized ? 13.5 : 15,
              tooltip: maximized
                  ? l10n.windowRestoreTooltip
                  : l10n.windowMaximizeTooltip,
              onTap: () => DesktopWindowService.instance.toggleMaximize(),
            );
          },
        ),
        _WindowCaptionButton(
          icon: Icons.close_rounded,
          tooltip: l10n.windowCloseTooltip,
          isClose: true,
          onTap: () => DesktopWindowService.instance.close(),
        ),
      ],
    );
  }
}

class _WindowCaptionButton extends StatefulWidget {
  const _WindowCaptionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.iconSize = 16,
    this.isClose = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final double iconSize;
  final bool isClose;

  @override
  State<_WindowCaptionButton> createState() => _WindowCaptionButtonState();
}

class _WindowCaptionButtonState extends State<_WindowCaptionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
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
              final hoverColor = widget.isClose ? warm.danger : warm.surfaceSoft;
              final bg = hoverColor.withValues(alpha: hoverColor.a * hoverT);
              final fg = Color.lerp(
                warm.muted,
                widget.isClose ? Colors.white : warm.ink,
                hoverT,
              )!;
              return Container(
                width: 34,
                height: 30,
                margin: const EdgeInsets.only(left: 2),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(CladeRadius.control - 1),
                ),
                alignment: Alignment.center,
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: fg,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
