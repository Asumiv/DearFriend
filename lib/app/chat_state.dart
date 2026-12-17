part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ChatActions on AppState {
  void _pushStreamingContent(String nextContent) =>
      _chat.output.push(nextContent, () => _disposed, _safeNotifyListeners);

  void _resetStreamingContent() => _chat.output.reset(_disposed);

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
      final replyTarget = replyToMessageId == null ? null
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
      final freshMessages = await _store.getMessages(personaId);
      final valid = freshMessages
          .where((m) => !m.isError && m.hasRenderableBody)
          .toList();
      if (valid.isEmpty || valid.last.role != MessageRole.user) return;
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
      final fresh = await _store.getMessages(personaId);
      if (_roster.activeId != personaId) return;
      _messages = fresh;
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
    final messages = await _store.getMessages(personaId);
    final personas = await _store.getPersonas();
    if (_disposed) return;
    _roster.entries = personas;
    if (_roster.activeId == personaId) _messages = messages;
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
      _messages = _messages.map((m) => m.id == result.id ? result : m).toList();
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
      final stillReferenced = (await _store.getAllMessages()).expand((m) => m.imagePaths).toSet();
      unawaited(_imageStore.deleteImages(images.difference(stillReferenced)));
    }
    await _refreshManagedChat(personaId);
  }

  Future<MemoryItem?> _memoryDraftFromMessageImpl(ChatMessage selected) async {
    final message = await _store.getChatMessage(selected.personaId, selected.id);
    if (message == null || !message.isModelContextAllowed) return null;
    final quote = String.fromCharCodes(message.content.trim().runes.take(380));
    return MemoryItem(
      id: _uuid.v4(), personaId: message.personaId, content: quote,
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
      final all = await _store.getMessages(persona.id);
      final end = all.indexWhere((m) => m.id == selected.id);
      if (end < 0) return false;
      final prior = all.sublist(0, end);
      final userAt = prior.lastIndexWhere((m) =>
          m.role == MessageRole.user && m.isModelContextAllowed);
      if (userAt < 0) return false;
      final payload = await PromptBuilder.buildRequestMessagesAsync(
        persona: persona.copyWith(conversationSummary: '', clearCompressionWatermark: true),
        memories: const [],
        history: prior.sublist(0, userAt + 1),
        contextLimit: provider.contextMessageLimit,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
      );
      if (_disposed || epoch != _conversationEpochFor(persona.id)) return false;
      final raw = await _chatService.completeChat(provider: provider, messages: payload);
      if (_disposed || epoch != _conversationEpochFor(persona.id) || raw.trim().isEmpty) return false;
      final target = await _store.getChatMessage(persona.id, selected.id);
      if (target == null || epoch != _conversationEpochFor(persona.id)) return false;
      await _store.insertMessage(ChatMessage(
        id: _uuid.v4(), personaId: persona.id, role: MessageRole.assistant,
        content: raw.trim(), createdAt: target.createdAt,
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
    final history = await _store.getMessages(source.id);
    final end = history.indexWhere((m) => m.id == selected.id);
    if (end < 0) return null;
    final now = DateTime.now();
    final fork = source.copyWith(
      id: _uuid.v4(), name: name.trim(), conversationSummary: '',
      createdAt: now, updatedAt: now, turnsSinceMemoryExtract: 0,
      clearCompressionWatermark: true, clearModelContextBarrier: true,
      clearRollingSummaryAt: true, proactiveEnabled: false,
      clearLastProactiveAt: true, roster: const FriendRoster(),
      clearAvatarImage: !(source.avatarImagePath?.startsWith('assets/') ?? false),
    );
    final prefix = history.sublist(0, end + 1);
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
      );
    }
    _roster.entries = await _store.getPersonas();
    if (_roster.activeId == latest.id) {
      _messages = await _store.getMessages(latest.id);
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
    final partialStream = _chat.output.text.trim();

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
        final trimmed = seg.trim();
        if (trimmed.isEmpty) continue;
        final bubble = ChatMessage(
          id: _uuid.v4(),
          personaId: personaId,
          role: MessageRole.assistant,
          content: trimmed,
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
        _messages = await _store.getMessages(personaId);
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

    // Always read the freshest persona summary, memories, compressed chunks,
    // and history from SQLite so context stays 100% consistent across persona
    // switches and background tasks.
    bool mayContinue() => token == _chat.generationToken && !_disposed;
    final visionRoute = _ProviderRoutingActions(this)._liveProviderRoute(provider, ProviderRouteKind.vision);
    var visualNotes = const <String, String>{};
    var selectedMemoryIds = const <String>[];
    Future<List<Map<String, dynamic>>> buildFreshPayload(
      ApiProviderConfig destination, {required bool rawImages, bool includeVisualNotes = true}
    ) async {
      final freshPersona = await _store.getPersona(persona.id) ?? persona;
      final freshMemories = await _store.getMemories(persona.id);
      final freshHistory = await _store.getMessages(persona.id);
      final freshSummaries = await _store.getContextSummaries(persona.id);
      if (_roster.activeId == persona.id) {
        _memories = freshMemories;
        _contextSummaries = freshSummaries;
      }
      Future<List<Map<String, dynamic>>> build(Map<String, String> notes) =>
          PromptBuilder.buildRequestMessagesAsync(
            persona: freshPersona,
            memories: freshMemories,
            history: freshHistory,
            contextLimit: destination.contextMessageLimit,
            contextSummaries: freshSummaries,
            contextTokenLimit: destination.contextTokenLimit,
            maxOutputTokens: destination.maxTokens,
            imageDataUrlResolver: rawImages ? _imageStore.encodeAsDataUrl : null,
            visualNotes: notes,
            onMemoriesSelected: (ids) => selectedMemoryIds = ids,
          );
      final notes = includeVisualNotes ? visualNotes : const <String, String>{};
      try {
        return await build(notes);
      } on ContextBudgetExceeded {
        if (notes.isEmpty) rethrow;
        // Recognition is supplemental context, never a reason to drop the
        // latest user input or exceed the destination model's budget.
        return build(const {});
      }
    }

    late final Persona latestPersona;
    var payload = <Map<String, dynamic>>[];
    var emittedAssistantText = false;

    Future<void> executeRequest(
      ApiProviderConfig destination, List<Map<String, dynamic>> requestPayload, {
      bool Function()? routeStillAllowed,
    }) async {
      final selectedForAttempt = selectedMemoryIds;
      bool mayDispatch() => mayContinue() && (routeStillAllowed?.call() ?? true);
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
        final segments = PacingEngine.splitReply(fullText, enabled: true);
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
        final buffer = StringBuffer();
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
            buffer.write(chunk);
            _pushStreamingContent(buffer.toString());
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

        final finalText = buffer.toString().trim();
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
      latestPersona = await _store.getPersona(persona.id) ?? persona;
      final allowPrimaryImages = visionRoute == null && providerCapability(provider).vision != false;
      payload = await buildFreshPayload(provider, rawImages: allowPrimaryImages);
      if (!mayContinue()) return;
      if (visionRoute != null) {
        final visionAbort = Completer<void>();
        _chat.activeRequestAbort = visionAbort;
        final history = await _store.getMessages(persona.id);
        final summaries = await _store.getContextSummaries(persona.id);
        final barrier = ChatContextPolicy.barrier(latestPersona, history);
        final allowed = ChatContextPolicy.persona(
          latestPersona, ChatContextPolicy.summaries(summaries, barrier), barrier,
        );
        visualNotes = await _ProviderRoutingActions(this)._recognizeCurrentImages(
          source: provider, route: visionRoute, history: history,
          visibleUncompressedIds: PromptBuilder.sliceUncompressedHistory(history, allowed).map((m) => m.id).toSet(),
          mayContinue: mayContinue, abortTrigger: visionAbort.future,
        );
        if (!mayContinue()) return;
        if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute)) {
          visualNotes = const {};
        }
        if (visualNotes.isNotEmpty) {
          payload = await buildFreshPayload(provider, rawImages: false);
          if (!mayContinue()) return;
          if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.vision, visionRoute)) {
            visualNotes = const {};
            payload = await buildFreshPayload(provider, rawImages: false);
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
        if (ContextCompressor.isContextLengthExceededError(e) &&
            _chat.output.text.isEmpty) {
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
            payload = await buildFreshPayload(provider, rawImages: allowPrimaryImages);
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
          final destination = _ProviderRoutingActions(this)._effectiveProvider(route.destination)!;
          await _chatService.validateEndpoint(destination);
          if (!mayContinue()) return;
          if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.fallback, route)) rethrow;
          final caps = providerCapability(destination);
          final rawImages = visionRoute == null && route.rule.allowImages && caps.vision == true &&
              (caps.visionSource == ProviderCapabilityOrigin.metadata ||
               caps.visionSource == ProviderCapabilityOrigin.manual);
          // The image recognition grant discloses descriptions only to the
          // main chat model, never to a separate automatic fallback.
          payload = await buildFreshPayload(destination, rawImages: rawImages, includeVisualNotes: false);
          if (!mayContinue()) return;
          bool backupStillAllowed() {
            if (!_ProviderRoutingActions(this)._routeStillMatches(provider, ProviderRouteKind.fallback, route)) {
              return false;
            }
            final finalCaps = providerCapability(destination);
            return !rawImages || (finalCaps.vision == true &&
                (finalCaps.visionSource == ProviderCapabilityOrigin.metadata ||
                 finalCaps.visionSource == ProviderCapabilityOrigin.manual));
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

/// Owns live reply resources and per-chat generation/debounce guards.
/// It is not a notifier: AppState controls when listeners see transitions.
class _ChatRuntime {
  final output = _StreamingReplyBuffer();
  bool isGenerating = false;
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

/// The live string is lossless; only the widget listenable is throttled.
/// Global listeners see the first token, not every subsequent chunk.
class _StreamingReplyBuffer {
  static const _throttle = Duration(milliseconds: 32);
  final notifier = ValueNotifier<String>('');
  String text = '';
  Timer? _flushTimer;
  DateTime? _lastPushAt;

  void push(String next, bool Function() isDisposed, VoidCallback onFirstToken) {
    final wasEmpty = text.isEmpty;
    text = next;
    if (isDisposed()) return;

    final now = DateTime.now();
    if (wasEmpty) {
      _cancelTimer();
      _lastPushAt = now;
      notifier.value = next;
      onFirstToken();
      return;
    }

    final elapsed = _lastPushAt == null
        ? _throttle
        : now.difference(_lastPushAt!);
    if (elapsed >= _throttle) {
      _cancelTimer();
      _lastPushAt = now;
      notifier.value = next;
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
    text = '';
    if (!disposed && notifier.value.isNotEmpty) notifier.value = '';
  }

  void dispose() {
    _cancelTimer();
    notifier.dispose();
  }
}
