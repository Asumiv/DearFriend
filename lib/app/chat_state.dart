part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ChatActions on AppState {
  void _appendStreamingContent(String chunk) =>
      _chat.output.append(chunk, () => _disposed, _safeNotifyListeners);

  void _resetStreamingContent() {
    _chat.visionPreview = null;
    _chat.output.reset(_disposed);
  }

  Future<void> _sendMessageImpl(
    String rawText, {
    List<PendingChatImage> images = const [],
    String? replyToMessageId,
    String? consumeDraftFor,
    int? expectedDraftRevision,
    VoidCallback? onAccepted,
  }) async {
    final text = rawText.trim();
    final persona = activePersona;
    if ((text.isEmpty && images.isEmpty) || persona == null) return;

    if (consumeDraftFor != null && !_drafts.claim(
      consumeDraftFor,
      _roster.activeId,
      text: text,
      images: images,
      expectedRevision: expectedDraftRevision,
    )) {
      return;
    }
    final navigationAtDispatch = _drafts.navigationRevision;
    bool leftDraft() => consumeDraftFor != null &&
        (_disposed || !_drafts.isCurrentDispatch(
          persona.id, _roster.activeId, navigationAtDispatch,
        ));
    final storedImagePaths = <String>[];
    ChatMessage? replyTarget;
    late final ChatMessage userMsg;
    try {
      if (images.isNotEmpty) {
        final capped = images.take(ChatImageStore.maxImagesPerMessage);
        for (final img in capped) {
          final stored = await _imageStore.saveImageBytes(
            personaId: persona.id,
            bytes: img.bytes,
            originalFileName: img.fileName,
          );
          storedImagePaths.add(stored);
        }
      }

      // Preparing a large attachment may outlive a conversation switch. Never
      // interrupt the newly selected friend's stream or hand them this turn.
      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      // If previous bubbles are still pacing in or streaming, flush already
      // received text cleanly into SQLite before appending the new user turn.
      if (_chat.isPacingBubbles || _chat.isGenerating) {
        await _flushAndStopGeneration(savePartial: true, recordTurn: true);
      }

      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      replyTarget = replyToMessageId == null ? null
          : await _store.getChatMessage(persona.id, replyToMessageId);
      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      userMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.user,
        content: text,
        imagePaths: storedImagePaths,
        replyToMessageId: replyTarget?.id,
        createdAt: clock(),
      );

      if (consumeDraftFor != null) {
        await _store.insertMessageFromDraft(userMsg);
        _drafts.acceptCommitted(consumeDraftFor);
      } else {
        await _store.insertMessage(userMsg);
      }
    } catch (_) {
      await _imageStore.deleteImages(storedImagePaths);
      rethrow;
    } finally {
      if (consumeDraftFor != null) {
        _drafts.release(consumeDraftFor);
        _safeNotifyListeners();
      }
    }
    onAccepted?.call();
    if (_settings.proactiveCheckinEnabled && persona.proactiveEnabled && !persona.roster.quiet) {
      try {
        if (await _store.proposeCareEvent(userMsg)) {
          _care.recordProposal(persona.id);
        }
      } catch (_) {
        // A local suggestion is optional. The message is already committed.
      }
    }
    if (_roster.activeId == persona.id) {
      _paging.rememberQuote(replyTarget);
      _messages = [..._messages, userMsg];
    }

    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    final touchedPersona = latestPersona.copyWith(updatedAt: DateTime.now());
    await _store.upsertPersona(touchedPersona);
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    if (leftDraft()) return;
    if (_settings.messageDebounceEnabled) {
      _scheduleInAppDebounce(touchedPersona.id);
      return;
    }

    await _generateAssistantReply(touchedPersona);
  }

  Duration get _effectiveDebounceDelay =>
      debounceDelayOverride ?? Duration(milliseconds: _settings.messageDebounceMs);

  void _notifyUserTypingActivityImpl() {
    if (!isWaitingDebounce || _chat.debouncePersonaId == null) return;
    final lastSent = _chat.debounceLastSentAt;
    if (lastSent != null &&
        DateTime.now().difference(lastSent) >= AppState._maxDebounceTypingExtension) {
      return;
    }
    final personaId = _chat.debouncePersonaId!;
    _chat.debounceTimer?.cancel();
    _chat.debounceTimer = Timer(
      _effectiveDebounceDelay,
      () => unawaited(_fireInAppDebounce(personaId)),
    );
  }

  Future<void> _flushPendingDebounceImpl() async {
    final personaId = _chat.debouncePersonaId;
    if (personaId == null || _chat.debounceTimer == null) return;
    await _fireInAppDebounce(personaId);
  }

  void _scheduleInAppDebounce(String personaId) {
    if (_chat.debouncePersonaId != personaId) {
      _cancelInAppDebounce(notify: false);
      _chat.debouncePersonaId = personaId;
      _chat.debounceMessageCount = 0;
    }
    _chat.debounceMessageCount++;
    _chat.debounceLastSentAt = DateTime.now();
    _chat.debounceDoneCompleter ??= Completer<void>();
    _chat.debounceTimer?.cancel();
    _chat.debounceTimer = Timer(
      _effectiveDebounceDelay,
      () => unawaited(_fireInAppDebounce(personaId)),
    );
    _safeNotifyListeners();
  }

  Future<void> _fireInAppDebounce(String personaId) async {
    if (_disposed || _chat.debouncePersonaId != personaId) return;
    final completer = _chat.debounceDoneCompleter;
    _chat.debounceTimer?.cancel();
    _chat.debounceTimer = null;
    _chat.debouncePersonaId = null;
    _chat.debounceMessageCount = 0;
    _chat.debounceLastSentAt = null;
    _chat.debounceDoneCompleter = null;
    _safeNotifyListeners();

    try {
      if (_roster.activeId != personaId) return;
      final freshPersona = await _store.getPersona(personaId);
      if (_disposed || freshPersona == null) return;
      if ((await _store.getLatestRenderableMessage(personaId))?.role != MessageRole.user ||
          _roster.activeId != personaId) {
        return;
      }
      await _generateAssistantReply(freshPersona);
    } finally {
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  void _cancelInAppDebounce({bool notify = true}) {
    final hadPending = _chat.debounceTimer != null || _chat.debouncePersonaId != null;
    _chat.debounceTimer?.cancel();
    _chat.debounceTimer = null;
    _chat.debouncePersonaId = null;
    _chat.debounceMessageCount = 0;
    _chat.debounceLastSentAt = null;
    final completer = _chat.debounceDoneCompleter;
    _chat.debounceDoneCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    if (hadPending && notify) {
      _safeNotifyListeners();
    }
  }

  Future<void> _retryFailedReplyImpl(String personaId, String errorId) async {
    if (_retryingReply || _chat.isGenerating || _roster.activeId != personaId ||
        _messages.isEmpty || !_messages.last.isError || _messages.last.id != errorId || _messages.last.source != null) {
      return;
    }
    final lastUser = _messages.reversed.where(
      (message) => message.role == MessageRole.user,
    ).firstOrNull;
    if (lastUser == null || !lastUser.isModelContextAllowed) return;
    _retryingReply = true;
    try {
      final persona = await _store.getPersona(personaId);
      if (persona == null || _roster.activeId != personaId ||
          _messages.lastOrNull?.id != errorId) {
        return;
      }
      // Clear only the failed placeholder. Retry neither appends a new user
      // turn nor uses the historical-alternative workflow.
      await _store.deleteMessage(errorId);
      await _reloadChatWindows(personaId);
      if (_roster.activeId != personaId) return;
      _safeNotifyListeners();
      if (_messages.lastOrNull?.id == lastUser.id && lastUser.isModelContextAllowed) {
        await _generateAssistantReply(persona);
      }
    } finally {
      _retryingReply = false;
    }
  }

  Future<void> _regenerateLastReplyImpl() async {
    final last = _messages.lastOrNull;
    if (last != null && last.role == MessageRole.assistant) {
      await regenerateMessageVersion(last);
    }
  }

  Future<void> _deleteMessageImpl(ChatMessage message) =>
      deleteSelectedMessages(message.personaId, {message.id});

  Future<void> _refreshManagedChat(String personaId) async {
    await _reloadChatWindows(personaId);
    final personas = await _store.getPersonas();
    if (_disposed) return;
    _roster.entries = personas;
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
  }

  Future<void> _cancelStaleContext(String personaId) async {
    _bumpConversationEpoch(personaId);
    if (_chat.generatingPersonaId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
  }

  Future<bool> _updateChatMessageImpl(
    ChatMessage message, {
    String? content, bool? favorite, bool? pinned, bool? excludedFromContext,
  }) async {
    if (message.isLocalCare && excludedFromContext == false) return false;
    if (content != null || excludedFromContext == true) {
      await _cancelStaleContext(message.personaId);
    }
    final result = await _store.updateChatMessageManagement(
      message.personaId, message.id, content: content?.trim(), favorite: favorite,
      pinned: pinned, excludedFromContext: excludedFromContext,
    );
    if (result == null || _disposed) return false;
    if (_roster.activeId == message.personaId) {
      _contextUsage.invalidate();
      await _reflectChatMutation(result);
    }
    if ((content != null && result.content != message.content) ||
        (excludedFromContext == true && !message.excludedFromContext)) {
      _roster.entries = _roster.entries.map((p) => p.id != message.personaId ? p : p.copyWith(
        modelContextBarrier: ChatContextPolicy.newestBarrier(
          p.modelContextBarrier, result.effectiveUpdatedAt,
        ),
      )).toList();
    }
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
    return true;
  }

  Future<void> _deleteSelectedMessagesImpl(String personaId, Set<String> ids) async {
    await _cancelStaleContext(personaId);
    final removed = await _store.deleteSelectedChatMessages(personaId, ids);
    final images = removed.expand((m) => m.imagePaths).toSet();
    if (images.isNotEmpty) {
      final orphaned = await _store.unreferencedChatImagePaths(images);
      unawaited(_imageStore.deleteImages(orphaned));
    }
    await _refreshManagedChat(personaId);
  }

  Future<MemoryItem?> _memoryDraftFromMessageImpl(ChatMessage selected) async {
    final message = await _store.getChatMessage(selected.personaId, selected.id);
    if (message == null || !message.isModelContextAllowed) return null;
    final quote = String.fromCharCodes(message.content.trim().runes.take(380));
    return MemoryItem(
      id: _uuid.v4(), personaId: message.personaId, content: quote,
      qqMember: message.qqMember,
      createdAt: DateTime.now(), source: MemorySource(
        message.id, message.createdAt, quote, role: message.role,
      ),
    );
  }

  Future<bool> _regenerateMessageVersionImpl(ChatMessage selected) async {
    final persona = await _store.getPersona(selected.personaId);
    if (persona == null || selected.role != MessageRole.assistant ||
        _chat.isGenerating || !_regeneratingHistoryIds.add(selected.id)) {
      return false;
    }
    try {
      final provider = resolveProviderFor(persona);
      if (provider == null) throw OpenAiApiException(AppL10n.of(_settings.language).noApiRuntimeError);
      final epoch = _conversationEpochFor(persona.id);
      final revision = await _store.historyRevisionFor(persona.id);
      final selectedRow = await _store.getChatMessage(persona.id, selected.id);
      if (selectedRow == null || selectedRow.role != MessageRole.assistant ||
          selectedRow.isUnattributedQq) {
        return false;
      }
      final lastUser = await _store.getLastUserBefore(persona.id, selectedRow);
      if (lastUser == null) return false;
      final rawPersona = persona.copyWith(conversationSummary: '', clearCompressionWatermark: true);
      final history = await _store.getEffectiveMessageTurns(rawPersona,
          turnLimit: _requestTurnLimit(provider), through: lastUser, qqMember: selectedRow.qqMember);
      final refs = await _store.getMessagesByIds(persona.id,
          history.map((m) => m.replyToMessageId).whereType<String>());
      final payload = await PromptBuilder.buildRequestMessagesAsync(
        persona: rawPersona, memories: const [], history: history,
        resolvedWindow: ResolvedPromptWindow(refs, qqMember: selectedRow.qqMember),
        contextLimit: provider.contextMessageLimit,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
      );
      if (_disposed || epoch != _conversationEpochFor(persona.id)) return false;
      final raw = await _chatService.completeChat(provider: provider, messages: payload,
          mayDispatch: () async => await _store.historyRevisionFor(persona.id) == revision &&
              !_disposed && epoch == _conversationEpochFor(persona.id));
      if (_disposed || epoch != _conversationEpochFor(persona.id) || raw.trim().isEmpty) return false;
      final target = await _store.getChatMessage(persona.id, selected.id);
      if (target == null || await _store.historyRevisionFor(persona.id) != revision ||
          epoch != _conversationEpochFor(persona.id)) {
        return false;
      }
      await _store.insertMessage(ChatMessage(
        id: _uuid.v4(), personaId: persona.id, role: MessageRole.assistant,
        content: AssistantReplyText.complete(raw), createdAt: target.createdAt,
        qqMember: target.qqMember,
        updatedAt: DateTime.now(), excludedFromContext: true, alternativeToId: target.id,
      ));
      await _refreshManagedChat(persona.id);
      return true;
    } finally {
      _regeneratingHistoryIds.remove(selected.id);
    }
  }

  Future<Persona?> _branchChatFromImpl(ChatMessage selected, String name) async {
    final source = await _store.getPersona(selected.personaId);
    if (source == null || name.trim().isEmpty) return null;
    final prefix = await _store.getMessagePrefix(source.id, selected);
    if (prefix.lastOrNull?.id != selected.id) return null;
    final now = DateTime.now();
    final fork = source.copyWith(
      id: _uuid.v4(), name: name.trim(), conversationSummary: '',
      createdAt: now, updatedAt: now, turnsSinceMemoryExtract: 0,
      clearCompressionWatermark: true, clearModelContextBarrier: true,
      qqLegacyGuarded: prefix.any((message) => message.isUnattributedQq),
      clearRollingSummaryAt: true, proactiveEnabled: false,
      clearLastProactiveAt: true, roster: const FriendRoster(),
      clearAvatarImage: !(source.avatarImagePath?.startsWith('assets/') ?? false),
    );
    final ids = {for (final message in prefix) message.id: _uuid.v4()};
    final groups = <String, String>{};
    final imageCopies = <String, String>{};
    final copies = <ChatMessage>[];
    try {
      for (final message in prefix) {
        final images = <String>[];
        for (final path in message.imagePaths) {
          var copied = imageCopies[path];
          if (copied == null) {
            final file = await _imageStore.resolveFile(path);
            if (file != null && await file.exists()) {
              copied = await _imageStore.saveImageBytes(
                personaId: fork.id, bytes: await file.readAsBytes(),
                originalFileName: file.uri.pathSegments.last,
              );
              imageCopies[path] = copied;
            }
          }
          if (copied != null) images.add(copied);
        }
        final group = message.groupId;
        copies.add(message.copyWith(
          id: ids[message.id], personaId: fork.id, imagePaths: images,
          groupId: group == null ? null : groups.putIfAbsent(group, _uuid.v4),
          replyToMessageId: ids[message.replyToMessageId],
          clearReplyTo: !ids.containsKey(message.replyToMessageId),
          alternativeToId: ids[message.alternativeToId],
          clearAlternativeTo: !ids.containsKey(message.alternativeToId),
          updatedAt: now,
        ));
      }
      await _store.createChatBranch(fork, copies);
    } catch (_) {
      await _imageStore.deleteImages(imageCopies.values);
      rethrow;
    }
    await _refreshManagedChat(fork.id);
    await selectPersona(fork.id);
    return fork;
  }

  Future<void> _clearCurrentConversationImpl() async {
    _drafts.markNavigation();
    final persona = activePersona;
    if (persona == null) return;
    _bumpConversationEpoch(persona.id);
    _cancelInAppDebounce();
    _cancelImDebouncesWhere((entry) => entry.binding.personaId == persona.id);
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    await _store.clearMessages(persona.id);
    unawaited(_imageStore.deletePersonaImages(persona.id));
    await _store.clearContextSummaries(persona.id);
    final latest = await _store.getPersona(persona.id) ?? persona;
    final updated = latest.copyWith(
      conversationSummary: '',
      turnsSinceMemoryExtract: 0,
      clearCompressionWatermark: true,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    if (latest.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: latest.id,
          role: MessageRole.assistant,
          content: latest.greeting.trim(),
          createdAt: DateTime.now(),
        ),
        trackUnread: false,
      );
    }
    _roster.entries = await _store.getPersonas();
    if (_roster.activeId == latest.id) {
      await _reloadChatWindows(latest.id);
      _contextSummaries = [];
    }
    _safeNotifyListeners();
  }

  void _skipPacingImpl() {
    if (_chat.skipPacingCompleter != null && !_chat.skipPacingCompleter!.isCompleted) {
      _chat.skipPacingCompleter!.complete();
    }
  }

  void _stopGenerationImpl() {
    unawaited(_flushAndStopGeneration(savePartial: true, recordTurn: true));
  }

  Future<void> _flushAndStopGeneration({
    required bool savePartial,
    required bool recordTurn,
    bool notify = true,
  }) async {
    final personaId = _chat.generatingPersonaId;
    final groupId = _chat.generatingGroupId;
    final pendingSegments = List<String>.from(_chat.pendingPacingSegments);
    final partialStream = savePartial ? _chat.output.completed : '';

    _chat.generationToken++;
    if (_chat.activeRequestAbort != null && !_chat.activeRequestAbort!.isCompleted) {
      _chat.activeRequestAbort!.complete();
    }
    _chat.activeRequestAbort = null;
    unawaited(_chat.streamSub?.cancel().catchError((Object _) {}));
    _chat.streamSub = null;
    if (_chat.streamDoneCompleter != null && !_chat.streamDoneCompleter!.isCompleted) {
      _chat.streamDoneCompleter!.complete();
    }
    _chat.streamDoneCompleter = null;
    if (_chat.skipPacingCompleter != null && !_chat.skipPacingCompleter!.isCompleted) {
      _chat.skipPacingCompleter!.complete();
    }
    _chat.skipPacingCompleter = null;
    _chat.generatingPersonaId = null;
    _chat.generatingGroupId = null;
    _chat.pendingPacingSegments = <String>[];
    _chat.isGenerating = false;
    _chat.isPacingBubbles = false;
    _resetStreamingContent();
    if (notify) {
      _safeNotifyListeners();
    }

    if (!savePartial || personaId == null) return;

    var persistedAny = false;
    if (pendingSegments.isNotEmpty) {
      for (final seg in pendingSegments) {
        if (seg.isEmpty) continue;
        final bubble = ChatMessage(
          id: _uuid.v4(),
          personaId: personaId,
          role: MessageRole.assistant,
          content: seg,
          createdAt: DateTime.now(),
          groupId: groupId,
        );
        await _store.insertMessage(bubble);
        if (_roster.activeId == personaId) {
          _messages = [..._messages, bubble];
        }
        persistedAny = true;
      }
    } else if (partialStream.isNotEmpty) {
      final reply = ChatMessage(
        id: _uuid.v4(),
        personaId: personaId,
        role: MessageRole.assistant,
        content: partialStream,
        createdAt: DateTime.now(),
        groupId: groupId,
      );
      await _store.insertMessage(reply);
      if (_roster.activeId == personaId) {
        _messages = [..._messages, reply];
      }
      persistedAny = true;
    }

    if (persistedAny) {
      if (_roster.activeId == personaId) {
        await _reloadChatWindows(personaId);
      }
      if (notify) {
        _safeNotifyListeners();
      }
      if (recordTurn) {
        final persona = await _store.getPersona(personaId);
        final provider = resolveProviderFor(persona);
        if (provider != null) {
          await _recordTurnAndMaybeExtractMemory(personaId, provider);
        }
      }
    }
  }

  Future<void> _generateAssistantReply(Persona persona) async {
    final provider = resolveProviderFor(persona);
    if (provider == null) {
      final errMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: AppL10n.of(_settings.language).noApiRuntimeError,
        createdAt: DateTime.now(),
        isError: true,
      );
      await _store.insertMessage(errMsg);
      if (_roster.activeId == persona.id) {
        _messages = [..._messages, errMsg];
      }
      _safeNotifyListeners();
      return;
    }

    final token = ++_chat.generationToken;
    final groupId = _uuid.v4();
    _chat.generatingPersonaId = persona.id;
    _chat.generatingGroupId = groupId;
    _chat.pendingPacingSegments = <String>[];
    _chat.isGenerating = true;
    _chat.isPacingBubbles = false;
    _resetStreamingContent();
    _safeNotifyListeners();

    bool mayContinue() => token == _chat.generationToken && !_disposed;
    final request = _ProviderRoutingActions(this)._chatPromptPlan(provider);
    final visionRoute = request.visionRoute;
    late final pacingTarget = _pickPacingTarget();
    final historyCache = _RequestHistory(_store, persona.id);
    late _ResolvedHistory snapshot;
    int? notesRevision;
    var visualNotes = const <String, String>{};
    var selectedMemoryIds = const <String>[];
    Future<List<Map<String, dynamic>>> buildFreshPayload(
      _ChatPromptDestination destination, {bool includeVisualNotes = true}
    ) async {
      snapshot = await historyCache.forProvider(destination.provider!,
          includeVision: request.vision != null && includeVisualNotes);
      if (notesRevision != snapshot.revision) visualNotes = const {};
      Future<List<Map<String, dynamic>>> build(Map<String, String> notes) =>
          PromptBuilder.buildRequestMessagesAsync(
            persona: snapshot.persona,
            pacingTarget: snapshot.persona.humanizedPacing ? pacingTarget : null,
            memories: snapshot.memories,
            history: snapshot.messages,
            resolvedWindow: snapshot.window,
            contextLimit: destination.messages,
            contextSummaries: snapshot.summaries,
            contextTokenLimit: destination.window,
            maxOutputTokens: destination.maxOutput,
            now: clock(),
            imageDataUrlResolver: destination.rawImages ? _imageStore.encodeAsDataUrl : null,
            visualNotes: notes,
            onMemoriesSelected: (ids) => selectedMemoryIds = ids,
          );
      var notes = includeVisualNotes ? visualNotes : const <String, String>{};
      List<Map<String, dynamic>> built;
      try {
        built = await build(notes);
      } on ContextBudgetExceeded {
        if (notes.isEmpty) rethrow;
        // Recognition is supplemental context, never a reason to drop the
        // latest user input or exceed the destination model's budget.
        notes = const {};
        built = await build(notes);
      }
      if (includeVisualNotes && mayContinue()) {
        _chat.visionPreview = notesRevision == snapshot.revision
            ? (personaId: persona.id, revision: snapshot.revision, key: request.key, notes: notes)
            : null;
      }
      return built;
    }

    late final Persona latestPersona;
    var payload = <Map<String, dynamic>>[];
    var emittedAssistantText = false;

    Future<void> executeRequest(
      ApiProviderConfig destination, List<Map<String, dynamic>> requestPayload, {
      bool Function()? routeStillAllowed,
    }) async {
      final selectedForAttempt = selectedMemoryIds;
      final revision = snapshot.revision;
      Future<bool> mayDispatch() async => await _store.historyRevisionFor(persona.id) == revision &&
          mayContinue() && (routeStillAllowed?.call() ?? true);
      final requestAbort = Completer<void>();
      _chat.activeRequestAbort = requestAbort;
      if (latestPersona.humanizedPacing) {
        final fullText = await _chatService.completeChat(
          provider: destination,
          messages: requestPayload,
          abortTrigger: requestAbort.future,
          onAccepted: () => _markMemoriesUsed(persona.id, selectedForAttempt),
          mayDispatch: mayDispatch,
        );
        if (token != _chat.generationToken || _disposed) return;

        emittedAssistantText = fullText.trim().isNotEmpty;
        final parts = AssistantReplyText.prepareParts(fullText);
        final segments = PacingEngine.groupParts(parts, maxBubbles: pacingTarget)
            .map(AssistantReplyText.joinParts)
            .toList(growable: false);
        if (segments.isEmpty) {
          _finishGeneration();
          return;
        }

        _chat.pendingPacingSegments = List<String>.from(segments);
        _chat.isPacingBubbles = segments.length > 1;
        _chat.skipPacingCompleter = Completer<void>();
        _safeNotifyListeners();

        for (var i = 0; i < segments.length; i++) {
          if (token != _chat.generationToken || _disposed) return;
          final delay = PacingEngine.computeTypingDelay(segments[i], index: i);
          if (!_chat.skipPacingCompleter!.isCompleted) {
            await Future.any([
              Future<void>.delayed(delay),
              _chat.skipPacingCompleter!.future,
            ]);
          }
          if (token != _chat.generationToken || _disposed) return;

          if (_chat.pendingPacingSegments.isNotEmpty) {
            _chat.pendingPacingSegments.removeAt(0);
          }

          final bubble = ChatMessage(
            id: _uuid.v4(),
            personaId: persona.id,
            role: MessageRole.assistant,
            content: segments[i],
            createdAt: DateTime.now(),
            groupId: groupId,
          );
          await _store.insertMessage(bubble);
          if (token == _chat.generationToken && _roster.activeId == persona.id) {
            _messages = [..._messages, bubble];
          }
          _safeNotifyListeners();
        }
        _finishGeneration();
      } else {
        final streamDone = Completer<void>();
        _chat.streamDoneCompleter = streamDone;

        _chat.streamSub = _chatService
            .streamChatCompletion(
              provider: destination,
              messages: requestPayload,
              abortTrigger: requestAbort.future,
              onAccepted: () => _markMemoriesUsed(persona.id, selectedForAttempt),
              mayDispatch: mayDispatch,
            )
            .listen(
          (chunk) {
            if (token != _chat.generationToken || _disposed) return;
            if (chunk.isNotEmpty) emittedAssistantText = true;
            _appendStreamingContent(chunk);
          },
          onError: (Object err) {
            if (!streamDone.isCompleted) streamDone.completeError(err);
          },
          onDone: () {
            if (!streamDone.isCompleted) streamDone.complete();
          },
          cancelOnError: true,
        );

        try {
          await streamDone.future;
        } finally {
          if (identical(_chat.streamDoneCompleter, streamDone)) {
            _chat.streamDoneCompleter = null;
          }
        }
        if (token != _chat.generationToken || _disposed) return;

        final finalText = _chat.output.completed;
        if (finalText.isNotEmpty) {
          final reply = ChatMessage(
            id: _uuid.v4(),
            personaId: persona.id,
            role: MessageRole.assistant,
            content: finalText,
            createdAt: DateTime.now(),
            groupId: groupId,
          );
          await _store.insertMessage(reply);
          if (_roster.activeId == persona.id) {
            _messages = [..._messages, reply];
          }
        }
        _finishGeneration();
      }
    }

    try {
      payload = await buildFreshPayload(request.primary);
      if (!mayContinue()) return;
      latestPersona = snapshot.persona;
      if (visionRoute != null) {
        final visionAbort = Completer<void>();
        _chat.activeRequestAbort = visionAbort;
        final imageSnapshot = snapshot;
        visualNotes = await _ProviderRoutingActions(this)._recognizeCurrentImages(
          source: provider, route: visionRoute, vision: request.vision!, history: imageSnapshot.vision!,
          visibleUncompressedIds: imageSnapshot.messages.map((m) => m.id).toSet(),
          snapshotCurrent: () async => await _store.historyRevisionFor(persona.id) == imageSnapshot.revision,
          mayContinue: mayContinue, abortTrigger: visionAbort.future,
        );
        notesRevision = imageSnapshot.revision;
        if (!mayContinue()) return;
        if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute)) {
          visualNotes = const {};
        }
        if (visualNotes.isNotEmpty || await _store.historyRevisionFor(persona.id) != snapshot.revision) {
          payload = await buildFreshPayload(request.primary);
          if (!mayContinue()) return;
          if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute)) {
            visualNotes = const {};
            payload = await buildFreshPayload(request.primary);
          }
        }
      }
      if (!mayContinue()) return;
      bool allowPrimaryDispatch() => visionRoute == null || visualNotes.isEmpty ||
          _ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute);
      try {
        await executeRequest(provider, payload, routeStillAllowed: allowPrimaryDispatch);
      } catch (e) {
        if (!mayContinue()) return;
        // Automatic emergency compaction & single retry on context-window overflow.
        if (e is DispatchNotAuthorized && !emittedAssistantText &&
            await _store.historyRevisionFor(persona.id) != snapshot.revision && mayContinue()) {
          visualNotes = const {};
          payload = await buildFreshPayload(request.primary);
          if (!mayContinue()) return;
          await executeRequest(provider, payload, routeStillAllowed: allowPrimaryDispatch);
        } else if (ContextCompressor.isContextLengthExceededError(e) &&
            !_chat.output.hasRawText) {
          final outcome = await compressContextForPersona(
            persona.id,
            emergency: true,
            silent: true,
          );
          if (token != _chat.generationToken || _disposed) return;
          if (outcome.didCompress) {
            if (visionRoute != null &&
                !_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute)) {
              visualNotes = const {};
            }
            payload = await buildFreshPayload(request.primary);
            if (!mayContinue()) return;
            await executeRequest(provider, payload, routeStillAllowed: allowPrimaryDispatch);
          } else {
            rethrow;
          }
        } else {
          // Exactly one alternate route, only for pre-output transient errors.
          // Auth, policy, safety, context, and partial/canceled replies never
          // forward the user's payload to a second provider.
          final route = !emittedAssistantText && _ProviderRoutingActions(this)._isFallbackEligible(e)
              ? _ProviderRoutingActions(this)._liveProviderRoute(provider, ProviderRouteKind.fallback) : null;
          if (route == null) rethrow;
          final fallback = _ProviderRoutingActions(this)._fallbackPromptDestination(route, separateVision: visionRoute != null);
          final destination = fallback.provider!;
          await _chatService.validateEndpoint(destination);
          if (!mayContinue()) return;
          if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.fallback, route)) rethrow;
          // An independent recognition grant does not authorize disclosure
          // of its description, or its raw images, to a fallback model.
          _chat.visionPreview = null;
          payload = await buildFreshPayload(fallback, includeVisualNotes: false);
          if (!mayContinue()) return;
          bool backupStillAllowed() {
            if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.fallback, route)) return false;
            return !fallback.rawImages ||
                _ProviderRoutingActions(this)._fallbackPromptDestination(route, separateVision: visionRoute != null).rawImages;
          }
          if (!backupStillAllowed()) rethrow;
          await executeRequest(destination, payload, routeStillAllowed: backupStillAllowed);
        }
      }

      if (token != _chat.generationToken || _disposed) return;
      // Increment turn counter and optionally trigger background compression/memory.
      await _recordTurnAndMaybeExtractMemory(persona.id, provider);
    } catch (e) {
      if (token != _chat.generationToken || _disposed) return;
      final l10n = AppL10n.of(_settings.language);
      final errorContent = switch (e) {
        ContextBudgetExceeded() =>
          l10n.contextBudgetExceeded(e.requiredTokens, e.inputBudget),
        ApiEndpointPolicyException() => l10n.apiEndpointError(e.security),
        _ when _payloadHasImagePart(payload) &&
            ChatImageStore.isVisionUnsupportedError(e) =>
          '${l10n.visionModelUnsupportedHint}\n\n${l10n.replyFailedPrefix(e)}',
        _ => l10n.replyFailedPrefix(e),
      };
      final errorBubble = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: errorContent,
        createdAt: DateTime.now(),
        groupId: groupId,
        isError: true,
      );
      await _store.insertMessage(errorBubble);
      if (_roster.activeId == persona.id) {
        _messages = [..._messages, errorBubble];
      }
      _finishGeneration();
    }
  }

  void _finishGeneration() {
    _chat.streamSub = null;
    _chat.streamDoneCompleter = null;
    _chat.activeRequestAbort = null;
    _chat.skipPacingCompleter = null;
    _chat.generatingPersonaId = null;
    _chat.generatingGroupId = null;
    _chat.pendingPacingSegments = <String>[];
    _chat.isGenerating = false;
    _chat.isPacingBubbles = false;
    _resetStreamingContent();
    _safeNotifyListeners();
  }
}

