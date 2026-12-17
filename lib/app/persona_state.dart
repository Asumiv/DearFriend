part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _PersonaActions on AppState {
  Future<void> _reloadAll() async {
    _draftIds = await _store.drafts.listIds();
    _providers = await _store.getProviders();
    if (_providers.isNotEmpty &&
        !_providers.any((p) => p.id == _defaultProviderId)) {
      _defaultProviderId = _providers.first.id;
    }
    if (_compressProviderId != null &&
        !_providers.any((p) => p.id == _compressProviderId)) {
      _compressProviderId = null;
    }

    _personas = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_personas.isEmpty) {
      _activePersonaId = null;
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }

    if (!_personas.any((p) => p.id == _activePersonaId)) {
      _activePersonaId = _personas.first.id;
    }

    await _loadActivePersonaData();
  }

  Future<void> _loadActivePersonaData() async {
    final id = _activePersonaId;
    final seq = ++_personaLoadSeq;
    if (id == null) {
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }
    final revision = _draftRevision;
    final draft = await _store.drafts.read(id);
    final msgs = await _store.getMessages(id);
    final mems = await _store.getMemories(id);
    final chunks = await _store.getContextSummaries(id);
    if (_disposed || seq != _personaLoadSeq || _activePersonaId != id) {
      return;
    }
    if (_draftOwner != id || revision == _draftRevision) {
      _activeDraft = draft;
      _draftOwner = id;
    }
    _messages = msgs;
    _memories = mems;
    _contextSummaries = chunks;
  }

  Future<void> _selectPersonaImpl(String personaId) async {
    final previousPersonaId = _activePersonaId;
    if (previousPersonaId == personaId) return;
    _navigationRevision++;

    // Persist any already-generated bubbles or streamed partial text before
    // leaving the current persona so nothing is lost on switch.
    _cancelInAppDebounce();
    await _flushAndStopGeneration(savePartial: true, recordTurn: true);

    _activePersonaId = personaId;
    _unreadProactivePersonaIds.remove(personaId);
    await _loadActivePersonaData();
    _safeNotifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefActivePersonaId, personaId);

    // Opportunistically distill memories for the persona we just chatted with
    // in the background so switching away preserves long-term context too.
    if (_autoMemoryEnabled && previousPersonaId != null) {
      unawaited(_maybeExtractMemoryOnLeave(previousPersonaId));
    }
  }

  Future<void> _savePersonaImpl(Persona persona, {bool isNew = false}) async {
    if (isNew) _navigationRevision++;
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
    _personas = await _store.getPersonas();
    if (isNew || _activePersonaId == null) {
      _activePersonaId = toSave.id;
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
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }
  }

  Future<void> _deletePersonaImpl(String personaId) async {
    if (personaId == _activePersonaId) _navigationRevision++;
    if (_debouncePersonaId == personaId) {
      _cancelInAppDebounce();
    }
    _unreadProactivePersonaIds.remove(personaId);
    _cancelImDebouncesWhere((entry) => entry.binding.personaId == personaId);
    if (_activePersonaId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
    final existing = await _store.getPersona(personaId);
    await _store.drafts.settled;
    await _store.deletePersona(personaId);
    _store.drafts.forget(personaId);
    _draftIds.remove(personaId);
    unawaited(_imageStore.deletePersonaImages(personaId));
    if (existing?.avatarImagePath != null) {
      unawaited(_imageStore.deleteAvatar(existing!.avatarImagePath));
    }
    _personas = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_personas.isEmpty) {
      await _store.seedDefaultsIfEmpty();
      _personas = await _store.getPersonas();
    }
    if (_activePersonaId == personaId ||
        !_personas.any((p) => p.id == _activePersonaId)) {
      _activePersonaId = _personas.first.id;
    }
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }
}
