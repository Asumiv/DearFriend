part of 'app_state.dart';

/// A device-local display preference. Dates remain visible in all three modes.
enum MessageTimeMode {
  interval,
  everyMessage,
  hidden;

  static MessageTimeMode fromPreference(Object? value) => switch (value) {
    'everyMessage' => everyMessage,
    'hidden' => hidden,
    _ => interval,
  };
}

extension ChatTimeSettings on AppState {
  MessageTimeMode get messageTimeMode => _settings.messageTimeMode;

  Future<void> setMessageTimeMode(MessageTimeMode mode) async {
    if (mode == _settings.messageTimeMode) return;
    _settings.messageTimeMode = mode;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_AppSettings.messageTimeModeKey, mode.name);
  }
}

// Compatibility slice: AppState keeps its public API and notification owner.
extension _SettingsActions on AppState {
  Future<void> _setThemeModeImpl(ThemeMode mode) async {
    _settings.themeMode = mode;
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
    if (_settings.language == lang) return;
    _settings.language = lang;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefLanguage, lang.code);
  }

  Future<void> _setMinimizeToTrayOnCloseImpl(bool enabled) async {
    if (_settings.minimizeToTrayOnClose == enabled) return;
    _settings.minimizeToTrayOnClose = enabled;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefMinimizeToTrayOnClose, enabled);
  }

  Future<void> _syncDesktopTray() {
    if (!DesktopWindowService.isSystemTraySupported) {
      return Future<void>.value();
    }
    final l10n = AppL10n.of(_settings.language);
    return DesktopWindowService.instance.configureTray(
      minimizeToTrayOnClose: _settings.minimizeToTrayOnClose,
      showLabel: l10n.trayShowWindow,
      quitLabel: l10n.trayQuitApp,
    );
  }

  Future<void> _setAutoMemorySettingsImpl({
    required bool enabled,
    required int interval,
  }) async {
    _settings.autoMemoryEnabled = enabled;
    _settings.autoMemoryInterval = interval.clamp(2, 50);
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefAutoMemoryEnabled, _settings.autoMemoryEnabled);
    await prefs.setInt(AppState._prefAutoMemoryInterval, _settings.autoMemoryInterval);
  }

  Future<void> _setAutoCompressEnabledImpl(bool enabled) async {
    if (_settings.autoCompressEnabled == enabled) return;
    _settings.autoCompressEnabled = enabled;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefAutoCompressEnabled, enabled);
  }

  Future<void> _setCompressProviderIdImpl(String? providerId) async {
    final normalized =
        (providerId != null && _providerRegistry.byId(providerId) != null)
            ? providerId
            : null;
    if (_providerRegistry.compressionId == normalized) return;
    _providerRegistry.compressionId = normalized;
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
    _settings.messageDebounceEnabled = enabled;
    _settings.messageDebounceMs = clampedDelay;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefMessageDebounceEnabled, _settings.messageDebounceEnabled);
    await prefs.setInt(AppState._prefMessageDebounceMs, _settings.messageDebounceMs);
    if (!enabled && _chat.debounceTimer != null) {
      unawaited(flushPendingDebounce());
    }
  }

  Future<void> _toggleMessageDebounceImpl() {
    return setMessageDebounceSettings(
      enabled: !_settings.messageDebounceEnabled,
      delayMs: _settings.messageDebounceMs,
    );
  }

  Future<void> _setProactiveSettingsImpl({
    bool? enabled,
    bool? quietHoursEnabled,
    int? quietHoursStart,
    int? quietHoursEnd,
    bool? deliverToIm,
  }) async {
    if (enabled != null) _settings.proactiveCheckinEnabled = enabled;
    if (quietHoursEnabled != null) _settings.quietHoursEnabled = quietHoursEnabled;
    if (quietHoursStart != null) _settings.quietHoursStart = quietHoursStart.clamp(0, 23);
    if (quietHoursEnd != null) _settings.quietHoursEnd = quietHoursEnd.clamp(0, 23);
    if (deliverToIm != null) _settings.proactiveDeliverToIm = deliverToIm;
    _safeNotifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppState._prefProactiveEnabled, _settings.proactiveCheckinEnabled);
    await prefs.setBool(AppState._prefQuietHoursEnabled, _settings.quietHoursEnabled);
    await prefs.setInt(AppState._prefQuietHoursStart, _settings.quietHoursStart);
    await prefs.setInt(AppState._prefQuietHoursEnd, _settings.quietHoursEnd);
    await prefs.setBool(AppState._prefProactiveDeliverToIm, _settings.proactiveDeliverToIm);
  }
}