// Zero explicitly means unlimited. With just a token bound, each logical
// turn costs at least four protocol tokens even before its content.
int _requestTurnLimit(ApiProviderConfig provider) => provider.contextMessageLimit > 0
    ? provider.contextMessageLimit
    : provider.contextTokenLimit == 0 ? 0 : 2 + provider.contextTokenLimit ~/ 4;

class _RequestHistory {
  _RequestHistory(this.store, this.personaId, {this.qqMember});
  final LocalStore store;
  final String personaId;
  final QqGroupMember? qqMember;
  _ResolvedHistory? _cached;

  Future<_ResolvedHistory> read({
    required int turnLimit, bool oldestFirst = false,
    bool includeVision = false, int adaptiveTokenBudget = 0,
  }) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final revision = await store.historyRevisionFor(personaId);
      final cached = _cached;
      if (cached != null && cached.revision == revision &&
          cached.turnLimit == turnLimit && cached.oldestFirst == oldestFirst &&
          cached.adaptiveTokenBudget == adaptiveTokenBudget &&
          (!includeVision || cached.vision != null)) {
        return cached;
      }
      final persona = await store.getPersona(personaId);
      if (persona == null) throw StateError('Conversation no longer exists');
      final barrier = ChatContextPolicy.newestBarrier(persona.modelContextBarrier,
          await store.inferredModelContextBarrier(personaId));
      final summaries = qqMember != null ? const <ContextSummaryChunk>[] : ChatContextPolicy.summaries(
          await store.getContextSummaries(personaId), barrier);
      final safe = ChatContextPolicy.persona(persona, summaries, barrier, qqMember: qqMember);
      final memories = await store.getModelMemories(personaId,
          contextInvalidated: barrier != null, qqMember: qqMember);
      var n = adaptiveTokenBudget > 0 && turnLimit > 32 ? 32 : turnLimit;
      List<ChatMessage> rows;
      while (true) {
        rows = await store.getEffectiveMessageTurns(safe, turnLimit: n,
            oldestFirst: oldestFirst, qqMember: qqMember);
        if (n == turnLimit) break;
        // Whole logical turns, never a guessed raw-row cutoff. Read a larger
        // window only when additional turns could still fit the token budget.
        var turns = 0;
        MessageRole? lastRole;
        var lowerBound = 0.0;
        for (final m in rows) {
          if (lastRole != m.role) {
            turns++;
            lastRole = m.role;
            lowerBound += 4;
          }
          lowerBound += TokenEstimator.estimateTextUnits(m.content.trim());
        }
        if (turns < n || lowerBound > adaptiveTokenBudget) break;
        n = math.min(n * 2, turnLimit);
      }
      final ids = rows.map((m) => m.id).toSet();
      final missing = rows.map((m) => m.replyToMessageId).whereType<String>()
          .where((id) => !ids.contains(id)).toSet();
      final refs = missing.isEmpty ? const <String, ChatMessage>{} :
          await store.getMessagesByIds(personaId, missing);
      final vision = includeVision ? await store.getCurrentVisionMessages(personaId) : null;
      if (await store.historyRevisionFor(personaId) == revision) {
        return _cached = _ResolvedHistory(revision, safe, memories, summaries,
            rows, ResolvedPromptWindow(refs, qqMember: qqMember), vision, turnLimit, oldestFirst, adaptiveTokenBudget);
      }
    }
    throw StateError('Conversation changed while preparing context; please retry');
  }

  Future<_ResolvedHistory> forProvider(ApiProviderConfig provider, {bool includeVision = false}) =>
      read(turnLimit: _requestTurnLimit(provider), includeVision: includeVision,
          adaptiveTokenBudget: provider.contextMessageLimit == 0 ? provider.contextTokenLimit : 0);
}

