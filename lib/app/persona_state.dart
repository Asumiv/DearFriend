part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _PersonaActions on AppState {
  Future<void> _reloadAll() async {
    _drafts.replaceKnownIds(await _store.drafts.listIds());
    _providerRegistry.reload(await _store.getProviders());

    _roster.entries = await _store.getPersonas();
    await _refreshChatUnread();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_roster.entries.isEmpty) {
      _roster.activeId = null;
      _paging.reset(null);
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }

    _roster.selectAvailable();
    await _loadActivePersonaData();
  }

  Future<void> _loadActivePersonaData() async {
    final id = _roster.activeId;
    final seq = ++_roster.loadSequence;
    if (_paging.owner != id) {
      _paging.reset(id);
      _messages = [];
    }
    if (id == null) {
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }
    final revision = _drafts.revision;
    final draft = await _store.drafts.read(id);
    final mems = await _store.getMemories(id);
    final chunks = await _store.getContextSummaries(id);
    bool current() => !_disposed &&
        seq == _roster.loadSequence && _roster.activeId == id;
    if (!current()) return;
    await _reloadChatWindows(
      id,
      notify: _initialized,
      mayPublish: current,
      onPublish: () {
        _drafts.acceptLoaded(id, revision, draft);
        _memories = mems;
        _contextSummaries = chunks;
      },
    );
  }

  Future<void> _selectPersonaImpl(String personaId) async {
    bool selectable() => _roster.visible.any((p) => p.id == personaId);
    if (!selectable()) return;
    final previousPersonaId = _roster.activeId;
    if (previousPersonaId == personaId) {
      // A tap on the current friend cancels a different switch that hasn't
      // published yet (e.g. still saving a partial streamed reply).
      if (_roster.pendingSelection case final pending? when pending != personaId) {
        _roster.selectionSequence++;
        _roster.pendingSelection = null;
      }
      return;
    }

    final seq = ++_roster.selectionSequence;
    _roster.pendingSelection = personaId;
    _drafts.markNavigation();
    bool current() => !_disposed && seq == _roster.selectionSequence && selectable();

    try {
      // Persist already generated bubbles once, before whichever navigation
      // wins. A faster second switch must not overtake the same write.
      _cancelInAppDebounce();
      final flush = _roster.selectionFlush ??=
          _flushAndStopGeneration(savePartial: true, recordTurn: true);
      try {
        await flush;
      } finally {
        if (identical(_roster.selectionFlush, flush)) _roster.selectionFlush = null;
      }
      if (!current()) return;
      _roster.activeId = personaId;
      _care.unread.remove(personaId);
      await _loadActivePersonaData();
      if (!current() || _roster.activeId != personaId) return;
      _safeNotifyListeners();

      final prefs = await SharedPreferences.getInstance();
      if (!current() || _roster.activeId != personaId) return;
      await prefs.setString(AppState._prefActivePersonaId, personaId);

      // Distill memories only for a friend this navigation actually left.
      if (_settings.autoMemoryEnabled && previousPersonaId != null) {
        unawaited(_maybeExtractMemoryOnLeave(previousPersonaId));
      }
    } finally {
      if (seq == _roster.selectionSequence) _roster.pendingSelection = null;
    }
  }

  Future<void> _savePersonaImpl(Persona persona, {bool isNew = false}) async {
    if (isNew) _drafts.markNavigation();
    var toSave = persona;
    String? oldAvatarPath;
    if (!isNew) {
      final latest = await _store.getPersona(persona.id);
      if (latest != null) {
        oldAvatarPath = latest.avatarImagePath;
        toSave = persona.copyWith(
          conversationSummary: latest.conversationSummary,
          modelContextBarrier: ChatContextPolicy.newestBarrier(persona.modelContextBarrier, latest.modelContextBarrier),
          rollingSummaryAt: latest.rollingSummaryAt,
          rollingSummaryBarrier: latest.rollingSummaryBarrier,
          turnsSinceMemoryExtract: latest.turnsSinceMemoryExtract,
          compressedUntilMessageId: latest.compressedUntilMessageId,
          compressedUntilTime: latest.compressedUntilTime,
          lastProactiveAt: latest.lastProactiveAt,
        );
      }
    }
    await _store.upsertPersona(toSave);
    if (oldAvatarPath != null && oldAvatarPath != toSave.avatarImagePath) {
      unawaited(_imageStore.deleteAvatar(oldAvatarPath));
    }
    if (isNew && toSave.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: toSave.id,
          role: MessageRole.assistant,
          content: toSave.greeting.trim(),
          createdAt: DateTime.now(),
        ),
        trackUnread: false,
      );
    }
    _roster.entries = await _store.getPersonas();
    if (isNew || _roster.activeId == null) {
      _roster.activeId = toSave.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AppState._prefActivePersonaId, toSave.id);
    }
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }

  Future<void> _toggleHumanizedPacingForActiveImpl() async {
    final p = activePersona;
    if (p == null) return;
    final latest = await _store.getPersona(p.id) ?? p;
    final updated = latest.copyWith(
      humanizedPacing: !latest.humanizedPacing,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }
  }

  Future<void> _deletePersonaImpl(String personaId) async {
    if (personaId == _roster.activeId) _drafts.markNavigation();
    if (_chat.debouncePersonaId == personaId) {
      _cancelInAppDebounce();
    }
    _care.unread.remove(personaId);
    _cancelImDebouncesWhere((entry) => entry.binding.personaId == personaId);
    if (_roster.activeId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
    final existing = await _store.getPersona(personaId);
    await _store.drafts.settled;
    await _store.deletePersona(personaId);
    _store.drafts.forget(personaId);
    _drafts.forget(personaId);
    unawaited(_imageStore.deletePersonaImages(personaId));
    if (existing?.avatarImagePath != null) {
      unawaited(_imageStore.deleteAvatar(existing!.avatarImagePath));
    }
    _roster.entries = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_roster.entries.isEmpty) {
      await _store.seedDefaultsIfEmpty();
      _roster.entries = await _store.getPersonas();
    }
    _roster.selectAvailable();
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }
}

