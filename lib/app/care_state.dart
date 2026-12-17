part of 'app_state.dart';

extension CareState on AppState {
  bool careNoticeFor(String id) => _newCarePersona == id;
  void openedCare(String id) {
    if (_newCarePersona == id) {
      _newCarePersona = null;
      _safeNotifyListeners();
    }
  }

  Future<void> changeCareTime(String id, String source, DateTime when) async {
    await _store.changeCareTime(id, source, when, clock());
    _careRevision++;
    _safeNotifyListeners();
  }

  int get careRevision => _careRevision;
  Future<({CarePreferences prefs, List<CareEvent> events})> careDashboard(
    String id,
  ) async => (
    prefs: await _store.carePreferences(id),
    events: await _store.upcomingCare(id, clock()),
  );

  Future<void> updateCarePreferences(String id, CarePreferences prefs) async {
    await _store.saveCarePreferences(id, prefs);
    if (!prefs.detectEvents && _newCarePersona == id) _newCarePersona = null;
    _careRevision++;
    _safeNotifyListeners();
  }

  Future<void> allowCare(String id, String source, {DateTime? due}) async {
    await _store.approveCare(id, source, clock(), due: due);
    _careRevision++;
    _safeNotifyListeners();
  }

  Future<void> dismissCare(String id, String source) async {
    await _store.cancelCare(id, source);
    _careRevision++;
    _safeNotifyListeners();
  }

