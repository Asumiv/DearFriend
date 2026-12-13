import 'dart:math';

import 'package:material_ui/material_ui.dart';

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
    )..repeat();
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
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: warm.surfaceElevated,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: warm.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedBuilder(
                  animation: _controller,
                  builder: (context, _) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(3, (i) {
                        final phase = (_controller.value * 2 * pi) - (i * 0.8);
                        final opacity = 0.35 + 0.65 * ((sin(phase) + 1) / 2);
                        final offsetY = -2.0 * ((sin(phase) + 1) / 2);
                        return Transform.translate(
                          offset: Offset(0, offsetY),
                          child: Container(
                            width: 6,
                            height: 6,
                            margin: EdgeInsets.only(right: i < 2 ? 5 : 0),
                            decoration: BoxDecoration(
                              color: warm.accent.withValues(alpha: opacity),
                              shape: BoxShape.circle,
                            ),
                          ),
                        );
                      }),
                    );
                  },
                ),
                const SizedBox(width: 10),
                Text(
                  '${widget.name} 正在输入...',
                  style: TextStyle(
                    color: warm.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          if (widget.showSkip && widget.onSkip != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: widget.onSkip,
              style: TextButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '立即显示',
                style: TextStyle(fontSize: 12, color: warm.textMuted),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
