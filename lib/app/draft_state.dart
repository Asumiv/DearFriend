part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _DraftActions on AppState {
  Future<void> _setCtrlEnterToSendImpl(bool value) async {
    _settings.ctrlEnterToSend = value;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('composer_ctrl_enter_to_send', value);
  }

  Future<void> _saveDraftImpl(String id, ChatDraft draft, {required bool imagesChanged}) {
    final badgeChanged = _drafts.edit(id, _roster.activeId, draft);
    if (badgeChanged == null) return Future.value();
    final write = _store.drafts.save(id, draft, imagesChanged: imagesChanged);
    if (badgeChanged) _safeNotifyListeners();
    return write;
  }
}

/// Owns in-memory draft identity and the synchronous send-claim decision.
/// SQLite persists draft bytes and the app owns navigation and notification.
/// The claim is made before any async image work begins.
class _DraftSession {
  Set<String> _knownIds = {};
  String? _owner;
  ChatDraft _draft = const ChatDraft();
  int _revision = 0;
  int _navigationRevision = 0;
  final Set<String> _committing = {};

  int get revision => _revision;
  int get navigationRevision => _navigationRevision;
  bool hasDraft(String id) => _knownIds.contains(id);
  bool isCommitting(String id) => _committing.contains(id);
  bool isReady(String id, String? activeId) => _owner == id && activeId == id;
  ChatDraft activeFor(String? activeId) =>
      _owner == activeId ? _draft : const ChatDraft();

  void replaceKnownIds(Set<String> ids) => _knownIds = ids;
  void markNavigation() => _navigationRevision++;
  void forget(String id) => _knownIds.remove(id);

  void acceptLoaded(String id, int revisionAtRead, ChatDraft draft) {
    // A reload for the same friend must not overwrite newer typing.
    if (_owner != id || revisionAtRead == _revision) {
      _draft = draft;
      _owner = id;
    }
  }

  /// Null means that this edit is stale. Otherwise the result says whether
  /// the global draft badge changed (the composer owns its live input).
  bool? edit(String id, String? activeId, ChatDraft draft) {
    if (!isReady(id, activeId) || isCommitting(id)) return null;
    _revision++;
    _draft = draft;
    return draft.hasContent ? _knownIds.add(id) : _knownIds.remove(id);
  }

  bool claim(
    String id,
    String? activeId, {
    required String text,
    required List<PendingChatImage> images,
    required int? expectedRevision,
  }) =>
      isReady(id, activeId) &&
      _draft.hasContent &&
      (expectedRevision == null || expectedRevision == _revision) &&
      _draft.text.trim() == text &&
      _sameStagedImages(_draft.images, images) &&
      _committing.add(id);

  bool isCurrentDispatch(
    String personaId, String? activeId, int navigationAtDispatch,
  ) => activeId == personaId && _navigationRevision == navigationAtDispatch;

  void acceptCommitted(String id) {
    if (_owner == id) {
      _draft = const ChatDraft();
      _revision++;
    }
    forget(id);
  }

  void release(String id) => _committing.remove(id);

  static bool _sameStagedImages(List<PendingChatImage> a, List<PendingChatImage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }
}