/// Device preferences restored from their original keys and defaults.
/// AppState still coordinates tray side effects and change notifications.
class _AppSettings {
  _AppSettings({required this.messageDebounceEnabled});

  static const messageTimeModeKey = 'chat_message_time_mode';
  MessageTimeMode messageTimeMode = MessageTimeMode.interval;
  ThemeMode themeMode = ThemeMode.system;
  AppLanguage language = AppLanguage.zhHans;
  bool autoMemoryEnabled = true;
  int autoMemoryInterval = AppState.defaultAutoMemoryInterval;
  bool autoCompressEnabled = true;
  bool minimizeToTrayOnClose = true;
  bool messageDebounceEnabled;
  int messageDebounceMs = AppState.defaultMessageDebounceMs;
  bool proactiveCheckinEnabled = true;
  bool quietHoursEnabled = true;
  int quietHoursStart = ProactiveCheckinService.defaultQuietHoursStart;
  int quietHoursEnd = ProactiveCheckinService.defaultQuietHoursEnd;
  bool proactiveDeliverToIm = true;
  bool ctrlEnterToSend = false;

  void restore(SharedPreferences prefs, bool defaultMessageDebounceEnabled) {
    final themeStr = prefs.getString(AppState._prefThemeMode) ?? 'system';
    themeMode = switch (themeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    messageTimeMode = MessageTimeMode.fromPreference(prefs.get(messageTimeModeKey));
    language = AppLanguage.fromCode(prefs.getString(AppState._prefLanguage));
    ctrlEnterToSend = prefs.getBool('composer_ctrl_enter_to_send') ?? false;
    autoMemoryEnabled = prefs.getBool(AppState._prefAutoMemoryEnabled) ?? true;
    autoMemoryInterval =
        (prefs.getInt(AppState._prefAutoMemoryInterval) ?? AppState.defaultAutoMemoryInterval)
            .clamp(2, 50);
    autoCompressEnabled = prefs.getBool(AppState._prefAutoCompressEnabled) ?? true;
    minimizeToTrayOnClose = prefs.getBool(AppState._prefMinimizeToTrayOnClose) ?? true;
    messageDebounceEnabled = prefs.getBool(AppState._prefMessageDebounceEnabled) ??
        defaultMessageDebounceEnabled;
    messageDebounceMs =
        (prefs.getInt(AppState._prefMessageDebounceMs) ?? AppState.defaultMessageDebounceMs)
            .clamp(AppState.minMessageDebounceMs, AppState.maxMessageDebounceMs);
    proactiveCheckinEnabled = prefs.getBool(AppState._prefProactiveEnabled) ?? true;
    quietHoursEnabled = prefs.getBool(AppState._prefQuietHoursEnabled) ?? true;
    quietHoursStart = (prefs.getInt(AppState._prefQuietHoursStart) ??
            ProactiveCheckinService.defaultQuietHoursStart)
        .clamp(0, 23);
    quietHoursEnd = (prefs.getInt(AppState._prefQuietHoursEnd) ??
            ProactiveCheckinService.defaultQuietHoursEnd)
        .clamp(0, 23);
    proactiveDeliverToIm = prefs.getBool(AppState._prefProactiveDeliverToIm) ?? true;
  }
}
