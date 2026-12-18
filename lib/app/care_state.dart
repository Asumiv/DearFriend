part of 'app_state.dart';

extension CareState on AppState {
  bool careNoticeFor(String id) => _care.noticeFor == id;
  void openedCare(String id) {
    if (_care.clearNotice(id)) _safeNotifyListeners();
  }

  Future<void> changeCareTime(String id, String source, DateTime when) async {
    await _store.changeCareTime(id, source, when, clock());
    _care.revision++;
    _safeNotifyListeners();
  }

  int get careRevision => _care.revision;
  Future<({CarePreferences prefs, List<CareEvent> events})> careDashboard(
    String id,
  ) async => (
    prefs: await _store.carePreferences(id),
    events: await _store.upcomingCare(id, clock()),
  );

  Future<void> updateCarePreferences(String id, CarePreferences prefs) async {
    await _store.saveCarePreferences(id, prefs);
    if (!prefs.detectEvents) _care.clearNotice(id);
    _care.revision++;
    _safeNotifyListeners();
  }

  Future<void> allowCare(String id, String source, {DateTime? due}) async {
    await _store.approveCare(id, source, clock(), due: due);
    _care.revision++;
    _safeNotifyListeners();
  }

  Future<void> dismissCare(String id, String source) async {
    await _store.cancelCare(id, source);
    _care.revision++;
    _safeNotifyListeners();
  }

