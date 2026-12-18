import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueListenable, debugPrint, mapEquals, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/api_request_usage.dart';
import '../data/models/provider_capabilities.dart';
import '../data/models/provider_routing.dart';
import '../data/models/backup_bundle.dart';
import '../data/models/chat_message.dart';
import '../data/models/chat_album.dart';
import '../data/models/care_event.dart';
import '../data/models/cloud_sync_models.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/history_search.dart';
import '../data/models/im_channel_binding.dart';
import '../data/models/local_storage_report.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import '../data/repositories/local_store.dart';
import '../data/repositories/provider_policy_store.dart';
import '../data/repositories/chat_draft_store.dart';
import '../services/app_update_service.dart';
import '../services/assistant_reply_text.dart';
import '../services/chat_context_policy.dart';
import '../services/chat_image_store.dart';
import '../services/chat_album_storage.dart';
import '../services/context_compressor.dart';
import '../services/desktop_window_service.dart';
import '../services/im/im_channel_adapter.dart';
import '../services/im/im_channel_manager.dart';
import '../services/im/im_pacing_scheduler.dart';
import '../services/local_storage_service.dart';
import '../services/memory_extractor.dart';
import '../services/openai_chat_service.dart';
import '../services/pacing_engine.dart';
import '../services/proactive_checkin_service.dart';
import '../services/prompt_builder.dart';
import '../services/sync/cloud_sync_coordinator.dart';
import '../services/sync/cloud_sync_engine.dart';
import '../services/sync/onedrive_auth_service.dart';
import '../services/token_estimator.dart';
import 'app_info.dart';
import 'app_l10n.dart';

