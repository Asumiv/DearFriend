part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _UpdateActions on AppState {
  static String _updatePromptKey(UpdateCheckResult result) {
    final raw = (result.releaseTag ?? result.latestVersion ?? '').trim();
    return raw.toLowerCase();
  }

  Future<AppVersionInfo> _ensureAppVersionLoadedImpl() async {
    if (_appVersionLoaded) return _appVersion;
    try {
      final loaded = await _versionLoader();
      if (_disposed) return _appVersion;
      _appVersion = loaded;
      _appVersionLoaded = true;
      _safeNotifyListeners();
    } catch (_) {
      _appVersionLoaded = true;
    }
    return _appVersion;
  }

  void _startAutoUpdateChecks() {
    if (_disposed) return;
    unawaited(checkForUpdates(silent: true));
    _updateCheckTimer?.cancel();
    if (updateCheckInterval > Duration.zero) {
      _updateCheckTimer = Timer.periodic(updateCheckInterval, (_) {
        if (_disposed) {
          _updateCheckTimer?.cancel();
          _updateCheckTimer = null;
          return;
        }
        unawaited(checkForUpdates(silent: true));
      });
    }
  }

  void _markUpdatePromptedImpl(UpdateCheckResult result) {
    final key = _updatePromptKey(result);
    if (key.isEmpty) return;
    final changed =
        _lastPromptedUpdateKey != key || _pendingAutoPromptKey != null;
    _lastPromptedUpdateKey = key;
    if (_pendingAutoPromptKey == key) {
      _pendingAutoPromptKey = null;
    }
    if (changed) {
      _safeNotifyListeners();
    }
  }

  Future<UpdateCheckResult?> _checkForUpdatesImpl({bool silent = false}) async {
    if (_disposed) return null;

    if (!silent) {
      _inFlightHasManualCaller = true;
    }

    final existing = _inFlightUpdateCheck;
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        if (silent) return null;
        rethrow;
      }
    }

    final future = _runUpdateCheck(triggeredSilently: silent);
    _inFlightUpdateCheck = future;
    try {
      return await future;
    } catch (_) {
      if (silent) return null;
      rethrow;
    } finally {
      if (identical(_inFlightUpdateCheck, future)) {
        _inFlightUpdateCheck = null;
        _inFlightHasManualCaller = false;
      }
    }
  }

  Future<UpdateCheckResult> _runUpdateCheck({
    required bool triggeredSilently,
  }) async {
    _isCheckingUpdate = true;
    _safeNotifyListeners();

    try {
      final versionInfo = await ensureAppVersionLoaded();
      final result = await _updateService.checkForUpdate(
        currentVersion: versionInfo.version,
      );
      if (!_disposed) {
        _latestUpdate = result;
        final key = _updatePromptKey(result);
        if (result.hasUpdate && key.isNotEmpty) {
          final isManual = !triggeredSilently || _inFlightHasManualCaller;
          if (isManual) {
            _lastPromptedUpdateKey = key;
            _pendingAutoPromptKey = null;
          } else if (key != _lastPromptedUpdateKey) {
            _pendingAutoPromptKey = key;
          }
        } else {
          _pendingAutoPromptKey = null;
        }
      }
      return result;
    } finally {
      if (!_disposed) {
        _isCheckingUpdate = false;
        _safeNotifyListeners();
      }
    }
  }
}
