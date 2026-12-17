import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/backup_bundle.dart';
import '../data/models/chat_message.dart';
import '../data/models/care_event.dart';
import '../data/models/cloud_sync_models.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/history_search.dart';
import '../data/models/im_channel_binding.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import '../data/repositories/local_store.dart';
import '../data/repositories/chat_draft_store.dart';
import '../services/app_update_service.dart';
import '../services/chat_context_policy.dart';
import '../services/chat_image_store.dart';
import '../services/context_compressor.dart';
import '../services/desktop_window_service.dart';
import '../services/im/im_channel_adapter.dart';
import '../services/im/im_channel_manager.dart';
import '../services/im/im_pacing_scheduler.dart';
import '../services/memory_extractor.dart';
import '../services/openai_chat_service.dart';
import '../services/pacing_engine.dart';
import '../services/proactive_checkin_service.dart';
import '../services/prompt_builder.dart';
import '../services/sync/cloud_sync_coordinator.dart';
import '../services/sync/onedrive_auth_service.dart';
import '../services/token_estimator.dart';
import 'app_info.dart';
import 'app_l10n.dart';

part 'chat_state.dart';
part 'memory_state.dart';
part 'persona_state.dart';
part 'provider_state.dart';
part 'draft_state.dart';
part 'settings_state.dart';
part 'update_state.dart';
part 'im_state.dart';
part 'care_state.dart';
part 'cloud_state.dart';

class ContextCompressionOutcome {
  const ContextCompressionOutcome({
    required this.compressedTurns,
    required this.compressedMessages,
    this.newMemoriesCount = 0,
    this.archivedOldChunks = false,
  });

  final int compressedTurns;
  final int compressedMessages;
  final int newMemoriesCount;
  final bool archivedOldChunks;

  bool get didCompress => compressedTurns > 0;
}

class ProactiveCheckinOutcome {
  const ProactiveCheckinOutcome({
    required this.sent,
    this.imDeliveredCount = 0,
    this.imErrors = const [],
  });

  final bool sent;
  final int imDeliveredCount;
  final List<String> imErrors;
}

class AppState extends ChangeNotifier {
  AppState({
    required this._store,
    required this._chatService,
    ImChannelManager? imChannelManager,
    AppUpdateService? updateService,
    ChatImageStore? imageStore,
    this.remoteImageDownloader,
    Future<AppVersionInfo> Function()? versionLoader,
    this.autoUpdateCheckEnabled = false,
    this.updateCheckInterval = defaultUpdateCheckInterval,
    this.defaultMessageDebounceEnabled = false,
    this.debounceDelayOverride,
    this.proactiveSchedulerEnabled = false,
    this.proactiveCheckInterval = defaultProactiveCheckInterval,
    this.cloudSyncSchedulerEnabled = false,
    CloudSyncCoordinator? cloudSyncCoordinator,
    this.clock = DateTime.now,
  })  : _memoryExtractor = MemoryExtractor(_chatService),
        _contextCompressor = ContextCompressor(_chatService),
        _imManager = imChannelManager ?? ImChannelManager(),
        _updateService = updateService ?? AppUpdateService(),
        _ownsUpdateService = updateService == null,
        _imageStore = imageStore ?? ChatImageStore(),
        _versionLoader = versionLoader ?? AppInfo.loadVersion,
        _messageDebounceEnabled = defaultMessageDebounceEnabled {
    _cloudSync = cloudSyncCoordinator ??
        CloudSyncCoordinator(
          store: _store,
          imageStore: _imageStore,
          onStateChanged: _safeNotifyListeners,
          onLocalDataUpdated: _handleCloudSyncAppliedLocally,
          isBusyGenerating: () =>
              _isGenerating ||
              _isPacingBubbles ||
              isWaitingDebounce ||
              _extractingPersonaIds.isNotEmpty ||
              _compressingPersonaIds.isNotEmpty ||
              _runningProactivePersonaIds.isNotEmpty ||
              _imReplyQueues.isNotEmpty,
          clock: clock,
        );
    _ownsCloudSync = cloudSyncCoordinator == null;
    _store.onDataMutated = _cloudSync.markLocalDirty;
    _imManager.onInboundMessage = _handleIncomingImMessage;
    _imManager.onStatusChanged = _safeNotifyListeners;
    _imManager.onChannelAutoDisabled = _handleImChannelAutoDisabled;
  }

  final LocalStore _store;
  final OpenAiChatService _chatService;

  Set<String> _draftIds = {};
  String? _draftOwner;
  ChatDraft _activeDraft = const ChatDraft();
  int _draftRevision = 0;
  int get draftRevision => _draftRevision;
  int _navigationRevision = 0;
  int get navigationRevision => _navigationRevision;
  bool _ctrlEnterToSend = false;
  bool get ctrlEnterToSend => _ctrlEnterToSend;
  bool hasDraft(String id) => _draftIds.contains(id);
  ChatDraft get activeDraft => _draftOwner == _activePersonaId ? _activeDraft : const ChatDraft();
  bool draftReady(String id) => _draftOwner == id && id == _activePersonaId;
  final _committingDrafts = <String>{};
  bool committingDraft(String id) => _committingDrafts.contains(id);
  Future<void> get draftWritesSettled => _store.drafts.settled;