extension FriendManagement on AppState {
  List<Persona> get archivedFriends => _roster.archived;
  bool get sortFriendsByRecent => _roster.recent;
  Future<void> setSortFriendsByRecent(bool value) async {
    _roster.recent = value;
    _safeNotifyListeners();
    await (await SharedPreferences.getInstance()).setBool('friend_sort_recent', value);
  }

  Future<void> editFriend(String id, {bool? pinned, bool? muted, bool? archived,
      String? group, String? note, Iterable<String>? tags}) async {
    await _store.editFriendRoster({id: (old) => old.copyWith(pinned: pinned, muted: muted,
      archived: archived, group: group, note: note, tags: tags)}, clock());
    if (archived == true || muted == true) {
      _care.unread.remove(id);
      _care.clearNotice(id);
    }
    if (archived == true && _roster.activeId == id) {
      _drafts.markNavigation();
      _cancelInAppDebounce();
      await _flushAndStopGeneration(savePartial: true, recordTurn: true);
    }
    _roster.entries = await _store.getPersonas();
    final oldId = _roster.activeId;
    _roster.selectAvailable();
    if (oldId != _roster.activeId) {
      await _loadActivePersonaData();
      final prefs = await SharedPreferences.getInstance();
      final id = _roster.activeId;
      if (id == null) {
        await prefs.remove(AppState._prefActivePersonaId);
      } else {
        await prefs.setString(AppState._prefActivePersonaId, id);
      }
    }
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
  }

  /// Reorder the displayed subset within a pinned tier. Friends hidden by a
  /// group filter keep their slots; dragging never silently changes group or pin.
  Future<void> reorderFriends(List<String> previous, List<String> next) async {
    if (_roster.recent || previous.length < 2 || previous.length != next.length ||
        previous.toSet().length != previous.length || !previous.toSet().containsAll(next) ||
        next.toSet().length != next.length) {
      return;
    }
    final ids = previous.toSet();
    final full = personas.where((p) => ids.contains(p.id)).toList();
    if (full.length != previous.length || full.map((p) => p.roster.pinned).toSet().length != 1) return;
    for (var i=0;i<full.length;i++) { if (full[i].id != previous[i]) return; }
    var cursor = 0;
    final tier = personas.where((p) => p.roster.pinned == full.first.roster.pinned);
    final sequence = [for (final p in tier) ids.contains(p.id) ? next[cursor++] : p.id];
    await _store.editFriendRoster({for (var i=0;i<sequence.length;i++)
      sequence[i]: (old) => old.copyWith(rank: i)}, clock());
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
  }
}

/// Selection and the async-load generation belong to the persona domain.
/// Shared chat/debounce cleanup stays in the existing switch orchestration.
class _PersonaRoster {
  List<Persona> _entries = [];
  List<Persona> get entries => _entries;
  set entries(List<Persona> value) {
    _entries = value;
    _refresh();
  }
  bool _recent = false;
  bool get recent => _recent;
  set recent(bool value) {
    _recent = value;
    _refresh();
  }
  List<Persona> visible = const [], archived = const [];
  void _refresh() {
    final ordered = [..._entries]..sort((a,b) {
      if (a.roster.pinned != b.roster.pinned) return a.roster.pinned ? -1 : 1;
      if (recent) {
        final activity = (b.lastChatAt?.millisecondsSinceEpoch ?? -1)
            .compareTo(a.lastChatAt?.millisecondsSinceEpoch ?? -1);
        if (activity != 0) return activity;
      }
      final rank = (a.roster.rank ?? 0x7fffffff).compareTo(b.roster.rank ?? 0x7fffffff);
      if (rank != 0) return rank;
      final age = b.createdAt.compareTo(a.createdAt);
      return age == 0 ? a.id.compareTo(b.id) : age;
    });
    visible = List.unmodifiable(ordered.where((p) => !p.roster.archived));
    archived = List.unmodifiable(ordered.where((p) => p.roster.archived));
  }
  String? activeId;
  int loadSequence = 0;
  int selectionSequence = 0;
  String? pendingSelection;
  Future<void>? selectionFlush;

  Persona? get active => visible.where((p) => p.id == activeId).firstOrNull;

  void selectAvailable() {
    if (!visible.any((persona) => persona.id == activeId)) {
      activeId = visible.firstOrNull?.id;
    }
  }
}
