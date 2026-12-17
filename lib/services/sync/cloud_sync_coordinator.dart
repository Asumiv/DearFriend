import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/cloud_sync_models.dart';
import '../../data/repositories/local_store.dart';
import '../../data/repositories/secret_store.dart';
import '../chat_image_store.dart';
import 'cloud_sync_engine.dart';
import 'cloud_sync_transport.dart';
import 'onedrive_auth_service.dart';
import 'onedrive_transport.dart';
import 'webdav_transport.dart';

typedef CloudSyncTransportFactory = CloudSyncTransport Function(
  CloudSyncConfig config,
  String webDavPassword,
  OneDriveAuthService oneDriveAuth,
);

/// Manages cloud sync configuration, secure credentials, OneDrive OAuth flows,
/// WebDAV settings, manual/automatic sync execution, and rollback checkpoints.
class CloudSyncCoordinator {
  CloudSyncCoordinator({
    required LocalStore store,
    required ChatImageStore imageStore,
    OneDriveAuthService? oneDriveAuth,
    CloudSyncEngine? engine,
    this.transportFactory,
    this.onStateChanged,
    this.onLocalDataUpdated,
    this.isBusyGenerating,
    this.autoSyncDebounceDelay = defaultAutoSyncDebounceDelay,
    this.clock = DateTime.now,
  })  : _secretStore = store.secretStore,
        _oneDriveAuth =
            oneDriveAuth ?? OneDriveAuthService(secretStore: store.secretStore),
        _ownsOneDriveAuth = oneDriveAuth == null,
        _engine = engine ??
            CloudSyncEngine(
              store: store,
              imageStore: imageStore,
              clock: clock,
            );

  static const Duration defaultAutoSyncDebounceDelay = Duration(seconds: 25);

  static const _prefBackend = 'cloud_sync_backend';
  static const _prefAutoStartup = 'cloud_sync_auto_startup';
  static const _prefAutoAfterReply = 'cloud_sync_auto_after_reply';
  static const _prefSyncImages = 'cloud_sync_images';
  static const _prefE2eeEnabled = 'cloud_sync_e2ee_enabled';
  static const _prefDeviceId = 'cloud_sync_device_id';
  static const _prefDeviceName = 'cloud_sync_device_name';
  static const _prefWebDavPreset = 'cloud_sync_webdav_preset';
  static const _prefWebDavUrl = 'cloud_sync_webdav_url';
  static const _prefWebDavRemoteDir = 'cloud_sync_webdav_dir';
  static const _prefWebDavUsername = 'cloud_sync_webdav_user';
  static const _prefOneDriveClientId = 'cloud_sync_onedrive_client_id';
  static const _prefOneDriveName = 'cloud_sync_onedrive_name';
  static const _prefOneDriveEmail = 'cloud_sync_onedrive_email';
  static const _prefOneDriveAccountId = 'cloud_sync_onedrive_account_id';
  static const _prefLastRevision = 'cloud_sync_last_revision';
  static const _prefLastSyncedAt = 'cloud_sync_last_synced_at';
  static const _prefLastEtag = 'cloud_sync_last_etag';
  static const _prefLastSnapshotHash = 'cloud_sync_last_hash';
  static const _prefHasLocalChanges = 'cloud_sync_has_local_changes';

  static const _secretWebDavPasswordKey = 'dearfriend_webdav_password_v1';
  static const _secretE2eePassphraseKey = 'dearfriend_sync_e2ee_passphrase_v1';

  final SecretStore _secretStore;
  final OneDriveAuthService _oneDriveAuth;
  final bool _ownsOneDriveAuth;
  final CloudSyncEngine _engine;
  final CloudSyncTransportFactory? transportFactory;
  final VoidCallback? onStateChanged;
  final Future<void> Function()? onLocalDataUpdated;
  final bool Function()? isBusyGenerating;
  final Duration autoSyncDebounceDelay;
  final DateTime Function() clock;
  final _uuid = const Uuid();

