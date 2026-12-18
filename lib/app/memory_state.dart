part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _MemoryActions on AppState {
  ContextUsageSnapshot? get _activeContextUsageImpl {
    final persona = activePersona;
    if (persona == null) return null;
    return _contextUsage.inspect(
      persona: persona,
      plan: _ProviderRoutingActions(this)._chatPromptPlan(resolveProviderFor(persona)),
      now: clock(),
      messages: _messages,
      historyEpoch: _conversationEpochFor(persona.id) + _paging.latestRead,
      memories: _memories,
      summaries: _contextSummaries,
    );
  }

  Future<ContextUsageSnapshot?> _inspectActiveContextUsageImpl() async {
    final persona = activePersona;
    if (persona == null) return null;
    return _usageFromStore(persona);
  }

  Future<ContextUsageSnapshot?> _usageFromStore(Persona persona) async {
    final cache = _RequestHistory(_store, persona.id);
    for (var attempt = 0; attempt < 3; attempt++) {
      final plan = _ProviderRoutingActions(this)._chatPromptPlan(resolveProviderFor(persona));
      final provider = plan.primary.provider;
      final vision = plan.vision;
      final snap = provider == null ? await cache.read(turnLimit: plan.primary.messages)
          : await cache.forProvider(provider, includeVision: vision != null);
      final counts = await _store.getContextHistoryCounts(snap.persona);
      final now = clock();
      final fallbackPlan = plan.fallback;
      final fallback = fallbackPlan == null ? null : await cache.forProvider(fallbackPlan.provider!);
      if (fallback != null && fallback.revision != snap.revision) continue;

      ContextVisionEstimate? visionCost;
      var notes = const <String, String>{};
      var captionPending = false;
      if (vision != null) {
        final photos = _VisionPrompt.photos(snap.vision!, snap.messages.map((m) => m.id).toSet());
        final imageCount = await _ProviderRoutingActions(this)._countVisionPhotos(vision, photos);
        if (imageCount > 0) {
          visionCost = ContextVisionEstimate(model: vision.provider.normalizedModelId,
              estimatedTokens: vision.tokens(imageCount), inputBudget: vision.inputBudget, imageCount: imageCount);
        }
        final current = _chat.visionPreview;
        if (current?.personaId == persona.id && current?.key == plan.key && current?.revision == snap.revision) {
          notes = current!.notes;
        } else if (imageCount > 0) {
          captionPending = true;
        } else if (photos.isNotEmpty) {
          // The live recognizer emits an explicit short note (not a caption)
          // when none of the candidate files can be sent.
          notes = {photos.first.messageId: AppL10n.of(_settings.language).providerVisionUnavailable};
        }
      }
      if (await _store.historyRevisionFor(persona.id) != snap.revision) continue;
      if (_disposed || _roster.activeId != persona.id) return null;
      if (_ProviderRoutingActions(this)._chatPromptPlan(resolveProviderFor(activePersona)).key != plan.key) continue;

      return plan.primary.inspect(
        persona: snap.persona, memories: snap.memories, history: snap.messages,
        resolvedWindow: snap.window, counts: counts, summaries: snap.summaries,
        now: now, notes: notes, pendingVisionCaption: captionPending, vision: visionCost,
        fallback: fallback == null ? null : fallbackPlan!.inspect(
            persona: fallback.persona, memories: fallback.memories, history: fallback.messages,
            resolvedWindow: fallback.window, counts: counts, summaries: fallback.summaries, now: now),
      );
    }
    return null;
  }

  Future<bool> _saveMemoryImpl(MemoryItem item, {MemoryItem? expected}) async {
    final bool changed;
    if (expected == null) {
      if (item.source != null) {
        final message = await _store.getMemoryOriginal(item);
        if (message == null || !message.isModelContextAllowed) return false;
      }
      await _store.upsertMemory(item);
      changed = true;
    } else {
      changed = await _store.editMemory(expected, item);
    }
    await _refreshMemories(item.personaId);
    return changed;
  }

  Future<void> _refreshMemories(String personaId) async {
    if (_disposed || personaId != _roster.activeId) return;
    final updated = await _store.getMemories(personaId);
    if (_disposed || personaId != _roster.activeId) return;
    _memories = updated;
    _safeNotifyListeners();
  }

  Future<void> _markMemoriesUsed(String personaId, List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await _store.recordMemoryUse(personaId, ids, clock());
      await _refreshMemories(personaId);
    } catch (_) {
      // Usage telemetry must not interfere with a reply already in progress.
    }
  }

  Future<void> _toggleMemoryEnabledImpl(MemoryItem item) async {
    if (item.qqLegacyUnsafe) return;
    await saveMemory(item.copyWith(enabled: !item.enabled), expected: item);
  }

  Future<ChatMessage?> _getMemoryOriginalImpl(MemoryItem item) =>
      _store.getMemoryOriginal(item);

  Future<bool> _resolveMemoryConflictImpl(
    MemoryItem proposed, MemoryItem? reviewedOld, {required bool accept}
  ) async {
    final changed = await _store.resolveMemoryConflict(
      proposed, reviewedOld, accept: accept,
    );
    await _refreshMemories(proposed.personaId);
    return changed;
  }

  Future<void> _deleteMemoryImpl(String id) async {
    await _store.deleteMemory(id);
    _memories = _memories.where((m) => m.id != id).toList();
    _safeNotifyListeners();
  }

  Future<void> _updateConversationSummaryImpl(String summary) async {
    final p = activePersona;
    if (p == null) return;
    final latest = await _store.getPersona(p.id) ?? p;
    if (latest.hasBlockedLegacyQqSummary) return;
    final updated = latest.copyWith(
      conversationSummary: summary.trim(), rollingSummaryAt: DateTime.now(),
      rollingSummaryBarrier: ChatContextPolicy.newestBarrier(
          latest.modelContextBarrier, await _store.inferredModelContextBarrier(p.id)),
    );
    await _store.upsertPersona(updated);
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }
  }

  Future<int> _extractMemoriesNowImpl({bool silent = false, QqGroupMember? qqMember}) async {
    final id = _roster.activeId;
    if (id == null) return 0;
    if (qqMember != null) {
      return _extractForMember(id, silent: silent, member: qqMember,
          through: (await _store.pendingQqTurns(id))[qqMember]);
    }
    return extractMemoriesForPersona(id, silent: silent);
  }

  Future<int> _extractMemoriesForPersonaImpl(
    String personaId, {
    bool silent = false,
  }) async {
    // Manual extraction covers recent participants, with a separate model
    // request for each. Never attribute a mixed transcript to the last speaker.
    final epoch = _conversationEpochFor(personaId);
    final recent = await _store.recentQqMembers(personaId, MemoryExtractor.recentTurnLimit);
    final pending = await _store.pendingQqTurns(personaId);
    var count = await _extractForMember(personaId, silent: silent);
    for (final member in recent) {
      if (_disposed || _conversationEpochFor(personaId) != epoch) break;
      count += await _extractForMember(personaId, silent: silent,
          member: member, through: pending[member]);
    }
    return count;
  }

  Future<void> _extractPendingQq(String personaId, {QqGroupMember? member}) async {
    try {
      final pending = await _store.pendingQqTurns(personaId, member: member,
          minimum: member == null ? 1 : _settings.autoMemoryInterval);
      for (final entry in pending.entries) {
        if (_disposed || !_settings.autoMemoryEnabled) return;
        await _extractForMember(personaId, silent: true, member: entry.key, through: entry.value);
      }
    } catch (_) {
      // Pending turns survive failures and can be retried after the next reply.
    }
  }

  Future<int> _extractForMember(
    String personaId, {
    required bool silent,
    QqGroupMember? member,
    int? through,
  }) async {
    final work = (personaId, member);
    if (_disposed || _memoryWork.extracting.contains(work)) return 0;

    Persona? persona;
    try {
      persona = await _store.getPersona(personaId);
    } catch (_) {
      if (!silent) rethrow;
      return 0;
    }
    if (persona == null || _disposed) return 0;

    final provider = resolveCompressionProviderFor(persona);
    if (provider == null) {
      if (!silent) {
        throw OpenAiApiException(AppL10n.of(_settings.language).needApiForMemoryError);
      }
      return 0;
    }

    if (!_memoryWork.extracting.add(work)) return 0;
    _safeNotifyListeners();

    try {
      final startEpoch = _conversationEpochFor(personaId);
      final revision = await _store.historyRevisionFor(personaId);
      final barrier = ChatContextPolicy.newestBarrier(persona.modelContextBarrier,
          await _store.inferredModelContextBarrier(personaId));
      final safePersona = ChatContextPolicy.persona(persona, const [], barrier, qqMember: member);
      final existingMemories = await _store.getModelMemories(personaId,
          contextInvalidated: barrier != null, qqMember: member);
      final recentMessages = await _store.getRecentMessageTurns(
        personaId,
        turnLimit: MemoryExtractor.recentTurnLimit,
        forModel: true,
        qqMember: member,
      );
      final capturedTurns = persona.turnsSinceMemoryExtract;

      final result = await _memoryExtractor.extract(
        provider: provider,
        persona: safePersona,
        existingMemories: existingMemories,
        recentMessages: recentMessages,
        qqMember: member,
        mayDispatch: () async => await _store.historyRevisionFor(personaId) == revision &&
            !_disposed && _conversationEpochFor(personaId) == startEpoch,
      );

      if (_disposed || _conversationEpochFor(personaId) != startEpoch) {
        return 0;
      }

      // Verify the persona still exists before writing to avoid FK failures if
      // the user deleted it while extraction was in flight.
      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null ||
          _conversationEpochFor(personaId) != startEpoch) {
        return 0;
      }

      final inserted = await _store.insertExtractedMemories(
        personaId, result.newMemories,
      );

      if (result.parsed && member != null) {
        if (through != null) await _store.finishQqTurns(personaId, member, through);
      } else if (result.parsed) {
        final remainingTurns =
            (latestPersona.turnsSinceMemoryExtract - capturedTurns)
                .clamp(0, 1 << 30);
        final proposedIds = result.newMemories.map((m) => m.id).toSet();
        final hasNewConflict = proposedIds.isNotEmpty &&
            (await _store.getMemories(personaId)).any(
              (m) => proposedIds.contains(m.id) && m.isPendingConflict,
            );
        final nextSummary = !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
            ? result.updatedSummary! : latestPersona.conversationSummary;
        final updatedPersona = latestPersona.copyWith(
          conversationSummary: nextSummary,
          rollingSummaryAt: !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
              ? DateTime.now() : latestPersona.rollingSummaryAt,
          rollingSummaryBarrier: !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
              ? barrier : latestPersona.rollingSummaryBarrier,
          turnsSinceMemoryExtract: remainingTurns,
        );
        await _store.upsertPersona(updatedPersona);
      }

      _roster.entries = await _store.getPersonas();
      if (_roster.activeId == personaId) {
        _memories = await _store.getMemories(personaId);
      }
      return inserted;
    } catch (_) {
      if (!silent) rethrow;
      return 0;
    } finally {
      _memoryWork.extracting.remove(work);
      _safeNotifyListeners();
    }
  }

  Future<ContextCompressionOutcome> _compressContextNowImpl({
    bool silent = false,
  }) async {
    final id = _roster.activeId;
    if (id == null) {
      return const ContextCompressionOutcome(
        compressedTurns: 0,
        compressedMessages: 0,
      );
    }
    return compressContextForPersona(id, manual: true, silent: silent);
  }

  Future<ContextCompressionOutcome> _compressContextForPersonaImpl(
    String personaId, {
    bool manual = false,
    bool emergency = false,
    bool silent = false,
  }) async {
    const emptyOutcome = ContextCompressionOutcome(
      compressedTurns: 0,
      compressedMessages: 0,
    );
    if (_disposed || _memoryWork.compressing.contains(personaId)) {
      return emptyOutcome;
    }

    Persona? persona;
    try {
      persona = await _store.getPersona(personaId);
    } catch (_) {
      if (!silent) rethrow;
      return emptyOutcome;
    }
    if (persona == null || _disposed) return emptyOutcome;

    final chatProvider = resolveProviderFor(persona);
    final compressProvider = resolveCompressionProviderFor(persona);
    if (compressProvider == null) {
      if (!silent) {
        throw OpenAiApiException(AppL10n.of(_settings.language).needApiForMemoryError);
      }
      return emptyOutcome;
    }

    _memoryWork.compressing.add(personaId);
    _safeNotifyListeners();

    try {
      final startEpoch = _conversationEpochFor(personaId);
      // Keep enough complete turns to prove the hot-tail size without
      // materializing years of history just to compress the oldest batch.
      final snapshot = await _RequestHistory(_store, personaId).read(
          turnLimit: AppState.maxTurnsPerCompressionBatch + 120, oldestFirst: true);
      final safePersona = snapshot.persona;
      final barrier = safePersona.modelContextBarrier;
      final existingSummaries = snapshot.summaries;
      final existingMemories = snapshot.memories;
      final uncompressed = snapshot.messages;
      final turns = PromptBuilder.mergeIntoLogicalTurns(
        uncompressed,
        humanizedPacing: persona.humanizedPacing,
      );

      final minRequiredTurns = emergency ? 4 : (manual ? 6 : 16);
      if (turns.length < minRequiredTurns) {
        return emptyOutcome;
      }

      // Compute how many recent turns remain hot (uncompressed).
      final int keepHotTurns;
      if (emergency) {
        keepHotTurns = math.min(6, math.max(2, turns.length ~/ 3));
      } else if (manual) {
        keepHotTurns = math.min(12, math.max(2, turns.length ~/ 3));
      } else {
        final msgLimit = chatProvider?.contextMessageLimit ??
            ApiProviderConfig.defaultContextMessageLimit;
        keepHotTurns = msgLimit > 0
            ? (msgLimit * 0.65).round().clamp(10, 120)
            : math.min(24, math.max(10, turns.length ~/ 2));
      }

      final availableToCompress = turns.length - keepHotTurns;
      if (availableToCompress < (emergency ? 2 : 4)) {
        return emptyOutcome;
      }

      final batchTurnCount = math.min(
        availableToCompress,
        AppState.maxTurnsPerCompressionBatch,
      );
      final batchTurns = turns.sublist(0, batchTurnCount);
      final batchMessages = <ChatMessage>[
        for (final t in batchTurns) ...t.messages,
      ];
      if (batchMessages.isEmpty) return emptyOutcome;

      final result = await _contextCompressor.compressBatch(
        provider: compressProvider,
        persona: safePersona,
        messagesToCompress: batchMessages,
        existingSummaries: existingSummaries,
        existingMemories: existingMemories,
        extractMemories: _settings.autoMemoryEnabled && !emergency,
        mayDispatch: () async => await _store.historyRevisionFor(personaId) == snapshot.revision &&
            !_disposed && _conversationEpochFor(personaId) == startEpoch,
      );

      if (_disposed || _conversationEpochFor(personaId) != startEpoch) {
        return emptyOutcome;
      }
      if (await _store.historyRevisionFor(personaId) != snapshot.revision) return emptyOutcome;
      final summaryText = result.summary.trim();
      if (summaryText.isEmpty) return emptyOutcome;

      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null ||
          _conversationEpochFor(personaId) != startEpoch) {
        return emptyOutcome;
      }

      final lastIndex = batchMessages.indexWhere(
        (message) => message.id == result.coveredThroughMessageId,
      );
      if (lastIndex < 0) return emptyOutcome;
      final compressedBatch = batchMessages.sublist(0, lastIndex + 1);
      final firstMsg = compressedBatch.first;
      final lastMsg = compressedBatch.last;
      final chunk = ContextSummaryChunk(
        id: _uuid.v4(),
        personaId: personaId,
        summary: summaryText,
        fromMessageId: firstMsg.id,
        toMessageId: lastMsg.id,
        fromCreatedAt: firstMsg.createdAt,
        toCreatedAt: lastMsg.createdAt,
        messageCount: compressedBatch.length,
        estimatedTokens: TokenEstimator.estimateText(summaryText),
        level: 0,
        createdAt: DateTime.now(),
        modelContextBarrier: barrier,
      );
      await _store.upsertContextSummary(chunk);

      final inserted = await _store.insertExtractedMemories(
        personaId, result.newMemories,
      );

      final updatedPersona = latestPersona.copyWith(
        compressedUntilMessageId: lastMsg.id,
        compressedUntilTime: lastMsg.createdAt,
        turnsSinceMemoryExtract:
            inserted > 0 ? 0 : latestPersona.turnsSinceMemoryExtract,
      );
      await _store.upsertPersona(updatedPersona);

      // Level-2 hierarchical archive merge when summary chunks pile up.
      var archived = false;
      final freshChunks = ChatContextPolicy.summaries(
          await _store.getContextSummaries(personaId), barrier);
      if (freshChunks.length > AppState.maxSummaryChunksBeforeArchive &&
          !_disposed &&
          _conversationEpochFor(personaId) == startEpoch) {
        try {
          final oldest = freshChunks.take(AppState.archiveMergeBatchSize).toList();
          final archiveRevision = await _store.historyRevisionFor(personaId);
          final merged = await _contextCompressor.archiveChunks(
            provider: compressProvider,
            persona: updatedPersona.copyWith(modelContextBarrier: barrier),
            chunksToMerge: oldest,
            mayDispatch: () async => await _store.historyRevisionFor(personaId) == archiveRevision &&
                !_disposed && _conversationEpochFor(personaId) == startEpoch,
          );
          if (!_disposed && _conversationEpochFor(personaId) == startEpoch) {
            await _store.replaceContextSummaries(
              deleteIds: oldest.map((e) => e.id).toList(),
              mergedChunk: merged,
            );
            archived = true;
          }
        } catch (_) {
          // Archiving is opportunistic; keep newly created chunk intact if it fails.
        }
      }

      _roster.entries = await _store.getPersonas();
      if (_roster.activeId == personaId) {
        _contextSummaries = await _store.getContextSummaries(personaId);
        if (inserted > 0) {
          _memories = await _store.getMemories(personaId);
        }
      }

      return ContextCompressionOutcome(
        compressedTurns: PromptBuilder.mergeIntoLogicalTurns(
          compressedBatch, humanizedPacing: persona.humanizedPacing,
        ).length,
        compressedMessages: compressedBatch.length,
        newMemoriesCount: inserted,
        archivedOldChunks: archived,
      );
    } catch (_) {
      if (!silent) rethrow;
      return emptyOutcome;
    } finally {
      _memoryWork.compressing.remove(personaId);
      _safeNotifyListeners();
    }
  }

  Future<void> _updateContextSummaryChunkImpl(ContextSummaryChunk chunk) async {
    final trimmed = chunk.summary.trim();
    if (trimmed.isEmpty) return;
    final updated = chunk.copyWith(
      summary: trimmed,
      estimatedTokens: TokenEstimator.estimateText(trimmed),
    );
    await _store.upsertContextSummary(updated);
    if (chunk.personaId == _roster.activeId) {
      _contextSummaries = await _store.getContextSummaries(chunk.personaId);
      _safeNotifyListeners();
    }
  }

  Future<void> _deleteContextSummaryChunkImpl(String chunkId) async {
    final personaId = _roster.activeId;
    if (personaId == null) return;
    await _store.deleteContextSummary(chunkId);
    final remaining = await _store.getContextSummaries(personaId);
    final latestPersona = await _store.getPersona(personaId);
    if (latestPersona != null) {
      if (remaining.isEmpty) {
        await _store.upsertPersona(
          latestPersona.copyWith(clearCompressionWatermark: true),
        );
      } else {
        final tail = remaining.last;
        await _store.upsertPersona(
          latestPersona.copyWith(
            compressedUntilMessageId: tail.toMessageId,
            compressedUntilTime: tail.toCreatedAt,
          ),
        );
      }
      _roster.entries = await _store.getPersonas();
    }
    if (_roster.activeId == personaId) {
      _contextSummaries = remaining;
    }
    _safeNotifyListeners();
  }

  Future<void> _resetContextCompressionImpl() async {
    final persona = activePersona;
    if (persona == null) return;
    _bumpConversationEpoch(persona.id);
    await _store.clearContextSummaries(persona.id);
    final latest = await _store.getPersona(persona.id) ?? persona;
    await _store.upsertPersona(latest.copyWith(clearCompressionWatermark: true));
    _roster.entries = await _store.getPersonas();
    if (_roster.activeId == persona.id) {
      _contextSummaries = [];
    }
    _safeNotifyListeners();
  }

  Future<bool> _shouldAutoCompress(
    Persona persona,
    ApiProviderConfig provider,
  ) async {
    if (!_settings.autoCompressEnabled || _memoryWork.compressing.contains(persona.id)) {
      return false;
    }
    if (provider.contextMessageLimit == 0 && provider.contextTokenLimit == 0) return false;
    // One extra turn suffices to detect message-limit clipping. At least
    // sixteen are needed for the minimum-length guard, even on a tiny window.
    final probe = math.max(16, _requestTurnLimit(provider) + 1);
    final snap = await _RequestHistory(_store, persona.id).read(turnLimit: probe,
        adaptiveTokenBudget: provider.contextMessageLimit == 0 ? provider.contextTokenLimit : 0);
    final primary = _ProviderRoutingActions(this)._chatPromptPlan(provider).primary;
    final usage = primary.inspect(
      persona: snap.persona, memories: snap.memories, history: snap.messages,
      resolvedWindow: snap.window, summaries: snap.summaries, now: clock(),
    );

    if (usage.rawTurnCount < 16) return false;

    // Trigger when raw turns exceed the turn limit + buffer, or token budget
    // reaches 80%, or turns are already being clipped.
    if (usage.droppedTurnCount > 0) return true;
    if (provider.contextTokenLimit > 0 && usage.usageRatio >= 0.80) {
      return true;
    }
    if (provider.contextMessageLimit > 0) {
      final keepHot =
          (provider.contextMessageLimit * 0.65).round().clamp(10, 120);
      final triggerAt = math.max(provider.contextMessageLimit, keepHot + 12);
      if (usage.rawTurnCount >= triggerAt) return true;
    }
    return false;
  }

  Future<void> _maybeExtractMemoryOnLeave(String personaId) async {
    if (_disposed || !_settings.autoMemoryEnabled) return;
    try {
      await _extractPendingQq(personaId);
      final persona = await _store.getPersona(personaId);
      if (_disposed || persona == null || persona.turnsSinceMemoryExtract <= 0) {
        return;
      }
      if (resolveCompressionProviderFor(persona) == null) return;
      await _extractForMember(personaId, silent: true);
    } catch (_) {
      // Silent background extraction should never surface uncaught errors.
    }
  }

  Future<void> _recordTurnAndMaybeExtractMemory(
    String personaId,
    ApiProviderConfig provider,
  ) async {
    final current = await _store.getPersona(personaId);
    if (current == null) return;

    final nextTurns = current.turnsSinceMemoryExtract + 1;
    final updated = current.copyWith(
      turnsSinceMemoryExtract: nextTurns,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    if (await _shouldAutoCompress(updated, provider)) {
      unawaited(compressContextForPersona(personaId, silent: true));
      return;
    }

    if (_settings.autoMemoryEnabled &&
        nextTurns >= _settings.autoMemoryInterval &&
        !_memoryWork.extracting.contains((personaId, null))) {
      unawaited(_extractForMember(personaId, silent: true));
    }
  }
}

