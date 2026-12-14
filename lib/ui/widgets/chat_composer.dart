import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../services/chat_image_store.dart';
import '../../services/clipboard_image_service.dart';
import 'clade_ui.dart';

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.personaName,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
    this.humanizedPacing = true,
    this.onTogglePacing,
    this.onTypingActivity,
    this.allowImages = true,
  });

  final String personaName;
  final bool isGenerating;
  final void Function(String text, List<PendingChatImage> images) onSend;
  final VoidCallback onStop;
  final bool humanizedPacing;
  final VoidCallback? onTogglePacing;
  final VoidCallback? onTypingActivity;
  final bool allowImages;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final List<PendingChatImage> _pendingImages = [];
  bool _hasText = false;
  bool _focused = false;

  bool get _canSend => _hasText || _pendingImages.isNotEmpty;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  bool get _isMacOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final has = _controller.text.trim().isNotEmpty;
      if (has != _hasText) {
        setState(() => _hasText = has);
      }
      if (has) {
        widget.onTypingActivity?.call();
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
    if (text.isEmpty && _pendingImages.isEmpty) return;
    final images = List<PendingChatImage>.from(_pendingImages);
    _controller.clear();
    if (_pendingImages.isNotEmpty) {
      setState(() => _pendingImages.clear());
    }
    widget.onSend(text, images);
    _focusNode.requestFocus();
  }

  void _stageImages(List<PendingChatImage> candidates) {
    if (candidates.isEmpty || !mounted) return;
    final l10n = context.l10n;
    final remaining =
        ChatImageStore.maxImagesPerMessage - _pendingImages.length;
    if (remaining <= 0) {
      showCladeToast(
        context,
        l10n.maxImagesReachedToast(ChatImageStore.maxImagesPerMessage),
      );
      return;
    }

    final overflowed = candidates.length > remaining;
    final added = <PendingChatImage>[];
    for (final item in candidates.take(remaining)) {
      if (item.bytes.isEmpty) continue;
      if (item.bytes.length > ChatImageStore.maxRawFileBytes) {
        showCladeToast(
          context,
          l10n.imagePickFailedToast('Max 15 MB'),
          isError: true,
        );
        continue;
      }
      final mime = ChatImageStore.detectMimeType(
        item.bytes,
        fileName: item.fileName,
      );
      if (mime == null) continue;
      added.add(item);
    }

    if (added.isNotEmpty) {
      setState(() => _pendingImages.addAll(added));
      widget.onTypingActivity?.call();
      _focusNode.requestFocus();
    }
    if (overflowed) {
      showCladeToast(
        context,
        l10n.maxImagesReachedToast(ChatImageStore.maxImagesPerMessage),
      );
    }
  }

  Future<void> _handlePasteFromClipboard() async {
    final images = await ClipboardImageService.readClipboardImages();
    if (!mounted) return;
    if (images.isNotEmpty) {
      _stageImages(images);
      return;
    }

    // No image on clipboard: fall back to standard plain-text paste.
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final pasted = data?.text;
    if (pasted == null || pasted.isEmpty) return;

    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;
    final start =
        selection.isValid ? selection.start.clamp(0, text.length) : text.length;
    final end =
        selection.isValid ? selection.end.clamp(start, text.length) : text.length;
    final nextText = text.replaceRange(start, end, pasted);
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + pasted.length),
    );
  }

  Future<void> _pickImages() async {
    final l10n = context.l10n;
    final remaining =
        ChatImageStore.maxImagesPerMessage - _pendingImages.length;
    if (remaining <= 0) {
      showCladeToast(
        context,
        l10n.maxImagesReachedToast(ChatImageStore.maxImagesPerMessage),
      );
      return;
    }

    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.image,
        compressionQuality: 0,
        darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.compatible,
        ),
      );
      if (picked.isEmpty || !mounted) return;

      final candidates = <PendingChatImage>[];
      for (final file in picked) {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        candidates.add(PendingChatImage(bytes: bytes, fileName: file.name));
      }
      if (!mounted) return;
      _stageImages(candidates);
    } catch (e) {
      if (mounted) {
        showCladeToast(context, l10n.imagePickFailedToast(e), isError: true);
      }
    }
  }

  void _removePendingImage(int index) {
    if (index < 0 || index >= _pendingImages.length) return;
    setState(() => _pendingImages.removeAt(index));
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
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedSize(
                  duration: CladeMotion.fast,
                  curve: CladeMotion.editorial,
                  alignment: Alignment.topLeft,
                  child: _pendingImages.isNotEmpty
                      ? Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: SizedBox(
                            height: 68,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _pendingImages.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (ctx, i) {
                                final img = _pendingImages[i];
                                return _PendingImageThumbnail(
                                  bytes: img.bytes,
                                  removeTooltip: l10n.removeImageTooltip,
                                  onRemove: () => _removePendingImage(i),
                                );
                              },
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                Focus(
                  onKeyEvent: (node, event) {
                    if (!_isDesktop || event is! KeyDownEvent) {
                      return KeyEventResult.ignored;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.enter &&
                        !HardwareKeyboard.instance.isShiftPressed) {
                      _submit();
                      return KeyEventResult.handled;
                    }
                    final isPasteShortcut = widget.allowImages &&
                        event.logicalKey == LogicalKeyboardKey.keyV &&
                        (_isMacOS
                            ? (HardwareKeyboard.instance.isMetaPressed &&
                                !HardwareKeyboard.instance.isControlPressed &&
                                !HardwareKeyboard.instance.isAltPressed)
                            : (HardwareKeyboard.instance.isControlPressed &&
                                !HardwareKeyboard.instance.isMetaPressed &&
                                !HardwareKeyboard.instance.isAltPressed));
                    if (isPasteShortcut) {
                      unawaited(_handlePasteFromClipboard());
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
                    contextMenuBuilder: widget.allowImages
                        ? (ctx, editableTextState) {
                            final items = editableTextState
                                .contextMenuButtonItems
                                .map((item) {
                              if (item.type == ContextMenuButtonType.paste) {
                                return ContextMenuButtonItem(
                                  label: item.label,
                                  type: item.type,
                                  onPressed: () {
                                    ContextMenuController.removeAny();
                                    unawaited(_handlePasteFromClipboard());
                                  },
                                );
                              }
                              return item;
                            }).toList();
                            return AdaptiveTextSelectionToolbar.buttonItems(
                              anchors: editableTextState.contextMenuAnchors,
                              buttonItems: items,
                            );
                          }
                        : null,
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
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.allowImages) ...[
                              _ComposerIconButton(
                                tooltip: l10n.attachImageTooltip,
                                active: _pendingImages.isNotEmpty,
                                icon: Icons.image_outlined,
                                onTap: _pickImages,
                              ),
                              if (widget.onTogglePacing != null)
                                const SizedBox(width: 6),
                            ],
                            if (widget.onTogglePacing != null)
                              _ComposerTogglePill(
                                tooltip: widget.humanizedPacing
                                    ? l10n.pacingHumanizedTooltip
                                    : l10n.pacingStreamTooltip,
                                active: widget.humanizedPacing,
                                icon: widget.humanizedPacing
                                    ? Icons.forum_outlined
                                    : Icons.subject_rounded,
                                label: widget.humanizedPacing
                                    ? l10n.pacingHumanized
                                    : l10n.pacingStream,
                                onTap: widget.onTogglePacing!,
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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
                        onTap: _canSend ? _submit : null,
                        background: _canSend
                            ? warm.primary
                            : warm.primaryDisabled,
                        foreground:
                            _canSend ? warm.onPrimary : warm.mutedSoft,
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

class _PendingImageThumbnail extends StatelessWidget {
  const _PendingImageThumbnail({
    required this.bytes,
    required this.removeTooltip,
    required this.onRemove,
  });

  final Uint8List bytes;
  final String removeTooltip;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final cachePx =
        (64 * MediaQuery.devicePixelRatioOf(context)).round().clamp(64, 256);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 64,
          height: 64,
          margin: const EdgeInsets.only(top: 4, right: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(CladeRadius.tile),
            border: Border.all(color: warm.hairline),
            color: warm.surfaceSoft,
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.memory(
            bytes,
            cacheWidth: cachePx,
            cacheHeight: cachePx,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Center(
              child: Icon(
                Icons.broken_image_outlined,
                size: 20,
                color: warm.mutedSoft,
              ),
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Tooltip(
            message: removeTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: onRemove,
                child: Container(
                  width: 19,
                  height: 19,
                  decoration: const BoxDecoration(
                    // Intentional Clade high-contrast inverted scrim badge (#181715 / #FAF9F5)
                    // so the dismiss icon stays legible over bright photos in both themes.
                    color: Color(0xDD181715),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.close_rounded,
                    size: 12,
                    color: Color(0xFFFAF9F5),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ComposerIconButton extends StatelessWidget {
  const _ComposerIconButton({
    required this.tooltip,
    required this.active,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final bool active;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4.5),
            decoration: BoxDecoration(
              color: active ? warm.primaryWash : warm.surfaceSoft,
              borderRadius: BorderRadius.circular(CladeRadius.tag),
              border: Border.all(
                color: active
                    ? warm.primary.withValues(alpha: 0.30)
                    : warm.hairline,
              ),
            ),
            child: Icon(
              icon,
              size: 15,
              color: active ? warm.primary : warm.muted,
            ),
          ),
        ),
      ),
    );
  }
}

class _ComposerTogglePill extends StatelessWidget {
  const _ComposerTogglePill({
    required this.tooltip,
    required this.active,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final String tooltip;
  final bool active;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: active ? warm.primaryWash : warm.surfaceSoft,
              borderRadius: BorderRadius.circular(CladeRadius.tag),
              border: Border.all(
                color: active
                    ? warm.primary.withValues(alpha: 0.30)
                    : warm.hairline,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 13,
                  color: active ? warm.primary : warm.muted,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    color: active ? warm.primary : warm.muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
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
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(
              end: (enabled && _hovered && widget.background == warm.primary)
                  ? 1.0
                  : 0.0,
            ),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, t, inner) {
              final effectiveBg = widget.background == warm.primary
                  ? Color.lerp(warm.primary, warm.primaryActive, t)!
                  : bg;
              return Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: effectiveBg,
                  borderRadius: BorderRadius.circular(CladeRadius.tooltip),
                ),
                alignment: Alignment.center,
                child: inner,
              );
            },
            child: Icon(widget.icon, size: 18, color: widget.foreground),
          ),
        ),
      ),
    );
  }
}
