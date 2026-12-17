import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import 'clade_ui.dart';

extension ChatBubbleReadingLabels on AppL10n {
  String get showFullMessage => switch (language) {
    AppLanguage.zhHans => '展开全文',
    AppLanguage.zhHant => '展開全文',
    AppLanguage.en => 'Show full message',
  };
  String get foldMessage => switch (language) {
    AppLanguage.zhHans => '收起全文',
    AppLanguage.zhHant => '收起全文',
    AppLanguage.en => 'Collapse message',
  };
  String get copyCodeBlock => switch (language) {
    AppLanguage.zhHans => '复制代码',
    AppLanguage.zhHant => '複製程式碼',
    AppLanguage.en => 'Copy code',
  };
  String get clipboardWriteFailed => switch (language) {
    AppLanguage.zhHans => '无法写入剪贴板，请重试。',
    AppLanguage.zhHant => '無法寫入剪貼簿，請再試一次。',
    AppLanguage.en => 'Couldn’t copy to the clipboard. Try again.',
  };
}

Future<void> copyChatText(BuildContext context, String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    if (context.mounted) {
      showCladeToast(context, context.l10n.clipboardWriteFailed, isError: true);
    }
    return;
  }
  if (context.mounted) {
    showCladeToast(
      context,
      context.l10n.copiedToClipboard,
      duration: const Duration(seconds: 1),
    );
  }
}

/// Measures the actual formatted body, not source character or newline counts.
/// Attachments, metadata and menus are outside of this viewport. Its child
/// never receives a truncated Markdown document or a nested vertical scroller.
class FoldableChatBody extends StatefulWidget {
  const FoldableChatBody({
    super.key,
    required this.messageId,
    required this.child,
    this.onReadingLayoutChanged,
  });

  final String messageId;
  final Widget child;
  final VoidCallback? onReadingLayoutChanged;

  @override
  State<FoldableChatBody> createState() => _FoldableChatBodyState();
}

class _FoldableChatBodyState extends State<FoldableChatBody> {
  bool _expanded = false;
  bool _overflows = false;

  Object get _storageKey => ('chat-fold', widget.messageId);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expanded =
        PageStorage.maybeOf(context)
            ?.readState(context, identifier: _storageKey) ==
        true;
  }

  @override
  void didUpdateWidget(FoldableChatBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.messageId != oldWidget.messageId) {
      _overflows = false;
      _expanded =
          PageStorage.maybeOf(context)
              ?.readState(context, identifier: _storageKey) ==
          true;
    }
  }

  void _toggle() {
    widget.onReadingLayoutChanged?.call();
    setState(() => _expanded = !_expanded);
    PageStorage.maybeOf(context)
        ?.writeState(context, _expanded, identifier: _storageKey);
  }

  @override
  Widget build(BuildContext context) {
    final label = _expanded
        ? context.l10n.foldMessage
        : context.l10n.showFullMessage;
    final messageId = widget.messageId;
    final controlHeight = MediaQuery.textScalerOf(context).scale(12) + 32;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReadingViewport(
          key: ValueKey(messageId),
          // Roughly ten lines at the bubble's native text style.
          limit: MediaQuery.textScalerOf(context).scale(15) * 15,
          expanded: _expanded,
          // Reserve the control in the first layout. Discovering an oversized
          // row during pagination must not move the viewport on the next frame.
          pendingControlHeight: _overflows ? 0 : controlHeight,
          onOverflow: (value) {
            if (mounted &&
                widget.messageId == messageId &&
                _overflows != value) {
              setState(() => _overflows = value);
            }
          },
          child: ExcludeFocus(
            excluding: _overflows && !_expanded,
            child: widget.child,
          ),
        ),
        if (_overflows)
          SizedBox(
            height: controlHeight,
            child: Semantics(
              expanded: _expanded,
              child: TextButton.icon(
                key: ValueKey('chat-fold-$messageId'),
                onPressed: _toggle,
                style: TextButton.styleFrom(
                  foregroundColor: context.warm.primary,
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: Icon(
                  _expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 16,
                ),
                label: Text(label),
              ),
            ),
          ),
      ],
    );
  }
}

class _ReadingViewport extends SingleChildRenderObjectWidget {
  const _ReadingViewport({
    super.key,
    required this.limit,
    required this.expanded,
    required this.pendingControlHeight,
    required this.onOverflow,
    required super.child,
  });

  final double limit;
  final bool expanded;
  final double pendingControlHeight;
  final ValueChanged<bool> onOverflow;

  @override
  _RenderReadingViewport createRenderObject(BuildContext context) =>
      _RenderReadingViewport(limit, expanded, pendingControlHeight, onOverflow);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReadingViewport renderObject,
  ) => renderObject.update(limit, expanded, pendingControlHeight, onOverflow);
}

class _RenderReadingViewport extends RenderProxyBox {
  _RenderReadingViewport(
    this.limit,
    this.expanded,
    this.pendingControlHeight,
    this.onOverflow,
  );

  double limit;
  bool expanded;
  double pendingControlHeight;
  ValueChanged<bool> onOverflow;
  bool _lastOverflow = false;

  void update(
    double newLimit,
    bool newExpanded,
    double newPendingControlHeight,
    ValueChanged<bool> callback,
  ) {
    onOverflow = callback;
    if (limit == newLimit &&
        expanded == newExpanded &&
        pendingControlHeight == newPendingControlHeight) {
      return;
    }
    pendingControlHeight = newPendingControlHeight;
    limit = newLimit;
    expanded = newExpanded;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  Size _visibleSize(BoxConstraints constraints, Size natural) =>
      constraints.constrain(
        Size(
          natural.width,
          natural.height > limit
              ? (expanded ? natural.height : limit) + pendingControlHeight
              : natural.height,
        ),
      );

  @override
  Size computeDryLayout(BoxConstraints constraints) => _visibleSize(
    constraints,
    child!.getDryLayout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
    ),
  );

  @override
  void performLayout() {
    child!.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
    size = _visibleSize(constraints, child!.size);
    final overflow = child!.size.height > limit;
    if (_lastOverflow != overflow) {
      _lastOverflow = overflow;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached && _lastOverflow == overflow) onOverflow(overflow);
      });
    }
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      expanded || !_lastOverflow
      ? null
      : Rect.fromLTWH(0, 0, size.width, limit);

  @override
  void paint(PaintingContext context, Offset offset) {
    final clip = describeApproximatePaintClip(child!);
    if (clip == null) {
      super.paint(context, offset);
    } else {
      context.pushClipRect(needsCompositing, offset, clip, super.paint);
    }
  }
}