  Future<void> setCtrlEnterToSend(bool value) => _DraftActions(this)._setCtrlEnterToSendImpl(value);

  Future<void> saveDraft(String id, ChatDraft draft, {required bool imagesChanged}) =>
      _DraftActions(this)._saveDraftImpl(id, draft, imagesChanged: imagesChanged);

  final MemoryExtractor _memoryExtractor;
  final ContextCompressor _contextCompressor;
  final ImChannelManager _imManager;
  final AppUpdateService _updateService;
  final bool _ownsUpdateService;
  final ChatImageStore _imageStore;
  final Future<Uint8List?> Function(String url)? remoteImageDownloader;
  final Future<AppVersionInfo> Function() _versionLoader;
  final bool autoUpdateCheckEnabled;
  final Duration updateCheckInterval;
  final bool defaultMessageDebounceEnabled;
  final Duration? debounceDelayOverride;
  final bool proactiveSchedulerEnabled;
  final Duration proactiveCheckInterval;
  final bool cloudSyncSchedulerEnabled;
  final DateTime Function() clock;
  final _uuid = const Uuid();
  late final CloudSyncCoordinator _cloudSync;
  late final bool _ownsCloudSync;

  static const _prefThemeMode = 'theme_mode';
  static const _prefLanguage = 'app_language';
  static const _prefDefaultProviderId = 'default_provider_id';
  static const _prefActivePersonaId = 'active_persona_id';
  static const _prefAutoMemoryEnabled = 'auto_memory_enabled';
  static const _prefAutoMemoryInterval = 'auto_memory_interval';
  static const _prefAutoCompressEnabled = 'auto_compress_enabled';
  static const _prefCompressProviderId = 'compress_provider_id';
  static const _prefMinimizeToTrayOnClose = 'minimize_to_tray_on_close';
  static const _prefMessageDebounceEnabled = 'message_debounce_enabled';
  static const _prefMessageDebounceMs = 'message_debounce_ms';
  static const _prefProactiveEnabled = 'proactive_checkin_enabled';
  static const _prefQuietHoursEnabled = 'proactive_quiet_hours_enabled';
  static const _prefQuietHoursStart = 'proactive_quiet_hours_start';
  static const _prefQuietHoursEnd = 'proactive_quiet_hours_end';
  static const _prefProactiveDeliverToIm = 'proactive_deliver_to_im';
  static const _prefMigratedDefaultDaFeiYu = 'migrated_default_dafeiyu_v1';

  static const int defaultAutoMemoryInterval = 6;
  static const int defaultMessageDebounceMs = 1500;
  static const int minMessageDebounceMs = 500;
  static const int maxMessageDebounceMs = 6000;
  static const Duration _maxDebounceTypingExtension = Duration(seconds: 12);
  static const Duration defaultProactiveCheckInterval = Duration(minutes: 15);
  static const int maxSummaryChunksBeforeArchive = 6;
  static const int archiveMergeBatchSize = 4;
  static const int maxTurnsPerCompressionBatch = 60;
  static const Duration defaultUpdateCheckInterval = Duration(hours: 6);

  bool _initialized = false;
  bool _disposed = false;
  ThemeMode _themeMode = ThemeMode.system;
  AppLanguage _language = AppLanguage.zhHans;
  bool _autoMemoryEnabled = true;
  int _autoMemoryInterval = defaultAutoMemoryInterval;
  bool _autoCompressEnabled = true;
  String? _compressProviderId;
  bool _minimizeToTrayOnClose = true;
  bool _messageDebounceEnabled;
  int _messageDebounceMs = defaultMessageDebounceMs;
  bool _proactiveCheckinEnabled = true;
  bool _quietHoursEnabled = true;
  int _quietHoursStart = ProactiveCheckinService.defaultQuietHoursStart;
  int _quietHoursEnd = ProactiveCheckinService.defaultQuietHoursEnd;
  bool _proactiveDeliverToIm = true;

  List<ApiProviderConfig> _providers = [];
  String? _defaultProviderId;

  List<Persona> _personas = [];
  String? _activePersonaId;

  List<ChatMessage> _messages = [];
  List<MemoryItem> _memories = [];
  List<ContextSummaryChunk> _contextSummaries = [];
  List<ImChannelBinding> _imChannels = [];

  // Active reply state
  static const Duration _streamingUiThrottle = Duration(milliseconds: 32);
  bool _isGenerating = false;
  bool _isPacingBubbles = false;
  String _streamingContent = '';
  final ValueNotifier<String> streamingContentNotifier = ValueNotifier<String>('');
  Timer? _streamingFlushTimer;
  DateTime? _lastStreamingUiPushAt;
  final Set<String> _extractingPersonaIds = <String>{};
  final Set<String> _compressingPersonaIds = <String>{};

  // Memoized context usage snapshot to avoid rescanning history on every rebuild.
  ContextUsageSnapshot? _cachedContextUsage;
  Persona? _cachedContextPersona;
  List<ChatMessage>? _cachedContextMessages;
  List<MemoryItem>? _cachedContextMemories;
  List<ContextSummaryChunk>? _cachedContextSummaries;
  ApiProviderConfig? _cachedContextProvider;
  int? _cachedContextMinuteKey;