  CloudSyncConfig _config = const CloudSyncConfig();
  bool _hasWebDavPassword = false;
  bool _hasE2eePassphrase = false;
  bool _isSyncing = false;
  bool _isAuthenticatingOneDrive = false;
  String? _lastError;
  CloudSyncOutcome? _lastOutcome;
  Timer? _autoSyncTimer;
  Future<CloudSyncOutcome>? _inFlightSync;
  bool _inFlightForcePush = false;
  bool _inFlightIsRestore = false;
  int _localMutationEpoch = 0;
  bool _disposed = false;
  bool _reviewing = false;
  bool _needsReviewedSync = false;
  static const _prefPartial = 'cloud_sync_needs_review_after_publish';
  SyncReview? _activeReview;
  String? _rootAccount, _rootClient, _verifiedRoot;
  int _settingsEpoch = 0, _reviewSettingsEpoch = 0;
  static const _prefTimeline = 'cloud_sync_safe_timeline_v1';
  final _timeline = <SyncLogEntry>[];
  SyncDiagnostic? _diagnostic;
  SyncDiagnostic? get diagnostic => _diagnostic;
  List<SyncLogEntry> get timeline => List.unmodifiable(_timeline);

  CloudSyncConfig get config => _config;
  bool get hasWebDavPassword => _hasWebDavPassword;
  bool get hasE2eePassphrase => _hasE2eePassphrase;
  bool get isSyncing => _isSyncing || _reviewing;
  bool get isAuthenticatingOneDrive => _isAuthenticatingOneDrive;
  String? get lastError => _lastError;
  CloudSyncOutcome? get lastOutcome => _lastOutcome;

  String get effectiveOneDriveClientId =>
      OneDriveAuthService.resolveClientId(_config.oneDriveCustomClientId);

  bool get isReadyToSync {
    if (!_config.isEnabled) return false;
    if (_config.e2eeEnabled && !_hasE2eePassphrase) return false;
    return switch (_config.backend) {
      CloudSyncBackend.none => false,
      CloudSyncBackend.oneDrive =>
        _config.isOneDriveSignedIn && effectiveOneDriveClientId.isNotEmpty,
      CloudSyncBackend.webDav => _config.isWebDavConfigured,
    };
  }

  void _notify() {
    if (!_disposed) {
      onStateChanged?.call();
    }
  }

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _needsReviewedSync = prefs.getBool(_prefPartial) ?? false;
    if (_needsReviewedSync) _diagnostic = const SyncDiagnostic(SyncIssue.published);
    _rootAccount = prefs.getString('cloud_sync_root_account');
    _rootClient = prefs.getString('cloud_sync_root_client');
    _verifiedRoot = prefs.getString('cloud_sync_root_id');
    _timeline.clear();
    _timeline.addAll((prefs.getStringList(_prefTimeline) ?? []).take(80).map(SyncLogEntry.decode).nonNulls);
    var deviceId = (prefs.getString(_prefDeviceId) ?? '').trim();
    if (deviceId.isEmpty) {
      deviceId = _uuid.v4();
      await prefs.setString(_prefDeviceId, deviceId);
    }

    var deviceName = (prefs.getString(_prefDeviceName) ?? '').trim();
    if (deviceName.isEmpty) {
      deviceName = _defaultDeviceName();
      await prefs.setString(_prefDeviceName, deviceName);
    }

    final rawLastSynced = prefs.getInt(_prefLastSyncedAt);
    _config = CloudSyncConfig(
      backend: CloudSyncBackend.fromWireValue(prefs.getString(_prefBackend)),
      autoSyncOnStartup: prefs.getBool(_prefAutoStartup) ?? true,
      autoSyncAfterReply: prefs.getBool(_prefAutoAfterReply) ?? true,
      syncImages: prefs.getBool(_prefSyncImages) ?? true,
      e2eeEnabled: prefs.getBool(_prefE2eeEnabled) ?? false,
      deviceId: deviceId,
      deviceName: deviceName,
      webDavPreset:
          WebDavPreset.fromWireValue(prefs.getString(_prefWebDavPreset)),
      webDavUrl: prefs.getString(_prefWebDavUrl) ?? '',
      webDavRemoteDir: prefs.getString(_prefWebDavRemoteDir) ?? '/DearFriend',
      webDavUsername: prefs.getString(_prefWebDavUsername) ?? '',
      oneDriveCustomClientId: prefs.getString(_prefOneDriveClientId) ?? '',
      oneDriveAccountName: prefs.getString(_prefOneDriveName) ?? '',
      oneDriveAccountEmail: prefs.getString(_prefOneDriveEmail) ?? '',
      oneDriveAccountId: prefs.getString(_prefOneDriveAccountId) ?? '',
      lastSyncedRevision: prefs.getInt(_prefLastRevision) ?? 0,
      lastSyncedAt: rawLastSynced != null
          ? DateTime.fromMillisecondsSinceEpoch(rawLastSynced)
          : null,
      lastRemoteEtag: prefs.getString(_prefLastEtag),
      lastSnapshotHash: prefs.getString(_prefLastSnapshotHash),
      hasLocalChanges: prefs.getBool(_prefHasLocalChanges) ?? false,
    );

