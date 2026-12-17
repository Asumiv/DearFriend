part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _DraftActions on AppState {
  Future<void> _setCtrlEnterToSendImpl(bool value) async {
    _ctrlEnterToSend = value;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('composer_ctrl_enter_to_send', value);
  }

  Future<void> _saveDraftImpl(String id, ChatDraft draft, {required bool imagesChanged}) {
    if (!draftReady(id) || committingDraft(id)) return Future.value();
    _draftRevision++;
    _activeDraft = draft;
    final changed = draft.hasContent ? _draftIds.add(id) : _draftIds.remove(id);
    final write = _store.drafts.save(id, draft, imagesChanged: imagesChanged);
    if (changed) _safeNotifyListeners();
    return write;
  }
}