  int _personaLoadSeq = 0;
  int _generationToken = 0;
  String? _generatingPersonaId;
  String? _generatingGroupId;
  List<String> _pendingPacingSegments = <String>[];
  StreamSubscription<String>? _streamSub;
  Completer<void>? _streamDoneCompleter;
  Completer<void>? _activeRequestAbort;
  Completer<void>? _skipPacingCompleter;
  final Map<String, int> _personaConversationEpoch = <String, int>{};

  int _conversationEpochFor(String personaId) =>
      _personaConversationEpoch[personaId] ?? 0;

  void _bumpConversationEpoch(String personaId) {
    _personaConversationEpoch[personaId] =
        (_personaConversationEpoch[personaId] ?? 0) + 1;
  }

  // Consecutive user message debounce state (in-app & external IM)
  Timer? _debounceTimer;
  String? _debouncePersonaId;
  int _debounceMessageCount = 0;
  DateTime? _debounceLastSentAt;
  Completer<void>? _debounceDoneCompleter;
  final Map<String, _PendingImDebounce> _pendingImDebounces = {};
  final Map<String, Future<void>> _imReplyQueues = {};

  // Proactive check-in scheduler & unread state
  String? _newCarePersona;
  int _careRevision = 0;
  bool _checkingCycle = false;
  Timer? _proactiveTimer;
  final Set<String> _runningProactivePersonaIds = <String>{};
  final Set<String> _unreadProactivePersonaIds = <String>{};

  // App update check state
  AppVersionInfo _appVersion = AppInfo.fallback;
  bool _appVersionLoaded = false;
  UpdateCheckResult? _latestUpdate;
  bool _isCheckingUpdate = false;
  String? _lastPromptedUpdateKey;
  String? _pendingAutoPromptKey;
  Timer? _updateCheckTimer;
  Future<UpdateCheckResult>? _inFlightUpdateCheck;
  bool _inFlightHasManualCaller = false;

  // Getters
  bool get initialized => _initialized;
  AppVersionInfo get appVersion => _appVersion;
  UpdateCheckResult? get latestUpdate => _latestUpdate;
  bool get isCheckingUpdate => _isCheckingUpdate;
  bool get hasAvailableUpdate => _latestUpdate?.hasUpdate ?? false;

  /// Returns the latest available update if it was discovered by a background
  /// check and has not been automatically presented to the user yet during
  /// this app session.
  UpdateCheckResult? get pendingAutoUpdatePrompt {
    final update = _latestUpdate;
    if (update == null || !update.hasUpdate) return null;
    final key = _UpdateActions._updatePromptKey(update);
    if (key.isEmpty ||
        key != _pendingAutoPromptKey ||
        key == _lastPromptedUpdateKey) {
      return null;
    }
    return update;
  }
  ThemeMode get themeMode => _themeMode;
  AppLanguage get language => _language;
  bool get autoMemoryEnabled => _autoMemoryEnabled;
  int get autoMemoryInterval => _autoMemoryInterval;
  bool get autoCompressEnabled => _autoCompressEnabled;
  String? get compressProviderId => _compressProviderId;
  bool get minimizeToTrayOnClose => _minimizeToTrayOnClose;
  bool get messageDebounceEnabled => _messageDebounceEnabled;
  int get messageDebounceMs => _messageDebounceMs;
  bool get proactiveCheckinEnabled => _proactiveCheckinEnabled;
  bool get quietHoursEnabled => _quietHoursEnabled;
  int get quietHoursStart => _quietHoursStart;
  int get quietHoursEnd => _quietHoursEnd;
  bool get proactiveDeliverToIm => _proactiveDeliverToIm;
  bool hasUnreadProactive(String personaId) =>
      _unreadProactivePersonaIds.contains(personaId);
  bool isSendingProactiveFor(String personaId) =>
      _runningProactivePersonaIds.contains(personaId);
  bool get isWaitingDebounce =>
      _debounceTimer != null &&
      _debouncePersonaId != null &&
      _debouncePersonaId == _activePersonaId;
  int get pendingDebounceCount =>
      isWaitingDebounce ? _debounceMessageCount : 0;
  Future<void>? get pendingDebounceFuture => _debounceDoneCompleter?.future;

  List<ApiProviderConfig> get providers => List.unmodifiable(_providers);
  String? get defaultProviderId => _defaultProviderId;

  List<Persona> get personas => List.unmodifiable(_personas);
  String? get activePersonaId => _activePersonaId;

  Persona? get activePersona {
    if (_personas.isEmpty) return null;
    return _personas.firstWhere(
      (p) => p.id == _activePersonaId,
      orElse: () => _personas.first,
    );
  }

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<MemoryItem> get memories => List.unmodifiable(_memories);
  Future<List<HistoryHit>> searchHistory(HistoryQuery query) =>
      _store.searchHistory(query);
  List<ContextSummaryChunk> get contextSummaries =>
      List.unmodifiable(_contextSummaries);
  List<ImChannelBinding> get imChannels => List.unmodifiable(_imChannels);

