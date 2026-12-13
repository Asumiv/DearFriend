import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:intl/intl.dart';

import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/persona.dart';
import 'persona_avatar.dart';

class TimeDivider extends StatelessWidget {
  const TimeDivider({super.key, required this.timestamp});

  final DateTime timestamp;

  static String formatFriendly(DateTime dt, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final date = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(date).inDays;
    final hm = DateFormat('HH:mm').format(dt);

    if (diffDays == 0) return '今天 $hm';
    if (diffDays == 1) return '昨天 $hm';
    if (dt.year == current.year) {
      return DateFormat('M月d日 HH:mm').format(dt);
    }
    return DateFormat('yyyy年M月d日 HH:mm').format(dt);
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Center(
        child: Text(
          formatFriendly(timestamp),
          style: TextStyle(
            color: warm.textMuted,
            fontSize: 11.5,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }
}

class MessageBubble extends StatefulWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.persona,
    this.showAssistantHeader = true,
    this.isLastAssistant = false,
    this.onRegenerate,
    this.onDelete,
  });

  final ChatMessage message;
  final Persona persona;
  final bool showAssistantHeader;
  final bool isLastAssistant;
  final VoidCallback? onRegenerate;
  final VoidCallback? onDelete;

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble> {
  bool _hovered = false;

  void _copyContent() {
    Clipboard.setData(ClipboardData(text: widget.message.content));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已复制到剪贴板'),
        duration: Duration(seconds: 1),
      ),
    );
  }

  void _showMobileActions() {
    final warm = context.warm;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: warm.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    TimeDivider.formatFriendly(widget.message.createdAt),
                    style: TextStyle(color: warm.textMuted, fontSize: 12),
                  ),
                ),
                ListTile(
                  leading: Icon(Icons.copy_rounded, color: warm.textSecondary),
                  title: const Text('复制内容'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _copyContent();
                  },
                ),
                if (widget.isLastAssistant && widget.onRegenerate != null)
                  ListTile(
                    leading:
                        Icon(Icons.refresh_rounded, color: warm.textSecondary),
                    title: const Text('重新生成回复'),
                    onTap: () {
                      Navigator.pop(ctx);
                      widget.onRegenerate!();
                    },
                  ),
                if (widget.onDelete != null)
                  ListTile(
                    leading:
                        Icon(Icons.delete_outline_rounded, color: warm.danger),
                    title: Text('删除此条消息', style: TextStyle(color: warm.danger)),
                    onTap: () {
                      Navigator.pop(ctx);
                      widget.onDelete!();
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isUser = widget.message.role == MessageRole.user;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onLongPress: _showMobileActions,
        child: isUser ? _buildUserBubble(context) : _buildAssistantBubble(context),
      ),
    );
  }

  Widget _buildUserBubble(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                color: warm.userBubble,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(20),
                  topRight: Radius.circular(20),
                  bottomLeft: Radius.circular(20),
                  bottomRight: Radius.circular(6),
                ),
              ),
              child: SelectableText(
                widget.message.content,
                style: TextStyle(
                  color: warm.textPrimary,
                  fontSize: 15,
                  height: 1.55,
                ),
              ),
            ),
          ),
          _buildHoverActions(context, alignEnd: true),
        ],
      ),
    );
  }

  Widget _buildAssistantBubble(BuildContext context) {
    final warm = context.warm;
    final isError = widget.message.isError;

    return Padding(
      padding: EdgeInsets.only(
        top: widget.showAssistantHeader ? 14 : 4,
        bottom: 2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showAssistantHeader)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  PersonaAvatar(persona: widget.persona, size: 24),
                  const SizedBox(width: 8),
                  Text(
                    widget.persona.name,
                    style: TextStyle(
                      color: warm.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          Container(
            padding: isError
                ? const EdgeInsets.symmetric(horizontal: 14, vertical: 10)
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isError
                  ? warm.danger.withValues(alpha: 0.08)
                  : warm.surface,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(6),
                topRight: Radius.circular(18),
                bottomLeft: Radius.circular(18),
                bottomRight: Radius.circular(18),
              ),
              border: Border.all(
                color: isError
                    ? warm.danger.withValues(alpha: 0.35)
                    : warm.border.withValues(alpha: 0.75),
              ),
            ),
            child: isError
                ? SelectableText(
                    widget.message.content,
                    style: TextStyle(
                      color: warm.danger,
                      fontSize: 14,
                      height: 1.5,
                    ),
                  )
                : MarkdownBody(
                    data: widget.message.content,
                    selectable: true,
                    styleSheet: _markdownStyle(context),
                  ),
          ),
          _buildHoverActions(context, alignEnd: false),
        ],
      ),
    );
  }

  Widget _buildHoverActions(BuildContext context, {required bool alignEnd}) {
    final warm = context.warm;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 140),
      opacity: _hovered ? 1 : 0,
      child: IgnorePointer(
        ignoring: !_hovered,
        child: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            mainAxisAlignment:
                alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [
              Text(
                DateFormat('HH:mm').format(widget.message.createdAt),
                style: TextStyle(color: warm.textMuted, fontSize: 11),
              ),
              const SizedBox(width: 6),
              _TinyActionButton(
                icon: Icons.copy_rounded,
                tooltip: '复制',
                onTap: _copyContent,
              ),
              if (widget.isLastAssistant && widget.onRegenerate != null)
                _TinyActionButton(
                  icon: Icons.refresh_rounded,
                  tooltip: '重新生成',
                  onTap: widget.onRegenerate!,
                ),
              if (widget.onDelete != null)
                _TinyActionButton(
                  icon: Icons.delete_outline_rounded,
                  tooltip: '删除',
                  color: warm.danger,
                  onTap: widget.onDelete!,
                ),
            ],
          ),
        ),
      ),
    );
  }

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final warm = context.warm;
    final fontFamily = AppTheme.platformFontFamily;
    final fontFallback = AppTheme.platformFontFallback;
    return MarkdownStyleSheet(
      p: TextStyle(
        color: warm.textPrimary,
        fontSize: 15,
        height: 1.62,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
      ),
      h1: TextStyle(
        color: warm.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
      ),
      h2: TextStyle(
        color: warm.textPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
      ),
      h3: TextStyle(
        color: warm.textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
      ),
      code: TextStyle(
        color: warm.accent,
        backgroundColor: warm.surfaceElevated,
        fontSize: 13.5,
        fontFamily: AppTheme.isWindowsDesktop ? 'Consolas' : 'monospace',
        fontFamilyFallback: fontFallback,
      ),
      codeblockDecoration: BoxDecoration(
        color: warm.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: warm.border),
      ),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: warm.accent, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.only(left: 12),
      listBullet: TextStyle(color: warm.textSecondary, fontSize: 15),
    );
  }
}

class _TinyActionButton extends StatelessWidget {
  const _TinyActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 14, color: color ?? warm.textMuted),
        ),
      ),
    );
  }
}
