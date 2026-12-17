import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';

/// Shows a Clade-style dark floating toast (`#181715` bg, `#FAF9F5` text, hairline border;
/// or `--error` bg when [isError] is true).
void showCladeToast(
  BuildContext context,
  String message, {
  bool isError = false,
  IconData? icon,
  Duration duration = const Duration(seconds: 2),
}) {
  final warm = context.warm;
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      duration: duration,
      backgroundColor: isError ? warm.danger : const Color(0xFF181715),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(CladeRadius.tooltip),
        side: BorderSide(
          color: isError ? warm.danger : const Color(0xFF2D2B27),
        ),
      ),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon ??
                (isError
                    ? Icons.error_outline_rounded
                    : Icons.check_circle_outline_rounded),
            size: 16,
            color: isError ? Colors.white : warm.primary,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFFFAF9F5),
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Clade's circular hairline icon button (`.btn-circle`), with optional warning dot.
class CladeCircleButton extends StatefulWidget {
  const CladeCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 32,
    this.iconSize = 16,
    this.active = false,
    this.warning = false,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final bool active;
  final bool warning;
  final bool danger;

  @override
  State<CladeCircleButton> createState() => _CladeCircleButtonState();
}

class _CladeCircleButtonState extends State<CladeCircleButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, hoverT, _) {
              final bg = widget.warning
                  ? warm.warningWash
                  : widget.active
                      ? warm.primaryWash
                      : Color.lerp(
                          warm.surfaceElevated,
                          warm.surfaceSoft,
                          hoverT,
                        )!;
              final border = widget.warning
                  ? warm.warning.withValues(alpha: 0.45)
                  : widget.active
                      ? warm.primary.withValues(alpha: 0.45)
                      : warm.hairline;
              final fg = widget.danger
                  ? warm.danger
                  : widget.warning
                      ? warm.warning
                      : widget.active
                          ? warm.primary
                          : Color.lerp(warm.muted, warm.ink, hoverT)!;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: widget.size,
                    height: widget.size,
                    decoration: BoxDecoration(
                      color: bg,
                      shape: BoxShape.circle,
                      border: Border.all(color: border),
                    ),
                    alignment: Alignment.center,
                    child: Icon(widget.icon, size: widget.iconSize, color: fg),
                  ),
                  if (widget.warning)
                    Positioned(
                      right: 1,
                      top: 1,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: warm.warning,
                          shape: BoxShape.circle,
                          border: Border.all(color: warm.canvas, width: 1.2),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Clade `.badge-pill` (`9999px`, `--surface-card` or tinted wash).
class CladePillBadge extends StatelessWidget {
  const CladePillBadge({
    super.key,
    required this.label,
    this.icon,
    this.accent = false,
    this.teal = false,
    this.mono = false,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool accent;
  final bool teal;
  final bool mono;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final bg = accent
        ? warm.primaryWash
        : teal
            ? warm.teal.withValues(alpha: 0.16)
            : warm.surfaceCard;
    final fg = accent
        ? warm.primary
        : teal
            ? warm.teal
            : warm.muted;
    final border = accent
        ? warm.primary.withValues(alpha: 0.25)
        : teal
            ? warm.teal.withValues(alpha: 0.28)
            : warm.hairline;

    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(CladeRadius.full),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12.5, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: mono
                ? CladeFonts.mono(
                    context,
                    size: 11,
                    weight: FontWeight.w500,
                    color: fg,
                  )
                : TextStyle(
                    color: fg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                  ),
          ),
        ],
      ),
    );

    if (onTap == null) return content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: content),
    );
  }
}

/// Clade `.book-tag`: 6px radius monospace technical tag on `--canvas` + hairline.
class CladeMonoTag extends StatelessWidget {
  const CladeMonoTag({
    super.key,
    required this.label,
    this.highlight = false,
  });

  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: highlight ? warm.primaryWash : warm.canvas,
        borderRadius: BorderRadius.circular(CladeRadius.tag),
        border: Border.all(
          color: highlight
              ? warm.primary.withValues(alpha: 0.35)
              : warm.hairline,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: CladeFonts.mono(
          context,
          size: 11,
          color: highlight ? warm.primary : warm.muted,
        ),
      ),
    );
  }
}