class _ResolvedHistory {
  const _ResolvedHistory(this.revision, this.persona, this.memories, this.summaries,
      this.messages, this.window, this.vision, this.turnLimit, this.oldestFirst, this.adaptiveTokenBudget);
  final int revision;
  final Persona persona;
  final List<MemoryItem> memories;
  final List<ContextSummaryChunk> summaries;
  final List<ChatMessage> messages;
  final ResolvedPromptWindow window;
  final List<ChatMessage>? vision;
  final int turnLimit;
  final bool oldestFirst;
  final int adaptiveTokenBudget;
}

/// Owns live reply resources and per-chat generation/debounce guards.
/// It is not a notifier: AppState controls when listeners see transitions.
class _ChatRuntime {
  final output = _StreamingReplyBuffer();
  bool isGenerating = false;
  ({String personaId, int revision, Object key, Map<String,String> notes})? visionPreview;
  bool isPacingBubbles = false;
  int generationToken = 0;
  String? generatingPersonaId;
  String? generatingGroupId;
  List<String> pendingPacingSegments = <String>[];
  StreamSubscription<String>? streamSub;
  Completer<void>? streamDoneCompleter;
  Completer<void>? activeRequestAbort;
  Completer<void>? skipPacingCompleter;

  Timer? debounceTimer;
  String? debouncePersonaId;
  int debounceMessageCount = 0;
  DateTime? debounceLastSentAt;
  Completer<void>? debounceDoneCompleter;
  final Map<String, int> _conversationEpochs = {};