  Future<bool> _deliverCare(String id, DateTime now) async {
    if (!_care.running.add(id)) return false;
    try {
      final m = await _store.deliverDueCare(
        id,
        now,
        AppL10n.of(_settings.language).careGreeting,
        mayDeliver: () =>
            !_disposed &&
            _settings.proactiveCheckinEnabled &&
            _chat.generatingPersonaId != id &&
            _chat.debouncePersonaId != id &&
            !ProactiveCheckinService.isInQuietHours(
              now: now,
              enabled: _settings.quietHoursEnabled,
              startHour: _settings.quietHoursStart,
              endHour: _settings.quietHoursEnd,
            ),
      );
      if (m == null || _disposed) return false;
      _roster.entries = await _store.getPersonas();
      if (_roster.activeId == id) {
        if (!_messages.any((existing) => existing.id == m.id)) {
          _messages = [..._messages, m];
        }
      } else {
        _care.unread.add(id);
      }
      _care.revision++;
      _safeNotifyListeners();
      // Deliver in this chat only; no IM, notification preview or model request.
      return true;
    } finally {
      _care.running.remove(id);
    }
  }
}

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ProactiveActions on AppState {
  void _startProactiveScheduler() {
    if (_disposed) return;
    _care.timer?.cancel();
    if (proactiveCheckInterval <= Duration.zero) return;
    // Slight initial delay after launch so startup stays responsive.
    _care.timer = Timer(const Duration(seconds: 30), () {
      if (_disposed) return;
      unawaited(runProactiveCheckCycle());
      _care.timer = Timer.periodic(proactiveCheckInterval, (_) {
        if (_disposed) {
          _care.timer?.cancel();
          _care.timer = null;
          return;
        }
        unawaited(runProactiveCheckCycle());
      });
    });
  }

  Future<int> _runProactiveCheckCycleImpl({DateTime? now}) async {
    if (_care.checkingCycle || _disposed || !_settings.proactiveCheckinEnabled) return 0;
    _care.checkingCycle = true;
    try {
      return await _runCareCycle((now ?? clock()).toLocal());
    } finally {
      _care.checkingCycle = false;
    }
  }

  Future<int> _runCareCycle(DateTime current) async {
    await _store.pruneOldCare(current);
    if (ProactiveCheckinService.isInQuietHours(
      now: current,
      enabled: _settings.quietHoursEnabled,
      startHour: _settings.quietHoursStart,
      endHour: _settings.quietHoursEnd,
    )) {
      return 0;
    }

    final personas = await _store.getPersonas();
    var triggered = 0;
    for (final persona in personas) {
      if (_disposed || triggered >= 2) break;
      if (!persona.proactiveEnabled || persona.roster.quiet) continue;
      if (_care.running.contains(persona.id)) continue;
      if (_chat.generatingPersonaId == persona.id ||
          _chat.debouncePersonaId == persona.id) {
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
    if (_disposed || _care.running.contains(personaId)) {
      return const ProactiveCheckinOutcome(sent: false);
    }

    final persona = await _store.getPersona(personaId);
    if (persona == null || persona.roster.archived || (!manual && persona.roster.muted) || _disposed) {
      return const ProactiveCheckinOutcome(sent: false);
    }

    final provider = resolveProviderFor(persona);
    if (provider == null) {
      if (manual) {
        throw OpenAiApiException(AppL10n.of(_settings.language).noApiRuntimeError);
      }
      return const ProactiveCheckinOutcome(sent: false);
    }

    if (!_care.running.add(personaId)) {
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

      final parts = AssistantReplyText.prepareParts(
        rawReply,
        enabled: persona.humanizedPacing,
      );
      if (parts.isEmpty) return const ProactiveCheckinOutcome(sent: false);
      final segments = PacingEngine.groupParts(parts, maxBubbles: 2)
          .map(AssistantReplyText.joinParts)
          .toList(growable: false);

      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null || latestPersona.roster.archived || (!manual && latestPersona.roster.muted) || _disposed) {
        return const ProactiveCheckinOutcome(sent: false);
      }
      // Recheck consent, contact windows, and replies received while the
      // provider was generating. A newly approved event owns the next nudge.
      if (!manual) {
        final deliveryTime = (now ?? clock()).toLocal();
        final fresh = await _store.getProactiveMessageStats(personaId);
        if (!_settings.proactiveCheckinEnabled ||
            ProactiveCheckinService.isInQuietHours(now: deliveryTime,
              enabled: _settings.quietHoursEnabled, startHour: _settings.quietHoursStart, endHour: _settings.quietHoursEnd) ||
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
        inserted.add(msg);
      }

      if (!await _store.commitProactiveMessages(personaId, inserted, current, manual: manual)) {
        return const ProactiveCheckinOutcome(sent: false);
      }
      _roster.entries = await _store.getPersonas();

      if (_roster.activeId == personaId) {
        _messages = [..._messages, ...inserted];
      } else {
        _care.unread.add(personaId);
      }
      _safeNotifyListeners();

      // User-requested greetings still appear in a muted chat, but never
      // generate a desktop notification or get forwarded to an external IM.
      final notifyFriend = await _store.getPersona(personaId);
      if (_disposed || notifyFriend == null || notifyFriend.roster.quiet) {
        return const ProactiveCheckinOutcome(sent: true);
      }
      final preview = segments.join(' ');
      unawaited(
        DesktopWindowService.instance.showNotification(
          title: notifyFriend.name,
          body: preview,
        ),
      );

      ProactiveImDeliveryResult imResult = const ProactiveImDeliveryResult();
      if (_settings.proactiveDeliverToIm) {
        imResult = await _imManager.sendProactiveSegmentsForPersona(
          personaId: personaId,
          bindings: _imChannels,
          segments: segments,
          singleMessageText: AssistantReplyText.joinParts(parts, preserveParagraphs: true),
          maySend: () async => !_disposed && (await _store.getPersona(personaId))?.roster.quiet == false,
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
      _care.running.remove(personaId);
      _safeNotifyListeners();
    }
  }
}

/// Care UI revisions and the scheduler share a per-persona busy guard, but
/// the owner never publishes notifications independently of AppState.
class _CareRuntime {
  String? noticeFor;
  int revision = 0;
  bool checkingCycle = false;
  Timer? timer;
  final Set<String> running = {};
  final Set<String> unread = {};

  void recordProposal(String personaId) {
    noticeFor = personaId;
    revision++;
  }

  bool clearNotice(String personaId) {
    if (noticeFor != personaId) return false;
    noticeFor = null;
    return true;
  }
}
