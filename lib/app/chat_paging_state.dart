part of 'app_state.dart';

/// Live messages and a search neighborhood are separate timelines. A reply
/// arriving while inspecting an old hit must never bridge the gap between them.
class _ChatPages {
  String? owner;
  int latestRead = 0;
  int focusRead = 0;
  int pinRead = 0;
  Object? pendingPage;
  bool older = false;
  bool focusOlder = false;
  bool focusNewer = false;
  String? anchor;
  bool readingRestored = false;
  List<ChatMessage> focused = const [];
  Map<String, ChatMessage> recentQuotes = {};
  Map<String, ChatMessage> focusedQuotes = {};
  ChatMessage? pinned;

  void reset(String? persona) {
    owner = persona;
    latestRead++;
    pinRead++;
    older = false;
    recentQuotes = {};
    pinned = null;
    clearFocus();
  }

  void clearFocus() {
    focusRead++;
    pendingPage = null;
    anchor = null;
    readingRestored = false;
    focused = const [];
    focusedQuotes = {};
    focusOlder = false;
    focusNewer = false;
  }

  void rememberQuote(ChatMessage? target) {
    if (target != null && owner == target.personaId) {
      recentQuotes[target.id] = target;
    }
  }
}

extension ChatPaging on AppState {
  static const initialSize = 80;
  static const pageSize = 50;
  static const _radius = 25;

  String? get chatAnchorId => _paging.anchor;
  /// A centered reading window has the same bounded layout as a search
  /// result, but does not highlight a hit or replace the user's return point.
  bool get isChatReadingRestored => _paging.readingRestored;
  List<ChatMessage> get visibleChatMessages =>
      UnmodifiableListView(_paging.anchor == null ? _messages : _paging.focused);

  ChatMessage? get latestPinnedMessage => _paging.pinned;
  ChatMessage? quotedChatMessage(String? id) =>
      _paging.focusedQuotes[id] ?? _paging.recentQuotes[id];

  Future<List<ChatMessage>> markedChatMessages(String personaId) =>
      _store.getMarkedChatMessages(personaId);
  Future<List<ChatMessage>> allChatMessagesForExport(String personaId) =>
      _store.getAllPersonaMessages(personaId);
  Future<List<String>> allChatMessageIds(String personaId) =>
      _store.getPersonaMessageIds(personaId);
  Future<List<ChatMessage>> selectedChatMessages(
    String personaId,
    Set<String> ids,
  ) async {
    final rows = await _store.getMessagesByIds(personaId, ids);
    return rows.values.toList(growable: false);
  }

  bool _isPageOwner(String id) =>
      !_disposed && _roster.activeId == id && _paging.owner == id;

  /// Look up only missing quote targets (including ones older than page one).
  /// Linked rows never become ordinary bubbles in the visible timeline.
  Future<Map<String, ChatMessage>> _pageQuotes(
    String id,
    List<ChatMessage> page,
  ) async {
    final needed = page
        .map((m) => m.replyToMessageId)
        .whereType<String>()
        .toSet();
    if (needed.isEmpty) return {};
    final found = {
      for (final m in page)
        if (needed.remove(m.id)) m.id: m,
    };
    if (needed.isNotEmpty) {
      found.addAll(await _store.getMessagesByIds(id, needed));
    }
    return found;
  }

  Future<void> _reloadChatWindows(
    String id, {
    bool notify = true,
    bool Function()? mayPublish,
    VoidCallback? onPublish,
  }) async {
    if (!_isPageOwner(id)) return;
    final seq = ++_paging.latestRead;
    _paging.pendingPage = null;
    final focus = _paging.focusRead;
    final anchor = _paging.anchor;
    bool current() => _isPageOwner(id) && seq == _paging.latestRead &&
        (mayPublish?.call() ?? true);
    while (current()) {
      final revision = await _store.historyRevisionFor(id);
      final rows = await _store.getMessagePage(id, limit: initialSize);
      final quotes = await _pageQuotes(id, rows);
      final pins = await _store.getMarkedChatMessages(
        id,
        pinnedOnly: true,
        limit: 1,
      );
      final nearby = anchor == null
          ? const <ChatMessage>[]
          : await _store.getMessageWindow(id, anchor, radius: _radius);
      final linked = await _pageQuotes(id, nearby);
      if (revision != await _store.historyRevisionFor(id)) continue;
      if (!current()) return;
      _messages = rows;
      _paging.older = rows.length == initialSize;
      _paging.recentQuotes = quotes;
      _paging.pinned = pins.firstOrNull;
      if (anchor != null && focus == _paging.focusRead) {
        _applyFocus(anchor, nearby, linked);
      }
      // Publish associated persona data and messages in the same UI update.
      onPublish?.call();
      if (notify) _safeNotifyListeners();
      return;
    }
  }

