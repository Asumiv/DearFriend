import 'dart:async';
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/chat_reading_l10n.dart';
import '../../../app/theme.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/persona.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/message_bubble.dart';
import '../../widgets/typing_indicator.dart';

/// A semantic reading anchor. The offset is relative to the viewport so the
/// same bubble stays in view even if the window changed size between visits.
class ChatReadingPosition {
  const ChatReadingPosition(
    this.messageId,
    this.offset, {
    this.atLatest = false,
  });

  final String messageId;
  final double offset;
  final bool atLatest;
}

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
    this.canReadChat,
    this.onReadingPosition,
    this.restorePosition,
    this.onBackToReading,
    this.onJumpToLatest,
    required this.selectedIds,
    required this.onMessageAction,
    required this.onOpenQuote,
  });

  final AppState state;
  final Persona persona;
  final int scrollSignal;
  final bool Function()? canReadChat;
  final ValueChanged<ChatReadingPosition>? onReadingPosition;
  final ChatReadingPosition? restorePosition;
  final VoidCallback? onBackToReading;
  final VoidCallback? onJumpToLatest;
  final Set<String> selectedIds;
  final void Function(ChatMessage, ChatMessageAction) onMessageAction;
  final ValueChanged<String> onOpenQuote;

  @override
  State<ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatMessageListState extends State<ChatMessageList>
    with WidgetsBindingObserver {
  static const _shortThreadShrinkWrapLimit = 20;
  static const _autoFollowThresholdPx = 48.0;

  final _scrollController = ScrollController(keepScrollOffset: false);
  final _focusController = ScrollController(keepScrollOffset: false);
  final _viewportKey = GlobalKey();
  final _rows = <(String, String), BuildContext>{};
  final _boundaries = <String, String>{};
  bool _viewportReportPending = false;
  bool _windowFocused = true;
  int? _viewId;
  bool _restoring = false;
  int _geometryRevision = 0;
  (String, String)? _readInFlight;
  ModalRoute<dynamic>? _route;
  late String _lastPersonaId;
  String? _lastAnchor;
  String? _lastMessageId;
  String? _firstVisibleWindowId;
  int _visibleWindowLength = 0;
  late MessageTimeMode _lastTimeMode;
  late bool _lastIsGenerating;
  late int _lastScrollSignal;
  String? get _anchorId => widget.state.chatAnchorId;

  bool get _isNearBottom =>
      _anchorId == null &&
      (!_scrollController.hasClients ||
          _scrollController.offset <= _autoFollowThresholdPx);

  bool get _searching =>
      _anchorId != null && !widget.state.isChatReadingRestored;
  ScrollController get _visibleController =>
      _anchorId == null ? _scrollController : _focusController;

  bool get _viewCanRead {
    final life = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        !_searching &&
        !_restoring &&
        _windowFocused &&
        (life == null || life == AppLifecycleState.resumed) &&
        _route?.isCurrent != false &&
        (widget.canReadChat?.call() ?? true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncSnapshots();
    _syncUnreadBoundary();
    _placeRestoredRow();
    widget.state.streamingContentNotifier.addListener(
      _onStreamingContentChanged,
    );
  }

  @override
  void dispose() {
    widget.state.streamingContentNotifier.removeListener(
      _onStreamingContentChanged,
    );
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    _focusController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleViewportReport();
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (!mounted || _viewId != event.viewId) return;
    _windowFocused = event.state == ViewFocusState.focused;
    if (_windowFocused) _scheduleViewportReport();
  }

  void _onStreamingContentChanged() {
    if (!mounted) return;
    if (widget.state.streamingContentNotifier.value.isNotEmpty &&
        _isNearBottom) {
      _scrollToLatest(animate: true);
    } else if (!_searching) {
      _preserveCurrentGeometry();
    }
    _scheduleViewportReport();
  }

  void _syncUnreadBoundary() {
    final owner = widget.persona.id;
    final state = widget.state;
    final count = state.unreadChatCount(owner);
    final first = state.firstUnreadChatId(owner);
    // Do not remove a displayed separator simply because the latest bubble
    // became visible. A new batch, or deletion of its first row, can move it.
    if (count > 0 && first != null && _boundaries[owner] != first) {
      _boundaries[owner] = first;
    }
  }

  void _registerRow((String, String) key, BuildContext context) {
    _rows[key] = context;
  }

  void _unregisterRow((String, String) key, BuildContext context) {
    if (identical(_rows[key], context)) _rows.remove(key);
  }

  Rect? _rect(BuildContext? context) {
    final render = context?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return null;
    }
    return render.localToGlobal(Offset.zero) & render.size;
  }

  Rect? _rowRect(String id) => _rect(_rows[(widget.persona.id, id)]);
  Rect? get _viewport => _rect(_viewportKey.currentContext);

  ChatReadingPosition? _measureReading({bool preferLatest = true}) {
    final viewport = _viewport;
    if (viewport == null || viewport.height <= 0.0) return null;
    final latest = widget.state.messages.lastOrNull;
    final latestBox = latest == null ? null : _rowRect(latest.id);
    if (preferLatest &&
        _isNearBottom &&
        latest != null &&
        latestBox != null &&
        latestBox.overlaps(viewport) &&
        latestBox.bottom <= viewport.bottom + 1) {
      return ChatReadingPosition(
        latest.id,
        (latestBox.top - viewport.top) / viewport.height,
        atLatest: true,
      );
    }
    (String, Rect)? reading;
    for (final MapEntry(key: (owner, id), value: ctx) in _rows.entries) {
      if (owner != widget.persona.id) continue;
      final box = _rect(ctx);
      if (box != null &&
          box.overlaps(viewport) &&
          (reading == null || box.top < reading.$2.top)) {
        reading = (id, box);
      }
    }
    if (reading == null) return null;
    return ChatReadingPosition(
      reading.$1,
      (reading.$2.top - viewport.top) / viewport.height,
    );
  }

  void _scheduleViewportReport() {
    if (_viewportReportPending) return;
    _viewportReportPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportReportPending = false;
      if (!_viewCanRead) return;
      final owner = widget.persona.id;
      final state = widget.state;
      if (state.activePersonaId != owner) return;
      final reading = _measureReading();
      if (reading != null) widget.onReadingPosition?.call(reading);
      final latest = state.messages.lastOrNull;
      if (latest == null ||
          !_isBubbleRead(latest.id) ||
          state.unreadChatCount(owner) <= 0) {
        return;
      }
      final read = (owner, latest.id);
      if (_readInFlight == read) return;
      _readInFlight = read;
      unawaited(_markVisibleRead(state, read));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _isBubbleRead(String id) {
    final viewport = _viewport;
    final box = _rowRect(id);
    return viewport != null &&
        box != null &&
        box.overlaps(viewport) &&
        box.bottom <= viewport.bottom + 1;
  }

  Future<void> _markVisibleRead(AppState state, (String, String) read) async {
    bool stillVisible() =>
        _viewCanRead &&
        state.activePersonaId == read.$1 &&
        _isBubbleRead(read.$2);
    try {
      if (stillVisible()) {
        await state.markChatReadThrough(
          read.$1,
          read.$2,
          mayMarkRead: stillVisible,
        );
      }
    } catch (_) {
      // The local read marker can be retried on the next viewport update.
    } finally {
      if (_readInFlight == read) _readInFlight = null;
    }
  }

  void _placeRestoredRow() {
    final restored = widget.restorePosition;
    if (widget.state.isChatReadingRestored &&
        restored != null &&
        restored.messageId == _anchorId) {
      _scheduleCorrection(restored);
    }
  }

  void _preserveCurrentGeometry() {
    if (_restoring || _isNearBottom) return;
    final reading = _measureReading(preferLatest: false);
    if (reading != null) _scheduleCorrection(reading);
  }

  void _scheduleCorrection(ChatReadingPosition reading) {
    final revision = ++_geometryRevision;
    final owner = widget.persona.id;
    final anchor = _anchorId;
    _restoring = true;
    bool current() => mounted && revision == _geometryRevision &&
        owner == widget.persona.id && anchor == _anchorId;
    void finish() {
      if (!current()) return;
      _restoring = false;
      _scheduleViewportReport();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current()) return;
      final viewport = _viewport;
      final box = _rowRect(reading.messageId);
      final controller = _visibleController;
      if (viewport != null && box != null && controller.hasClients) {
        final position = controller.position;
        final dy = box.top - viewport.top - reading.offset * viewport.height;
        final pixels = (position.pixels +
                (position.axisDirection == AxisDirection.up ? -dy : dy))
            .clamp(position.minScrollExtent, position.maxScrollExtent);
        if ((pixels - position.pixels).abs() > 1) {
          controller.jumpTo(pixels);
          // A scroll jump changes pixels immediately, but the rows still have
          // their previous geometry until the next layout. Don't capture that
          // stale geometry as a new reading/search origin or read receipt.
          WidgetsBinding.instance.addPostFrameCallback((_) => finish());
          WidgetsBinding.instance.ensureVisualUpdate();
          return;
        }
      }
      finish();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncSnapshots() {
    final messages = widget.state.messages;
    _lastPersonaId = widget.persona.id;
    _lastAnchor = _anchorId;
    _lastMessageId = messages.isEmpty ? null : messages.last.id;
    final visible = widget.state.visibleChatMessages;
    _firstVisibleWindowId = visible.firstOrNull?.id;
    _visibleWindowLength = visible.length;
    _lastTimeMode = widget.state.messageTimeMode;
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
    final anchorChanged = _lastAnchor != _anchorId;
    final generationChanged = state.isGenerating != _lastIsGenerating;
    final visible = state.visibleChatMessages;
    final pageStartChanged = _firstVisibleWindowId != visible.firstOrNull?.id ||
        _visibleWindowLength != visible.length;
    final timeModeChanged = state.messageTimeMode != _lastTimeMode;
    final lastBoundary = _boundaries[widget.persona.id];
    _syncUnreadBoundary();
    final boundaryChanged = lastBoundary != _boundaries[widget.persona.id];
    if (personaChanged || anchorChanged || signalChanged) {
      _geometryRevision++;
      _restoring = false;
      _placeRestoredRow();
    } else if (newMessageArrived ||
        generationChanged ||
        pageStartChanged ||
        timeModeChanged ||
        boundaryChanged) {
      _preserveCurrentGeometry();
    }

    _syncSnapshots();
    _scheduleViewportReport();

    if (_anchorId != null) return;
    if (personaChanged || anchorChanged) {
      _scrollToLatest(animate: false);
    } else if (signalChanged ||
        ((newMessageArrived || generationChanged) && _isNearBottom)) {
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
    if (notice.depth != 0) return false;
    _scheduleViewportReport();
    if (_restoring || notice is! ScrollUpdateNotification) return false;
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
    _route = ModalRoute.of(context);
    _viewId = View.of(context).viewId;
    _scheduleViewportReport();
    final messages = state.visibleChatMessages;
    final unread = state.unreadChatCount(persona.id);
    final time = state.messageTimeMode;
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
                showTimestamp: time == MessageTimeMode.everyMessage,
                isStreaming: true,
                showAssistantHeader:
                    messages.isEmpty ||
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
      final newDay =
          prev == null ||
          !DateUtils.isSameDay(
            prev.createdAt.toLocal(),
            msg.createdAt.toLocal(),
          );
      final newInterval =
          prev == null ||
          newDay ||
          msg.createdAt.difference(prev.createdAt).inMinutes >= 5;
      final newMessages = msg.id == _boundaries[persona.id];

      final showAssistantHeader =
          msg.role == MessageRole.assistant &&
          (prev == null || prev.role != MessageRole.assistant || newInterval);

      final isLastAssistant =
          _anchorId == null &&
          msg.role == MessageRole.assistant &&
          index == messages.length - 1 &&
          !state.isGenerating;

      final quote = state.quotedChatMessage(msg.replyToMessageId);
      final row = Column(
        key: ValueKey(msg.id),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (newDay)
            _TimelineDivider(
              key: ValueKey('chat-date-${msg.id}'),
              label: context.l10n.chatDateLabel(msg.createdAt.toLocal()),
            ),
          if (time == MessageTimeMode.interval && newInterval)
            TimeDivider(timestamp: msg.createdAt),
          if (newMessages)
            _TimelineDivider(
              key: ValueKey('chat-unread-${msg.id}'),
              label: context.l10n.chatUnreadBoundary,
              accent: true,
            ),
          _MeasuredBubble(
            rowId: (persona.id, msg.id),
            register: _registerRow,
            unregister: _unregisterRow,
            child: MessageBubble(
              message: msg,
              persona: persona,
              showAssistantHeader: showAssistantHeader,
              showTimestamp: time == MessageTimeMode.everyMessage,
              onReadingLayoutChanged: _preserveCurrentGeometry,
              isLastAssistant: isLastAssistant,
              imageFileResolver: state.resolveChatImageFile,
              onRegenerate: isLastAssistant
                  ? () => widget.onMessageAction(
                      msg,
                      ChatMessageAction.regenerate,
                    )
                  : null,
              onAction: (action) => widget.onMessageAction(msg, action),
              quotedMessage: quote,
              onOpenQuote: quote != null
                  ? () => widget.onOpenQuote(msg.replyToMessageId!)
                  : null,
              selectionMode: widget.selectedIds.isNotEmpty,
              selected: widget.selectedIds.contains(msg.id),
            ),
          ),
        ],
      );
      if (msg.id != _anchorId || !_searching) return row;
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
    final restoration = widget.restorePosition;
    final centeredAt =
        state.isChatReadingRestored &&
            restoration != null &&
            restoration.messageId == _anchorId
        ? restoration.offset.clamp(0.0, 0.9)
        : (anchor == 0 ? 0.0 : 0.2);
    int? indexFor(Key key, int first, int end, {bool reversed = false}) {
      if (key is! ValueKey<String>) return null;
      final i = messages.indexWhere((message) => message.id == key.value);
      return i < first || i >= end
          ? null
          : (reversed ? end - i - 1 : i - first);
    }

    final stream = anchor < 0
        ? ListView.builder(
            key: ValueKey('chat-stream-${persona.id}'),
            controller: _scrollController,
            reverse: true,
            shrinkWrap: useShrinkWrap,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
            itemCount: totalCount,
            findChildIndexCallback: (key) =>
                indexFor(key, 0, totalCount, reversed: true),
            itemBuilder: (ctx, i) => buildRow(ctx, totalCount - 1 - i),
          )
        : CustomScrollView(
            key: ValueKey((
              persona.id,
              _anchorId,
              widget.scrollSignal,
              _searching,
            )),
            controller: _focusController,
            primary: false,
            center: const ValueKey('chat-center'),
            anchor: centeredAt,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                sliver: SliverList.builder(
                  itemCount: anchor,
                  findChildIndexCallback: (key) =>
                      indexFor(key, 0, anchor, reversed: true),
                  itemBuilder: (ctx, i) => buildRow(ctx, anchor - 1 - i),
                ),
              ),
              SliverPadding(
                key: const ValueKey('chat-center'),
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 64),
                sliver: SliverList.builder(
                  itemCount: totalCount - anchor,
                  findChildIndexCallback: (key) =>
                      indexFor(key, anchor, totalCount),
                  itemBuilder: (ctx, i) => buildRow(ctx, anchor + i),
                ),
              ),
            ],
          );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Stack(
          key: _viewportKey,
          children: [
            NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: stream,
            ),
            if (_searching || anchor >= 0 || unread > 0)
              Positioned(
                bottom: 8,
                right: 20,
                left: 20,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      if (_searching && widget.onBackToReading != null)
                        FilledButton.tonal(
                          onPressed: widget.onBackToReading,
                          child: Text(context.l10n.backToReading),
                        ),
                      if (_searching || anchor >= 0 || unread > 0)
                        FilledButton.tonalIcon(
                          key: const ValueKey('chat-jump-latest'),
                          onPressed:
                              widget.onJumpToLatest ??
                              () {
                                state.backToLatestChat();
                                _scrollToLatest(animate: false);
                              },
                          icon: const Icon(
                            Icons.arrow_downward_rounded,
                            size: 16,
                          ),
                          label: Text(
                            !_searching && unread > 0
                                ? context.l10n.chatUnreadJump(unread)
                                : context.l10n.backToLatest,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TimelineDivider extends StatelessWidget {
  const _TimelineDivider({super.key, required this.label, this.accent = false});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final color = accent ? warm.primary : warm.mutedSoft;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Expanded(child: Divider(height: 1, color: warm.hairlineSoft)),
          Flexible(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: CladeFonts.mono(context, size: 11, color: color),
              ),
            ),
          ),
          Expanded(child: Divider(height: 1, color: warm.hairlineSoft)),
        ],
      ),
    );
  }
}

class _MeasuredBubble extends StatefulWidget {
  const _MeasuredBubble({
    required this.rowId,
    required this.register,
    required this.unregister,
    required this.child,
  });

  final (String, String) rowId;
  final void Function((String, String), BuildContext) register;
  final void Function((String, String), BuildContext) unregister;
  final Widget child;

  @override
  State<_MeasuredBubble> createState() => _MeasuredBubbleState();
}

class _MeasuredBubbleState extends State<_MeasuredBubble> {
  @override
  void initState() {
    super.initState();
    widget.register(widget.rowId, context);
  }

  @override
  void didUpdateWidget(covariant _MeasuredBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rowId != widget.rowId) {
      oldWidget.unregister(oldWidget.rowId, context);
      widget.register(widget.rowId, context);
    }
  }

  @override
  void dispose() {
    widget.unregister(widget.rowId, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
