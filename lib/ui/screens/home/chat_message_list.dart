import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/theme.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/persona.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/message_bubble.dart';
import '../../widgets/typing_indicator.dart';

/// Conversation stream anchored to the latest message at the bottom.
///
/// Uses `reverse: true` so opening chat, switching workspace tabs, or switching
/// personas immediately renders the latest messages at scroll offset 0 without
/// lazy-layout extent estimation drift. For short conversations, `shrinkWrap`
/// with top alignment keeps messages flowing naturally from the top until they
/// fill the viewport.
class ChatMessageList extends StatefulWidget {
  const ChatMessageList({
    super.key,
    required this.state,
    required this.persona,
    required this.scrollSignal,
    required this.selectedIds,
    required this.onMessageAction,
    required this.onOpenQuote,
  });

  final AppState state;
  final Persona persona;
  final int scrollSignal;
  final Set<String> selectedIds;
  final void Function(ChatMessage, ChatMessageAction) onMessageAction;
  final ValueChanged<String> onOpenQuote;

  @override
  State<ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatMessageListState extends State<ChatMessageList> {
  static const _shortThreadShrinkWrapLimit = 20;
  static const _autoFollowThresholdPx = 48.0;

  final _scrollController = ScrollController();
  late String _lastPersonaId;
  String? _lastAnchor;
  String? _lastMessageId;
  late bool _lastIsGenerating;
  late int _lastScrollSignal;
  String? get _anchorId => widget.state.chatAnchorId;

  bool get _isNearBottom =>
      !_scrollController.hasClients ||
      _scrollController.offset <= _autoFollowThresholdPx;

  @override
  void initState() {
    super.initState();
    _syncSnapshots();
    widget.state.streamingContentNotifier.addListener(_onStreamingContentChanged);
  }

  @override
  void dispose() {
    widget.state.streamingContentNotifier.removeListener(
      _onStreamingContentChanged,
    );
    _scrollController.dispose();
    super.dispose();
  }

  void _onStreamingContentChanged() {
    if (!mounted) return;
    if (widget.state.streamingContentNotifier.value.isNotEmpty &&
        _isNearBottom) {
      _scrollToLatest(animate: true);
    }
  }

  void _syncSnapshots() {
    final messages = widget.state.messages;
    _lastPersonaId = widget.persona.id;
    _lastAnchor = _anchorId;
    _lastMessageId = messages.isEmpty ? null : messages.last.id;
    _lastIsGenerating = widget.state.isGenerating;
    _lastScrollSignal = widget.scrollSignal;
  }

  void _scrollToLatest({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.offset <= 0.5) return;
      if (animate) {
        _scrollController.animateTo(
          0,
          duration: CladeMotion.page,
          curve: CladeMotion.editorial,
        );
      } else {
        _scrollController.jumpTo(0);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state, widget.state)) {
      oldWidget.state.streamingContentNotifier.removeListener(
        _onStreamingContentChanged,
      );
      widget.state.streamingContentNotifier.addListener(
        _onStreamingContentChanged,
      );
    }
    final state = widget.state;
    final messages = state.messages;
    final lastMsgId = messages.isEmpty ? null : messages.last.id;

    final personaChanged = widget.persona.id != _lastPersonaId;
    final signalChanged = widget.scrollSignal != _lastScrollSignal;
    final newMessageArrived = lastMsgId != null && lastMsgId != _lastMessageId;
    final leftAnchor = _lastAnchor != null && _anchorId == null;
    final startedGenerating = state.isGenerating && !_lastIsGenerating;

    _syncSnapshots();

    if (_anchorId != null) return;
    if (personaChanged || leftAnchor) {
      _scrollToLatest(animate: false);
    } else if (signalChanged || ((newMessageArrived || startedGenerating) && _isNearBottom)) {
      _scrollToLatest(animate: true);
    }
  }

  Future<void> _loadPage({bool newer = false}) async {
    final owner = widget.persona.id;
    try {
      await widget.state.loadChatPage(newer: newer);
    } catch (_) {
      if (mounted && widget.persona.id == owner) {
        showCladeToast(context, context.l10n.chatManageFailed, isError: true);
      }
    }
  }