  bool _applyFocus(
    String anchor,
    List<ChatMessage> rows,
    Map<String, ChatMessage> quotes,
  ) {
    final at = rows.indexWhere((m) => m.id == anchor);
    if (at < 0) {
      _paging.clearFocus();
      return false;
    }
    _paging.anchor = anchor;
    _paging.focused = rows;
    _paging.focusedQuotes = quotes;
    _paging.focusOlder = at >= _radius;
    _paging.focusNewer = rows.length - at - 1 >= _radius;
    return true;
  }

  Future<bool> openChatMessage(
    String personaId,
    String targetId, {
    bool Function()? mayPublish,
  }) => _openChatWindow(personaId, targetId, restored: false, mayPublish: mayPublish);

  Future<bool> restoreChatReading(
    String personaId,
    String messageId, {
    bool Function()? mayPublish,
  }) => _openChatWindow(personaId, messageId, restored: true, mayPublish: mayPublish);

  Future<bool> _openChatWindow(
    String id,
    String targetId, {
    required bool restored,
    bool Function()? mayPublish,
  }) async {
    if (!_isPageOwner(id) || !(mayPublish?.call() ?? true)) return false;
    final seq = ++_paging.focusRead;
    _paging.pendingPage = null;
    bool current() => _isPageOwner(id) && seq == _paging.focusRead &&
        (mayPublish?.call() ?? true);
    while (current()) {
      final revision = await _store.historyRevisionFor(id);
      final rows = await _store.getMessageWindow(id, targetId, radius: _radius);
      final quotes = await _pageQuotes(id, rows);
      if (revision != await _store.historyRevisionFor(id)) continue;
      if (!current()) return false;
      if (!rows.any((m) => m.id == targetId)) return false;
      _applyFocus(targetId, rows, quotes);
      _paging.readingRestored = restored;
      _safeNotifyListeners();
      return true;
    }
    return false;
  }

  void backToLatestChat() {
    final wasFocused = _paging.anchor != null;
    _paging.clearFocus();
    if (wasFocused) _safeNotifyListeners();
  }

  Future<void> loadChatPage({bool newer = false}) async {
    final id = _paging.owner;
    if (id == null || !_isPageOwner(id) || _paging.pendingPage != null) return;
    final focused = _paging.anchor != null;
    if (newer
        ? !focused || !_paging.focusNewer
        : !(focused ? _paging.focusOlder : _paging.older)) {
      return;
    }
    final rows = focused ? _paging.focused : _messages;
    if (rows.isEmpty) return;
    final edge = newer ? rows.last : rows.first;
    final ticket = Object();
    _paging.pendingPage = ticket;
    bool current() =>
        _isPageOwner(id) && identical(_paging.pendingPage, ticket);
    try {
      while (current()) {
        final revision = await _store.historyRevisionFor(id);
        final page = await _store.getMessagePage(
          id,
          before: newer ? null : edge,
          after: newer ? edge : null,
          limit: pageSize,
        );
        final quotes = await _pageQuotes(id, page);
        if (revision != await _store.historyRevisionFor(id)) continue;
        if (!current()) return;
        final live = focused ? _paging.focused : _messages;
        if ((newer ? live.lastOrNull : live.firstOrNull)?.id != edge.id) return;
        final next = newer ? [...live, ...page] : [...page, ...live];
        if (focused) {
          _paging.focused = next;
          _paging.focusedQuotes.addAll(quotes);
          if (newer) {
            _paging.focusNewer = page.length == pageSize;
          } else {
            _paging.focusOlder = page.length == pageSize;
          }
        } else {
          _messages = next;
          _paging.recentQuotes.addAll(quotes);
          _paging.older = page.length == pageSize;
        }
        _safeNotifyListeners();
        return;
      }
    } finally {
      if (identical(_paging.pendingPage, ticket)) _paging.pendingPage = null;
    }
  }

  Future<void> _reflectChatMutation(ChatMessage result) async {
    final owner = result.personaId;
    if (!_isPageOwner(owner)) return;
    _messages = [for (final m in _messages) m.id == result.id ? result : m];
    _paging.pendingPage = null;
    if (_paging.anchor != null) {
      _paging.focused = [
        for (final m in _paging.focused) m.id == result.id ? result : m,
      ];
    }
    for (final refs in [_paging.focusedQuotes, _paging.recentQuotes]) {
      if (refs.containsKey(result.id)) refs[result.id] = result;
    }
    if (result.pinned || _paging.pinned?.id == result.id) {
      final read = ++_paging.pinRead;
      final pins = await _store.getMarkedChatMessages(
        owner,
        pinnedOnly: true,
        limit: 1,
      );
      if (_isPageOwner(owner) && read == _paging.pinRead) {
        _paging.pinned = pins.firstOrNull;
      }
    }
  }
}