  List<ImChannelBinding> imChannelsForPersona(String personaId) =>
      _imChannels.where((c) => c.personaId == personaId).toList(growable: false);

  ImChannelRuntimeStatus imChannelStatus(String channelId) =>
      _imManager.statusFor(channelId);

  int get onlineImChannelsCount => _imManager.onlineCount;

  bool hasOnlineImChannelForPersona(String personaId) =>
      _imManager.hasOnlineChannelForPersona(personaId, _imChannels);

  Set<ImChannelType> onlineImChannelTypesForPersona(String personaId) =>
      _imManager.onlineChannelTypesForPersona(personaId, _imChannels);

  bool get isGenerating => _isGenerating;
  bool get isPacingBubbles => _isPacingBubbles;
  String get streamingContent => _streamingContent;
  ChatImageStore get imageStore => _imageStore;

  // Cloud sync getters
  CloudSyncConfig get cloudSyncConfig => _cloudSync.config;
  bool get isCloudSyncing => _cloudSync.isSyncing;
  bool get isCloudSyncReady => _cloudSync.isReadyToSync;
  bool get hasWebDavPassword => _cloudSync.hasWebDavPassword;
  bool get hasCloudE2eePassphrase => _cloudSync.hasE2eePassphrase;
  bool get isAuthenticatingOneDrive => _cloudSync.isAuthenticatingOneDrive;
  String? get cloudSyncLastError => _cloudSync.lastError;
  CloudSyncOutcome? get cloudSyncLastOutcome => _cloudSync.lastOutcome;
  String get effectiveOneDriveClientId => _cloudSync.effectiveOneDriveClientId;

  File? resolveChatImageFile(String storedPath) =>
      _imageStore.resolveFileSync(storedPath);
  bool get isExtractingMemory =>
      _activePersonaId != null &&
      _extractingPersonaIds.contains(_activePersonaId);

  bool isExtractingMemoryFor(String personaId) =>
      _extractingPersonaIds.contains(personaId);

  bool get isCompressingContext =>
      _activePersonaId != null &&
      _compressingPersonaIds.contains(_activePersonaId);

  bool isCompressingContextFor(String personaId) =>
      _compressingPersonaIds.contains(personaId);

  /// Live token/turn usage diagnostics for the currently active chat.
  ContextUsageSnapshot? get activeContextUsage => _MemoryActions(this)._activeContextUsageImpl;

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  ApiProviderConfig? resolveProviderFor(Persona? persona) =>
      _ProviderActions(this)._resolveProviderForImpl(persona);

  ApiProviderConfig? get activeProvider => _ProviderActions(this)._activeProviderImpl;

