import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../data/repositories/chat_draft_store.dart';
import '../../services/chat_image_store.dart';
import '../../services/clipboard_image_service.dart';
import 'clade_ui.dart';

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.personaName,
    required this.isGenerating,
    required this.onDispatch,
    this.draft = const ChatDraft(),
    this.onDraftChanged,
    this.canDispatch,
    this.navigationRevision = 0,
    this.readDraftRevision,
    this.commitInProgress = false,
    this.ctrlEnterToSend = false,
    this.onToggleShortcut,
    this.onRetry,
    required this.onStop,
    this.humanizedPacing = true,
    this.onTogglePacing,
    this.onTypingActivity,
    this.allowImages = true,
  });

  final String personaName;
  final bool isGenerating;
  /// Call accept only after the local user turn has been committed. Nothing has
  /// reached a provider or IM merely because the Undo button was displayed.
  final Future<void> Function(String, List<PendingChatImage>, int?, VoidCallback) onDispatch;
  final int Function()? readDraftRevision;
  final ChatDraft draft;
  final Future<void> Function(ChatDraft draft, bool imagesChanged)? onDraftChanged;
  final bool Function()? canDispatch;
  final int navigationRevision;
  final bool commitInProgress;
  final bool ctrlEnterToSend;
  final VoidCallback? onToggleShortcut;
  final VoidCallback? onRetry;
  final VoidCallback onStop;
  final bool humanizedPacing;
  final VoidCallback? onTogglePacing;
  final VoidCallback? onTypingActivity;
  final bool allowImages;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final List<PendingChatImage> _pendingImages = [];
  bool _hasText = false;
  bool _focused = false;
  Timer? _pending;
  int? _armedRevision;
  bool _dispatching = false;
  bool _restoring = false;
  bool _draftWriteWarning = false;
  bool get _locked => _pending != null || _dispatching || widget.commitInProgress;
  static const _grace = Duration(seconds: 3);

  void _persist({bool imagesChanged = false}) {
    if (_restoring) return;
    final save = widget.onDraftChanged;
    if (save == null) return;
    final snapshot = ChatDraft(text: _controller.text, images: List.unmodifiable(_pendingImages));
    unawaited(save(snapshot, imagesChanged).then<void>((_) {
      _draftWriteWarning = false;
    }, onError: (Object _) {
      if (mounted && !_draftWriteWarning) {
        _draftWriteWarning = true;
        showCladeToast(context, context.l10n.draftSaveFailed, isError: true);
      }
    }));
  }

  void _restore(ChatDraft draft) {
    _restoring = true;
    if (_controller.text != draft.text) {
      _controller.value = TextEditingValue(text: draft.text, selection: TextSelection.collapsed(offset: draft.text.length));
    }
    _pendingImages..clear()..addAll(draft.images);
    _hasText = draft.text.trim().isNotEmpty;
    _restoring = false;
  }

  @override
  void didUpdateWidget(ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.navigationRevision != oldWidget.navigationRevision ||
        !(widget.canDispatch?.call() ?? true)) {
      _cancel();
    }
    if (!identical(oldWidget.draft, widget.draft)) _restore(widget.draft);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancel();
  }

  void _cancel() {
    if (_pending == null) return;
    _pending!.cancel();
    setState(() => _pending = null);
  }

  bool get _canSend => _hasText || _pendingImages.isNotEmpty;

  bool get _isDesktop =>
      !kIsWeb && const {TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}.contains(defaultTargetPlatform);

  bool get _isMacOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restore(widget.draft);
    var lastText = _controller.text;
    _controller.addListener(() {
      final changed = lastText != _controller.text;
      lastText = _controller.text;
      if (_restoring || !changed) return;
      _persist();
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
    _pending?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _submit() {
    if (_locked || !_canSend || widget.isGenerating || !(widget.canDispatch?.call() ?? true)) return;
    _armedRevision = widget.readDraftRevision?.call();
    setState(() => _pending = Timer(_grace, _dispatch));
  }

  Future<void> _dispatch() async {
    if (!mounted || _pending == null) return;
    final allowed = (widget.canDispatch?.call() ?? true) && !widget.isGenerating &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    _pending!.cancel();
    setState(() { _pending = null; _dispatching = allowed; });
    if (!allowed) return;
    final text = _controller.text.trim();
    final images = List<PendingChatImage>.of(_pendingImages);
    var accepted = false;
    void accept() {
      accepted = true;
      if (!mounted) return;
      setState(() { _restore(const ChatDraft()); _dispatching = false; });
    }
    try {
      await widget.onDispatch(text, images, _armedRevision, accept);
    } catch (_) {
      if (mounted && !accepted) {
        showCladeToast(context, context.l10n.sendFailedLocal, isError: true);
      }
    } finally {
      if (!accepted && mounted) setState(() => _dispatching = false);
    }
  }

  void _stageImages(List<PendingChatImage> candidates) {
    if (candidates.isEmpty || !mounted || _locked) return;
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
      _persist(imagesChanged: true);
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
    if (_locked || pasted == null || pasted.isEmpty) return;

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
    if (_locked) return;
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
      for (final file in picked.take(remaining)) {
        if ((await file.length() ?? 0) > ChatImageStore.maxRawFileBytes) {
          if (mounted) showCladeToast(context, l10n.imagePickFailedToast('Max 15 MB'), isError: true);
          continue;
        }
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
    if (_locked || index < 0 || index >= _pendingImages.length) return;
    setState(() => _pendingImages.removeAt(index));
    _persist(imagesChanged: true);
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
                if (widget.onRetry != null)
                  Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                    icon: const Icon(Icons.refresh, size: 15),
                    label: Text(l10n.retryLastReply), onPressed: _locked ? null : widget.onRetry,
                  )),
                if (_pending != null)
                  Row(children: [
                    Expanded(child: Text(l10n.pendingSendHint)),
                    TextButton.icon(onPressed: _cancel, icon: const Icon(Icons.undo, size: 16), label: Text(l10n.undoPendingSend)),
                  ]),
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
                    final kb = HardwareKeyboard.instance;
                    final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
                    if (enter) {
                      // Let the platform IME commit its candidate rather than submit.
                      final composing = _controller.value.composing;
                      if (composing.isValid && !composing.isCollapsed) return KeyEventResult.skipRemainingHandlers;
                      if (kb.isShiftPressed || kb.isAltPressed || kb.isMetaPressed ||
                          kb.isControlPressed != widget.ctrlEnterToSend) {
                        return KeyEventResult.ignored;
                      }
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
                    readOnly: _locked,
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
                            if (_isDesktop && widget.onToggleShortcut != null) ...[
                              _ComposerIconButton(tooltip: l10n.switchSendShortcut, active: widget.ctrlEnterToSend,
                                icon: Icons.keyboard_outlined, onTap: widget.onToggleShortcut!),
                              const SizedBox(width: 6),
                            ],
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
                        widget.ctrlEnterToSend ? l10n.ctrlEnterHint : l10n.composerDesktopHint,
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
                            ? (widget.ctrlEnterToSend ? l10n.ctrlEnterHint : l10n.sendDesktopTooltip)
                            : l10n.sendMobileTooltip,
                        onTap: _canSend && !_locked ? _submit : null,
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
