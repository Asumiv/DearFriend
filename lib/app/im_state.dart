part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ImActions on AppState {
  Future<void> _saveImChannelImpl(ImChannelBinding binding) async {
    _imManager.clearChannelError(binding.id);
    var toSave = binding;
    final existingIdx = _imChannels.indexWhere((c) => c.id == binding.id);
    if (existingIdx >= 0) {
      final existing = _imChannels[existingIdx];
      if (existing.type == binding.type) {
        toSave = binding.copyWith(
          lastSenderId: binding.lastSenderId.trim().isNotEmpty
              ? binding.lastSenderId
              : existing.lastSenderId,
          lastContextToken: binding.lastContextToken.trim().isNotEmpty
              ? binding.lastContextToken
              : existing.lastContextToken,
        );
      }
    }
    await _store.upsertImChannel(toSave);
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  Future<void> _toggleImChannelEnabledImpl(String channelId, bool enabled) async {
    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0) return;
    _imManager.clearChannelError(channelId);
    final updated = _imChannels[idx].copyWith(
      enabled: enabled,
      updatedAt: DateTime.now(),
    );
    await saveImChannel(updated);
  }

  Future<void> _handleImChannelAutoDisabled(
    String channelId,
    String? reason,
  ) async {
    if (_disposed) return;
    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0 || !_imChannels[idx].enabled) return;
    final updated = _imChannels[idx].copyWith(
      enabled: false,
      updatedAt: DateTime.now(),
    );
    await _store.upsertImChannel(updated);
    if (_disposed) return;
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  Future<void> _deleteImChannelImpl(String channelId) async {
    _cancelImDebouncesWhere((entry) => entry.binding.id == channelId);
    await _store.deleteImChannel(channelId);
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  void _cancelImDebouncesWhere(bool Function(_PendingImDebounce entry) test) {
    final toRemove = <String>[];
    for (final entry in _imWork.pending.entries) {
      if (test(entry.value)) {
        entry.value.timer.cancel();
        toRemove.add(entry.key);
      }
    }
    for (final key in toRemove) {
      _imWork.pending.remove(key);
    }
  }

  Future<void> _enqueueImReply(
    String personaId,
    Future<void> Function() task,
  ) {
    final prev = _imWork.queues[personaId] ?? Future<void>.value();
    late final Future<void> next;
    next = prev.then((_) async {
      if (_disposed) return;
      try {
        await task();
      } catch (_) {
        // Errors are already surfaced safely inside _processIncomingImReply.
      }
    }).whenComplete(() {
      if (identical(_imWork.queues[personaId], next)) {
        _imWork.queues.remove(personaId);
      }
    });
    _imWork.queues[personaId] = next;
    return next;
  }

  Future<ImConnectionTestResult> _testImChannelConnectionImpl(
    ImChannelBinding binding,
  ) {
    return _imManager.testConnection(binding);
  }

  Future<void> _handleIncomingImMessage(
    ImChannelBinding binding,
    ImChannelAdapter adapter,
    ImInboundMessage message,
  ) async {
    if (_disposed) return;
    final text = message.text.trim();
    if (text.isEmpty && !message.hasImages) return;
    if (message.target.groupId != null &&
        (message.target.groupId!.trim().isEmpty || message.target.senderId.trim().isEmpty)) {
      return;
    }

    final persona = await _store.getPersona(message.personaId);
    if (persona == null || _disposed) return;

    final storedImagePaths = <String>[];
    if (message.hasImages) {
      for (final url
          in message.imageUrls.take(ChatImageStore.maxImagesPerMessage)) {
        final bytes = await _downloadRemoteImageSafely(url);
        if (bytes == null || bytes.isEmpty || _disposed) continue;
        try {
          final stored = await _imageStore.saveImageBytes(
            personaId: persona.id,
            bytes: bytes,
            originalFileName: Uri.tryParse(url)?.pathSegments.lastOrNull,
          );
          storedImagePaths.add(stored);
        } catch (_) {
          // Skip unsupported or corrupt external images without failing chat.
        }
      }
    }
    if (text.isEmpty && storedImagePaths.isEmpty) return;

    // If the user is actively chatting with this exact persona inside the app,
    // flush any in-progress local reply first so turns remain strictly ordered.
    if (_chat.generatingPersonaId == persona.id &&
        (_chat.isGenerating || _chat.isPacingBubbles)) {
      await _flushAndStopGeneration(savePartial: true, recordTurn: true);
    }

    final sourceTag = message.channelType.messageSource;
    final userMsg = ChatMessage(
      id: _uuid.v4(),
      personaId: persona.id,
      role: MessageRole.user,
      content: text,
      imagePaths: storedImagePaths,
      createdAt: message.receivedAt,
      source: sourceTag,
      qqMember: message.qqMember,
    );
    await _store.insertMessage(userMsg);
    if (_roster.activeId == persona.id) {
      // A delayed external event can have an earlier persisted timestamp.
      // Use SQLite's millisecond ordering and append after all equal times
      // (the newest rowid), instead of moving the date/unread boundary to tail.
      final millis = userMsg.createdAt.millisecondsSinceEpoch;
      final at = _messages.lastIndexWhere(
        (m) => m.createdAt.millisecondsSinceEpoch <= millis,
      ) + 1;
      // Older-than-window rows are read when the reader requests that page.
      if (at > 0 || !_paging.older || _messages.isEmpty) {
        _messages = [
          ..._messages.take(at), userMsg, ..._messages.skip(at),
        ];
      }
    }

    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    final touchedPersona = latestPersona.copyWith(updatedAt: DateTime.now());
    await _store.upsertPersona(touchedPersona);
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    // Persist the latest private chat sender & context token so proactive
    // outreach can deliver to this IM conversation even after app restarts.
    if (!message.target.isGroup) {
      await _recordLatestImTarget(
        channelId: binding.id,
        senderId: message.target.senderId,
        contextToken: message.target.contextToken,
      );
    }

    if (_settings.messageDebounceEnabled) {
      final key =
          '${binding.id}|${message.target.senderId}|${message.target.groupId ?? ''}';
      _imWork.pending.remove(key)?.timer.cancel();
      final timer = Timer(
        _effectiveDebounceDelay,
        () {
          final pending = _imWork.pending.remove(key);
          if (pending == null || _disposed) return;
          unawaited(
            _enqueueImReply(
              pending.binding.personaId,
              () => _processIncomingImReply(
                binding: pending.binding,
                adapter: pending.adapter,
                message: pending.message,
              ),
            ),
          );
        },
      );
      _imWork.pending[key] = _PendingImDebounce(
        binding: binding,
        adapter: adapter,
        message: message,
        timer: timer,
      );
      return;
    }

    await _enqueueImReply(
      binding.personaId,
      () => _processIncomingImReply(
        binding: binding,
        adapter: adapter,
        message: message,
      ),
    );
  }

  Future<void> _processIncomingImReply({
    required ImChannelBinding binding,
    required ImChannelAdapter adapter,
    required ImInboundMessage message,
  }) async {
    if (_disposed) return;
    final persona = await _store.getPersona(message.personaId);
    if (persona == null || _disposed) return;
    final sourceTag = message.channelType.messageSource;
    final touchedPersona = persona;

    final provider = resolveProviderFor(touchedPersona);
    if (provider == null) {
      final errText = AppL10n.of(_settings.language).noApiRuntimeError;
      final errMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: errText,
        createdAt: DateTime.now(),
        isError: true,
        source: sourceTag,
        qqMember: message.qqMember,
      );
      await _store.insertMessage(errMsg);
      if (_roster.activeId == persona.id) {
        _messages = [..._messages, errMsg];
      }
      _safeNotifyListeners();
      try {
        await _imManager.sendThrottledSegment(
          binding: binding,
          adapter: adapter,
          target: message.target,
          text: errText,
          sequence: 1,
        );
      } catch (_) {}
      return;
    }

    var selectedMemoryIds = const <String>[];
    late final pacingTarget = binding.pacingMode == ImPacingMode.followPersona
        ? _pickPacingTarget() : null;
    final member = message.qqMember;
    final historyCache = _RequestHistory(_store, persona.id, qqMember: member);
    late _ResolvedHistory snapshot;
    Future<List<Map<String, dynamic>>> buildFreshPayload({int? turnLimit}) async {
      snapshot = turnLimit == null ? await historyCache.forProvider(provider)
          : await historyCache.read(turnLimit: turnLimit);
      return PromptBuilder.buildRequestMessagesAsync(
        persona: snapshot.persona,
        pacingTarget: snapshot.persona.humanizedPacing ? pacingTarget : null,
        memories: snapshot.memories,
        history: snapshot.messages,
        resolvedWindow: snapshot.window,
        contextLimit: provider.contextMessageLimit,
        contextSummaries: snapshot.summaries,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
        onMemoriesSelected: (ids) => selectedMemoryIds = ids,
      );
    }

    final groupId = _uuid.v4();
    final epoch = _conversationEpochFor(persona.id);
    bool contextChanged() => _disposed || _conversationEpochFor(persona.id) != epoch;
    Future<bool> authorized() async => snapshot.revision == await _store.historyRevisionFor(persona.id) && !contextChanged();
    unawaited(adapter.sendTyping(message.target, isTyping: true));
    try {
      var payload = await buildFreshPayload();
      if (contextChanged()) return;

      String fullText;
      try {
        fullText = await _chatService.completeChat(
          provider: provider,
          messages: payload,
          mayDispatch: authorized,
          onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
        );
      } catch (e) {
        if (_disposed) return;
        if (e is DispatchNotAuthorized && !contextChanged() &&
            snapshot.revision != await _store.historyRevisionFor(persona.id)) {
          payload = await buildFreshPayload();
          if (contextChanged()) return;
          fullText = await _chatService.completeChat(provider: provider, messages: payload,
              mayDispatch: authorized, onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds));
        } else if (ContextCompressor.isContextLengthExceededError(e)) {
          // Group replies must never trigger compression of an unrelated private chat.
          final retryTurns = member == null ? null : math.max(1,
              PromptBuilder.mergeIntoLogicalTurns(snapshot.messages,
                  humanizedPacing: persona.humanizedPacing).length ~/ 2);
          final retry = member != null || (await compressContextForPersona(
            persona.id, emergency: true, silent: true,
          )).didCompress;
          if (_disposed) return;
          if (retry) {
            payload = await buildFreshPayload(turnLimit: retryTurns);
            if (contextChanged()) return;
            fullText = await _chatService.completeChat(
              provider: provider,
              messages: payload,
              mayDispatch: authorized,
              onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
            );
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      if (contextChanged()) return;
      final freshPersona = await _store.getPersona(persona.id) ?? touchedPersona;
      if (contextChanged()) return;
      final segments = ImPacingScheduler.planSegments(
        fullText,
        personaHumanizedPacing: freshPersona.humanizedPacing,
        pacingTarget: freshPersona.humanizedPacing ? pacingTarget : null,
        binding: binding,
      );
      if (segments.isEmpty) return;

      for (var i = 0; i < segments.length; i++) {
        if (contextChanged()) return;
        final seg = segments[i];
        if (i > 0) {
          unawaited(adapter.sendTyping(message.target, isTyping: true));
        }
        await _imManager.sendThrottledSegment(
          binding: binding,
          adapter: adapter,
          target: message.target,
          text: seg.text,
          sequence: seg.sequence,
          plannedDelay: seg.delay,
        );

        final bubble = ChatMessage(
          id: _uuid.v4(),
          personaId: persona.id,
          role: MessageRole.assistant,
          content: seg.text,
          createdAt: DateTime.now(),
          groupId: groupId,
          source: sourceTag,
          qqMember: member,
        );
        await _store.insertMessage(bubble, completedQqTurn: member != null && i == segments.length - 1);
        if (_roster.activeId == persona.id) {
          _messages = [..._messages, bubble];
        }
        _safeNotifyListeners();
      }

      if (member == null) {
        await _recordTurnAndMaybeExtractMemory(persona.id, provider);
      } else {
        if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
        if (_settings.autoMemoryEnabled) {
          unawaited(_MemoryActions(this)._extractPendingQq(persona.id, member: member));
        }
      }
    } catch (e) {
      if (_disposed) return;
      final safeErr = ImSecretSanitizer.redact(
        e,
        secrets: [binding.secret, provider.apiKey],
      );
      final errorBubble = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: e is ContextBudgetExceeded
            ? AppL10n.of(_settings.language).contextBudgetExceeded(e.requiredTokens, e.inputBudget)
            : AppL10n.of(_settings.language).replyFailedPrefix(safeErr),
        createdAt: DateTime.now(),
        groupId: groupId,
        isError: true,
        source: sourceTag,
        qqMember: member,
      );
      await _store.insertMessage(errorBubble);
      if (_roster.activeId == persona.id) {
        _messages = [..._messages, errorBubble];
      }
      _safeNotifyListeners();
    } finally {
      unawaited(adapter.sendTyping(message.target, isTyping: false));
    }
  }

  bool _payloadHasImagePart(List<Map<String, dynamic>> payload) {
    for (final msg in payload) {
      final content = msg['content'];
      if (content is List) {
        for (final part in content) {
          if (part is Map && part['type'] == 'image_url') return true;
        }
      }
    }
    return false;
  }

  Future<Uint8List?> _downloadRemoteImageSafely(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasAuthority) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') return null;

    if (remoteImageDownloader != null) {
      try {
        final data = await remoteImageDownloader!(url);
        if (data != null &&
            data.isNotEmpty &&
            data.length <= ChatImageStore.maxRawFileBytes) {
          return data;
        }
      } catch (_) {}
      return null;
    }

    final client = http.Client();
    try {
      final resp = await client.get(uri).timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 &&
          resp.statusCode < 300 &&
          resp.bodyBytes.isNotEmpty &&
          resp.bodyBytes.length <= ChatImageStore.maxRawFileBytes) {
        return resp.bodyBytes;
      }
    } catch (_) {
      // Ignore failed external media downloads without breaking chat.
    } finally {
      client.close();
    }
    return null;
  }

  Future<void> _recordLatestImTarget({
    required String channelId,
    required String senderId,
    String? contextToken,
  }) async {
    final cleanSender = senderId.trim();
    final cleanToken = (contextToken ?? '').trim();
    if (cleanSender.isEmpty && cleanToken.isEmpty) return;

    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0) return;
    final current = _imChannels[idx];
    final nextSender =
        cleanSender.isNotEmpty ? cleanSender : current.lastSenderId;
    final nextToken =
        cleanToken.isNotEmpty ? cleanToken : current.lastContextToken;
    if (nextSender == current.lastSenderId &&
        nextToken == current.lastContextToken) {
      return;
    }

    final updated = current.copyWith(
      lastSenderId: nextSender,
      lastContextToken: nextToken,
    );
    await _store.upsertImChannel(updated);
    if (_disposed) return;
    _imChannels = [
      for (final c in _imChannels) c.id == channelId ? updated : c,
    ];
  }
}

class _ImRuntime {
  final Map<String, _PendingImDebounce> pending = {};
  final Map<String, Future<void>> queues = {};
}

class _PendingImDebounce {
  const _PendingImDebounce({
    required this.binding,
    required this.adapter,
    required this.message,
    required this.timer,
  });

  final ImChannelBinding binding;
  final ImChannelAdapter adapter;
  final ImInboundMessage message;
  final Timer timer;
}
