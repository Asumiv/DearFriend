import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.personaName,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
  });

  final String personaName;
  final bool isGenerating;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _hasText = false;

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

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            warm.canvas.withValues(alpha: 0.0),
            warm.canvas.withValues(alpha: 0.92),
            warm.canvas,
          ],
          stops: const [0.0, 0.28, 1.0],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
            decoration: BoxDecoration(
              color: warm.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: warm.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Focus(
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
                      textInputAction: _isDesktop
                          ? TextInputAction.newline
                          : TextInputAction.newline,
                      style: TextStyle(
                        color: warm.textPrimary,
                        fontSize: 15,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        hintText: '和 ${widget.personaName} 聊点什么…',
                        hintStyle: TextStyle(
                          color: warm.textMuted,
                          fontSize: 14.5,
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        isDense: true,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: widget.isGenerating
                      ? IconButton.filled(
                          tooltip: '停止生成',
                          onPressed: widget.onStop,
                          style: IconButton.styleFrom(
                            backgroundColor: warm.textPrimary,
                            foregroundColor: warm.canvas,
                            minimumSize: const Size(38, 38),
                          ),
                          icon: const Icon(Icons.stop_rounded, size: 20),
                        )
                      : IconButton.filled(
                          tooltip: _isDesktop ? '发送 (Enter)' : '发送',
                          onPressed: _hasText ? _submit : null,
                          style: IconButton.styleFrom(
                            backgroundColor: warm.accent,
                            disabledBackgroundColor:
                                warm.border.withValues(alpha: 0.8),
                            foregroundColor: Colors.white,
                            disabledForegroundColor: warm.textMuted,
                            minimumSize: const Size(38, 38),
                          ),
                          icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
