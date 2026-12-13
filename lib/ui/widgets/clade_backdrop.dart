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

  /// 哪些背景需要「持续」动效（而非只在入场时动一下）。
  ///
  /// 四个都用同一个 ambient 控制器驱动，但幅度各不相同：
  /// gears 转一整圈、cardDeck 极缓慢开合、shanshui 起伏流动。
  /// starburst 是聊天页空态，页面上还有轮播文案，背景再动会抢戏，故不动。
  static bool _hasAmbient(CladeBackdropKind kind) {
    return kind == CladeBackdropKind.gears ||
        kind == CladeBackdropKind.cardDeck ||
        kind == CladeBackdropKind.shanshui;
  }

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    )..forward();

    _ambientCtrl = AnimationController(
      vsync: this,
      // 18 秒一圈：36 秒时山脊和卡片的变化太慢，人眼几乎察觉不到。
      // 齿轮跟着快一倍也还好，本来就在转。
      duration: const Duration(seconds: 18),
    );
    if (_hasAmbient(widget.kind)) {
      _ambientCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant CladeBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) {
      _enterCtrl
        ..reset()
        ..forward();
      if (_hasAmbient(widget.kind)) {
        if (!_ambientCtrl.isAnimating) _ambientCtrl.repeat();
      } else {
        _ambientCtrl.stop();
      }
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
  });

  final CladeBackdropKind kind;
  final Color color;
  final Color canvasColor;
  final double enter;
  final double ambient;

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

    // 扇面开合：18 秒一个来回（与 _ambientCtrl 周期一致）。
    // 幅度是 ±0.18 弧度——注意这里的单位是弧度不是百分比：spread 在
    // 0.06~0.42 之间摆动，最外两张卡的角度差从约 7° 张到约 48°。
    // 最早用 ±0.042 弧度，实测截图有变化但人眼完全感知不到。
    final breathe = math.sin(ambient * 2 * math.pi) * 0.18;
    final spread = 0.24 + breathe;

    const count = 5;
    for (var i = 0; i < count; i++) {
      final t = (i - 2) / 2.0; // -1.0 .. 1.0
      final angle = (-0.34 + t * spread) * enter;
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
    final baseY = size.height;
    final drift = ambient * 2 * math.pi;

    void drawRidge({
      required double yFactor,
      required double amp,
      required double freq,
      required double phase,
      required double strokeWidth,
      required double alphaScale,
    }) {
      final path = Path();
      final stroke = Paint()
        ..color = color.withValues(alpha: color.a * alphaScale)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;

      const steps = 64;
      for (var i = 0; i <= steps; i++) {
        final x = size.width * (i / steps);
        final nx = i / steps;
        final y = baseY * yFactor -
            math.sin(nx * math.pi * freq + phase) * amp -
            math.cos(nx * math.pi * (freq * 0.6) - phase * 0.5) * (amp * 0.45);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, stroke);
    }

    // Distant, mid, and near minimalist contour ridges
    //
    // 相位漂移幅度放大过：原来只有 0.08/0.06，配 36 秒周期等于几乎不动，
    // 用户会说"记忆页没有持续动效"。现在山脊会缓慢起伏，像水面在呼吸。
    drawRidge(
      yFactor: 0.80,
      amp: 28 * enter,
      freq: 2.2,
      phase: 0.4 + math.sin(drift) * 1.15,
      strokeWidth: 1.1,
      alphaScale: 0.65,
    );
    drawRidge(
      yFactor: 0.86,
      amp: 22 * enter,
      freq: 2.8,
      phase: 1.9 + math.cos(drift) * 0.92,
      strokeWidth: 1.25,
      alphaScale: 0.85,
    );
    drawRidge(
      yFactor: 0.92,
      amp: 14 * enter,
      freq: 3.4,
      // 最近的一道也要动，只是幅度最小（近处的水面本就不该大幅晃动）。
      phase: 3.1 + math.sin(drift + 0.9) * 0.62,
      strokeWidth: 1.4,
      alphaScale: 1.0,
    );

    // Subtle horizontal water ripples
    final ripplePaint = Paint()
      ..color = color.withValues(alpha: color.a * 0.55)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 4; i++) {
      final y = size.height - 14.0 - i * 9.0;
      final shift = math.sin(drift + i * 1.4) * 14;
      final xStart = size.width * (0.16 + i * 0.17) + shift;
      canvas.drawLine(
        Offset(xStart, y),
        Offset(xStart + 46 + i * 8, y),
        ripplePaint,
      );
    }
  }

  void _paintGears(Canvas canvas, Size size) {
    final unit = math.min(size.width, size.height).clamp(240.0, 500.0);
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
      ..strokeWidth = 1.5
      ..strokeJoin = StrokeJoin.round;

    final innerR = outerR * 0.84;
    final hubR = outerR * 0.34;
    final path = Path();
    final step = (2 * math.pi) / teeth;

    for (var i = 0; i < teeth; i++) {
      final a0 = rotation + i * step;
      final a1 = a0 + step * 0.20;
      final a2 = a0 + step * 0.32;
      final a3 = a0 + step * 0.62;
      final a4 = a0 + step * 0.74;

      final p0 = Offset(
        center.dx + math.cos(a0) * innerR,
        center.dy + math.sin(a0) * innerR,
      );
      final p1 = Offset(
        center.dx + math.cos(a1) * innerR,
        center.dy + math.sin(a1) * innerR,
      );
      final p2 = Offset(
        center.dx + math.cos(a2) * outerR,
        center.dy + math.sin(a2) * outerR,
      );
      final p3 = Offset(
        center.dx + math.cos(a3) * outerR,
        center.dy + math.sin(a3) * outerR,
      );
      final p4 = Offset(
        center.dx + math.cos(a4) * innerR,
        center.dy + math.sin(a4) * innerR,
      );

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

    canvas.drawPath(path, stroke);
    canvas.drawCircle(center, hubR, stroke);
    canvas.drawCircle(center, hubR * 0.36, stroke);
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter oldDelegate) {
    return oldDelegate.kind != kind ||
        oldDelegate.color != color ||
        oldDelegate.enter != enter ||
        oldDelegate.ambient != ambient;
  }
}