  /// Resolves the provider used for background context compression & memory
  /// distillation. Falls back to the persona's active provider when unset.
  ApiProviderConfig? resolveCompressionProviderFor(Persona? persona) =>
      _ProviderActions(this)._resolveCompressionProviderForImpl(persona);

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------
  Future<void> initialize() async {
    try {
      await _imageStore.ensureRootDir();
    } catch (_) {
      // Safe fallback in environments without platform path_provider bindings.
    }
    await _store.seedDefaultsIfEmpty();

    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_prefMigratedDefaultDaFeiYu) ?? false)) {
      final migrated = await _store.migrateLegacyDefaultLinToDaFeiYu();
      await prefs.setBool(_prefMigratedDefaultDaFeiYu, true);
      if (migrated &&
          prefs.getString(_prefActivePersonaId) ==
              LocalStore.legacyDefaultLinId) {
        await prefs.setString(
          _prefActivePersonaId,
          LocalStore.defaultDaFeiYuId,
        );
      }
    }

    final themeStr = prefs.getString(_prefThemeMode) ?? 'system';
    _themeMode = switch (themeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _language = AppLanguage.fromCode(prefs.getString(_prefLanguage));
    _ctrlEnterToSend = prefs.getBool('composer_ctrl_enter_to_send') ?? false;
    _defaultProviderId = prefs.getString(_prefDefaultProviderId);
    _activePersonaId = prefs.getString(_prefActivePersonaId);
    _autoMemoryEnabled = prefs.getBool(_prefAutoMemoryEnabled) ?? true;
    _autoMemoryInterval =
        (prefs.getInt(_prefAutoMemoryInterval) ?? defaultAutoMemoryInterval)
            .clamp(2, 50);
    _autoCompressEnabled = prefs.getBool(_prefAutoCompressEnabled) ?? true;
    _compressProviderId = prefs.getString(_prefCompressProviderId);
    _minimizeToTrayOnClose = prefs.getBool(_prefMinimizeToTrayOnClose) ?? true;
    _messageDebounceEnabled = prefs.getBool(_prefMessageDebounceEnabled) ??
        defaultMessageDebounceEnabled;
    _messageDebounceMs =
        (prefs.getInt(_prefMessageDebounceMs) ?? defaultMessageDebounceMs)
            .clamp(minMessageDebounceMs, maxMessageDebounceMs);
    _proactiveCheckinEnabled = prefs.getBool(_prefProactiveEnabled) ?? true;
    _quietHoursEnabled = prefs.getBool(_prefQuietHoursEnabled) ?? true;
    _quietHoursStart = (prefs.getInt(_prefQuietHoursStart) ??
            ProactiveCheckinService.defaultQuietHoursStart)
        .clamp(0, 23);
    _quietHoursEnd = (prefs.getInt(_prefQuietHoursEnd) ??
            ProactiveCheckinService.defaultQuietHoursEnd)
        .clamp(0, 23);
    _proactiveDeliverToIm = prefs.getBool(_prefProactiveDeliverToIm) ?? true;
    unawaited(_syncDesktopTray());

    await _reloadAll();
    await _cloudSync.initialize();
    _initialized = true;
    _safeNotifyListeners();

    if (autoUpdateCheckEnabled) {
      _startAutoUpdateChecks();
    } else {
      unawaited(ensureAppVersionLoaded());
    }
    if (proactiveSchedulerEnabled) {
      _startProactiveScheduler();
    }
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.triggerStartupAutoSync();
    }
    // Prune very old sync tombstones even when cloud sync is disabled so the
    // table never grows without bound.
    unawaited(
      _store
          .pruneTombstonesOlderThan(clock().subtract(const Duration(days: 30)))
          .catchError((Object _) => 0),
    );
  }

  // ---------------------------------------------------------------------------
  // App Update Checks (Startup + Periodic + Manual)
  // ---------------------------------------------------------------------------
  Future<AppVersionInfo> ensureAppVersionLoaded() => _UpdateActions(this)._ensureAppVersionLoadedImpl();

  void _startAutoUpdateChecks() => _UpdateActions(this)._startAutoUpdateChecks();

  /// Marks [result] as already prompted automatically so subsequent periodic
  /// checks do not repeatedly interrupt the user for the same version.
  void markUpdatePrompted(UpdateCheckResult result) => _UpdateActions(this)._markUpdatePromptedImpl(result);

  /// Checks for a newer DearFriend release.
  ///
  /// When [silent] is `true` (startup / periodic background checks), network or
  /// server failures return `null` without throwing. When [silent] is `false`
  /// (manual check button), errors are rethrown so the UI can show feedback.
  Future<UpdateCheckResult?> checkForUpdates({bool silent = false}) =>
      _UpdateActions(this)._checkForUpdatesImpl(silent: silent);

  Future<void> _reloadAll() => _PersonaActions(this)._reloadAll();

  // ---------------------------------------------------------------------------
  // Preferences
  // ---------------------------------------------------------------------------
  Future<void> setThemeMode(ThemeMode mode) => _SettingsActions(this)._setThemeModeImpl(mode);

  Future<void> setLanguage(AppLanguage lang) => _SettingsActions(this)._setLanguageImpl(lang);

  Future<void> setMinimizeToTrayOnClose(bool enabled) =>
      _SettingsActions(this)._setMinimizeToTrayOnCloseImpl(enabled);

  Future<void> _syncDesktopTray() => _SettingsActions(this)._syncDesktopTray();

  Future<void> setAutoMemorySettings({
    required bool enabled,
    required int interval,
  }) => _SettingsActions(this)._setAutoMemorySettingsImpl(enabled: enabled, interval: interval);

  Future<void> setAutoCompressEnabled(bool enabled) =>
      _SettingsActions(this)._setAutoCompressEnabledImpl(enabled);

  Future<void> setCompressProviderId(String? providerId) =>
      _SettingsActions(this)._setCompressProviderIdImpl(providerId);

  Future<void> setMessageDebounceSettings({
    required bool enabled,
    required int delayMs,
  }) => _SettingsActions(this)._setMessageDebounceSettingsImpl(enabled: enabled, delayMs: delayMs);

  Future<void> toggleMessageDebounce() => _SettingsActions(this)._toggleMessageDebounceImpl();

  Future<void> setProactiveSettings({
    bool? enabled,
    bool? quietHoursEnabled,
    int? quietHoursStart,
    int? quietHoursEnd,
    bool? deliverToIm,
  }) =>
      _SettingsActions(this)._setProactiveSettingsImpl(enabled: enabled, quietHoursEnabled: quietHoursEnabled, quietHoursStart: quietHoursStart, quietHoursEnd: quietHoursEnd, deliverToIm: deliverToIm);

  // ---------------------------------------------------------------------------
  // API Providers
  // ---------------------------------------------------------------------------
  Future<void> saveProvider(ApiProviderConfig provider) => _ProviderActions(this)._saveProviderImpl(provider);

  Future<void> setDefaultProvider(String id) => _ProviderActions(this)._setDefaultProviderImpl(id);

  Future<void> deleteProvider(String id) => _ProviderActions(this)._deleteProviderImpl(id);

  Future<bool> hasLanHttpConsent(ApiProviderConfig provider) =>
      _ProviderActions(this)._hasLanHttpConsentImpl(provider);

  Future<bool> confirmLanHttp(ApiProviderConfig provider) =>
      _ProviderActions(this)._confirmLanHttpImpl(provider);

  Future<List<String>> fetchModels(ApiProviderConfig provider) =>
      _ProviderActions(this)._fetchModelsImpl(provider);

  Future<ConnectionTestResult> testConnection(ApiProviderConfig provider) =>
      _ProviderActions(this)._testConnectionImpl(provider);

  // ---------------------------------------------------------------------------
  // Personas
  // ---------------------------------------------------------------------------
  Future<void> selectPersona(String personaId) => _PersonaActions(this)._selectPersonaImpl(personaId);

  Future<void> savePersona(Persona persona, {bool isNew = false}) =>
      _PersonaActions(this)._savePersonaImpl(persona, isNew: isNew);

  Future<void> toggleHumanizedPacingForActive() =>
      _PersonaActions(this)._toggleHumanizedPacingForActiveImpl();

  Future<void> deletePersona(String personaId) => _PersonaActions(this)._deletePersonaImpl(personaId);

  // ---------------------------------------------------------------------------
  // Chatting & Humanized Pacing
  // ---------------------------------------------------------------------------
  Future<void> sendMessage(
    String rawText, {
    List<PendingChatImage> images = const [],
    String? replyToMessageId,
    String? consumeDraftFor,
    int? expectedDraftRevision,
    VoidCallback? onAccepted,
  }) =>
      _ChatActions(this)._sendMessageImpl(rawText, images: images, replyToMessageId: replyToMessageId, consumeDraftFor: consumeDraftFor, expectedDraftRevision: expectedDraftRevision, onAccepted: onAccepted);

  Duration get _effectiveDebounceDelay => _ChatActions(this)._effectiveDebounceDelay;

  /// Extends the active debounce countdown while the user is actively typing a
  /// follow-up bubble, capped at [_maxDebounceTypingExtension] after the last
  /// sent message so an abandoned draft never stalls replies forever.
  void notifyUserTypingActivity() => _ChatActions(this)._notifyUserTypingActivityImpl();

  /// Immediately fires the pending debounced reply without waiting for the
  /// pause timer to expire.
  Future<void> flushPendingDebounce() => _ChatActions(this)._flushPendingDebounceImpl();

  void _cancelInAppDebounce({bool notify = true}) =>
      _ChatActions(this)._cancelInAppDebounce(notify: notify);

  bool _retryingReply = false;
  Future<void> retryFailedReply(String personaId, String errorId) =>
      _ChatActions(this)._retryFailedReplyImpl(personaId, errorId);

  Future<void> regenerateLastReply() => _ChatActions(this)._regenerateLastReplyImpl();

  Future<void> deleteMessage(ChatMessage message) => _ChatActions(this)._deleteMessageImpl(message);

  Future<bool> updateChatMessage(
    ChatMessage message, {
    String? content, bool? favorite, bool? pinned, bool? excludedFromContext,
  }) =>
      _ChatActions(this)._updateChatMessageImpl(message, content: content, favorite: favorite, pinned: pinned, excludedFromContext: excludedFromContext);

  Future<void> deleteSelectedMessages(String personaId, Set<String> ids) =>
      _ChatActions(this)._deleteSelectedMessagesImpl(personaId, ids);

  Future<MemoryItem?> memoryDraftFromMessage(ChatMessage selected) =>
      _ChatActions(this)._memoryDraftFromMessageImpl(selected);

  final _regeneratingHistoryIds = <String>{};

  /// Generates with history ending before the selected answer. The new
  /// version stays local until explicitly included; the original is untouched.
  Future<bool> regenerateMessageVersion(ChatMessage selected) =>
      _ChatActions(this)._regenerateMessageVersionImpl(selected);

  /// A branch is an independent chat using the same persona settings and a
  /// copied prefix; images and IDs are remapped, never moved from the source.
  Future<Persona?> branchChatFrom(ChatMessage selected, String name) =>
      _ChatActions(this)._branchChatFromImpl(selected, name);

  Future<void> clearCurrentConversation() => _ChatActions(this)._clearCurrentConversationImpl();

  void skipPacing() => _ChatActions(this)._skipPacingImpl();

  void stopGeneration() => _ChatActions(this)._stopGenerationImpl();

  Future<void> _flushAndStopGeneration({
    required bool savePartial,
    required bool recordTurn,
    bool notify = true,
  }) =>
      _ChatActions(this)._flushAndStopGeneration(savePartial: savePartial, recordTurn: recordTurn, notify: notify);

  // ---------------------------------------------------------------------------
  // Long-Term Memories
  // ---------------------------------------------------------------------------
  Future<bool> saveMemory(MemoryItem item, {MemoryItem? expected}) =>
      _MemoryActions(this)._saveMemoryImpl(item, expected: expected);

  Future<void> _markMemoriesUsed(String personaId, List<String> ids) =>
      _MemoryActions(this)._markMemoriesUsed(personaId, ids);

  Future<void> toggleMemoryEnabled(MemoryItem item) => _MemoryActions(this)._toggleMemoryEnabledImpl(item);

  Future<ChatMessage?> getMemoryOriginal(MemoryItem item) =>
      _MemoryActions(this)._getMemoryOriginalImpl(item);

  Future<bool> resolveMemoryConflict(
    MemoryItem proposed, MemoryItem? reviewedOld, {required bool accept}
  ) => _MemoryActions(this)._resolveMemoryConflictImpl(proposed, reviewedOld, accept: accept);

  Future<void> deleteMemory(String id) => _MemoryActions(this)._deleteMemoryImpl(id);

  Future<void> updateConversationSummary(String summary) =>
      _MemoryActions(this)._updateConversationSummaryImpl(summary);

  Future<int> extractMemoriesNow({bool silent = false}) =>
      _MemoryActions(this)._extractMemoriesNowImpl(silent: silent);

  /// Extracts long-term memories and updates the rolling summary for a specific
  /// persona independently of whichever persona is currently active in the UI.
  Future<int> extractMemoriesForPersona(
    String personaId, {
    bool silent = false,
  }) => _MemoryActions(this)._extractMemoriesForPersonaImpl(personaId, silent: silent);

  // ---------------------------------------------------------------------------
  // Context Compression (Sliding-Window Compaction & Hierarchical Archiving)
  // ---------------------------------------------------------------------------
  Future<ContextCompressionOutcome> compressContextNow({
    bool silent = false,
  }) => _MemoryActions(this)._compressContextNowImpl(silent: silent);

  /// Compresses older uncompressed turns for [personaId] into a chronological
  /// [ContextSummaryChunk], advances the persona's compression watermark, and
  /// triggers level-2 archiving when chunk count exceeds the threshold.
  Future<ContextCompressionOutcome> compressContextForPersona(
    String personaId, {
    bool manual = false,
    bool emergency = false,
    bool silent = false,
  }) =>
      _MemoryActions(this)._compressContextForPersonaImpl(personaId, manual: manual, emergency: emergency, silent: silent);

  Future<void> updateContextSummaryChunk(ContextSummaryChunk chunk) =>
      _MemoryActions(this)._updateContextSummaryChunkImpl(chunk);

  Future<void> deleteContextSummaryChunk(String chunkId) =>
      _MemoryActions(this)._deleteContextSummaryChunkImpl(chunkId);

  Future<void> resetContextCompression() => _MemoryActions(this)._resetContextCompressionImpl();

  Future<void> _maybeExtractMemoryOnLeave(String personaId) =>
      _MemoryActions(this)._maybeExtractMemoryOnLeave(personaId);

  Future<void> _recordTurnAndMaybeExtractMemory(
    String personaId,
    ApiProviderConfig provider,
  ) => _MemoryActions(this)._recordTurnAndMaybeExtractMemory(personaId, provider);

  // ---------------------------------------------------------------------------
  // External IM Channels (QQ Official Bot / OneBot v11 / future WeChat)
  // ---------------------------------------------------------------------------
  Future<void> saveImChannel(ImChannelBinding binding) => _ImActions(this)._saveImChannelImpl(binding);

  Future<void> toggleImChannelEnabled(String channelId, bool enabled) =>
      _ImActions(this)._toggleImChannelEnabledImpl(channelId, enabled);

  Future<void> _handleImChannelAutoDisabled(
    String channelId,
    String? reason,
  ) => _ImActions(this)._handleImChannelAutoDisabled(channelId, reason);

  Future<void> deleteImChannel(String channelId) => _ImActions(this)._deleteImChannelImpl(channelId);

  void _cancelImDebouncesWhere(bool Function(_PendingImDebounce entry) test) =>
      _ImActions(this)._cancelImDebouncesWhere(test);

  Future<ImConnectionTestResult> testImChannelConnection(
    ImChannelBinding binding,
  ) => _ImActions(this)._testImChannelConnectionImpl(binding);

  Future<void> _handleIncomingImMessage(
    ImChannelBinding binding,
    ImChannelAdapter adapter,
    ImInboundMessage message,
  ) => _ImActions(this)._handleIncomingImMessage(binding, adapter, message);

  bool _payloadHasImagePart(List<Map<String, dynamic>> payload) =>
      _ImActions(this)._payloadHasImagePart(payload);

  // ---------------------------------------------------------------------------
  // Proactive Check-ins & Commitment Reminders (Local Scheduler)
  // ---------------------------------------------------------------------------
  void _startProactiveScheduler() => _ProactiveActions(this)._startProactiveScheduler();

  /// Evaluates all opted-in personas and triggers gentle proactive check-ins
  /// for those due outside quiet hours. Returns how many check-ins were sent.
  Future<int> runProactiveCheckCycle({DateTime? now}) =>
      _ProactiveActions(this)._runProactiveCheckCycleImpl(now: now);

  /// Generates and delivers a single gentle proactive check-in for [personaId].
  ///
  /// When [manual] is `true` (user tapped "Send a check-in now"), quiet hours
  /// and idle cooldown checks are bypassed and errors are rethrown for UI toast.
  Future<ProactiveCheckinOutcome> triggerProactiveCheckin(
    String personaId, {
    bool manual = false,
    DateTime? now,
  }) => _ProactiveActions(this)._triggerProactiveCheckinImpl(personaId, manual: manual, now: now);

  // ---------------------------------------------------------------------------
  // Cloud Sync (OneDrive & WebDAV)
  // ---------------------------------------------------------------------------
  Future<void> _handleCloudSyncAppliedLocally() => _CloudActions(this)._handleCloudSyncAppliedLocally();

  Future<void> setCloudSyncBackend(CloudSyncBackend backend) =>
      _CloudActions(this)._setCloudSyncBackendImpl(backend);

  Future<void> setCloudSyncOptions({
    bool? autoSyncOnStartup,
    bool? autoSyncAfterReply,
    bool? syncImages,
  }) =>
      _CloudActions(this)._setCloudSyncOptionsImpl(autoSyncOnStartup: autoSyncOnStartup, autoSyncAfterReply: autoSyncAfterReply, syncImages: syncImages);

  Future<void> saveWebDavSyncConfig({
    required WebDavPreset preset,
    required String url,
    required String remoteDir,
    required String username,
    String? password,
    bool clearPassword = false,
  }) =>
      _CloudActions(this)._saveWebDavSyncConfigImpl(preset: preset, url: url, remoteDir: remoteDir, username: username, password: password, clearPassword: clearPassword);

  Future<void> saveOneDriveCustomClientId(String clientId) =>
      _CloudActions(this)._saveOneDriveCustomClientIdImpl(clientId);

  Future<void> saveCloudE2eeSettings({
    required bool enabled,
    String? passphrase,
    bool clearPassphrase = false,
  }) =>
      _CloudActions(this)._saveCloudE2eeSettingsImpl(enabled: enabled, passphrase: passphrase, clearPassphrase: clearPassphrase);

  Future<CloudAccountInfo> signInOneDriveWithBrowser({
    String? customClientId,
  }) => _CloudActions(this)._signInOneDriveWithBrowserImpl(customClientId: customClientId);

  Future<OneDriveDeviceCodeSession> startOneDriveDeviceCodeSignIn({
    String? customClientId,
  }) => _CloudActions(this)._startOneDriveDeviceCodeSignInImpl(customClientId: customClientId);

  Future<CloudAccountInfo> completeOneDriveDeviceCodeSignIn(
    OneDriveDeviceCodeSession session,
  ) => _CloudActions(this)._completeOneDriveDeviceCodeSignInImpl(session);

  void cancelOneDriveSignIn() => _CloudActions(this)._cancelOneDriveSignInImpl();

  Future<void> signOutOneDrive() => _CloudActions(this)._signOutOneDriveImpl();

  Future<CloudAccountInfo> testCloudSyncConnection({
    WebDavPreset? webDavPreset,
    String? webDavUrl,
    String? webDavRemoteDir,
    String? webDavUsername,
    String? webDavPassword,
  }) =>
      _CloudActions(this)._testCloudSyncConnectionImpl(webDavPreset: webDavPreset, webDavUrl: webDavUrl, webDavRemoteDir: webDavRemoteDir, webDavUsername: webDavUsername, webDavPassword: webDavPassword);

  Future<CloudSyncOutcome> syncCloudNow({
    bool silent = false,
    bool forcePush = false,
  }) => _CloudActions(this)._syncCloudNowImpl(silent: silent, forcePush: forcePush);

  Future<List<CloudHistoryEntry>> listCloudSyncHistory() => _CloudActions(this)._listCloudSyncHistoryImpl();

  Future<CloudSyncOutcome> restoreCloudHistorySnapshot(
    String historyRelativePath,
  ) => _CloudActions(this)._restoreCloudHistorySnapshotImpl(historyRelativePath);

  // ---------------------------------------------------------------------------
  // Backup Import / Export
  // ---------------------------------------------------------------------------
  Future<BackupBundle> buildBackup({bool includeProviders = false}) =>
      _CloudActions(this)._buildBackupImpl(includeProviders: includeProviders);

  Future<ImportResult> restoreBackup(
    BackupBundle bundle, {
    ImportMode mode = ImportMode.merge,
    bool importProviders = false,
  }) => _CloudActions(this)._restoreBackupImpl(bundle, mode: mode, importProviders: importProviders);

  @override
  void dispose() {
    _disposed = true;
    _cancelInAppDebounce(notify: false);
    _cancelImDebouncesWhere((_) => true);
    _imReplyQueues.clear();
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
    _updateCheckTimer?.cancel();
    _updateCheckTimer = null;
    if (_ownsUpdateService) {
      _updateService.dispose();
    }
    if (_ownsCloudSync) {
      _cloudSync.dispose();
    }
    _store.onDataMutated = null;
    _generationToken++;
    if (_activeRequestAbort != null && !_activeRequestAbort!.isCompleted) {
      _activeRequestAbort!.complete();
    }
    _activeRequestAbort = null;
    _streamSub?.cancel();
    _streamSub = null;
    if (_streamDoneCompleter != null && !_streamDoneCompleter!.isCompleted) {
      _streamDoneCompleter!.complete();
    }
    _streamDoneCompleter = null;
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
    _skipPacingCompleter = null;
    _streamingFlushTimer?.cancel();
    _streamingFlushTimer = null;
    streamingContentNotifier.dispose();
    _chatService.dispose();
    unawaited(_imManager.dispose());
    super.dispose();
  }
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
