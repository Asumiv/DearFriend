import 'dart:io';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/persona.dart';
import 'chat_markdown.dart';
import 'chat_reading_body.dart';
import 'clade_ui.dart';
import 'persona_avatar.dart';

class TimeDivider extends StatelessWidget {
  const TimeDivider({super.key, required this.timestamp});

  final DateTime timestamp;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Row(
        children: [
          Expanded(child: Divider(color: warm.hairlineSoft, height: 1)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              context.l10n.chatTimeLabel(timestamp),
              style: CladeFonts.mono(
                context,
                size: 11,
                color: warm.mutedSoft,
                letterSpacing: 0.3,
              ),
            ),
          ),
          Expanded(child: Divider(color: warm.hairlineSoft, height: 1)),
        ],
      ),
    );
  }
}

enum ChatMessageAction {
  copy, quote, favorite, saveMemory, exclude, pin, edit,
  regenerate, branch, select, delete,
}

class MessageBubble extends StatefulWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.persona,
    this.showAssistantHeader = true,
    this.showTimestamp = true,
    this.isStreaming = false,
    this.onReadingLayoutChanged,
    this.isLastAssistant = false,
    this.imageFileResolver,
    this.onRegenerate,
    this.onDelete,
    this.onAction,
    this.quotedMessage,
    this.onOpenQuote,
    this.selectionMode = false,
    this.selected = false,
  });

  final ChatMessage message;
  final Persona persona;
  final bool showAssistantHeader;
  final bool showTimestamp;
  final bool isStreaming;
  final VoidCallback? onReadingLayoutChanged;
  final bool isLastAssistant;
  final File? Function(String storedPath)? imageFileResolver;
  final VoidCallback? onRegenerate;
  final VoidCallback? onDelete;
  final ValueChanged<ChatMessageAction>? onAction;
  final ChatMessage? quotedMessage;
  final VoidCallback? onOpenQuote;
  final bool selectionMode;
  final bool selected;

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble> {
  final ValueNotifier<bool> _hoveredNotifier = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _hoveredNotifier.dispose();
    super.dispose();
  }

  void _copyContent() {
    copyChatText(context, widget.message.content);
  }

  Widget _readingBody(Widget child) {
    if (widget.isStreaming) return child;
    return FoldableChatBody(
      key: ValueKey((widget.message.personaId, widget.message.id)),
      messageId: widget.message.id,
      onReadingLayoutChanged: widget.onReadingLayoutChanged,
      child: child,
    );
  }

  List<(ChatMessageAction, IconData, String)> _menuItems(AppL10n t) {
    final message = widget.message;
    final managed = widget.onAction != null;
    return [
      if (message.content.trim().isNotEmpty)
        (ChatMessageAction.copy, Icons.copy_rounded, t.copyContent),
      if (managed && message.isValidHistoryMessage) ...[
        (ChatMessageAction.quote, Icons.reply_rounded, t.chatQuoteReply),
        (ChatMessageAction.favorite, message.favorite ? Icons.star : Icons.star_border, message.favorite ? t.chatUnfavorite : t.chatFavorite),
        if (!message.excludedFromContext)
          (ChatMessageAction.saveMemory, Icons.bookmark_add_outlined, t.chatSaveMemory),
        if (!message.isLocalCare)
          (ChatMessageAction.exclude, Icons.visibility_off_outlined, message.excludedFromContext ? t.chatInclude : t.chatExclude),
        (ChatMessageAction.pin, Icons.push_pin_outlined, message.pinned ? t.chatUnpin : t.chatPin),
        (ChatMessageAction.edit, Icons.edit_outlined, t.chatEditMessage),
      ],
      if (message.role == MessageRole.assistant && (managed || widget.onRegenerate != null))
        (ChatMessageAction.regenerate, Icons.refresh_rounded, t.regenerateReply),
      if (managed) ...[
        (ChatMessageAction.branch, Icons.call_split_rounded, t.chatBranch),
        (ChatMessageAction.select, Icons.checklist_rounded, t.chatSelect),
      ],
      if (managed || widget.onDelete != null)
        (ChatMessageAction.delete, Icons.delete_outline_rounded, t.deleteMessage),
    ];
  }

  void _takeAction(ChatMessageAction action) {
    if (action == ChatMessageAction.copy) {
      _copyContent();
    } else if (widget.onAction case final callback?) {
      callback(action);
    } else if (action == ChatMessageAction.regenerate) {
      widget.onRegenerate?.call();
    } else if (action == ChatMessageAction.delete) {
      widget.onDelete?.call();
    }
  }

  Future<void> _showDesktopActions(TapDownDetails details) async {
    final options = _menuItems(context.l10n);
    if (options.isEmpty) return;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final point = overlay.globalToLocal(details.globalPosition);
    final result = await showMenu<ChatMessageAction>(
      context: context,
      position: RelativeRect.fromSize(point & const Size(1, 1), overlay.size),
      items: [
        for (final (action, icon, title) in options)
          PopupMenuItem(
            value: action,
            child: Row(children: [
              Icon(icon, size: 18),
              const SizedBox(width: 8),
              Flexible(child: Text(title)),
            ]),
          ),
      ],
    );
    if (mounted && result != null) _takeAction(result);
  }

  Future<void> _showMobileActions() async {
    final warm = context.warm;
    final options = _menuItems(context.l10n);
    if (options.isEmpty) return;
    final result = await showModalBottomSheet<ChatMessageAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: warm.canvas,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(CladeRadius.modal)),
        side: BorderSide(color: warm.hairline),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .78),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
            children: [
              Center(child: Text(ctx.l10n.formatFriendlyTime(widget.message.createdAt))),
              const SizedBox(height: 10),
              CladeSetCard(children: [
                for (final (action, icon, title) in options)
                  CladeSetRow(
                    leading: Icon(icon, size: 18,
                        color: action == ChatMessageAction.delete ? warm.danger : warm.muted),
                    title: title,
                    onTap: () => Navigator.pop(ctx, action),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
    if (mounted && result != null) _takeAction(result);
  }

  Widget _managementHeader(BuildContext context, bool isUser) {
    final message = widget.message;
    final quoted = widget.quotedMessage;
    if (message.replyToMessageId == null && !message.favorite && !message.pinned &&
        !message.excludedFromContext && message.alternativeToId == null) {
      return const SizedBox.shrink();
    }
    final t = context.l10n;
    final warm = context.warm;
    final quote = quoted == null ? t.chatQuoteUnavailable
        : quoted.content.trim().isEmpty ? t.chatImageAttachment
        : quoted.content.trim().replaceAll('\n', ' ');
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 2),
        child: Wrap(
          spacing: 8, runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (message.replyToMessageId != null)
              InkWell(
                key: ValueKey('chat-quote-${message.id}'),
                onTap: widget.onOpenQuote,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 210),
                  child: Text('↪ $quote', maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: warm.muted)),
                ),
              ),
            if (message.favorite) Tooltip(message: t.chatFavorite,
                child: Icon(Icons.star, size: 14, color: warm.primary)),
            if (message.pinned) Tooltip(message: t.chatPin,
                child: Icon(Icons.push_pin, size: 14, color: warm.primary)),
            if (message.alternativeToId != null) Text(t.chatAlternative,
                style: TextStyle(fontSize: 11, color: warm.muted)),
            if (message.excludedFromContext) Text(t.chatLocalOnly,
                style: TextStyle(fontSize: 11, color: warm.muted)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isUser = widget.message.role == MessageRole.user;
    return MouseRegion(
      onEnter: (_) => _hoveredNotifier.value = true,
      onExit: (_) => _hoveredNotifier.value = false,
      child: GestureDetector(
        key: ValueKey('managed-message-${widget.message.id}'),
        behavior: HitTestBehavior.opaque,
        onLongPress: _showMobileActions,
        onSecondaryTapDown: _showDesktopActions,
        onTap: widget.selectionMode ? () => widget.onAction?.call(ChatMessageAction.select) : null,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: widget.selected ? context.warm.primaryWash : null,
            borderRadius: BorderRadius.circular(CladeRadius.tile),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _managementHeader(context, isUser),
              isUser ? _buildUserBubble(context) : _buildAssistantBubble(context),
              if (widget.selectionMode)
                Align(
                  alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Checkbox(
                    value: widget.selected,
                    onChanged: (_) => widget.onAction?.call(ChatMessageAction.select),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUserBubble(BuildContext context) {
    final warm = context.warm;
    final hasText = widget.message.content.trim().isNotEmpty;
    final hasImages = widget.message.hasImages;
    final textStyle = TextStyle(color: warm.ink, fontSize: 14.5, height: 1.58);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (widget.message.isFromExternalIm)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _MessageSourceChip(
                label: widget.message.qqMember == null ? _resolveSourceLabel(context, widget.message.source)
                    : context.l10n.qqMemberShortLabel(widget.message.qqMember!.groupId, widget.message.qqMember!.senderId),
              ),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: hasImages && !hasText
                  ? const EdgeInsets.all(6)
                  : const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
              decoration: BoxDecoration(
                color: warm.userBubble,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(CladeRadius.box),
                  topRight: Radius.circular(CladeRadius.box),
                  bottomLeft: Radius.circular(CladeRadius.box),
                  bottomRight: Radius.circular(5),
                ),
                border: Border.all(color: warm.hairline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (hasImages)
                    _BubbleImageGrid(
                      imagePaths: widget.message.imagePaths,
                      imageFileResolver: widget.imageFileResolver,
                    ),
                  if (hasImages && hasText) const SizedBox(height: 8),
                  if (hasText)
                    _readingBody(
                      ChatMarkdown.mayContainFence(widget.message.content)
                          ? ChatMarkdown(
                              data: widget.message.content,
                              styleSheet: _markdownStyle(context),
                              literalUserStyle: textStyle,
                            )
                          : SelectableText(widget.message.content, style: textStyle),
                    ),
                ],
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
        top: widget.showAssistantHeader ? 16 : 4,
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
                    style: CladeFonts.serif(
                      context,
                      size: 15.5,
                      color: warm.ink,
                    ),
                  ),
                  if (widget.showTimestamp) ...[
                    const SizedBox(width: 8),
                    _bubbleTime(context),
                  ],
                  if (widget.message.isProactive) ...[
                    const SizedBox(width: 6),
                    _MessageSourceChip(
                      label: context.l10n.proactiveBadgeLabel,
                      accent: true,
                    ),
                  ] else if (widget.message.isFromExternalIm) ...[
                    const SizedBox(width: 6),
                    _MessageSourceChip(
                      label: _resolveSourceLabel(context, widget.message.source),
                    ),
                  ],
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
            decoration: BoxDecoration(
              color: isError ? warm.dangerWash : warm.surfaceSoft,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(widget.showAssistantHeader ? 5 : 14),
                topRight: const Radius.circular(CladeRadius.box),
                bottomLeft: const Radius.circular(CladeRadius.box),
                bottomRight: const Radius.circular(CladeRadius.box),
              ),
              border: Border.all(
                color: isError
                    ? warm.danger.withValues(alpha: 0.40)
                    : warm.hairlineSoft,
              ),
            ),
            child: isError
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: warm.danger,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: _readingBody(SelectableText(
                          widget.message.content,
                          style: TextStyle(
                            color: warm.danger,
                            fontSize: 13.5,
                            height: 1.55,
                          ),
                        )),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.message.hasImages) ...[
                        _BubbleImageGrid(
                          imagePaths: widget.message.imagePaths,
                          imageFileResolver: widget.imageFileResolver,
                        ),
                        if (widget.message.content.trim().isNotEmpty)
                          const SizedBox(height: 8),
                      ],
                      if (widget.message.content.trim().isNotEmpty)
                        _readingBody(ChatMarkdown(
                          data: widget.message.content,
                          styleSheet: _markdownStyle(context),
                        )),
                    ],
                  ),
          ),
          _buildHoverActions(context, alignEnd: false),
        ],
      ),
    );
  }

  Widget _bubbleTime(BuildContext context) => Text(
    context.l10n.chatTimeLabel(widget.message.createdAt),
    style: CladeFonts.mono(context, size: 11, color: context.warm.mutedSoft),
  );

  Widget _buildHoverActions(BuildContext context, {required bool alignEnd}) {
    final warm = context.warm;
    return Row(
      mainAxisAlignment: alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: [
        if (widget.showTimestamp && (alignEnd || !widget.showAssistantHeader))
          Padding(padding: const EdgeInsets.only(top: 5, right: 6), child: _bubbleTime(context)),
        Flexible(
          child: ValueListenableBuilder<bool>(
            valueListenable: _hoveredNotifier,
            builder: (context, hovered, child) {
              return AnimatedOpacity(
                duration: CladeMotion.fast,
                curve: CladeMotion.editorial,
                opacity: hovered ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !hovered,
                  child: child,
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Row(
                mainAxisAlignment:
                    alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.message.isProactive) ...[
                    _MessageSourceChip(
                      label: context.l10n.proactiveBadgeLabel,
                      accent: true,
                    ),
                    const SizedBox(width: 6),
                  ] else if (widget.message.isFromExternalIm) ...[
                    _MessageSourceChip(
                      label: _resolveSourceLabel(context, widget.message.source),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (widget.message.content.trim().isNotEmpty)
                    _TinyActionButton(
                      icon: Icons.copy_rounded,
                      tooltip: context.l10n.copy,
                      onTap: _copyContent,
                    ),
                  if (widget.isLastAssistant && widget.onRegenerate != null)
                    _TinyActionButton(
                      icon: Icons.refresh_rounded,
                      tooltip: context.l10n.regenerate,
                      onTap: widget.onRegenerate!,
                    ),
                  if (widget.onAction != null)
                    _TinyActionButton(
                      icon: Icons.more_horiz_rounded,
                      tooltip: context.l10n.moreActions,
                      onTap: _showMobileActions,
                    ),
                  if (widget.onDelete != null)
                    _TinyActionButton(
                      icon: Icons.delete_outline_rounded,
                      tooltip: context.l10n.delete,
                      color: warm.danger,
                      onTap: widget.onDelete!,
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final warm = context.warm;
    final sans = CladeFonts.sansFamily;
    final sansFallback = CladeFonts.sansFallback;

    return MarkdownStyleSheet(
      p: TextStyle(
        color: warm.bodyStrong,
        fontSize: 14.5,
        height: 1.65,
        fontFamily: sans,
        fontFamilyFallback: sansFallback,
      ),
      h1: CladeFonts.serif(context, size: 21, height: 1.3),
      h2: CladeFonts.serif(context, size: 18.5, height: 1.32),
      h3: CladeFonts.serif(context, size: 16.5, height: 1.35),
      strong: TextStyle(
        color: warm.ink,
        fontWeight: FontWeight.w600,
      ),
      code: CladeFonts.mono(
        context,
        size: 12.5,
        color: warm.primary,
      ).copyWith(backgroundColor: warm.canvas),
      codeblockPadding: const EdgeInsets.all(12),
      codeblockDecoration: BoxDecoration(
        color: warm.canvas,
        borderRadius: BorderRadius.circular(CladeRadius.tooltip),
        border: Border.all(color: warm.hairline),
      ),
      blockquoteDecoration: BoxDecoration(
        color: warm.canvas.withValues(alpha: 0.6),
        border: Border(left: BorderSide(color: warm.primary, width: 2.5)),
      ),
      blockquotePadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      listBullet: TextStyle(color: warm.muted, fontSize: 14.5),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: warm.hairline)),
      ),
    );
  }
}

class _TinyActionButton extends StatefulWidget {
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
  State<_TinyActionButton> createState() => _TinyActionButtonState();
}

class _TinyActionButtonState extends State<_TinyActionButton> {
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
          onTap: widget.onTap,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, t, _) {
              final idleIconColor =
                  widget.color?.withValues(alpha: 0.78) ?? warm.mutedSoft;
              final hoverIconColor = widget.color ?? warm.ink;
              return Container(
                margin: const EdgeInsets.only(left: 2),
                padding: const EdgeInsets.all(4.5),
                decoration: BoxDecoration(
                  color: Color.lerp(Colors.transparent, warm.surfaceCard, t),
                  borderRadius: BorderRadius.circular(CladeRadius.tag),
                ),
                child: Icon(
                  widget.icon,
                  size: 13.5,
                  color: Color.lerp(idleIconColor, hoverIconColor, t),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

String _resolveSourceLabel(BuildContext context, String? source) {
  if (source == 'wechat_clawbot') {
    return context.l10n.imSourceBadgeWechat;
  }
  return context.l10n.imSourceBadgeQq;
}

class _BubbleImageGrid extends StatelessWidget {
  const _BubbleImageGrid({
    required this.imagePaths,
    required this.imageFileResolver,
  });

  final List<String> imagePaths;
  final File? Function(String storedPath)? imageFileResolver;

  File? _resolve(String path) {
    if (imageFileResolver != null) return imageFileResolver!(path);
    if (path.trim().isEmpty) return null;
    return File(path);
  }

  void _openLightbox(BuildContext context, File file) {
    final l10n = context.l10n;
    showDialog<void>(
      context: context,
      // Intentional Clade dark photo lightbox scrim for clear image viewing
      // across both light and dark themes.
      barrierColor: const Color(0xE0181715),
      builder: (ctx) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.of(ctx).pop(),
                behavior: HitTestBehavior.opaque,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: InteractiveViewer(
                      minScale: 0.7,
                      maxScale: 4.0,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(CladeRadius.tile),
                        child: Image.file(
                          file,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 18,
              right: 18,
              child: Tooltip(
                message: l10n.closeImagePreviewTooltip,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => Navigator.of(ctx).pop(),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: const BoxDecoration(
                        // Intentional inverted lightbox control (#181715 / #FAF9F5)
                        color: Color(0xCC181715),
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: Color(0xFFFAF9F5),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final isSingle = imagePaths.length == 1;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final thumbCacheWidth =
        ((isSingle ? 260 : 120) * dpr).round().clamp(120, 1024);

    Widget buildUnavailable() {
      return Container(
        width: isSingle ? 180 : 116,
        height: isSingle ? 110 : 116,
        decoration: BoxDecoration(
          color: warm.surfaceSoft,
          borderRadius: BorderRadius.circular(CladeRadius.tile),
          border: Border.all(color: warm.hairline),
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 20,
              color: warm.mutedSoft,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.imageUnavailableLabel,
              style: TextStyle(color: warm.mutedSoft, fontSize: 11),
            ),
          ],
        ),
      );
    }

    Widget buildTile(String path) {
      final file = _resolve(path);
      if (file == null) {
        return buildUnavailable();
      }

      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => _openLightbox(context, file),
          child: Container(
            constraints: isSingle
                ? const BoxConstraints(
                    minWidth: 120,
                    minHeight: 88,
                    maxWidth: 260,
                    maxHeight: 260,
                  )
                : const BoxConstraints.tightFor(width: 120, height: 120),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(CladeRadius.tile),
              border: Border.all(color: warm.hairlineSoft),
              color: warm.surfaceSoft,
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.file(
              file,
              cacheWidth: thumbCacheWidth,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => buildUnavailable(),
            ),
          ),
        ),
      );
    }

    if (isSingle) {
      return buildTile(imagePaths.first);
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final p in imagePaths) buildTile(p)],
    );
  }
}

class _MessageSourceChip extends StatelessWidget {
  const _MessageSourceChip({
    required this.label,
    this.accent = false,
  });

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: accent ? warm.primaryWash : warm.surfaceCard,
        borderRadius: BorderRadius.circular(CladeRadius.tag),
        border: Border.all(
          color: accent
              ? warm.primary.withValues(alpha: 0.32)
              : warm.hairline,
        ),
      ),
      child: Text(
        label,
        style: CladeFonts.mono(
          context,
          size: 9.5,
          color: accent ? warm.primary : warm.muted,
          weight: FontWeight.w600,
        ),
      ),
    );
  }
}