/// Clade `.sw` sleek pill switch (`38×21`, `--surface-strong` off, `--primary` on).
class CladeSwitch extends StatelessWidget {
  const CladeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final disabled = onChanged == null;

    return MouseRegion(
      cursor: disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: disabled ? null : () => onChanged!(!value),
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: value ? 1.0 : 0.0),
          duration: CladeMotion.base,
          curve: CladeMotion.editorial,
          builder: (context, t, _) {
            final trackColor = Color.lerp(warm.surfaceStrong, warm.primary, t)!;
            final borderColor = Color.lerp(warm.hairline, warm.primary, t)!;
            final thumbColor = Color.lerp(warm.canvas, warm.onPrimary, t)!;
            return Container(
              width: 38,
              height: 21,
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                color: trackColor,
                borderRadius: BorderRadius.circular(CladeRadius.full),
                border: Border.all(color: borderColor),
              ),
              child: Align(
                alignment: Alignment(-1.0 + 2.0 * t, 0.0),
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: thumbColor,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: warm.hoverShadow,
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Clade `.set-card`: flat warm-paper container (`16px` radius, `1px` hairline)
/// with automatic `1px` hairline-soft dividers between rows.
class CladeSetCard extends StatelessWidget {
  const CladeSetCard({
    super.key,
    required this.children,
    this.backgroundColor,
    this.padding = EdgeInsets.zero,
  });

  final List<Widget> children;
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      items.add(children[i]);
      if (i < children.length - 1) {
        items.add(Divider(height: 1, thickness: 1, color: warm.hairlineSoft));
      }
    }

    return RepaintBoundary(
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: backgroundColor ?? warm.canvas,
          borderRadius: BorderRadius.circular(CladeRadius.card),
          border: Border.all(color: warm.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: items,
        ),
      ),
    );
  }
}

/// Clade `.set-row`: clean horizontal setting row with hover tint.
class CladeSetRow extends StatefulWidget {
  const CladeSetRow({
    super.key,
    required this.title,
    this.subtitle,
    this.titleMaxLines,
    this.subtitleMaxLines,
    this.leading,
    this.trailing,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
  });

  final String title;
  final String? subtitle;
  final int? titleMaxLines;
  final int? subtitleMaxLines;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  State<CladeSetRow> createState() => _CladeSetRowState();
}

class _CladeSetRowState extends State<CladeSetRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final interactive = widget.onTap != null;

    final rowContent = Padding(
      padding: widget.padding,
      child: Row(
        children: [
          if (widget.leading != null) ...[
            widget.leading!,
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  maxLines: widget.titleMaxLines,
                  overflow: widget.titleMaxLines == null ? null : TextOverflow.ellipsis,
                  style: TextStyle(
                    color: warm.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (widget.subtitle != null &&
                    widget.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    widget.subtitle!,
                    style: TextStyle(
                      color: warm.muted,
                      fontSize: 12.5,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (widget.trailing != null) ...[
            const SizedBox(width: 14),
            widget.trailing!,
          ],
        ],
      ),
    );

    if (!interactive) {
      return rowContent;
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          child: rowContent,
          builder: (context, hoverT, child) {
            return ColoredBox(
              color: hoverT > 0.001
                  ? warm.surfaceSoft.withValues(alpha: 0.7 * hoverT)
                  : Colors.transparent,
              child: child,
            );
          },
        ),
      ),
    );
  }
}

/// Clade `.seg` segmented control with sliding active pill.
class CladeSegmentedControl<T> extends StatelessWidget {
  const CladeSegmentedControl({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.expand = false,
    this.itemKey,
  });

