import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.personaName,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
    this.humanizedPacing = true,
    this.onTogglePacing,
  });

  final String personaName;
  final bool isGenerating;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;
  final bool humanizedPacing;
  final VoidCallback? onTogglePacing;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _hasText = false;
  bool _focused = false;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final has = _controller.text.trim().isNotEmpty;
      if (has != _hasText) {
        setState(() => _hasText = has);
      }
    });
    _focusNode.addListener(() {
      if (_focusNode.hasFocus != _focused) {
        setState(() => _focused = _focusNode.hasFocus);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    _controller.clear();
    widget.onSend(text);
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            warm.canvas.withValues(alpha: 0.0),
            warm.canvas.withValues(alpha: 0.94),
            warm.canvas,
          ],
          stops: const [0.0, 0.30, 1.0],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          // Animate only the scalar focus progress so theme colors follow
          // MaterialApp's Theme transition without lagging behind.
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _focused ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, focusT, child) {
              final borderColor =
                  Color.lerp(warm.hairline, warm.primary, focusT)!;
              return Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
                decoration: BoxDecoration(
                  color: warm.inputBg,
                  borderRadius: BorderRadius.circular(CladeRadius.card),
                  border: Border.all(color: borderColor, width: 1),
                  boxShadow: [
                    if (focusT > 0)
                      BoxShadow(
                        color: warm.primaryRing.withValues(
                          alpha: warm.primaryRing.a * focusT,
                        ),
                        blurRadius: 0,
                        spreadRadius: 3 * focusT,
                      ),
                    if (focusT < 1)
                      BoxShadow(
                        color: warm.hoverShadow.withValues(
                          alpha: warm.hoverShadow.a * (1.0 - focusT),
                        ),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                  ],
                ),
                child: child,
              );
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Focus(
                  onKeyEvent: (node, event) {
                    if (!_isDesktop) return KeyEventResult.ignored;
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.enter &&
                        !HardwareKeyboard.instance.isShiftPressed) {
                      _submit();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    minLines: 1,
                    maxLines: 6,
                    textInputAction: TextInputAction.newline,
                    style: TextStyle(
                      color: warm.ink,
                      fontSize: 14.5,
                      height: 1.55,
                    ),
                    decoration: InputDecoration(
                      hintText: l10n.composerHint(widget.personaName),
                      hintStyle: TextStyle(
                        color: warm.mutedSoft,
                        fontSize: 14,
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isDense: true,
                      contentPadding:
                          const EdgeInsets.fromLTRB(0, 4, 4, 8),
                    ),
                  ),
                ),
                Row(
                  children: [
                    if (widget.onTogglePacing != null)
                      Tooltip(
                        message: widget.humanizedPacing
                            ? l10n.pacingHumanizedTooltip
                            : l10n.pacingStreamTooltip,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: widget.onTogglePacing,
                            child: AnimatedContainer(
                              duration: CladeMotion.fast,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: widget.humanizedPacing
                                    ? warm.primaryWash
                                    : warm.surfaceSoft,
                                borderRadius:
                                    BorderRadius.circular(CladeRadius.tag),
                                border: Border.all(
                                  color: widget.humanizedPacing
                                      ? warm.primary.withValues(alpha: 0.30)
                                      : warm.hairline,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    widget.humanizedPacing
                                        ? Icons.forum_outlined
                                        : Icons.subject_rounded,
                                    size: 13,
                                    color: widget.humanizedPacing
                                        ? warm.primary
                                        : warm.muted,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    widget.humanizedPacing
                                        ? l10n.pacingHumanized
                                        : l10n.pacingStream,
                                    style: TextStyle(
                                      color: widget.humanizedPacing
                                          ? warm.primary
                                          : warm.muted,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    const Spacer(),
                    if (_isDesktop && MediaQuery.sizeOf(context).width >= 540) ...[
                      Text(
                        l10n.composerDesktopHint,
                        style: CladeFonts.mono(
                          context,
                          size: 10.5,
                          color: warm.mutedSoft,
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    if (widget.isGenerating)
                      _SendActionButton(
                        tooltip: l10n.stopGenerating,
                        onTap: widget.onStop,
                        background: warm.ink,
                        foreground: warm.canvas,
                        icon: Icons.stop_rounded,
                      )
                    else
                      _SendActionButton(
                        tooltip: _isDesktop
                            ? l10n.sendDesktopTooltip
                            : l10n.sendMobileTooltip,
                        onTap: _hasText ? _submit : null,
                        background: _hasText
                            ? warm.primary
                            : warm.primaryDisabled,
                        foreground:
                            _hasText ? warm.onPrimary : warm.mutedSoft,
                        icon: Icons.arrow_upward_rounded,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SendActionButton extends StatefulWidget {
  const _SendActionButton({
    required this.tooltip,
    required this.onTap,
    required this.background,
    required this.foreground,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Color background;
  final Color foreground;
  final IconData icon;

  @override
  State<_SendActionButton> createState() => _SendActionButtonState();
}

class _SendActionButtonState extends State<_SendActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final warm = context.warm;
    final bg = enabled && _hovered && widget.background == warm.primary
        ? warm.primaryActive
        : widget.background;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(CladeRadius.control + 2),
            ),
            alignment: Alignment.center,
            child: Icon(widget.icon, size: 18, color: widget.foreground),
          ),
        ),
      ),
    );
  }
}
