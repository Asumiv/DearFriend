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