part 'chat_state.dart';
part 'chat_read_state.dart';
part 'chat_paging_state.dart';
part 'memory_state.dart';
part 'persona_state.dart';
part 'provider_state.dart';
part 'provider_routing_state.dart';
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
    this._pickPacingTarget = PacingEngine.pickTarget,
  })  : _memoryExtractor = MemoryExtractor(_chatService),
        _contextCompressor = ContextCompressor(_chatService),
        _imManager = imChannelManager ?? ImChannelManager(),
        _updateService = updateService ?? AppUpdateService(),
        _ownsUpdateService = updateService == null,
        _imageStore = imageStore ?? ChatImageStore(),
        _versionLoader = versionLoader ?? AppInfo.loadVersion,
        _settings = _AppSettings(messageDebounceEnabled: defaultMessageDebounceEnabled) {
    _cloudSync = cloudSyncCoordinator ??
        CloudSyncCoordinator(
          store: _store,
          imageStore: _imageStore,
          onStateChanged: _safeNotifyListeners,
          onLocalDataUpdated: _handleCloudSyncAppliedLocally,
          isBusyGenerating: () =>
              _chat.isGenerating ||
              _chat.isPacingBubbles ||
              isWaitingDebounce ||
              _memoryWork.extracting.isNotEmpty ||
              _memoryWork.compressing.isNotEmpty ||
              _care.running.isNotEmpty ||
              _imWork.queues.isNotEmpty,
          clock: clock,
        );
    _ownsCloudSync = cloudSyncCoordinator == null;
    _store.onDataMutated = _cloudSync.markLocalDirty;
    _store.onChatUnreadChanged = _onChatUnreadChanged;
    final existingUsageListener = _chatService.onRequestUsage;
    _chatService.onRequestUsage = (attempt) {
      _providerPolicy.record(attempt);
      if (!_disposed) _providerUsage.value = _providerPolicy.usage;
      existingUsageListener?.call(attempt);
    };
    _imManager.onInboundMessage = _handleIncomingImMessage;
    _imManager.onStatusChanged = _safeNotifyListeners;
    _imManager.onChannelAutoDisabled = _handleImChannelAutoDisabled;
  }

  final LocalStore _store;
  final OpenAiChatService _chatService;

  final _drafts = _DraftSession();
  int get draftRevision => _drafts.revision;
  int get navigationRevision => _drafts.navigationRevision;
  bool get ctrlEnterToSend => _settings.ctrlEnterToSend;
  bool hasDraft(String id) => _drafts.hasDraft(id);
  ChatDraft get activeDraft => _drafts.activeFor(_roster.activeId);
  bool draftReady(String id) => _drafts.isReady(id, _roster.activeId);
  bool committingDraft(String id) => _drafts.isCommitting(id);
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
  final int Function() _pickPacingTarget;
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
  final _AppSettings _settings;

  final _providerRegistry = _ProviderRegistry();
  final _providerPolicy = ProviderPolicyStore();
  final _providerUsage = ValueNotifier(const ProviderUsageSummary());

  final _roster = _PersonaRoster();

  final _paging = _ChatPages();
  List<ChatMessage> _messages = [];
  List<MemoryItem> _memories = [];
  List<ContextSummaryChunk> _contextSummaries = [];
  List<ImChannelBinding> _imChannels = [];

  final _chat = _ChatRuntime();
  final _memoryWork = _MemoryWork();
  final _imWork = _ImRuntime();
  final _contextUsage = _ContextUsageCache();
  final _localStorage = LocalStorageService();
  final _chatRead = _ChatReadState();

  ValueNotifier<String> get streamingContentNotifier => _chat.output.notifier;
  int _conversationEpochFor(String personaId) => _chat.epochFor(personaId);
  void _bumpConversationEpoch(String personaId) => _chat.invalidate(personaId);

  final _care = _CareRuntime();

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
  ThemeMode get themeMode => _settings.themeMode;
  AppLanguage get language => _settings.language;
  bool get autoMemoryEnabled => _settings.autoMemoryEnabled;
  int get autoMemoryInterval => _settings.autoMemoryInterval;
  bool get autoCompressEnabled => _settings.autoCompressEnabled;
  String? get compressProviderId => _providerRegistry.compressionId;
  bool get minimizeToTrayOnClose => _settings.minimizeToTrayOnClose;
  bool get messageDebounceEnabled => _settings.messageDebounceEnabled;
  int get messageDebounceMs => _settings.messageDebounceMs;
  bool get proactiveCheckinEnabled => _settings.proactiveCheckinEnabled;
  bool get quietHoursEnabled => _settings.quietHoursEnabled;
  int get quietHoursStart => _settings.quietHoursStart;
  int get quietHoursEnd => _settings.quietHoursEnd;
  bool get proactiveDeliverToIm => _settings.proactiveDeliverToIm;
  bool hasUnreadProactive(String personaId) =>
      _care.unread.contains(personaId);

  int unreadChatCount(String personaId) => _chatRead.status[personaId]?.count ?? 0;
  String? firstUnreadChatId(String personaId) => _chatRead.status[personaId]?.firstId;

  Future<void> markChatReadThrough(
    String personaId,
    String messageId, {
    bool Function()? mayMarkRead,
  }) => _markChatReadThroughImpl(personaId, messageId, mayMarkRead: mayMarkRead);

  @visibleForTesting
  Future<void> get chatUnreadSettled => _waitForChatUnreadSettled();
  bool isSendingProactiveFor(String personaId) =>
      _care.running.contains(personaId);
  bool get isWaitingDebounce =>
      _chat.debounceTimer != null &&
      _chat.debouncePersonaId != null &&
      _chat.debouncePersonaId == _roster.activeId;
  int get pendingDebounceCount =>
      isWaitingDebounce ? _chat.debounceMessageCount : 0;
  Future<void>? get pendingDebounceFuture => _chat.debounceDoneCompleter?.future;

  List<ApiProviderConfig> get providers => _providerRegistry.snapshot;

  ApprovedProviderRoute? providerRoute(ApiProviderConfig source, ProviderRouteKind kind) =>
      _ProviderRoutingActions(this)._liveProviderRoute(source, kind)?.rule;

  Future<void> setProviderRoute(
    ApiProviderConfig source, ApiProviderConfig destination, {
    required ProviderRouteKind kind, bool allowImages = false,
  }) => _ProviderRoutingActions(this)._setProviderRoute(
    source, destination, kind: kind, allowImages: allowImages,
  );

  Future<void> clearProviderRoute(String sourceId, ProviderRouteKind kind) =>
      _ProviderRoutingActions(this)._clearProviderRoute(sourceId, kind);

  ProviderCapabilityView providerCapability(ApiProviderConfig provider) =>
      _providerPolicy.capability(provider, _ProviderRoutingActions._capabilityFrom(
        ProviderModelCapabilities.fromMetadata(provider.normalizedModelId, provider.protocol, const {}),
      ));

  Future<int> discoverProviderCapabilities(ApiProviderConfig provider) =>
      _ProviderRoutingActions(this)._discoverProviderCapabilities(provider);

  Future<void> setProviderModelOverride(ApiProviderConfig provider, ProviderModelOverride value) =>
      _ProviderRoutingActions(this)._setProviderModelOverride(provider, value);

  ProviderTokenPrice? providerTokenPrice(ApiProviderConfig provider) =>
      _providerPolicy.price(providerRouteIdentity(provider));

  Future<void> setProviderTokenPrice(ApiProviderConfig provider, ProviderTokenPrice? value) =>
      _ProviderRoutingActions(this)._setProviderTokenPrice(provider, value);

  ProviderUsageSummary get providerUsage => _providerPolicy.usage;
  ValueListenable<ProviderUsageSummary> get providerUsageListenable => _providerUsage;
  Future<void> get providerUsageSettled => _providerPolicy.usageSettled;

  String? get defaultProviderId => _providerRegistry.defaultId;

  List<Persona> get personas => _roster.visible;
  String? get activePersonaId => _roster.activeId;

  Persona? get activePersona => _roster.active;

  List<ChatMessage> get messages => UnmodifiableListView(_messages);
  List<MemoryItem> get memories => List.unmodifiable(_memories);
  Future<List<HistoryHit>> searchHistory(HistoryQuery query) =>
      _store.searchHistory(query, excludePersonaIds: _roster.archived.map((p) => p.id).toSet());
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

  bool get isGenerating => _chat.isGenerating;
  bool get isPacingBubbles => _chat.isPacingBubbles;
  String get streamingContent => _chat.output.text;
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

  Future<ChatAlbumPage> loadChatAlbumPage(
    String personaId,
    ChatAlbumCursor? after,
  ) => _store.getChatAlbumPage(personaId, after: after);

  Future<int?> measureChatAlbumStorage(
    String personaId,
    Future<File?> Function(String) resolve, {
    required bool Function() stillOpen,
  }) => ChatAlbumStorage.measure(
    load: (after) => loadChatAlbumPage(personaId, after),
    readRevision: () => _store.historyRevisionFor(personaId),
    resolve: resolve,
    stillOpen: () => !_disposed && stillOpen(),
  );

  Future<LocalStorageReport> inspectLocalStorage() async {
    final inventory = await _store.inspectStorageDatabase();
    return _localStorage.inspect(inventory, mediaRoot: _imageStore.cachedRootDir);
  }

  LocalCacheCleanupPreview previewLocalCacheCleanup() =>
      _localStorage.previewCacheCleanup();

  LocalCacheCleanupResult clearLocalCache(LocalCacheCleanupPreview preview) =>
      _disposed ? const LocalCacheCleanupResult(previewChanged: true)
          : _localStorage.clearCache(preview);

  File? resolveChatImageFile(String storedPath) =>
      _imageStore.resolveFileSync(storedPath);
  bool get isExtractingMemory =>
      _roster.activeId != null &&
      isExtractingMemoryFor(_roster.activeId!);

  bool isExtractingMemoryFor(String personaId) =>
      _memoryWork.extracting.any((entry) => entry.$1 == personaId);

  bool get isCompressingContext =>
      _roster.activeId != null &&
      _memoryWork.compressing.contains(_roster.activeId);

  bool isCompressingContextFor(String personaId) =>
      _memoryWork.compressing.contains(personaId);

  /// Live token/turn usage diagnostics for the currently active chat.
  ContextUsageSnapshot? get activeContextUsage => _MemoryActions(this)._activeContextUsageImpl;
  Future<ContextUsageSnapshot?> inspectActiveContextUsage() =>
      _MemoryActions(this)._inspectActiveContextUsageImpl();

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

    _settings.restore(prefs, defaultMessageDebounceEnabled);
    _providerPolicy.restore(prefs);
    _providerUsage.value = _providerPolicy.usage;
    _providerRegistry.defaultId = prefs.getString(_prefDefaultProviderId);
    _roster.recent = prefs.getBool('friend_sort_recent') ?? false;
    _roster.activeId = prefs.getString(_prefActivePersonaId);
    _providerRegistry.compressionId = prefs.getString(_prefCompressProviderId);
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

  /// Cancels generation and completes after saving the partial turn, if any.
  Future<void> stopGeneration() =>
      _flushAndStopGeneration(savePartial: true, recordTurn: true);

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

  int get qqDirectoryRevision => _store.directoryRevision;
  Future<List<QqMemberStats>> qqMemberDirectory(String personaId) =>
      _store.qqMemberDirectory(personaId);

  Future<bool> clearQqMemberMemories(
    String personaId, QqGroupMember member, Set<String> expectedIds,
  ) async {
    final work = (personaId, member);
    if (_disposed || activePersonaId != personaId || !_memoryWork.extracting.add(work)) {
      return false;
    }
    try {
      final cleared = await _store.clearQqMemberMemories(personaId, member, expectedIds);
      await _MemoryActions(this)._refreshMemories(personaId);
      return cleared;
    } finally {
      _memoryWork.extracting.remove(work);
      _safeNotifyListeners();
    }
  }

  Future<void> updateConversationSummary(String summary) =>
      _MemoryActions(this)._updateConversationSummaryImpl(summary);

  Future<int> extractMemoriesNow({bool silent = false, QqGroupMember? qqMember}) =>
      _MemoryActions(this)._extractMemoriesNowImpl(silent: silent, qqMember: qqMember);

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

  Future<SyncReview> previewCloudSync() => _cloudSync.beginReview();
  void cancelCloudSyncPreview(SyncReview plan) => _cloudSync.cancelReview(plan);
  Future<CloudSyncOutcome> applyCloudSyncPreview(SyncReview plan,Map<(String,String),SyncSide> choices) => _cloudSync.applyReview(plan,choices);
  List<SyncLogEntry> get cloudSyncTimeline => _cloudSync.timeline;
  SyncDiagnostic? get cloudSyncDiagnostic => _cloudSync.diagnostic;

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
    _imWork.queues.clear();
    _care.timer?.cancel();
    _care.timer = null;
    _updateCheckTimer?.cancel();
    _updateCheckTimer = null;
    if (_ownsUpdateService) {
      _updateService.dispose();
    }
    if (_ownsCloudSync) {
      _cloudSync.dispose();
    }
    _store.onDataMutated = null;
    _store.onChatUnreadChanged = null;
    _chat.dispose();
    _chatService.dispose();
    _providerUsage.dispose();
    unawaited(_imManager.dispose());
    super.dispose();
  }
}