  final List<(T value, String label, IconData? icon)> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool expand;
  final Key Function(T)? itemKey;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth =
            (expand && constraints.hasBoundedWidth && items.isNotEmpty)
                ? (constraints.maxWidth - 8) / items.length
                : double.infinity;
        final compact = slotWidth < 120;

        return Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: warm.surfaceSoft,
            borderRadius: BorderRadius.circular(CladeRadius.tooltip),
            border: Border.all(color: warm.hairline),
          ),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            children: items.map((item) {
              final isSelected = item.$1 == selected;
              final content = Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (item.$3 != null) ...[
                    Icon(
                      item.$3,
                      size: compact ? 14 : 15,
                      color: isSelected ? warm.ink : warm.muted,
                    ),
                    SizedBox(width: compact ? 4 : 6),
                  ],
                  Text(
                    item.$2,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: isSelected ? warm.ink : warm.muted,
                      fontSize: compact ? 12.5 : 13,
                      fontWeight:
                          isSelected ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ],
              );

              final child = MouseRegion(
                key: itemKey?.call(item.$1),
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(item.$1),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: isSelected ? 1.0 : 0.0),
                    duration: CladeMotion.base,
                    curve: CladeMotion.editorial,
                    builder: (context, t, inner) {
                      return Container(
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 6 : 12,
                          vertical: compact ? 8 : 7,
                        ),
                        decoration: BoxDecoration(
                          color: Color.lerp(
                            Colors.transparent,
                            warm.canvas,
                            t,
                          ),
                          borderRadius:
                              BorderRadius.circular(CladeRadius.control - 1),
                          border: Border.all(
                            color: Color.lerp(
                              Colors.transparent,
                              warm.hairline,
                              t,
                            )!,
                          ),
                          boxShadow: t > 0.01
                              ? [
                                  BoxShadow(
                                    color: warm.hoverShadow.withValues(
                                      alpha: warm.hoverShadow.a * t,
                                    ),
                                    blurRadius: 3,
                                    offset: const Offset(0, 1),
                                  ),
                                ]
                              : null,
                        ),
                        child: inner,
                      );
                    },
                    child: expand
                        ? FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.center,
                            child: content,
                          )
                        : content,
                  ),
                ),
              );
              return expand ? Expanded(child: child) : child;
            }).toList(),
          ),
        );
      },
    );
  }
}