  int epochFor(String personaId) => _conversationEpochs[personaId] ?? 0;
  void invalidate(String personaId) =>
      _conversationEpochs[personaId] = epochFor(personaId) + 1;

  void dispose() {
    generationToken++;
    if (activeRequestAbort != null && !activeRequestAbort!.isCompleted) {
      activeRequestAbort!.complete();
    }
    activeRequestAbort = null;
    unawaited(streamSub?.cancel().catchError((Object _) {}));
    streamSub = null;
    if (streamDoneCompleter != null && !streamDoneCompleter!.isCompleted) {
      streamDoneCompleter!.complete();
    }
    streamDoneCompleter = null;
    if (skipPacingCompleter != null && !skipPacingCompleter!.isCompleted) {
      skipPacingCompleter!.complete();
    }
    skipPacingCompleter = null;
    output.dispose();
  }
}

/// Keep provider chunks losslessly until this turn finishes or is stopped.
/// The Markdown-aware display is a throttled projection, not persistence
/// input: later chunks can reveal a heading, code fence or hard newline.
/// Global listeners see the first token, not every subsequent chunk.
class _StreamingReplyBuffer {
  static const _throttle = Duration(milliseconds: 32);
  final notifier = ValueNotifier<String>('');
  final _raw = StringBuffer();
  String? _preview;
  bool get hasRawText => _raw.isNotEmpty;
  String get text => _preview ??= AssistantReplyText.preview(_raw.toString());
  String get completed => AssistantReplyText.complete(_raw.toString());
  Timer? _flushTimer;
  DateTime? _lastPushAt;

  void append(String chunk, bool Function() isDisposed, VoidCallback onFirstToken) {
    if (chunk.isEmpty || isDisposed()) return;
    final wasEmpty = !hasRawText;
    _raw.write(chunk);
    _preview = null;

    final now = DateTime.now();
    if (wasEmpty) {
      _cancelTimer();
      _lastPushAt = now;
      notifier.value = text;
      onFirstToken();
      return;
    }

    final elapsed = _lastPushAt == null
        ? _throttle
        : now.difference(_lastPushAt!);
    if (elapsed >= _throttle) {
      _cancelTimer();
      _lastPushAt = now;
      notifier.value = text;
    } else {
      _flushTimer ??= Timer(_throttle - elapsed, () {
        _flushTimer = null;
        if (isDisposed()) return;
        _lastPushAt = DateTime.now();
        notifier.value = text;
      });
    }
  }

  void _cancelTimer() {
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  void reset(bool disposed) {
    _cancelTimer();
    _lastPushAt = null;
    _raw.clear();
    _preview = null;
    if (!disposed && notifier.value.isNotEmpty) notifier.value = '';
  }

  void dispose() {
    _cancelTimer();
    notifier.dispose();
  }
}