  Future<bool> _deliverCare(String id, DateTime now) async {
    if (!_runningProactivePersonaIds.add(id)) return false;
    try {
      final m = await _store.deliverDueCare(
        id,
        now,
        AppL10n.of(_language).careGreeting,
        mayDeliver: () =>
            !_disposed &&
            _proactiveCheckinEnabled &&
            _generatingPersonaId != id &&
            _debouncePersonaId != id &&
            !ProactiveCheckinService.isInQuietHours(
              now: now,
              enabled: _quietHoursEnabled,
              startHour: _quietHoursStart,
              endHour: _quietHoursEnd,
            ),
      );
      if (m == null || _disposed) return false;
      _personas = await _store.getPersonas();
      if (_activePersonaId == id) {
        if (!_messages.any((existing) => existing.id == m.id)) {
          _messages = [..._messages, m];
        }
      } else {
        _unreadProactivePersonaIds.add(id);
      }
      _careRevision++;
      _safeNotifyListeners();
      // Deliver in this chat only; no IM, notification preview or model request.
      return true;
    } finally {
      _runningProactivePersonaIds.remove(id);
    }
  }
}

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ProactiveActions on AppState {
  void _startProactiveScheduler() {
    if (_disposed) return;
    _proactiveTimer?.cancel();
    if (proactiveCheckInterval <= Duration.zero) return;
    // Slight initial delay after launch so startup stays responsive.
    _proactiveTimer = Timer(const Duration(seconds: 30), () {
      if (_disposed) return;
      unawaited(runProactiveCheckCycle());
      _proactiveTimer = Timer.periodic(proactiveCheckInterval, (_) {
        if (_disposed) {
          _proactiveTimer?.cancel();
          _proactiveTimer = null;
          return;
        }
        unawaited(runProactiveCheckCycle());
      });
    });
  }

  Future<int> _runProactiveCheckCycleImpl({DateTime? now}) async {
    if (_checkingCycle || _disposed || !_proactiveCheckinEnabled) return 0;
    _checkingCycle = true;
    try {
      return await _runCareCycle((now ?? clock()).toLocal());
    } finally {
      _checkingCycle = false;
    }
  }

  Future<int> _runCareCycle(DateTime current) async {
    await _store.pruneOldCare(current);
    if (ProactiveCheckinService.isInQuietHours(
      now: current,
      enabled: _quietHoursEnabled,
      startHour: _quietHoursStart,
      endHour: _quietHoursEnd,
    )) {
      return 0;
    }

    final personas = await _store.getPersonas();
    var triggered = 0;
    for (final persona in personas) {
      if (_disposed || triggered >= 2) break;
      if (!persona.proactiveEnabled) continue;
      if (_runningProactivePersonaIds.contains(persona.id)) continue;
      if (_generatingPersonaId == persona.id ||
          _debouncePersonaId == persona.id) {
        continue;
      }

      final carePrefs = await _store.carePreferences(persona.id);
      if (!carePrefs.permits(current)) continue;
      if (carePrefs.detectEvents && await _store.hasScheduledCare(persona.id, current)) {
        if (await _deliverCare(persona.id, current)) triggered++;
        // Reserve the next contact for the agreed event, even before it is due.
        continue;
      }
      final stats = await _store.getProactiveMessageStats(persona.id);
      if (!ProactiveCheckinService.shouldTriggerAutoCheckinFromStats(
        persona: persona,
        hasUserMessage: stats.hasUserMessage,
        lastValidMessageAt: stats.lastValidMessageAt,
        lastValidMessageIsProactive: stats.lastValidMessageIsProactive,
        now: current,
      )) {
        continue;
      }

      final outcome = await triggerProactiveCheckin(
        persona.id,
        manual: false,
        now: current,
      );
      if (outcome.sent) triggered++;
    }
    return triggered;
  }

  Future<ProactiveCheckinOutcome> _triggerProactiveCheckinImpl(
    String personaId, {
    bool manual = false,
    DateTime? now,
  }) async {
    if (_disposed || _runningProactivePersonaIds.contains(personaId)) {
      return const ProactiveCheckinOutcome(sent: false);
    }

    final persona = await _store.getPersona(personaId);
    if (persona == null || _disposed) {
      return const ProactiveCheckinOutcome(sent: false);
    }

    final provider = resolveProviderFor(persona);
    if (provider == null) {
      if (manual) {
        throw OpenAiApiException(AppL10n.of(_language).noApiRuntimeError);
      }
      return const ProactiveCheckinOutcome(sent: false);
    }

    if (!_runningProactivePersonaIds.add(personaId)) {
      return const ProactiveCheckinOutcome(sent: false);
    }
    _safeNotifyListeners();

    try {
      final epoch = _conversationEpochFor(personaId);
      final current = now ?? clock();
      final stats = await _store.getProactiveMessageStats(personaId);

      final payload = ProactiveCheckinService.buildProactivePayload(
        persona: persona,
        lastInteractionAt: stats.lastValidMessageAt,
        contextLimit: provider.contextMessageLimit,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: math.min(provider.maxTokens, 512),
        now: current,
      );

      if (_disposed || _conversationEpochFor(personaId) != epoch) {
        return const ProactiveCheckinOutcome(sent: false);
      }
      final rawReply = await _chatService.completeChat(
        provider: provider,
        messages: payload,
        maxTokens: ApiProviderConfig.outputTokenBudget(
          ApiProviderConfig.normalizeContextTokenLimit(provider.contextTokenLimit),
          math.min(provider.maxTokens, 512),
        ),
      );
      if (_disposed || _conversationEpochFor(personaId) != epoch) {
        return const ProactiveCheckinOutcome(sent: false);
      }

      final split = PacingEngine.splitReply(
        rawReply,
        enabled: persona.humanizedPacing,
      );
      if (split.isEmpty) return const ProactiveCheckinOutcome(sent: false);
      final segments = split.length > 2
          ? [split.first, split.sublist(1).join('\n')]
          : split;

      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null || _disposed) {
        return const ProactiveCheckinOutcome(sent: false);
      }
      // Recheck consent, contact windows, and replies received while the
      // provider was generating. A newly approved event owns the next nudge.
      if (!manual) {
        final deliveryTime = (now ?? clock()).toLocal();
        final fresh = await _store.getProactiveMessageStats(personaId);
        if (!_proactiveCheckinEnabled ||
            ProactiveCheckinService.isInQuietHours(now: deliveryTime,
              enabled: _quietHoursEnabled, startHour: _quietHoursStart, endHour: _quietHoursEnd) ||
            !(await _store.carePreferences(personaId)).permits(deliveryTime) ||
            await _store.hasScheduledCare(personaId, deliveryTime) ||
            !ProactiveCheckinService.shouldTriggerAutoCheckinFromStats(
              persona: latestPersona, hasUserMessage: fresh.hasUserMessage,
              lastValidMessageAt: fresh.lastValidMessageAt,
              lastValidMessageIsProactive: fresh.lastValidMessageIsProactive, now: deliveryTime)) {
          return const ProactiveCheckinOutcome(sent: false);
        }
      }

      final groupId = _uuid.v4();
      final inserted = <ChatMessage>[];
      for (var i = 0; i < segments.length; i++) {
        final msg = ChatMessage(
          id: _uuid.v4(),
          personaId: personaId,
          role: MessageRole.assistant,
          content: segments[i],
          createdAt: current.add(Duration(milliseconds: i * 10)),
          groupId: groupId,
          source: ChatMessage.proactiveSource,
        );
        await _store.insertMessage(msg);
        inserted.add(msg);
      }

      final updatedPersona = latestPersona.copyWith(
        lastProactiveAt: current,
        updatedAt: current,
      );
      await _store.upsertPersona(updatedPersona);
      _personas = await _store.getPersonas();

      if (_activePersonaId == personaId) {
        _messages = [..._messages, ...inserted];
      } else {
        _unreadProactivePersonaIds.add(personaId);
      }
      _safeNotifyListeners();

      final preview = segments.join(' ');
      unawaited(
        DesktopWindowService.instance.showNotification(
          title: updatedPersona.name,
          body: preview,
        ),
      );

      ProactiveImDeliveryResult imResult = const ProactiveImDeliveryResult();
      if (_proactiveDeliverToIm) {
        imResult = await _imManager.sendProactiveSegmentsForPersona(
          personaId: personaId,
          bindings: _imChannels,
          segments: segments,
        );
      }

      return ProactiveCheckinOutcome(
        sent: true,
        imDeliveredCount: imResult.deliveredCount,
        imErrors: imResult.errors,
      );
    } catch (_) {
      if (manual) rethrow;
      return const ProactiveCheckinOutcome(sent: false);
    } finally {
      _runningProactivePersonaIds.remove(personaId);
      _safeNotifyListeners();
    }
  }
}
