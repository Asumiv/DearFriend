part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _PersonaActions on AppState {
  Future<void> _reloadAll() async {
    _drafts.replaceKnownIds(await _store.drafts.listIds());
    _providerRegistry.reload(await _store.getProviders());

    _roster.entries = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_roster.entries.isEmpty) {
      _roster.activeId = null;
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
    if (id == null) {
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }
    final revision = _drafts.revision;
    final draft = await _store.drafts.read(id);
    final msgs = await _store.getMessages(id);
    final mems = await _store.getMemories(id);
    final chunks = await _store.getContextSummaries(id);
    if (_disposed || seq != _roster.loadSequence || _roster.activeId != id) {
      return;
    }
    _drafts.acceptLoaded(id, revision, draft);
    _messages = msgs;
    _memories = mems;
    _contextSummaries = chunks;
  }

  Future<void> _selectPersonaImpl(String personaId) async {
    final previousPersonaId = _roster.activeId;
    if (previousPersonaId == personaId) return;
    _drafts.markNavigation();

    // Persist any already-generated bubbles or streamed partial text before
    // leaving the current persona so nothing is lost on switch.
    _cancelInAppDebounce();
    await _flushAndStopGeneration(savePartial: true, recordTurn: true);

    _roster.activeId = personaId;
    _care.unread.remove(personaId);
    await _loadActivePersonaData();
    _safeNotifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefActivePersonaId, personaId);

    // Opportunistically distill memories for the persona we just chatted with
    // in the background so switching away preserves long-term context too.
    if (_settings.autoMemoryEnabled && previousPersonaId != null) {
      unawaited(_maybeExtractMemoryOnLeave(previousPersonaId));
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
    if (_roster.activeId == personaId ||
        !_roster.entries.any((p) => p.id == _roster.activeId)) {
      _roster.activeId = _roster.entries.first.id;
    }
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }
}

/// Selection and the async-load generation belong to the persona domain.
/// Shared chat/debounce cleanup stays in the existing switch orchestration.
class _PersonaRoster {
  List<Persona> entries = [];
  String? activeId;
  int loadSequence = 0;

  Persona? get active => entries.isEmpty ? null : entries.firstWhere(
    (persona) => persona.id == activeId,
    orElse: () => entries.first,
  );

  void selectAvailable() {
    if (!entries.any((persona) => persona.id == activeId)) {
      activeId = entries.firstOrNull?.id;
    }
  }
}