    final webDavPwd = await _secretStore.read(_secretWebDavPasswordKey);
    _hasWebDavPassword = webDavPwd != null && webDavPwd.isNotEmpty;

    final e2eePwd = await _secretStore.read(_secretE2eePassphraseKey);
    _hasE2eePassphrase = e2eePwd != null && e2eePwd.trim().isNotEmpty;

    // Verify stored OneDrive tokens still exist in SecretStore.
    if (_config.isOneDriveSignedIn) {
      final tokens = await _oneDriveAuth.loadTokens();
      if (tokens == null) {
        _config = _config.copyWith(
          oneDriveAccountName: '',
          oneDriveAccountEmail: '',
          oneDriveAccountId: '',
        );
        await _persistConfig(_config);
      }
    }

    _notify();
  }

  static String _defaultDeviceName() {
    if (kIsWeb) return 'Web';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isIOS) return 'iOS';
    return 'DearFriend';
  }

  /// Marks that local user data has changed since the last completed sync.
  void markLocalDirty() {
    if (_disposed) return;
    _localMutationEpoch++;
    if (!_config.hasLocalChanges) {
      _config = _config.copyWith(hasLocalChanges: true);
      unawaited(_persistLocalDirty(true));
      _notify();
    }
  }

  /// Schedules a debounced silent cloud sync after a conversation turn finishes.
  void scheduleAutoSyncAfterTurn() {
    if (_disposed || !_config.autoSyncAfterReply || !isReadyToSync) return;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(autoSyncDebounceDelay, () {
      if (_disposed) return;
      if (isBusyGenerating?.call() ?? false) {
        // Defer quietly if a new streaming reply started in the meantime.
        scheduleAutoSyncAfterTurn();
        return;
      }
      unawaited(syncNow(silent: true));
    });
  }

  /// Triggers startup sync pull when enabled and configured.
  void triggerStartupAutoSync() {
    if (_disposed || !_config.autoSyncOnStartup || !isReadyToSync) return;
    unawaited(syncNow(silent: true));
  }

  Future<void> updateBackend(CloudSyncBackend backend) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    if (_config.backend == backend) return;
    final switchingBackend = _config.backend != CloudSyncBackend.none &&
        backend != CloudSyncBackend.none &&
        _config.backend != backend;

    _config = _config.copyWith(
      backend: backend,
      lastSyncedRevision: switchingBackend ? 0 : _config.lastSyncedRevision,
      clearLastRemoteEtag: switchingBackend,
      clearLastSnapshotHash: switchingBackend,
    );
    _lastError = null;
    await _persistConfig(_config);
    _notify();
  }

  Future<void> updateSyncOptions({
    bool? autoSyncOnStartup,
    bool? autoSyncAfterReply,
    bool? syncImages,
  }) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    _config = _config.copyWith(
      autoSyncOnStartup: autoSyncOnStartup,
      autoSyncAfterReply: autoSyncAfterReply,
      syncImages: syncImages,
    );
    await _persistConfig(_config);
    _notify();
  }

  Future<void> saveWebDavSettings({
    required WebDavPreset preset,
    required String url,
    required String remoteDir,
    required String username,
    String? password,
    bool clearPassword = false,
  }) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    final normalizedDir = remoteDir.trim().isEmpty ? '/DearFriend' : remoteDir.trim();
    final credentialsChanged = _config.webDavUsername != username.trim() || _config.webDavUrl.trim() != url.trim();
    final endpointChanged = credentialsChanged ||
        _config.normalizedWebDavRemoteDir != normalizedDir;

    if (clearPassword || credentialsChanged && (password == null || password.isEmpty)) {
      await _secretStore.delete(_secretWebDavPasswordKey);
      _hasWebDavPassword = false;
    } else if (password != null && password.isNotEmpty) {
      await _secretStore.write(_secretWebDavPasswordKey, password);
      _hasWebDavPassword = true;
    }

    _config = _config.copyWith(
      backend: CloudSyncBackend.webDav,
      webDavPreset: preset,
      webDavUrl: url.trim(),
      webDavRemoteDir: normalizedDir,
      webDavUsername: username.trim(),
      lastSyncedRevision: endpointChanged ? 0 : _config.lastSyncedRevision,
      clearLastRemoteEtag: endpointChanged,
      clearLastSnapshotHash: endpointChanged,
    );
    _lastError = null;
    await _persistConfig(_config);
    _notify();
  }

  Future<void> saveOneDriveCustomClientId(String clientId) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    _config = _config.copyWith(oneDriveCustomClientId: clientId.trim());
    await _persistConfig(_config);
    _notify();
  }

  /// Updates E2EE toggle & optional passphrase (stored solely in [SecretStore]).
  Future<void> saveE2eeSettings({
    required bool enabled,
    String? passphrase,
    bool clearPassphrase = false,
  }) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    if (clearPassphrase) {
      await _secretStore.delete(_secretE2eePassphraseKey);
      _hasE2eePassphrase = false;
    } else if (passphrase != null && passphrase.trim().isNotEmpty) {
      await _secretStore.write(_secretE2eePassphraseKey, passphrase.trim());
      _hasE2eePassphrase = true;
    }

    if (enabled && !_hasE2eePassphrase) {
      throw const CloudSyncTransportException('启用端到端加密前请先设置加密口令');
    }

    _config = _config.copyWith(
      e2eeEnabled: enabled,
      hasLocalChanges: true,
    );
    _lastError = null;
    await _persistConfig(_config);
    _notify();
  }

  /// Signs into OneDrive via system browser + PKCE loopback (desktop).
  Future<CloudAccountInfo> signInOneDriveWithBrowser({
    String? customClientId,
  }) async {
    if (customClientId != null) {
      await saveOneDriveCustomClientId(customClientId);
    }
    _isAuthenticatingOneDrive = true;
    _lastError = null;
    _notify();

    try {
      final result = await _oneDriveAuth.signInWithBrowser(
        clientId: _config.oneDriveCustomClientId,
      );
      await _applyOneDriveSignIn(result.account);
      return result.account;
    } catch (e) {
      _diagnostic = SyncDiagnostic.from(e);
      _lastError = null;
      rethrow;
    } finally {
      _isAuthenticatingOneDrive = false;
      _notify();
    }
  }

  /// Step 1 of Device Code sign-in (Android & desktop fallback).
  Future<OneDriveDeviceCodeSession> startOneDriveDeviceCodeSignIn({
    String? customClientId,
  }) async {
    if (customClientId != null) {
      await saveOneDriveCustomClientId(customClientId);
    }
    _lastError = null;
    _notify();
    return _oneDriveAuth.startDeviceCodeFlow(
      clientId: _config.oneDriveCustomClientId,
    );
  }

  /// Step 2 of Device Code sign-in: polls until user authorizes or cancels.
  Future<CloudAccountInfo> completeOneDriveDeviceCodeSignIn(
    OneDriveDeviceCodeSession session,
  ) async {
    _isAuthenticatingOneDrive = true;
    _lastError = null;
    _notify();

    try {
      final result = await _oneDriveAuth.pollDeviceCodeSignIn(
        clientId: _config.oneDriveCustomClientId,
        session: session,
      );
      await _applyOneDriveSignIn(result.account);
      return result.account;
    } catch (e) {
      _diagnostic = SyncDiagnostic.from(e);
      _lastError = null;
      rethrow;
    } finally {
      _isAuthenticatingOneDrive = false;
      _notify();
    }
  }

  void cancelOneDriveSignIn() {
    _oneDriveAuth.cancelPendingSignIn();
    _isAuthenticatingOneDrive = false;
    _notify();
  }

  Future<void> signOutOneDrive() async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    await _oneDriveAuth.signOut();
    _config = _config.copyWith(
      oneDriveAccountName: '',
      oneDriveAccountEmail: '',
      oneDriveAccountId: '',
      lastSyncedRevision: 0,
      clearLastRemoteEtag: true,
      clearLastSnapshotHash: true,
    );
    _lastError = null;
    await _persistConfig(_config);
    _notify();
  }

  Future<void> _applyOneDriveSignIn(CloudAccountInfo account) async {
    if (_isSyncing) throw const SyncReviewException(SyncIssue.busy);
    _settingsEpoch++;
    final accountChanged = _config.oneDriveAccountId.isNotEmpty &&
        account.accountId.isNotEmpty &&
        _config.oneDriveAccountId != account.accountId;

    _config = _config.copyWith(
      backend: CloudSyncBackend.oneDrive,
      oneDriveAccountName: account.displayName,
      oneDriveAccountEmail: account.email,
      oneDriveAccountId: account.accountId,
      lastSyncedRevision: accountChanged ? 0 : _config.lastSyncedRevision,
      clearLastRemoteEtag: accountChanged,
      clearLastSnapshotHash: accountChanged,
    );
    await _persistConfig(_config);
  }

  /// Tests the active cloud backend connection.
  Future<CloudAccountInfo> testConnection({
    WebDavPreset? webDavPreset,
    String? webDavUrl,
    String? webDavRemoteDir,
    String? webDavUsername,
    String? webDavPassword,
  }) async {
    if (webDavUrl != null) {
      final sameCredentialScope = webDavUrl.trim() == _config.webDavUrl.trim() &&
          (webDavUsername ?? _config.webDavUsername).trim() == _config.webDavUsername.trim();
      final pwd = (webDavPassword != null && webDavPassword.isNotEmpty)
          ? webDavPassword
          : sameCredentialScope ? (await _secretStore.read(_secretWebDavPasswordKey) ?? '') : '';
      final probeConfig = _config.copyWith(
        backend: CloudSyncBackend.webDav,
        webDavPreset: webDavPreset ?? _config.webDavPreset,
        webDavUrl: webDavUrl.trim(),
        webDavRemoteDir:
            (webDavRemoteDir ?? _config.webDavRemoteDir).trim().isEmpty
                ? '/DearFriend'
                : (webDavRemoteDir ?? _config.webDavRemoteDir).trim(),
        webDavUsername: (webDavUsername ?? _config.webDavUsername).trim(),
      );
      final transport = _buildTransport(probeConfig, pwd);
      try {
        return await transport.testConnection();
      } finally {
        _disposeTransport(transport);
      }
    }

    final generation = _settingsEpoch;
    final transport = await _createActiveTransport();
    try {
      final info = await transport.testConnection();
      if (generation != _settingsEpoch) throw const SyncReviewException(SyncIssue.stale);
      if (_config.backend == CloudSyncBackend.oneDrive) {
        _config = _config.copyWith(
          oneDriveAccountName: info.displayName,
          oneDriveAccountEmail:
              info.email.isNotEmpty ? info.email : _config.oneDriveAccountEmail,
          oneDriveAccountId: info.accountId.isNotEmpty
              ? info.accountId
              : _config.oneDriveAccountId,
        );
        if(transport is OneDriveTransport && transport.verifiedRootId != null) {
          _rootAccount = _config.oneDriveAccountId;
          _rootClient = _config.oneDriveCustomClientId;
          _verifiedRoot = transport.verifiedRootId;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('cloud_sync_root_account',_rootAccount!);
          await prefs.setString('cloud_sync_root_client',_rootClient!);
          await prefs.setString('cloud_sync_root_id',_verifiedRoot!);
        }
        await _persistConfig(_config);
        _notify();
      }
      return info;
    } finally {
      _disposeTransport(transport);
    }
  }

  /// Hold auto-sync/restore while a human is looking at precisely these records.
  Future<SyncReview> beginReview() async {
    if (_reviewing || _isSyncing || _inFlightSync != null || (isBusyGenerating?.call() ?? false)) throw const SyncReviewException(SyncIssue.busy);
    _reviewing = true;
    _notify();
    final generation = _settingsEpoch;
    CloudSyncTransport? transport;
    try {
      final config = _config;
      transport = await _createActiveTransport(readOnly:true);
      final pass = await _secretStore.read(_secretE2eePassphraseKey);
      final review = await _engine.preview(transport:transport,config:config,e2eePassphrase:pass, readLocalMutationEpoch:()=>_localMutationEpoch);
      if (_disposed || generation != _settingsEpoch) throw const SyncReviewException(SyncIssue.stale);
      _activeReview = review;
      _reviewSettingsEpoch = generation;
      return review;
    } catch(e) {
      _reviewing = false;
      _notify();
      rethrow;
    } finally { if (transport != null) _disposeTransport(transport); }
  }

  void cancelReview(SyncReview plan) {
    if (!identical(plan,_activeReview)) return;
    _activeReview = null;
    _reviewing = false;
    _notify();
  }

  Future<CloudSyncOutcome> applyReview(SyncReview plan, Map<(String,String),SyncSide> choices) async {
    if (!identical(plan,_activeReview) || _reviewSettingsEpoch != _settingsEpoch) throw const SyncReviewException(SyncIssue.stale);
    if (isBusyGenerating?.call() ?? false) throw const SyncReviewException(SyncIssue.busy);
    _activeReview = null;
    try { return await _runSync(silent:false,forcePush:false,review:plan, choices:Map.of(choices)); }
    finally { _reviewing = false; _notify(); }
  }

  Future<void> _record(String operation,int revision,{SyncDiagnostic? failure}) async {
    _timeline.insert(0,SyncLogEntry(clock(),_config.backend,operation,revision,failure));
    if (_timeline.length > 80) _timeline.removeRange(80,_timeline.length);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefTimeline,_timeline.map((e)=>e.encode()).toList());
    } catch (_) { /* Successful synchronization is independent of log retention. */ }
  }

  /// Executes one cloud sync cycle. Coalesces concurrent requests safely while
  /// preserving each caller's [silent] error semantics and [forcePush] intent.
  Future<CloudSyncOutcome> syncNow({
    bool silent = false,
    bool forcePush = false,
  }) async {
    if (_needsReviewedSync || _reviewing) {
      if (!silent && _needsReviewedSync) throw const SyncReviewException(SyncIssue.published);
      if (!silent) throw const SyncReviewException(SyncIssue.busy);
      return CloudSyncOutcome(action:CloudSyncAction.upToDate,revision:_config.lastSyncedRevision,syncedAt:_config.lastSyncedAt ?? clock());
    }
    final existing = _inFlightSync;
    if (existing != null) {
      if ((forcePush && !_inFlightForcePush) || _inFlightIsRestore) {
        try {
          await existing;
        } catch (_) {
          // Proceed to execute the follow-up caller's requested sync.
        }
        return syncNow(silent: silent, forcePush: forcePush);
      }
      try {
        return await existing;
      } catch (_) {
        if (!silent) rethrow;
        return CloudSyncOutcome(
          action: CloudSyncAction.upToDate,
          revision: _config.lastSyncedRevision,
          syncedAt: _config.lastSyncedAt ?? clock(),
        );
      }
    }

    final future = _runSync(silent: silent, forcePush: forcePush);
    _inFlightSync = future;
    _inFlightForcePush = forcePush;
    _inFlightIsRestore = false;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_inFlightSync, future)) {
          _inFlightSync = null;
          _inFlightForcePush = false;
          _inFlightIsRestore = false;
        }
      }),
    );

    try {
      return await future;
    } catch (_) {
      if (!silent) rethrow;
      return CloudSyncOutcome(
        action: CloudSyncAction.upToDate,
        revision: _config.lastSyncedRevision,
        syncedAt: _config.lastSyncedAt ?? clock(),
      );
    }
  }

  Future<CloudSyncOutcome> _runSync({
    required bool silent,
    required bool forcePush, SyncReview? review, Map<(String,String),SyncSide> choices = const {},
  }) async {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;

    if (!_config.isEnabled) {
      throw const CloudSyncTransportException('尚未启用云同步');
    }

    _isSyncing = true;
    if (!silent) {
      _lastError = null;
    }
    _notify();

    CloudSyncTransport? transport;
    final startMutationEpoch = _localMutationEpoch;
    try {
      transport = await _createActiveTransport();
      final passphrase = await _secretStore.read(_secretE2eePassphraseKey);
      final generation = _settingsEpoch;
      bool current() => !_disposed && generation == _settingsEpoch;
      final outcome = review == null ? await _engine.sync(
        transport:transport,config:_config,e2eePassphrase:passphrase,forcePush:forcePush,
        readLocalMutationEpoch:()=>_localMutationEpoch,stillCurrent:current,
      ) : await _engine.applyReview(plan:review,choices:choices,
        transport:transport,config:_config,e2eePassphrase:passphrase,
        readLocalMutationEpoch:()=>_localMutationEpoch,stillCurrent:current);
      if (!current()) throw const SyncReviewException(SyncIssue.stale);
      final mutatedDuringSync = _localMutationEpoch != startMutationEpoch;
      _config = _config.copyWith(
        lastSyncedRevision: outcome.revision,
        lastSyncedAt: outcome.syncedAt,
        lastRemoteEtag: outcome.remoteEtag,
        lastSnapshotHash: outcome.snapshotHash,
        hasLocalChanges: mutatedDuringSync,
      );
      _needsReviewedSync = false;
      await (await SharedPreferences.getInstance()).remove(_prefPartial);
      _diagnostic = null;
      await _record(outcome.action.name,outcome.revision);
      _lastOutcome = outcome;
      _lastError = null;
      await _persistConfig(_config);

      if (outcome.dataChangedLocally && onLocalDataUpdated != null) {
        await onLocalDataUpdated!();
      }
      if (mutatedDuringSync) {
        scheduleAutoSyncAfterTurn();
      }
      return outcome;
    } catch (e) {
      _diagnostic = SyncDiagnostic.from(e);
      _lastError = null;
      if (e is SyncPublishedException) {
        _needsReviewedSync = true;
        await (await SharedPreferences.getInstance()).setBool(_prefPartial,true);
      }
      await _record(silent ? 'auto' : 'manual', e is SyncPublishedException ? e.outcome.revision : _config.lastSyncedRevision,failure:_diagnostic);
      rethrow;
    } finally {
      if (transport != null) {
        _disposeTransport(transport);
      }
      _isSyncing = false;
      _notify();
    }
  }

  Future<List<CloudHistoryEntry>> listHistory() async {
    final transport = await _createActiveTransport();
    try {
      return await _engine.listHistory(transport);
    } finally {
      _disposeTransport(transport);
    }
  }

  Future<CloudSyncOutcome> restoreHistorySnapshot(
    String historyRelativePath,
  ) async {
    if (_reviewing) throw const SyncReviewException(SyncIssue.busy);
    while (_inFlightSync != null) {
      try {
        await _inFlightSync;
      } catch (_) {
        // Ignore prior sync failure before running user-initiated restore.
      }
    }

    final future = _runRestoreHistorySnapshot(historyRelativePath);
    _inFlightSync = future;
    _inFlightForcePush = true;
    _inFlightIsRestore = true;
    unawaited(
      future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_inFlightSync, future)) {
          _inFlightSync = null;
          _inFlightForcePush = false;
          _inFlightIsRestore = false;
        }
      }),
    );
    return future;
  }

  Future<CloudSyncOutcome> _runRestoreHistorySnapshot(
    String historyRelativePath,
  ) async {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;

    _isSyncing = true;
    _lastError = null;
    _notify();

    CloudSyncTransport? transport;
    final startMutationEpoch = _localMutationEpoch;
    try {
      transport = await _createActiveTransport();
      final passphrase = await _secretStore.read(_secretE2eePassphraseKey);
      final outcome = await _engine.restoreHistorySnapshot(
        transport: transport,
        config: _config,
        historyRelativePath: historyRelativePath,
        e2eePassphrase: passphrase,
      );

      final mutatedDuringRestore = _localMutationEpoch != startMutationEpoch;
      _config = _config.copyWith(
        lastSyncedRevision: outcome.revision,
        lastSyncedAt: outcome.syncedAt,
        lastRemoteEtag: outcome.remoteEtag,
        lastSnapshotHash: outcome.snapshotHash,
        hasLocalChanges: mutatedDuringRestore,
      );
      _needsReviewedSync = false;
      await (await SharedPreferences.getInstance()).remove(_prefPartial);
      _diagnostic = null;
      await _record(outcome.action.name,outcome.revision);
      _lastOutcome = outcome;
      _lastError = null;
      await _persistConfig(_config);

      if (onLocalDataUpdated != null) {
        await onLocalDataUpdated!();
      }
      return outcome;
    } catch (e) {
      _diagnostic = SyncDiagnostic.from(e);
      _lastError = null;
      if (e is SyncPublishedException) {
        _needsReviewedSync = true;
        await (await SharedPreferences.getInstance()).setBool(_prefPartial,true);
      }
      await _record('restore', e is SyncPublishedException ? e.outcome.revision : _config.lastSyncedRevision,failure:_diagnostic);
      rethrow;
    } finally {
      if (transport != null) {
        _disposeTransport(transport);
      }
      _isSyncing = false;
      _notify();
    }
  }

  Future<CloudSyncTransport> _createActiveTransport({bool readOnly=false}) async {
    final webDavPwd = await _secretStore.read(_secretWebDavPasswordKey) ?? '';
    return _buildTransport(_config, webDavPwd,readOnly:readOnly);
  }

  CloudSyncTransport _buildTransport(
    CloudSyncConfig config,
    String webDavPassword, {bool readOnly=false}
  ) {
    if (transportFactory != null) {
      return transportFactory!(config, webDavPassword, _oneDriveAuth);
    }
    return switch (config.backend) {
      CloudSyncBackend.oneDrive => OneDriveTransport(
          authService: _oneDriveAuth,
          readOnlyCredentials:readOnly,
          readOnlyRootId:_rootAccount == config.oneDriveAccountId && _rootClient == config.oneDriveCustomClientId ? _verifiedRoot : null,
          clientId: config.oneDriveCustomClientId,
        ),
      CloudSyncBackend.webDav => WebDavTransport(
          baseUrl: config.webDavUrl,
          remoteDir: config.normalizedWebDavRemoteDir,
          username: config.webDavUsername,
          password: webDavPassword,
        ),
      CloudSyncBackend.none =>
        throw const CloudSyncTransportException('尚未选择云同步服务'),
    };
  }

  void _disposeTransport(CloudSyncTransport transport) {
    if (transport is WebDavTransport) {
      transport.dispose();
    } else if (transport is OneDriveTransport) {
      transport.dispose();
    }
  }

  Future<void> _persistLocalDirty(bool dirty) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefHasLocalChanges, dirty);
  }

  Future<void> _persistConfig(CloudSyncConfig cfg) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefBackend, cfg.backend.wireValue);
    await prefs.setBool(_prefAutoStartup, cfg.autoSyncOnStartup);
    await prefs.setBool(_prefAutoAfterReply, cfg.autoSyncAfterReply);
    await prefs.setBool(_prefSyncImages, cfg.syncImages);
    await prefs.setBool(_prefE2eeEnabled, cfg.e2eeEnabled);
    await prefs.setString(_prefDeviceId, cfg.deviceId);
    await prefs.setString(_prefDeviceName, cfg.deviceName);
    await prefs.setString(_prefWebDavPreset, cfg.webDavPreset.wireValue);
    await prefs.setString(_prefWebDavUrl, cfg.webDavUrl);
    await prefs.setString(_prefWebDavRemoteDir, cfg.webDavRemoteDir);
    await prefs.setString(_prefWebDavUsername, cfg.webDavUsername);
    await prefs.setString(_prefOneDriveClientId, cfg.oneDriveCustomClientId);
    await prefs.setString(_prefOneDriveName, cfg.oneDriveAccountName);
    await prefs.setString(_prefOneDriveEmail, cfg.oneDriveAccountEmail);
    await prefs.setString(_prefOneDriveAccountId, cfg.oneDriveAccountId);
    await prefs.setInt(_prefLastRevision, cfg.lastSyncedRevision);
    if (cfg.lastSyncedAt != null) {
      await prefs.setInt(
        _prefLastSyncedAt,
        cfg.lastSyncedAt!.millisecondsSinceEpoch,
      );
    } else {
      await prefs.remove(_prefLastSyncedAt);
    }
    if (cfg.lastRemoteEtag != null && cfg.lastRemoteEtag!.isNotEmpty) {
      await prefs.setString(_prefLastEtag, cfg.lastRemoteEtag!);
    } else {
      await prefs.remove(_prefLastEtag);
    }
    if (cfg.lastSnapshotHash != null && cfg.lastSnapshotHash!.isNotEmpty) {
      await prefs.setString(_prefLastSnapshotHash, cfg.lastSnapshotHash!);
    } else {
      await prefs.remove(_prefLastSnapshotHash);
    }
    await prefs.setBool(_prefHasLocalChanges, cfg.hasLocalChanges);
  }

  void dispose() {
    _disposed = true;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    if (_ownsOneDriveAuth) {
      _oneDriveAuth.dispose();
    }
  }
}
