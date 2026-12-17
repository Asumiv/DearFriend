part of 'app_state.dart';

/// Local unread publication is triggered by committed message mutations,
/// never by widget builds or by streaming token notifications.
class _ChatReadState {
  Map<String, ChatUnreadStatus> status = {};
  final dirty = <String>{};
  bool reloadAll = false;
  Future<void>? pending;
  final receipts = <Future<bool>>{};
}

extension _ChatReadActions on AppState {
  void _onChatUnreadChanged(String? personaId) {
    unawaited(_refreshChatUnread(personaId));
  }

  Future<void> _refreshChatUnread([String? personaId]) {
    if (_disposed) return Future.value();
    final work = _chatRead;
    if (personaId == null) {
      work.reloadAll = true;
      work.dirty.clear();
    } else if (!work.reloadAll) {
      work.dirty.add(personaId);
    }
    return work.pending ??= Future<void>.microtask(() async {
      try {
        while (!_disposed && (work.reloadAll || work.dirty.isNotEmpty)) {
          final all = work.reloadAll;
          final ids = work.dirty.toList();
          work.reloadAll = false;
          work.dirty.clear();
          try {
            final loaded = <String, ChatUnreadStatus>{};
            if (all) {
              loaded.addAll(await _store.getChatUnreadStatuses());
            } else {
              for (final id in ids) {
                loaded.addAll(
                  await _store.getChatUnreadStatuses(personaId: id),
                );
              }
            }
            if (_disposed) return;
            if (work.reloadAll) {
              continue; // A newer full snapshot superseded it.
            }
            final previous = work.status;
            final next = all ? loaded : {...previous};
            if (!all) {
              for (final id in ids) {
                if (loaded[id] case final value?) {
                  next[id] = value;
                } else {
                  next.remove(id);
                }
              }
            }
            if (!mapEquals(previous, next)) {
              work.status = next;
              if (_initialized) _safeNotifyListeners();
            }
          } catch (e) {
            // A failed refresh must not manufacture a read receipt. The next
            // committed change or initialization can retry the local query.
            debugPrint('Unable to load chat unread status: $e');
          }
        }
      } finally {
        work.pending = null;
      }
    });
  }

  Future<void> _waitForChatUnreadSettled() async {
    final work = _chatRead;
    while (work.pending != null || work.receipts.isNotEmpty) {
      await Future.wait<void>([
        ?work.pending,
        for (final receipt in work.receipts) receipt.then<void>((_) {}),
      ]);
    }
  }

  Future<void> _markChatReadThroughImpl(
    String personaId,
    String messageId, {
    bool Function()? mayMarkRead,
  }) async {
    final sequence = _roster.loadSequence;
    bool current() =>
        !_disposed &&
        _roster.activeId == personaId &&
        _paging.owner == personaId &&
        _roster.loadSequence == sequence &&
        (chatAnchorId == null || isChatReadingRestored) &&
        (mayMarkRead?.call() ?? true);
    if (!current() || unreadChatCount(personaId) == 0) return;
    if (_messages.lastOrNull?.id != messageId &&
        !_messages.any((m) => m.id == messageId)) {
      return;
    }
    final receipt = _store.markChatReadThrough(personaId, messageId, mayAdvance: current);
    _chatRead.receipts.add(receipt);
    try {
      await receipt;
      final publishing = _chatRead.pending;
      if (publishing != null) await publishing;
    } finally {
      _chatRead.receipts.remove(receipt);
    }
  }
}