  bool _onScroll(ScrollNotification notice) {
    if (notice.depth != 0 || notice is! ScrollUpdateNotification) return false;
    final delta = notice.scrollDelta ?? 0;
    final position = notice.metrics;
    // The live list is reversed. In both layouts the original rows keep their
    // offset when the older sliver grows away from the reader.
    final focus = _anchorId != null;
    if ((!focus && delta > 0 && position.extentAfter < 160) ||
        (focus && delta < 0 && position.extentBefore < 160)) {
      unawaited(_loadPage());
    } else if (focus && delta > 0 && position.extentAfter < 160) {
      unawaited(_loadPage(newer: true));
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final persona = widget.persona;
    final messages = state.visibleChatMessages;
    final hasGeneratingTail = _anchorId == null && state.isGenerating;
    final totalCount = messages.length + (hasGeneratingTail ? 1 : 0);
    final useShrinkWrap = totalCount <= _shortThreadShrinkWrapLimit;

    Widget buildRow(BuildContext context, int index) {
      if (index == messages.length) {
        return ValueListenableBuilder<String>(
          valueListenable: state.streamingContentNotifier,
          builder: (context, streamingText, _) {
            if (streamingText.isNotEmpty) {
              return MessageBubble(
                message: ChatMessage(
                  id: 'streaming',
                  personaId: persona.id,
                  role: MessageRole.assistant,
                  content: streamingText,
                  createdAt: DateTime.now(),
                ),
                persona: persona,
                showAssistantHeader: messages.isEmpty ||
                    messages.last.role != MessageRole.assistant,
              );
            }
            return Align(
              alignment: Alignment.centerLeft,
              child: TypingIndicator(
                name: persona.name,
                showSkip: state.isPacingBubbles,
                onSkip: state.skipPacing,
              ),
            );
          },
        );
      }

      final msg = messages[index];
      final prev = index > 0 ? messages[index - 1] : null;
      final showTimeDivider = prev == null ||
          msg.createdAt.difference(prev.createdAt).inMinutes >= 5;

      final showAssistantHeader = msg.role == MessageRole.assistant &&
          (prev == null ||
              prev.role != MessageRole.assistant ||
              showTimeDivider);

      final isLastAssistant = _anchorId == null && msg.role == MessageRole.assistant &&
          index == messages.length - 1 &&
          !state.isGenerating;

      final quote = state.quotedChatMessage(msg.replyToMessageId);
      final row = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTimeDivider) TimeDivider(timestamp: msg.createdAt),
          MessageBubble(
            message: msg,
            persona: persona,
            showAssistantHeader: showAssistantHeader,
            isLastAssistant: isLastAssistant,
            imageFileResolver: state.resolveChatImageFile,
            onRegenerate: isLastAssistant
                ? () => widget.onMessageAction(msg, ChatMessageAction.regenerate) : null,
            onAction: (action) => widget.onMessageAction(msg, action),
            quotedMessage: quote,
            onOpenQuote: quote != null
                ? () => widget.onOpenQuote(msg.replyToMessageId!) : null,
            selectionMode: widget.selectedIds.isNotEmpty,
            selected: widget.selectedIds.contains(msg.id),
          ),
        ],
      );
      if (msg.id != _anchorId) return row;
      final warm = context.warm;
      return DecoratedBox(
        key: ValueKey('chat-hit-${msg.id}'),
        decoration: BoxDecoration(
          color: warm.primaryWash,
          borderRadius: BorderRadius.circular(CladeRadius.tile),
          border: Border.all(color: warm.primary),
        ),
        child: row,
      );
    }

    final anchor = _anchorId == null
        ? -1
        : messages.indexWhere((m) => m.id == _anchorId);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: anchor < 0
            ? ListView.builder(
                key: ValueKey('chat-stream-${persona.id}'),
                controller: _scrollController,
                reverse: true,
                shrinkWrap: useShrinkWrap,
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                itemCount: totalCount,
                itemBuilder: (ctx, i) => buildRow(ctx, totalCount - 1 - i),
              )
            : Stack(
                children: [
                  // Both slivers grow away from the exact hit. No height
                  // estimates or eager layout of intervening bubbles needed.
                  CustomScrollView(
                    key: ValueKey(widget.scrollSignal),
                    primary: false,
                    center: const ValueKey('search-center'),
                    anchor: anchor == 0 ? 0 : 0.2,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                        sliver: SliverList.builder(
                          itemCount: anchor,
                          itemBuilder: (ctx, i) => buildRow(ctx, anchor - 1 - i),
                        ),
                      ),
                      SliverPadding(
                        key: const ValueKey('search-center'),
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 64),
                        sliver: SliverList.builder(
                          itemCount: totalCount - anchor,
                          itemBuilder: (ctx, i) => buildRow(ctx, anchor + i),
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    bottom: 8,
                    right: 20,
                    child: FilledButton.tonalIcon(
                      onPressed: state.backToLatestChat,
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                      label: Text(context.l10n.backToLatest),
                    ),
                  ),
                ],
              ),
        ),
      ),
    );
  }
}