/// Clade `.empty-state`: calm 1px dashed hairline frame for empty collections.
class CladeEmptyState extends StatelessWidget {
  const CladeEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return CustomPaint(
      painter: _DashedBorderPainter(
        color: warm.hairline,
        radius: CladeRadius.card,
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 38),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 30, color: warm.mutedSoft),
            const SizedBox(height: 10),
            Text(
              title,
              style: CladeFonts.serif(context, size: 18, color: warm.ink),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: warm.muted,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Clade dashed `.book-add` card button.
class CladeDashedCardButton extends StatefulWidget {
  const CladeDashedCardButton({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    required this.onTap,
    this.minHeight = 160,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;
  final double minHeight;

  @override
  State<CladeDashedCardButton> createState() => _CladeDashedCardButtonState();
}

class _CladeDashedCardButtonState extends State<CladeDashedCardButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: CustomPaint(
          painter: _DashedBorderPainter(
            color: _hovered ? warm.primary : warm.hairline,
            radius: CladeRadius.card,
          ),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, t, inner) {
              return Container(
                constraints: BoxConstraints(minHeight: widget.minHeight),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Color.lerp(
                    Colors.transparent,
                    warm.primaryWash.withValues(alpha: 0.45),
                    t,
                  ),
                  borderRadius: BorderRadius.circular(CladeRadius.card),
                ),
                alignment: Alignment.center,
                child: inner,
              );
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.icon,
                  size: 24,
                  color: _hovered ? warm.primary : warm.muted,
                ),
                const SizedBox(height: 8),
                Text(
                  widget.label,
                  style: CladeFonts.serif(
                    context,
                    size: 17,
                    color: _hovered ? warm.primary : warm.ink,
                  ),
                ),
                if (widget.subtitle != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    widget.subtitle!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: warm.mutedSoft, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);

    const dashWidth = 5.5;
    const dashSpace = 4.5;
    for (final metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final next = (distance + dashWidth).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashWidth + dashSpace;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}

/// Shows a Clade editorial modal with blurred overlay (`rgba(20,20,19,0.38)` + 8px blur),
/// `20px` radius, serif title header, scrollable body, and `--surface-soft` footer.
Future<T?> showCladeModal<T>({
  required BuildContext context,
  required String title,
  String? subtitle,
  required WidgetBuilder bodyBuilder,
  List<Widget> Function(BuildContext dialogContext)? actionsBuilder,
  double maxWidth = 540,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: const Color(0x61141413),
    transitionDuration: CladeMotion.base,
    pageBuilder: (dialogCtx, _, _) {
      final warm = dialogCtx.warm;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth,
              maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.86,
            ),
            child: Material(
              color: Colors.transparent,
              child: Container(
                decoration: BoxDecoration(
                  color: warm.canvas,
                  borderRadius: BorderRadius.circular(CladeRadius.modal),
                  border: Border.all(color: warm.hairline),
                  boxShadow: [
                    BoxShadow(
                      color: warm.modalShadow,
                      blurRadius: 48,
                      offset: const Offset(0, 18),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Flat editorial header (.mc-head)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 18, 16, 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  title,
                                  style: CladeFonts.serif(
                                    dialogCtx,
                                    size: 22,
                                    letterSpacing: -0.25,
                                  ),
                                ),
                                if (subtitle != null) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    subtitle,
                                    style: TextStyle(
                                      color: warm.muted,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          CladeCircleButton(
                            icon: Icons.close_rounded,
                            tooltip: dialogCtx.l10n.close,
                            onTap: () => Navigator.of(dialogCtx).pop(),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: warm.hairlineSoft),
                    // Scrollable body (.mc-body)
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                        child: bodyBuilder(dialogCtx),
                      ),
                    ),
                    // Soft surface footer (.mc-foot)
                    if (actionsBuilder != null) ...[
                      Divider(height: 1, color: warm.hairlineSoft),
                      Container(
                        color: warm.surfaceSoft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: () {
                            final actions = actionsBuilder(dialogCtx);
                            if (actions.isEmpty) return const <Widget>[];
                            return actions
                                .expand((w) => [w, const SizedBox(width: 8)])
                                .toList()
                              ..removeLast();
                          }(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (ctx, anim, _, child) {
      final t = CladeMotion.editorial.transform(anim.value.clamp(0.0, 1.0));
      return BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: 7 * t,
          sigmaY: 7 * t,
        ),
        child: Opacity(
          opacity: t,
          child: Transform.scale(
            scale: 0.96 + 0.04 * t,
            child: child,
          ),
        ),
      );
    },
  );
}

class CladeHourDropdown extends StatelessWidget {
  const CladeHourDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final int value;
  final ValueChanged<int>? onChanged;

  static String _formatHour(int h) => '${h.toString().padLeft(2, '0')}:00';

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final clamped = value.clamp(0, 23);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            color: warm.muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        PopupMenuButton<int>(
          enabled: onChanged != null,
          initialValue: clamped,
          onSelected: onChanged,
          itemBuilder: (_) => [
            for (var h = 0; h < 24; h++)
              PopupMenuItem<int>(
                value: h,
                child: Text(
                  _formatHour(h),
                  style: CladeFonts.mono(
                    context,
                    size: 12.5,
                    color: h == clamped ? warm.primary : warm.ink,
                    weight: h == clamped ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: warm.inputBg,
              borderRadius: BorderRadius.circular(CladeRadius.control),
              border: Border.all(color: warm.hairline),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _formatHour(clamped),
                  style: CladeFonts.mono(context, size: 12.5, color: warm.ink),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: warm.muted,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