/// Memoizes the planner result on the exact active snapshot and local minute.
/// This owner has no store, scheduler or notifier side effects.
class _ContextUsageCache {
  ({
    Persona persona,
    ChatMessage? lastMessage,
    int sampleCount,
    List<MemoryItem> memories,
    List<ContextSummaryChunk> summaries,
    Object planKey,
    int historyEpoch,
    int minute,
    ContextUsageSnapshot usage,
  })? _last;

  void invalidate() => _last = null;

  ContextUsageSnapshot inspect({
    required Persona persona,
    required List<ChatMessage> messages,
    required int historyEpoch,
    required List<MemoryItem> memories,
    required List<ContextSummaryChunk> summaries,
    required _ChatPromptPlan plan,
    required DateTime now,
  }) {
    final minute = now.millisecondsSinceEpoch ~/ 60000;
    final last = _last;
    final lastMessage = messages.lastOrNull;
    final sampleCount = math.min(messages.length, 80);
    final planKey = plan.key;
    if (last != null &&
        identical(last.persona, persona) &&
        identical(last.lastMessage, lastMessage) &&
        last.sampleCount == sampleCount && last.historyEpoch == historyEpoch &&
        identical(last.memories, memories) &&
        identical(last.summaries, summaries) &&
        last.planKey == planKey &&
        last.minute == minute) {
      return last.usage;
    }

    final sampled = messages.reversed.where((m) => m.qqMember == null)
        .take(80).toList().reversed.toList();
    final vision = plan.vision;
    var captionPending = false;
    if (vision != null && vision.canFit(1)) {
      final barrier = ChatContextPolicy.barrier(persona, sampled);
      final allowed = ChatContextPolicy.persona(persona, ChatContextPolicy.summaries(summaries, barrier), barrier);
      final visible = PromptBuilder.sliceUncompressedHistory(sampled, allowed).map((m) => m.id).toSet();
      captionPending = _VisionPrompt.photos(sampled, visible).isNotEmpty;
    }
    // Header remains synchronous: it uses the already-loaded tail and never
    // performs file/DB reads. Details obtain bounded authoritative snapshots.
    final usage = plan.primary.inspect(
      persona: persona, memories: memories.where((m) => m.qqMember == null).toList(), history: sampled,
      partialHistory: messages.length >= 80, summaries: summaries,
      pendingVisionCaption: captionPending, now: now,
    );
    _last = (
      persona: persona,
      lastMessage: lastMessage, sampleCount: sampleCount, historyEpoch: historyEpoch,
      memories: memories,
      summaries: summaries,
      planKey: planKey,
      minute: minute,
      usage: usage,
    );
    return usage;
  }
}

/// In-flight work is tracked separately by friend and kind. The coordinator
/// still uses these guards when deciding whether cloud data may be replaced.
class _MemoryWork {
  final Set<(String, QqGroupMember?)> extracting = {};
  final Set<String> compressing = {};
}
