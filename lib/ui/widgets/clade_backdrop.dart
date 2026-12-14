import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';

enum CladeBackdropKind {
  /// 12-petal Claude-style starburst (bottom-right) for Chat empty/launch vibes.
  starburst,

  /// Fanned 5-card minimalist outline deck (bottom-right) for Friends gallery.
  cardDeck,

  /// Layered terracotta contour / editorial mountain horizon for Memory archive.
  shanshui,

  /// Dual Braun-style meshing gears gently rotating for Settings.
  gears,
}

/// Subtle terracotta (`#D97757` at 14%–18% opacity) page backdrop inspired by
/// Clade's `PageBackdrop.tsx`. Strictly non-interactive and clipped safely.
class CladeBackdrop extends StatefulWidget {
  const CladeBackdrop({
    super.key,
    required this.kind,
  });

  final CladeBackdropKind kind;

  @override
  State<CladeBackdrop> createState() => _CladeBackdropState();
}

class _CladeBackdropState extends State<CladeBackdrop>
    with TickerProviderStateMixin {
  late final AnimationController _enterCtrl;
  late final AnimationController _ambientCtrl;

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    )..forward();

    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 36),
    );
  }

  void _syncAmbientAnimation({required bool reduced}) {
    final wantsAmbient = !reduced &&
        (widget.kind == CladeBackdropKind.gears ||
            widget.kind == CladeBackdropKind.shanshui);
    if (wantsAmbient) {
      if (!_ambientCtrl.isAnimating) _ambientCtrl.repeat();
    } else {
      if (_ambientCtrl.isAnimating) _ambientCtrl.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAmbientAnimation(reduced: MediaQuery.disableAnimationsOf(context));
  }

  @override
  void didUpdateWidget(covariant CladeBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) {
      _enterCtrl
        ..reset()
        ..forward();
      _syncAmbientAnimation(reduced: MediaQuery.disableAnimationsOf(context));
    }
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    _ambientCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final opacity = switch (widget.kind) {
      CladeBackdropKind.starburst => 0.14,
      CladeBackdropKind.cardDeck => 0.15,
      CladeBackdropKind.shanshui => 0.16,
      CladeBackdropKind.gears => 0.15,
    };

    if (widget.kind == CladeBackdropKind.gears) {
      // Confine the 60fps gear RepaintBoundary to the bottom-right corner
      // instead of rasterizing a full-screen layer on every frame.
      if (widget.kind == CladeBackdropKind.shanshui) {
      // Confine the animated contour ridges to the bottom band instead of
      // rasterizing a full-screen 60fps layer on every frame.
      return IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final fullH = constraints.maxHeight;
            final bandH = math.min(fullH, fullH * 0.22 + 56.0);
            return Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: constraints.maxWidth,
                height: bandH,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_enterCtrl, _ambientCtrl]),
                    builder: (context, _) {
                      final enter = reduced
                          ? 1.0
                          : CladeMotion.editorial.transform(_enterCtrl.value);
                      final ambient = reduced ? 0.0 : _ambientCtrl.value;
                      return CustomPaint(
                        painter: _BackdropPainter(
                          kind: widget.kind,
                          color: warm.backdropAccent
                              .withValues(alpha: opacity * enter),
                          canvasColor: warm.canvas,
                          enter: enter,
                          ambient: ambient,
                          shanshuiFullHeightOverride: fullH,
                        ),
                        size: Size(constraints.maxWidth, bandH),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    return IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final unit = math
                .min(constraints.maxWidth, constraints.maxHeight)
                .clamp(240.0, 500.0);
            final boxW = math.min(constraints.maxWidth, unit * 0.95);
            final boxH = math.min(constraints.maxHeight, unit * 0.95);
            return Align(
              alignment: Alignment.bottomRight,
              child: SizedBox(
                width: boxW,
                height: boxH,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_enterCtrl, _ambientCtrl]),
                    builder: (context, _) {
                      final enter = reduced
                          ? 1.0
                          : CladeMotion.editorial.transform(_enterCtrl.value);
                      final ambient = reduced ? 0.0 : _ambientCtrl.value;
                      return CustomPaint(
                        painter: _BackdropPainter(
                          kind: widget.kind,
                          color: warm.backdropAccent
                              .withValues(alpha: opacity * enter),
                          canvasColor: warm.canvas,
                          enter: enter,
                          ambient: ambient,
                          gearUnitOverride: unit,
                        ),
                        size: Size(boxW, boxH),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    if (widget.kind == CladeBackdropKind.shanshui) {
      // Confine the animated contour ridges to the bottom band instead of
      // rasterizing a full-screen 60fps layer on every frame.
      return IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final fullH = constraints.maxHeight;
            final bandH = math.min(fullH, fullH * 0.22 + 56.0);
            return Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: constraints.maxWidth,
                height: bandH,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_enterCtrl, _ambientCtrl]),
                    builder: (context, _) {
                      final enter = reduced
                          ? 1.0
                          : CladeMotion.editorial.transform(_enterCtrl.value);
                      final ambient = reduced ? 0.0 : _ambientCtrl.value;
                      return CustomPaint(
                        painter: _BackdropPainter(
                          kind: widget.kind,
                          color: warm.backdropAccent
                              .withValues(alpha: opacity * enter),
                          canvasColor: warm.canvas,
                          enter: enter,
                          ambient: ambient,
                          shanshuiFullHeightOverride: fullH,
                        ),
                        size: Size(constraints.maxWidth, bandH),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_enterCtrl, _ambientCtrl]),
          builder: (context, _) {
            final enter = reduced
                ? 1.0
                : CladeMotion.editorial.transform(_enterCtrl.value);
            final ambient = reduced ? 0.0 : _ambientCtrl.value;

            return CustomPaint(
              painter: _BackdropPainter(
                kind: widget.kind,
                color: warm.backdropAccent.withValues(alpha: opacity * enter),
                canvasColor: warm.canvas,
                enter: enter,
                ambient: ambient,
              ),
              size: Size.infinite,
            );
          },
        ),
      ),
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter({
    required this.kind,
    required this.color,
    required this.canvasColor,
    required this.enter,
    required this.ambient,
    this.gearUnitOverride,
    this.shanshuiFullHeightOverride,
  });

  final CladeBackdropKind kind;
  final Color color;
  final Color canvasColor;
  final double enter;
  final double ambient;
  final double? gearUnitOverride;
  final double? shanshuiFullHeightOverride;

  /// Unit-radius cached gear tooth paths (built once per tooth count) so
  /// 60fps rotation uses pure GPU matrix transform instead of trig loops.
  static final Map<int, Path> _unitGearPaths = <int, Path>{};

  static Path _unitGearPath(int teeth) {
    return _unitGearPaths.putIfAbsent(teeth, () {
      const outerR = 1.0;
      const innerR = 0.84;
      final path = Path();
      final step = (2 * math.pi) / teeth;

      for (var i = 0; i < teeth; i++) {
        final a0 = i * step;
        final a1 = a0 + step * 0.20;
        final a2 = a0 + step * 0.32;
        final a3 = a0 + step * 0.62;
        final a4 = a0 + step * 0.74;

        final p0 = Offset(math.cos(a0) * innerR, math.sin(a0) * innerR);
        final p1 = Offset(math.cos(a1) * innerR, math.sin(a1) * innerR);
        final p2 = Offset(math.cos(a2) * outerR, math.sin(a2) * outerR);
        final p3 = Offset(math.cos(a3) * outerR, math.sin(a3) * outerR);
        final p4 = Offset(math.cos(a4) * innerR, math.sin(a4) * innerR);

        if (i == 0) {
          path.moveTo(p0.dx, p0.dy);
        } else {
          path.lineTo(p0.dx, p0.dy);
        }
        path
          ..lineTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..lineTo(p4.dx, p4.dy);
      }
      path.close();
      return path;
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    switch (kind) {
      case CladeBackdropKind.starburst:
        _paintStarburst(canvas, size);
      case CladeBackdropKind.cardDeck:
        _paintCardDeck(canvas, size);
      case CladeBackdropKind.shanshui:
        _paintShanshui(canvas, size);
      case CladeBackdropKind.gears:
        _paintGears(canvas, size);
    }
  }

  void _paintStarburst(Canvas canvas, Size size) {
    final radius = math.min(size.width, size.height).clamp(240.0, 520.0) * 0.42;
    final center = Offset(size.width - radius * 0.42, size.height - radius * 0.36);

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate((-0.38 * (1 - enter)));

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    const petals = 12;
    for (var i = 0; i < petals; i++) {
      final angle = (i * 2 * math.pi / petals) * enter;
      final petalLen = (i.isEven ? 1.0 : 0.78) * radius * enter;
      final petalWidth = radius * 0.085;

      canvas.save();
      canvas.rotate(angle);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(radius * 0.16, -petalWidth / 2, petalLen * 0.76, petalWidth),
        Radius.circular(petalWidth / 2),
      );
      canvas.drawRRect(rect, paint);
      canvas.restore();
    }
    canvas.restore();
  }

  void _paintCardDeck(Canvas canvas, Size size) {
    final unit = math.min(size.width, size.height).clamp(240.0, 500.0);
    final pivot = Offset(size.width - unit * 0.22, size.height + unit * 0.08);
    final cardW = unit * 0.34;
    final cardH = unit * 0.46;

    final fillPaint = Paint()
      ..color = canvasColor
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;

    const count = 5;
    for (var i = 0; i < count; i++) {
      final t = (i - 2) / 2.0; // -1.0 .. 1.0
      final angle = (-0.34 + t * 0.24) * enter;
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(angle);

      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(-cardW * 0.55, -cardH * 1.05, cardW, cardH),
        const Radius.circular(14),
      );
      canvas.drawRRect(rect, fillPaint);
      canvas.drawRRect(rect, strokePaint);

      // Minimalist header/line glyph inside top card
      if (i == count - 1) {
        final linePaint = Paint()
          ..color = color
          ..strokeWidth = 1.3
          ..strokeCap = StrokeCap.round;
        final left = -cardW * 0.55 + 16;
        final top = -cardH * 1.05 + 22;
        canvas.drawLine(Offset(left, top), Offset(left + cardW * 0.45, top), linePaint);
        canvas.drawLine(
          Offset(left, top + 12),
          Offset(left + cardW * 0.28, top + 12),
          linePaint,
        );
      }
      canvas.restore();
    }
  }

  void _paintShanshui(Canvas canvas, Size size) {
    final fullH = shanshuiFullHeightOverride ?? size.height;
    final yOffset = fullH - size.height;
    final baseY = fullH;
    final drift = ambient * 2 * math.pi;

    void drawRidge({
      required double yFactor,
      required double amp,
      required double freq,
      required double phase,
      required double harmonicPhase,
      required double strokeWidth,
      required double alphaScale,
    }) {
      final path = Path();
      final stroke = Paint()
        ..color = color.withValues(alpha: color.a * alphaScale)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;

      const steps = 96;
      for (var i = 0; i <= steps; i++) {
        final x = size.width * (i / steps);
        final nx = i / steps;
        final y = baseY * yFactor -
            yOffset -
            math.sin(nx * math.pi * freq + phase) * amp -
            math.cos(nx * math.pi * (freq * 0.6) + harmonicPhase) * (amp * 0.45);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, stroke);
    }

    // Distant, mid, and near minimalist contour ridges flowing continuously
    // with layered parallax speeds; every phase advances by an exact integer
    // multiple of 2*pi per cycle so the loop wraps with zero seam.
    drawRidge(
      yFactor: 0.80,
      amp: 28 * enter,
      freq: 2.2,
      phase: 0.4 - drift,
      harmonicPhase: -0.2 + drift,
      strokeWidth: 1.1,
      alphaScale: 0.65,
    );
    drawRidge(
      yFactor: 0.86,
      amp: 22 * enter,
      freq: 2.8,
      phase: 1.9 - drift * 2,
      harmonicPhase: -0.95 + drift,
      strokeWidth: 1.25,
      alphaScale: 0.85,
    );
    drawRidge(
      yFactor: 0.92,
      amp: 14 * enter,
      freq: 3.4,
      phase: 3.1 - drift * 3,
      harmonicPhase: -1.55 - drift,
      strokeWidth: 1.4,
      alphaScale: 1.0,
    );

    // Subtle horizontal water ripples gliding in rhythm with the ridges
    final ripplePaint = Paint()
      ..color = color.withValues(alpha: color.a * 0.55)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 4; i++) {
      final y = size.height - 14.0 - i * 9.0;
      final shift = math.sin(drift * 2 + i * 1.4) * 20;
      final xStart = size.width * (0.16 + i * 0.17) + shift;
      canvas.drawLine(
        Offset(xStart, y),
        Offset(xStart + 46 + i * 8, y),
        ripplePaint,
      );
    }
  }

  void _paintGears(Canvas canvas, Size size) {
    final unit = gearUnitOverride ??
        math.min(size.width, size.height).clamp(240.0, 500.0);
    final bigR = unit * 0.25 * enter;
    final smallR = unit * 0.145 * enter;
    final bigCenter = Offset(size.width - bigR * 0.52, size.height - bigR * 0.45);
    final smallCenter = Offset(
      bigCenter.dx - (bigR + smallR) * 0.82,
      bigCenter.dy - (bigR + smallR) * 0.66,
    );

    final angleBig = ambient * 2 * math.pi;
    final angleSmall = -angleBig * (16 / 10) + 0.18;

    _drawGear(canvas, bigCenter, bigR, teeth: 16, rotation: angleBig);
    _drawGear(canvas, smallCenter, smallR, teeth: 10, rotation: angleSmall);
  }

  void _drawGear(
    Canvas canvas,
    Offset center,
    double outerR, {
    required int teeth,
    required double rotation,
  }) {
    if (outerR <= 4) return;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / outerR
      ..strokeJoin = StrokeJoin.round;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(rotation);
    canvas.scale(outerR, outerR);
    canvas.drawPath(_unitGearPath(teeth), stroke);
    canvas.drawCircle(Offset.zero, 0.34, stroke);
    canvas.drawCircle(Offset.zero, 0.34 * 0.36, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter oldDelegate) {
    return oldDelegate.kind != kind ||
        oldDelegate.color != color ||
        oldDelegate.canvasColor != canvasColor ||
        oldDelegate.enter != enter ||
        oldDelegate.ambient != ambient ||
        oldDelegate.gearUnitOverride != gearUnitOverride ||
        oldDelegate.shanshuiFullHeightOverride != shanshuiFullHeightOverride;
  }
}
