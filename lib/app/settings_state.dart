part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _SettingsActions on AppState {
  Future<void> _setThemeModeImpl(ThemeMode mode) async {
    _themeMode = mode;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final str = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await prefs.setString(AppState._prefThemeMode, str);
  }

  Future<void> _setLanguageImpl(AppLanguage lang) async {
    if (_language == lang) return;
    _language = lang;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefLanguage, lang.code);
  }

  Future<void> _setMinimizeToTrayOnCloseImpl(bool enabled) async {
    if (_minimizeToTrayOnClose == enabled) return;
    _minimizeToTrayOnClose = enabled;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefMinimizeToTrayOnClose, enabled);
  }

  Future<void> _syncDesktopTray() {
    if (!DesktopWindowService.isSystemTraySupported) {
      return Future<void>.value();
    }
    final l10n = AppL10n.of(_language);
    return DesktopWindowService.instance.configureTray(
      minimizeToTrayOnClose: _minimizeToTrayOnClose,
      showLabel: l10n.trayShowWindow,
      quitLabel: l10n.trayQuitApp,
    );
  }

  Future<void> _setAutoMemorySettingsImpl({
    required bool enabled,
    required int interval,
  }) async {
    _autoMemoryEnabled = enabled;
    _autoMemoryInterval = interval.clamp(2, 50);
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefAutoMemoryEnabled, _autoMemoryEnabled);
    await prefs.setInt(AppState._prefAutoMemoryInterval, _autoMemoryInterval);
  }

  Future<void> _setAutoCompressEnabledImpl(bool enabled) async {
    if (_autoCompressEnabled == enabled) return;
    _autoCompressEnabled = enabled;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefAutoCompressEnabled, enabled);
  }

  Future<void> _setCompressProviderIdImpl(String? providerId) async {
    final normalized =
        (providerId != null && _providers.any((p) => p.id == providerId))
            ? providerId
            : null;
    if (_compressProviderId == normalized) return;
    _compressProviderId = normalized;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (normalized != null) {
      await prefs.setString(AppState._prefCompressProviderId, normalized);
    } else {
      await prefs.remove(AppState._prefCompressProviderId);
    }
  }

  Future<void> _setMessageDebounceSettingsImpl({
    required bool enabled,
    required int delayMs,
  }) async {
    final clampedDelay = delayMs.clamp(
      AppState.minMessageDebounceMs,
      AppState.maxMessageDebounceMs,
    );
    _messageDebounceEnabled = enabled;
    _messageDebounceMs = clampedDelay;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefMessageDebounceEnabled, _messageDebounceEnabled);
    await prefs.setInt(AppState._prefMessageDebounceMs, _messageDebounceMs);
    if (!enabled && _debounceTimer != null) {
      unawaited(flushPendingDebounce());
    }
  }

  Future<void> _toggleMessageDebounceImpl() {
    return setMessageDebounceSettings(
      enabled: !_messageDebounceEnabled,
      delayMs: _messageDebounceMs,
    );
  }

  Future<void> _setProactiveSettingsImpl({
    bool? enabled,
    bool? quietHoursEnabled,
    int? quietHoursStart,
    int? quietHoursEnd,
    bool? deliverToIm,
  }) async {
    if (enabled != null) _proactiveCheckinEnabled = enabled;
    if (quietHoursEnabled != null) _quietHoursEnabled = quietHoursEnabled;
    if (quietHoursStart != null) _quietHoursStart = quietHoursStart.clamp(0, 23);
    if (quietHoursEnd != null) _quietHoursEnd = quietHoursEnd.clamp(0, 23);
    if (deliverToIm != null) _proactiveDeliverToIm = deliverToIm;
    _safeNotifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefProactiveEnabled, _proactiveCheckinEnabled);
    await prefs.setBool(AppState._prefQuietHoursEnabled, _quietHoursEnabled);
    await prefs.setInt(AppState._prefQuietHoursStart, _quietHoursStart);
    await prefs.setInt(AppState._prefQuietHoursEnd, _quietHoursEnd);
    await prefs.setBool(AppState._prefProactiveDeliverToIm, _proactiveDeliverToIm);
  }
}
