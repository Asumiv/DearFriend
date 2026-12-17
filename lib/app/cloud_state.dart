part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _CloudActions on AppState {
  Future<void> _handleCloudSyncAppliedLocally() async {
    if (_disposed) return;
    await _reloadAll();
    _safeNotifyListeners();
  }

  Future<void> _setCloudSyncBackendImpl(CloudSyncBackend backend) {
    return _cloudSync.updateBackend(backend);
  }

  Future<void> _setCloudSyncOptionsImpl({
    bool? autoSyncOnStartup,
    bool? autoSyncAfterReply,
    bool? syncImages,
  }) {
    return _cloudSync.updateSyncOptions(
      autoSyncOnStartup: autoSyncOnStartup,
      autoSyncAfterReply: autoSyncAfterReply,
      syncImages: syncImages,
    );
  }

  Future<void> _saveWebDavSyncConfigImpl({
    required WebDavPreset preset,
    required String url,
    required String remoteDir,
    required String username,
    String? password,
    bool clearPassword = false,
  }) {
    return _cloudSync.saveWebDavSettings(
      preset: preset,
      url: url,
      remoteDir: remoteDir,
      username: username,
      password: password,
      clearPassword: clearPassword,
    );
  }

  Future<void> _saveOneDriveCustomClientIdImpl(String clientId) {
    return _cloudSync.saveOneDriveCustomClientId(clientId);
  }

  Future<void> _saveCloudE2eeSettingsImpl({
    required bool enabled,
    String? passphrase,
    bool clearPassphrase = false,
  }) {
    return _cloudSync.saveE2eeSettings(
      enabled: enabled,
      passphrase: passphrase,
      clearPassphrase: clearPassphrase,
    );
  }

  Future<CloudAccountInfo> _signInOneDriveWithBrowserImpl({
    String? customClientId,
  }) {
    return _cloudSync.signInOneDriveWithBrowser(
      customClientId: customClientId,
    );
  }

  Future<OneDriveDeviceCodeSession> _startOneDriveDeviceCodeSignInImpl({
    String? customClientId,
  }) {
    return _cloudSync.startOneDriveDeviceCodeSignIn(
      customClientId: customClientId,
    );
  }

  Future<CloudAccountInfo> _completeOneDriveDeviceCodeSignInImpl(
    OneDriveDeviceCodeSession session,
  ) {
    return _cloudSync.completeOneDriveDeviceCodeSignIn(session);
  }

  void _cancelOneDriveSignInImpl() {
    _cloudSync.cancelOneDriveSignIn();
  }

  Future<void> _signOutOneDriveImpl() {
    return _cloudSync.signOutOneDrive();
  }

  Future<CloudAccountInfo> _testCloudSyncConnectionImpl({
    WebDavPreset? webDavPreset,
    String? webDavUrl,
    String? webDavRemoteDir,
    String? webDavUsername,
    String? webDavPassword,
  }) {
    return _cloudSync.testConnection(
      webDavPreset: webDavPreset,
      webDavUrl: webDavUrl,
      webDavRemoteDir: webDavRemoteDir,
      webDavUsername: webDavUsername,
      webDavPassword: webDavPassword,
    );
  }

  Future<CloudSyncOutcome> _syncCloudNowImpl({
    bool silent = false,
    bool forcePush = false,
  }) {
    return _cloudSync.syncNow(silent: silent, forcePush: forcePush);
  }

  Future<List<CloudHistoryEntry>> _listCloudSyncHistoryImpl() {
    return _cloudSync.listHistory();
  }

  Future<CloudSyncOutcome> _restoreCloudHistorySnapshotImpl(
    String historyRelativePath,
  ) async {
    _cancelInAppDebounce();
    _cancelImDebouncesWhere((_) => true);
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    return _cloudSync.restoreHistorySnapshot(historyRelativePath);
  }

  Future<BackupBundle> _buildBackupImpl({bool includeProviders = false}) {
    return _store.exportBackup(includeProviders: includeProviders);
  }

  Future<ImportResult> _restoreBackupImpl(
    BackupBundle bundle, {
    ImportMode mode = ImportMode.merge,
    bool importProviders = false,
  }) async {
    _cancelInAppDebounce();
    _cancelImDebouncesWhere((_) => true);
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    final res = await _store.importBackup(
      bundle,
      mode: mode,
      importProviders: importProviders,
    );
    await _reloadAll();
    _safeNotifyListeners();
    return res;
  }
}
