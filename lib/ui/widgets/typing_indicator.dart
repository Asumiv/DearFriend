import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';

class TypingIndicator extends StatefulWidget {
  const TypingIndicator({
    super.key,
    required this.name,
    this.showSkip = false,
    this.onSkip,
  });

  final String name;
  final bool showSkip;
  final VoidCallback? onSkip;

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      if (_controller.isAnimating) _controller.stop();
    } else {
      if (!_controller.isAnimating) _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            decoration: BoxDecoration(
              color: warm.surfaceSoft,
              borderRadius: BorderRadius.circular(CladeRadius.full),
              border: Border.all(color: warm.hairline),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      final reduced = MediaQuery.disableAnimationsOf(context);
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(3, (i) {
                          final phase = reduced
                              ? 0.0
                              : (_controller.value * 2 * pi) - (i * 0.85);
                          final wave = reduced ? 0.5 : (sin(phase) + 1) / 2;
                          final opacity = 0.30 + 0.70 * wave;
                          final offsetY = reduced ? 0.0 : -1.8 * wave;
                          return Transform.translate(
                            offset: Offset(0, offsetY),
                            child: Container(
                              width: 5.5,
                              height: 5.5,
                              margin: EdgeInsets.only(right: i < 2 ? 4.5 : 0),
                              decoration: BoxDecoration(
                                color: warm.primary.withValues(alpha: opacity),
                                shape: BoxShape.circle,
                              ),
                            ),
                          );
                        }),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 9),
                Text(
                  context.l10n.typingIndicatorText(widget.name),
                  style: TextStyle(
                    color: warm.muted,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          if (widget.showSkip && widget.onSkip != null) ...[
            const SizedBox(width: 8),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: widget.onSkip,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: warm.canvas,
                    borderRadius: BorderRadius.circular(CladeRadius.full),
                    border: Border.all(color: warm.hairline),
                  ),
                  child: Text(
                    context.l10n.showImmediately,
                    style: TextStyle(
                      fontSize: 12,
                      color: warm.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
