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

part 'care_state.dart';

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

  Future<void> setCtrlEnterToSend(bool value) async {
    _ctrlEnterToSend = value;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('composer_ctrl_enter_to_send', value);
  }

  Future<void> saveDraft(String id, ChatDraft draft, {required bool imagesChanged}) {
    if (!draftReady(id) || committingDraft(id)) return Future.value();
    _draftRevision++;
    _activeDraft = draft;
    final changed = draft.hasContent ? _draftIds.add(id) : _draftIds.remove(id);
    final write = _store.drafts.save(id, draft, imagesChanged: imagesChanged);
    if (changed) _safeNotifyListeners();
    return write;
  }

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
    final key = _updatePromptKey(update);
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

  void _pushStreamingContent(String nextContent) {
    final wasEmpty = _streamingContent.isEmpty;
    _streamingContent = nextContent;
    if (_disposed) return;

    final now = DateTime.now();
    if (wasEmpty) {
      _streamingFlushTimer?.cancel();
      _streamingFlushTimer = null;
      _lastStreamingUiPushAt = now;
      streamingContentNotifier.value = nextContent;
      // Notify global listeners once on first token so typing headers & tests
      // react promptly without rebuilding the full page on every subsequent chunk.
      _safeNotifyListeners();
      return;
    }

    final elapsed = _lastStreamingUiPushAt == null
        ? _streamingUiThrottle
        : now.difference(_lastStreamingUiPushAt!);
    if (elapsed >= _streamingUiThrottle) {
      _streamingFlushTimer?.cancel();
      _streamingFlushTimer = null;
      _lastStreamingUiPushAt = now;
      streamingContentNotifier.value = nextContent;
    } else {
      _streamingFlushTimer ??= Timer(_streamingUiThrottle - elapsed, () {
        _streamingFlushTimer = null;
        if (_disposed) return;
        _lastStreamingUiPushAt = DateTime.now();
        streamingContentNotifier.value = _streamingContent;
      });
    }
  }

  void _resetStreamingContent() {
    _streamingFlushTimer?.cancel();
    _streamingFlushTimer = null;
    _lastStreamingUiPushAt = null;
    _streamingContent = '';
    if (!_disposed && streamingContentNotifier.value.isNotEmpty) {
      streamingContentNotifier.value = '';
    }
  }

  /// Live token/turn usage diagnostics for the currently active chat.
  ContextUsageSnapshot? get activeContextUsage {
    final persona = activePersona;
    if (persona == null) return null;
    final provider = resolveProviderFor(persona);
    final now = clock();
    final minuteKey = now.millisecondsSinceEpoch ~/ 60000;

    if (_cachedContextUsage != null &&
        identical(_cachedContextPersona, persona) &&
        identical(_cachedContextMessages, _messages) &&
        identical(_cachedContextMemories, _memories) &&
        identical(_cachedContextSummaries, _contextSummaries) &&
        identical(_cachedContextProvider, provider) &&
        _cachedContextMinuteKey == minuteKey) {
      return _cachedContextUsage;
    }

    final computed = PromptBuilder.inspectContextUsage(
      persona: persona,
      memories: _memories,
      history: _messages,
      contextLimit:
          provider?.contextMessageLimit ??
          ApiProviderConfig.defaultContextMessageLimit,
      contextSummaries: _contextSummaries,
      contextTokenLimit:
          provider?.contextTokenLimit ??
          ApiProviderConfig.defaultContextTokenLimit,
      maxOutputTokens: provider?.maxTokens,
      now: now,
    );
    _cachedContextUsage = computed;
    _cachedContextPersona = persona;
    _cachedContextMessages = _messages;
    _cachedContextMemories = _memories;
    _cachedContextSummaries = _contextSummaries;
    _cachedContextProvider = provider;
    _cachedContextMinuteKey = minuteKey;
    return computed;
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  ApiProviderConfig? resolveProviderFor(Persona? persona) {
    if (_providers.isEmpty) return null;
    if (persona?.providerId != null) {
      for (final p in _providers) {
        if (p.id == persona!.providerId) return p;
      }
    }
    if (_defaultProviderId != null) {
      for (final p in _providers) {
        if (p.id == _defaultProviderId) return p;
      }
    }
    return _providers.first;
  }

  ApiProviderConfig? get activeProvider => resolveProviderFor(activePersona);

  /// Resolves the provider used for background context compression & memory
  /// distillation. Falls back to the persona's active provider when unset.
  ApiProviderConfig? resolveCompressionProviderFor(Persona? persona) {
    if (_compressProviderId != null) {
      for (final p in _providers) {
        if (p.id == _compressProviderId) return p;
      }
    }
    return resolveProviderFor(persona);
  }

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
  static String _updatePromptKey(UpdateCheckResult result) {
    final raw = (result.releaseTag ?? result.latestVersion ?? '').trim();
    return raw.toLowerCase();
  }

  Future<AppVersionInfo> ensureAppVersionLoaded() async {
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

  /// Marks [result] as already prompted automatically so subsequent periodic
  /// checks do not repeatedly interrupt the user for the same version.
  void markUpdatePrompted(UpdateCheckResult result) {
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

  /// Checks for a newer DearFriend release.
  ///
  /// When [silent] is `true` (startup / periodic background checks), network or
  /// server failures return `null` without throwing. When [silent] is `false`
  /// (manual check button), errors are rethrown so the UI can show feedback.
  Future<UpdateCheckResult?> checkForUpdates({bool silent = false}) async {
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

  Future<void> _reloadAll() async {
    _draftIds = await _store.drafts.listIds();
    _providers = await _store.getProviders();
    if (_providers.isNotEmpty &&
        !_providers.any((p) => p.id == _defaultProviderId)) {
      _defaultProviderId = _providers.first.id;
    }
    if (_compressProviderId != null &&
        !_providers.any((p) => p.id == _compressProviderId)) {
      _compressProviderId = null;
    }

    _personas = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_personas.isEmpty) {
      _activePersonaId = null;
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }

    if (!_personas.any((p) => p.id == _activePersonaId)) {
      _activePersonaId = _personas.first.id;
    }

    await _loadActivePersonaData();
  }

  Future<void> _loadActivePersonaData() async {
    final id = _activePersonaId;
    final seq = ++_personaLoadSeq;
    if (id == null) {
      _messages = [];
      _memories = [];
      _contextSummaries = [];
      return;
    }
    final revision = _draftRevision;
    final draft = await _store.drafts.read(id);
    final msgs = await _store.getMessages(id);
    final mems = await _store.getMemories(id);
    final chunks = await _store.getContextSummaries(id);
    if (_disposed || seq != _personaLoadSeq || _activePersonaId != id) {
      return;
    }
    if (_draftOwner != id || revision == _draftRevision) {
      _activeDraft = draft;
      _draftOwner = id;
    }
    _messages = msgs;
    _memories = mems;
    _contextSummaries = chunks;
  }

  // ---------------------------------------------------------------------------
  // Preferences
  // ---------------------------------------------------------------------------
  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final str = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await prefs.setString(_prefThemeMode, str);
  }

  Future<void> setLanguage(AppLanguage lang) async {
    if (_language == lang) return;
    _language = lang;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLanguage, lang.code);
  }

  Future<void> setMinimizeToTrayOnClose(bool enabled) async {
    if (_minimizeToTrayOnClose == enabled) return;
    _minimizeToTrayOnClose = enabled;
    _safeNotifyListeners();
    unawaited(_syncDesktopTray());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefMinimizeToTrayOnClose, enabled);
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

  Future<void> setAutoMemorySettings({
    required bool enabled,
    required int interval,
  }) async {
    _autoMemoryEnabled = enabled;
    _autoMemoryInterval = interval.clamp(2, 50);
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefAutoMemoryEnabled, _autoMemoryEnabled);
    await prefs.setInt(_prefAutoMemoryInterval, _autoMemoryInterval);
  }

  Future<void> setAutoCompressEnabled(bool enabled) async {
    if (_autoCompressEnabled == enabled) return;
    _autoCompressEnabled = enabled;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefAutoCompressEnabled, enabled);
  }

  Future<void> setCompressProviderId(String? providerId) async {
    final normalized =
        (providerId != null && _providers.any((p) => p.id == providerId))
            ? providerId
            : null;
    if (_compressProviderId == normalized) return;
    _compressProviderId = normalized;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (normalized != null) {
      await prefs.setString(_prefCompressProviderId, normalized);
    } else {
      await prefs.remove(_prefCompressProviderId);
    }
  }

  Future<void> setMessageDebounceSettings({
    required bool enabled,
    required int delayMs,
  }) async {
    final clampedDelay = delayMs.clamp(
      minMessageDebounceMs,
      maxMessageDebounceMs,
    );
    _messageDebounceEnabled = enabled;
    _messageDebounceMs = clampedDelay;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefMessageDebounceEnabled, _messageDebounceEnabled);
    await prefs.setInt(_prefMessageDebounceMs, _messageDebounceMs);
    if (!enabled && _debounceTimer != null) {
      unawaited(flushPendingDebounce());
    }
  }

  Future<void> toggleMessageDebounce() {
    return setMessageDebounceSettings(
      enabled: !_messageDebounceEnabled,
      delayMs: _messageDebounceMs,
    );
  }

  Future<void> setProactiveSettings({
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
    await prefs.setBool(_prefProactiveEnabled, _proactiveCheckinEnabled);
    await prefs.setBool(_prefQuietHoursEnabled, _quietHoursEnabled);
    await prefs.setInt(_prefQuietHoursStart, _quietHoursStart);
    await prefs.setInt(_prefQuietHoursEnd, _quietHoursEnd);
    await prefs.setBool(_prefProactiveDeliverToIm, _proactiveDeliverToIm);
  }

  // ---------------------------------------------------------------------------
  // API Providers
  // ---------------------------------------------------------------------------
  Future<void> saveProvider(ApiProviderConfig provider) async {
    await _store.upsertProvider(provider);
    if (provider.endpointSecurity != ApiEndpointSecurity.lanHttp) {
      await _chatService.clearLanHttpConsent(provider.id);
    }
    _providers = await _store.getProviders();
    if (_defaultProviderId == null || _providers.length == 1) {
      await setDefaultProvider(provider.id);
    } else {
      _safeNotifyListeners();
    }
  }

  Future<void> setDefaultProvider(String id) async {
    _defaultProviderId = id;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefDefaultProviderId, id);
  }

  Future<void> deleteProvider(String id) async {
    await _store.deleteProvider(id);
    await _chatService.clearLanHttpConsent(id);
    _providers = await _store.getProviders();
    if (_defaultProviderId == id) {
      _defaultProviderId = _providers.isNotEmpty ? _providers.first.id : null;
      final prefs = await SharedPreferences.getInstance();
      if (_defaultProviderId != null) {
        await prefs.setString(_prefDefaultProviderId, _defaultProviderId!);
      } else {
        await prefs.remove(_prefDefaultProviderId);
      }
    }
    if (_compressProviderId == id) {
      _compressProviderId = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefCompressProviderId);
    }
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
  }

  Future<bool> hasLanHttpConsent(ApiProviderConfig provider) =>
      _chatService.hasLanHttpConsent(provider);

  Future<bool> confirmLanHttp(ApiProviderConfig provider) =>
      _chatService.confirmLanHttp(provider);

  Future<List<String>> fetchModels(ApiProviderConfig provider) {
    return _chatService.fetchModels(provider);
  }

  Future<ConnectionTestResult> testConnection(ApiProviderConfig provider) {
    return _chatService.testConnection(provider);
  }

  // ---------------------------------------------------------------------------
  // Personas
  // ---------------------------------------------------------------------------
  Future<void> selectPersona(String personaId) async {
    final previousPersonaId = _activePersonaId;
    if (previousPersonaId == personaId) return;
    _navigationRevision++;

    // Persist any already-generated bubbles or streamed partial text before
    // leaving the current persona so nothing is lost on switch.
    _cancelInAppDebounce();
    await _flushAndStopGeneration(savePartial: true, recordTurn: true);

    _activePersonaId = personaId;
    _unreadProactivePersonaIds.remove(personaId);
    await _loadActivePersonaData();
    _safeNotifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefActivePersonaId, personaId);

    // Opportunistically distill memories for the persona we just chatted with
    // in the background so switching away preserves long-term context too.
    if (_autoMemoryEnabled && previousPersonaId != null) {
      unawaited(_maybeExtractMemoryOnLeave(previousPersonaId));
    }
  }

  Future<void> savePersona(Persona persona, {bool isNew = false}) async {
    if (isNew) _navigationRevision++;
    var toSave = persona;
    String? oldAvatarPath;
    if (!isNew) {
      final latest = await _store.getPersona(persona.id);
      if (latest != null) {
        oldAvatarPath = latest.avatarImagePath;
        toSave = persona.copyWith(
          conversationSummary: latest.conversationSummary,
          modelContextBarrier: ChatContextPolicy.newestBarrier(persona.modelContextBarrier, latest.modelContextBarrier),
          rollingSummaryAt: latest.rollingSummaryAt,
          rollingSummaryBarrier: latest.rollingSummaryBarrier,
          turnsSinceMemoryExtract: latest.turnsSinceMemoryExtract,
          compressedUntilMessageId: latest.compressedUntilMessageId,
          compressedUntilTime: latest.compressedUntilTime,
          lastProactiveAt: latest.lastProactiveAt,
        );
      }
    }
    await _store.upsertPersona(toSave);
    if (oldAvatarPath != null && oldAvatarPath != toSave.avatarImagePath) {
      unawaited(_imageStore.deleteAvatar(oldAvatarPath));
    }
    if (isNew && toSave.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: toSave.id,
          role: MessageRole.assistant,
          content: toSave.greeting.trim(),
          createdAt: DateTime.now(),
        ),
      );
    }
    _personas = await _store.getPersonas();
    if (isNew || _activePersonaId == null) {
      _activePersonaId = toSave.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefActivePersonaId, toSave.id);
    }
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }

  Future<void> toggleHumanizedPacingForActive() async {
    final p = activePersona;
    if (p == null) return;
    final latest = await _store.getPersona(p.id) ?? p;
    final updated = latest.copyWith(
      humanizedPacing: !latest.humanizedPacing,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }
  }

  Future<void> deletePersona(String personaId) async {
    if (personaId == _activePersonaId) _navigationRevision++;
    if (_debouncePersonaId == personaId) {
      _cancelInAppDebounce();
    }
    _unreadProactivePersonaIds.remove(personaId);
    _cancelImDebouncesWhere((entry) => entry.binding.personaId == personaId);
    if (_activePersonaId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
    final existing = await _store.getPersona(personaId);
    await _store.drafts.settled;
    await _store.deletePersona(personaId);
    _store.drafts.forget(personaId);
    _draftIds.remove(personaId);
    unawaited(_imageStore.deletePersonaImages(personaId));
    if (existing?.avatarImagePath != null) {
      unawaited(_imageStore.deleteAvatar(existing!.avatarImagePath));
    }
    _personas = await _store.getPersonas();
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    if (_personas.isEmpty) {
      await _store.seedDefaultsIfEmpty();
      _personas = await _store.getPersonas();
    }
    if (_activePersonaId == personaId ||
        !_personas.any((p) => p.id == _activePersonaId)) {
      _activePersonaId = _personas.first.id;
    }
    await _loadActivePersonaData();
    _safeNotifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Chatting & Humanized Pacing
  // ---------------------------------------------------------------------------
  static bool _sameStagedImages(List<PendingChatImage> a, List<PendingChatImage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  Future<void> sendMessage(
    String rawText, {
    List<PendingChatImage> images = const [],
    String? replyToMessageId,
    String? consumeDraftFor,
    int? expectedDraftRevision,
    VoidCallback? onAccepted,
  }) async {
    final text = rawText.trim();
    final persona = activePersona;
    if ((text.isEmpty && images.isEmpty) || persona == null) return;

    if (consumeDraftFor != null &&
        (!draftReady(consumeDraftFor) ||
            !_activeDraft.hasContent ||
            (expectedDraftRevision != null && expectedDraftRevision != _draftRevision) ||
            _activeDraft.text.trim() != text ||
            !_sameStagedImages(_activeDraft.images, images) ||
            !_committingDrafts.add(consumeDraftFor))) {
      return;
    }
    final navigationAtDispatch = _navigationRevision;
    bool leftDraft() => consumeDraftFor != null &&
        (_disposed || _activePersonaId != persona.id || _navigationRevision != navigationAtDispatch);
    final storedImagePaths = <String>[];
    late final ChatMessage userMsg;
    try {
      if (images.isNotEmpty) {
        final capped = images.take(ChatImageStore.maxImagesPerMessage);
        for (final img in capped) {
          final stored = await _imageStore.saveImageBytes(
            personaId: persona.id,
            bytes: img.bytes,
            originalFileName: img.fileName,
          );
          storedImagePaths.add(stored);
        }
      }

      // Preparing a large attachment may outlive a conversation switch. Never
      // interrupt the newly selected friend's stream or hand them this turn.
      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      // If previous bubbles are still pacing in or streaming, flush already
      // received text cleanly into SQLite before appending the new user turn.
      if (_isPacingBubbles || _isGenerating) {
        await _flushAndStopGeneration(savePartial: true, recordTurn: true);
      }

      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      final replyTarget = replyToMessageId == null ? null
          : await _store.getChatMessage(persona.id, replyToMessageId);
      if (leftDraft()) {
        await _imageStore.deleteImages(storedImagePaths);
        return;
      }
      userMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.user,
        content: text,
        imagePaths: storedImagePaths,
        replyToMessageId: replyTarget?.id,
        createdAt: clock(),
      );

      if (consumeDraftFor != null) {
        await _store.insertMessageFromDraft(userMsg);
        if (_draftOwner == consumeDraftFor) {
          _activeDraft = const ChatDraft();
          _draftRevision++;
        }
        _draftIds.remove(consumeDraftFor);
      } else {
        await _store.insertMessage(userMsg);
      }
    } catch (_) {
      await _imageStore.deleteImages(storedImagePaths);
      rethrow;
    } finally {
      if (consumeDraftFor != null) {
        _committingDrafts.remove(consumeDraftFor);
        _safeNotifyListeners();
      }
    }
    onAccepted?.call();
    if (_proactiveCheckinEnabled && persona.proactiveEnabled) {
      try {
        if (await _store.proposeCareEvent(userMsg)) {
          _newCarePersona = persona.id;
          _careRevision++;
        }
      } catch (_) {
        // A local suggestion is optional. The message is already committed.
      }
    }
    if (_activePersonaId == persona.id) {
      _messages = [..._messages, userMsg];
    }

    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    final touchedPersona = latestPersona.copyWith(updatedAt: DateTime.now());
    await _store.upsertPersona(touchedPersona);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    if (leftDraft()) return;
    if (_messageDebounceEnabled) {
      _scheduleInAppDebounce(touchedPersona.id);
      return;
    }

    await _generateAssistantReply(touchedPersona);
  }

  Duration get _effectiveDebounceDelay =>
      debounceDelayOverride ?? Duration(milliseconds: _messageDebounceMs);

  /// Extends the active debounce countdown while the user is actively typing a
  /// follow-up bubble, capped at [_maxDebounceTypingExtension] after the last
  /// sent message so an abandoned draft never stalls replies forever.
  void notifyUserTypingActivity() {
    if (!isWaitingDebounce || _debouncePersonaId == null) return;
    final lastSent = _debounceLastSentAt;
    if (lastSent != null &&
        DateTime.now().difference(lastSent) >= _maxDebounceTypingExtension) {
      return;
    }
    final personaId = _debouncePersonaId!;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      _effectiveDebounceDelay,
      () => unawaited(_fireInAppDebounce(personaId)),
    );
  }

  /// Immediately fires the pending debounced reply without waiting for the
  /// pause timer to expire.
  Future<void> flushPendingDebounce() async {
    final personaId = _debouncePersonaId;
    if (personaId == null || _debounceTimer == null) return;
    await _fireInAppDebounce(personaId);
  }

  void _scheduleInAppDebounce(String personaId) {
    if (_debouncePersonaId != personaId) {
      _cancelInAppDebounce(notify: false);
      _debouncePersonaId = personaId;
      _debounceMessageCount = 0;
    }
    _debounceMessageCount++;
    _debounceLastSentAt = DateTime.now();
    _debounceDoneCompleter ??= Completer<void>();
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      _effectiveDebounceDelay,
      () => unawaited(_fireInAppDebounce(personaId)),
    );
    _safeNotifyListeners();
  }

  Future<void> _fireInAppDebounce(String personaId) async {
    if (_disposed || _debouncePersonaId != personaId) return;
    final completer = _debounceDoneCompleter;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _debouncePersonaId = null;
    _debounceMessageCount = 0;
    _debounceLastSentAt = null;
    _debounceDoneCompleter = null;
    _safeNotifyListeners();

    try {
      if (_activePersonaId != personaId) return;
      final freshPersona = await _store.getPersona(personaId);
      if (_disposed || freshPersona == null) return;
      final freshMessages = await _store.getMessages(personaId);
      final valid = freshMessages
          .where((m) => !m.isError && m.hasRenderableBody)
          .toList();
      if (valid.isEmpty || valid.last.role != MessageRole.user) return;
      await _generateAssistantReply(freshPersona);
    } finally {
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  void _cancelInAppDebounce({bool notify = true}) {
    final hadPending = _debounceTimer != null || _debouncePersonaId != null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _debouncePersonaId = null;
    _debounceMessageCount = 0;
    _debounceLastSentAt = null;
    final completer = _debounceDoneCompleter;
    _debounceDoneCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    if (hadPending && notify) {
      _safeNotifyListeners();
    }
  }

  bool _retryingReply = false;
  Future<void> retryFailedReply(String personaId, String errorId) async {
    if (_retryingReply || _isGenerating || _activePersonaId != personaId ||
        _messages.isEmpty || !_messages.last.isError || _messages.last.id != errorId || _messages.last.source != null) {
      return;
    }
    final lastUser = _messages.reversed.where(
      (message) => message.role == MessageRole.user,
    ).firstOrNull;
    if (lastUser == null || !lastUser.isModelContextAllowed) return;
    _retryingReply = true;
    try {
      final persona = await _store.getPersona(personaId);
      if (persona == null || _activePersonaId != personaId ||
          _messages.lastOrNull?.id != errorId) {
        return;
      }
      // Clear only the failed placeholder. Retry neither appends a new user
      // turn nor uses the historical-alternative workflow.
      await _store.deleteMessage(errorId);
      final fresh = await _store.getMessages(personaId);
      if (_activePersonaId != personaId) return;
      _messages = fresh;
      _safeNotifyListeners();
      if (_messages.lastOrNull?.id == lastUser.id && lastUser.isModelContextAllowed) {
        await _generateAssistantReply(persona);
      }
    } finally {
      _retryingReply = false;
    }
  }

  Future<void> regenerateLastReply() async {
    final last = _messages.lastOrNull;
    if (last != null && last.role == MessageRole.assistant) {
      await regenerateMessageVersion(last);
    }
  }

  Future<void> deleteMessage(ChatMessage message) =>
      deleteSelectedMessages(message.personaId, {message.id});

  Future<void> _refreshManagedChat(String personaId) async {
    final messages = await _store.getMessages(personaId);
    final personas = await _store.getPersonas();
    if (_disposed) return;
    _personas = personas;
    if (_activePersonaId == personaId) _messages = messages;
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
  }

  Future<void> _cancelStaleContext(String personaId) async {
    _bumpConversationEpoch(personaId);
    if (_generatingPersonaId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
  }

  Future<bool> updateChatMessage(
    ChatMessage message, {
    String? content, bool? favorite, bool? pinned, bool? excludedFromContext,
  }) async {
    if (message.isLocalCare && excludedFromContext == false) return false;
    if (content != null || excludedFromContext == true) {
      await _cancelStaleContext(message.personaId);
    }
    final result = await _store.updateChatMessageManagement(
      message.personaId, message.id, content: content?.trim(), favorite: favorite,
      pinned: pinned, excludedFromContext: excludedFromContext,
    );
    if (result == null || _disposed) return false;
    if (_activePersonaId == message.personaId) {
      _messages = _messages.map((m) => m.id == result.id ? result : m).toList();
    }
    if ((content != null && result.content != message.content) ||
        (excludedFromContext == true && !message.excludedFromContext)) {
      _personas = _personas.map((p) => p.id != message.personaId ? p : p.copyWith(
        modelContextBarrier: ChatContextPolicy.newestBarrier(
          p.modelContextBarrier, result.effectiveUpdatedAt,
        ),
      )).toList();
    }
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) _cloudSync.scheduleAutoSyncAfterTurn();
    return true;
  }

  Future<void> deleteSelectedMessages(String personaId, Set<String> ids) async {
    await _cancelStaleContext(personaId);
    final removed = await _store.deleteSelectedChatMessages(personaId, ids);
    final images = removed.expand((m) => m.imagePaths).toSet();
    if (images.isNotEmpty) {
      final stillReferenced = (await _store.getAllMessages()).expand((m) => m.imagePaths).toSet();
      unawaited(_imageStore.deleteImages(images.difference(stillReferenced)));
    }
    await _refreshManagedChat(personaId);
  }

  Future<MemoryItem?> memoryDraftFromMessage(ChatMessage selected) async {
    final message = await _store.getChatMessage(selected.personaId, selected.id);
    if (message == null || !message.isModelContextAllowed) return null;
    final quote = String.fromCharCodes(message.content.trim().runes.take(380));
    return MemoryItem(
      id: _uuid.v4(), personaId: message.personaId, content: quote,
      createdAt: DateTime.now(), source: MemorySource(
        message.id, message.createdAt, quote, role: message.role,
      ),
    );
  }

  final _regeneratingHistoryIds = <String>{};

  /// Generates with history ending before the selected answer. The new
  /// version stays local until explicitly included; the original is untouched.
  Future<bool> regenerateMessageVersion(ChatMessage selected) async {
    final persona = await _store.getPersona(selected.personaId);
    if (persona == null || selected.role != MessageRole.assistant ||
        _isGenerating || !_regeneratingHistoryIds.add(selected.id)) {
      return false;
    }
    try {
      final provider = resolveProviderFor(persona);
      if (provider == null) throw OpenAiApiException(AppL10n.of(_language).noApiRuntimeError);
      final epoch = _conversationEpochFor(persona.id);
      final all = await _store.getMessages(persona.id);
      final end = all.indexWhere((m) => m.id == selected.id);
      if (end < 0) return false;
      final prior = all.sublist(0, end);
      final userAt = prior.lastIndexWhere((m) =>
          m.role == MessageRole.user && m.isModelContextAllowed);
      if (userAt < 0) return false;
      final payload = await PromptBuilder.buildRequestMessagesAsync(
        persona: persona.copyWith(conversationSummary: '', clearCompressionWatermark: true),
        memories: const [],
        history: prior.sublist(0, userAt + 1),
        contextLimit: provider.contextMessageLimit,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
      );
      if (_disposed || epoch != _conversationEpochFor(persona.id)) return false;
      final raw = await _chatService.completeChat(provider: provider, messages: payload);
      if (_disposed || epoch != _conversationEpochFor(persona.id) || raw.trim().isEmpty) return false;
      final target = await _store.getChatMessage(persona.id, selected.id);
      if (target == null || epoch != _conversationEpochFor(persona.id)) return false;
      await _store.insertMessage(ChatMessage(
        id: _uuid.v4(), personaId: persona.id, role: MessageRole.assistant,
        content: raw.trim(), createdAt: target.createdAt,
        updatedAt: DateTime.now(), excludedFromContext: true, alternativeToId: target.id,
      ));
      await _refreshManagedChat(persona.id);
      return true;
    } finally {
      _regeneratingHistoryIds.remove(selected.id);
    }
  }

  /// A branch is an independent chat using the same persona settings and a
  /// copied prefix; images and IDs are remapped, never moved from the source.
  Future<Persona?> branchChatFrom(ChatMessage selected, String name) async {
    final source = await _store.getPersona(selected.personaId);
    if (source == null || name.trim().isEmpty) return null;
    final history = await _store.getMessages(source.id);
    final end = history.indexWhere((m) => m.id == selected.id);
    if (end < 0) return null;
    final now = DateTime.now();
    final fork = source.copyWith(
      id: _uuid.v4(), name: name.trim(), conversationSummary: '',
      createdAt: now, updatedAt: now, turnsSinceMemoryExtract: 0,
      clearCompressionWatermark: true, clearModelContextBarrier: true,
      clearRollingSummaryAt: true, proactiveEnabled: false,
      clearLastProactiveAt: true,
      clearAvatarImage: !(source.avatarImagePath?.startsWith('assets/') ?? false),
    );
    final prefix = history.sublist(0, end + 1);
    final ids = {for (final message in prefix) message.id: _uuid.v4()};
    final groups = <String, String>{};
    final imageCopies = <String, String>{};
    final copies = <ChatMessage>[];
    try {
      for (final message in prefix) {
        final images = <String>[];
        for (final path in message.imagePaths) {
          var copied = imageCopies[path];
          if (copied == null) {
            final file = await _imageStore.resolveFile(path);
            if (file != null && await file.exists()) {
              copied = await _imageStore.saveImageBytes(
                personaId: fork.id, bytes: await file.readAsBytes(),
                originalFileName: file.uri.pathSegments.last,
              );
              imageCopies[path] = copied;
            }
          }
          if (copied != null) images.add(copied);
        }
        final group = message.groupId;
        copies.add(message.copyWith(
          id: ids[message.id], personaId: fork.id, imagePaths: images,
          groupId: group == null ? null : groups.putIfAbsent(group, _uuid.v4),
          replyToMessageId: ids[message.replyToMessageId],
          clearReplyTo: !ids.containsKey(message.replyToMessageId),
          alternativeToId: ids[message.alternativeToId],
          clearAlternativeTo: !ids.containsKey(message.alternativeToId),
          updatedAt: now,
        ));
      }
      await _store.createChatBranch(fork, copies);
    } catch (_) {
      await _imageStore.deleteImages(imageCopies.values);
      rethrow;
    }
    await _refreshManagedChat(fork.id);
    await selectPersona(fork.id);
    return fork;
  }

  Future<void> clearCurrentConversation() async {
    _navigationRevision++;
    final persona = activePersona;
    if (persona == null) return;
    _bumpConversationEpoch(persona.id);
    _cancelInAppDebounce();
    _cancelImDebouncesWhere((entry) => entry.binding.personaId == persona.id);
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    await _store.clearMessages(persona.id);
    unawaited(_imageStore.deletePersonaImages(persona.id));
    await _store.clearContextSummaries(persona.id);
    final latest = await _store.getPersona(persona.id) ?? persona;
    final updated = latest.copyWith(
      conversationSummary: '',
      turnsSinceMemoryExtract: 0,
      clearCompressionWatermark: true,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    if (latest.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: latest.id,
          role: MessageRole.assistant,
          content: latest.greeting.trim(),
          createdAt: DateTime.now(),
        ),
      );
    }
    _personas = await _store.getPersonas();
    if (_activePersonaId == latest.id) {
      _messages = await _store.getMessages(latest.id);
      _contextSummaries = [];
    }
    _safeNotifyListeners();
  }

  void skipPacing() {
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
  }

  void stopGeneration() {
    unawaited(_flushAndStopGeneration(savePartial: true, recordTurn: true));
  }

  Future<void> _flushAndStopGeneration({
    required bool savePartial,
    required bool recordTurn,
    bool notify = true,
  }) async {
    final personaId = _generatingPersonaId;
    final groupId = _generatingGroupId;
    final pendingSegments = List<String>.from(_pendingPacingSegments);
    final partialStream = _streamingContent.trim();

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
    _generatingPersonaId = null;
    _generatingGroupId = null;
    _pendingPacingSegments = <String>[];
    _isGenerating = false;
    _isPacingBubbles = false;
    _resetStreamingContent();
    if (notify) {
      _safeNotifyListeners();
    }

    if (!savePartial || personaId == null) return;

    var persistedAny = false;
    if (pendingSegments.isNotEmpty) {
      for (final seg in pendingSegments) {
        final trimmed = seg.trim();
        if (trimmed.isEmpty) continue;
        final bubble = ChatMessage(
          id: _uuid.v4(),
          personaId: personaId,
          role: MessageRole.assistant,
          content: trimmed,
          createdAt: DateTime.now(),
          groupId: groupId,
        );
        await _store.insertMessage(bubble);
        if (_activePersonaId == personaId) {
          _messages = [..._messages, bubble];
        }
        persistedAny = true;
      }
    } else if (partialStream.isNotEmpty) {
      final reply = ChatMessage(
        id: _uuid.v4(),
        personaId: personaId,
        role: MessageRole.assistant,
        content: partialStream,
        createdAt: DateTime.now(),
        groupId: groupId,
      );
      await _store.insertMessage(reply);
      if (_activePersonaId == personaId) {
        _messages = [..._messages, reply];
      }
      persistedAny = true;
    }

    if (persistedAny) {
      if (_activePersonaId == personaId) {
        _messages = await _store.getMessages(personaId);
      }
      if (notify) {
        _safeNotifyListeners();
      }
      if (recordTurn) {
        final persona = await _store.getPersona(personaId);
        final provider = resolveProviderFor(persona);
        if (provider != null) {
          await _recordTurnAndMaybeExtractMemory(personaId, provider);
        }
      }
    }
  }

  Future<void> _generateAssistantReply(Persona persona) async {
    final provider = resolveProviderFor(persona);
    if (provider == null) {
      final errMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: AppL10n.of(_language).noApiRuntimeError,
        createdAt: DateTime.now(),
        isError: true,
      );
      await _store.insertMessage(errMsg);
      if (_activePersonaId == persona.id) {
        _messages = [..._messages, errMsg];
      }
      _safeNotifyListeners();
      return;
    }

    final token = ++_generationToken;
    final groupId = _uuid.v4();
    _generatingPersonaId = persona.id;
    _generatingGroupId = groupId;
    _pendingPacingSegments = <String>[];
    _isGenerating = true;
    _isPacingBubbles = false;
    _resetStreamingContent();
    _safeNotifyListeners();

    // Always read the freshest persona summary, memories, compressed chunks,
    // and history from SQLite so context stays 100% consistent across persona
    // switches and background tasks.
    var selectedMemoryIds = const <String>[];
    Future<List<Map<String, dynamic>>> buildFreshPayload() async {
      final freshPersona = await _store.getPersona(persona.id) ?? persona;
      final freshMemories = await _store.getMemories(persona.id);
      final freshHistory = await _store.getMessages(persona.id);
      final freshSummaries = await _store.getContextSummaries(persona.id);
      if (_activePersonaId == persona.id) {
        _memories = freshMemories;
        _contextSummaries = freshSummaries;
      }
      return PromptBuilder.buildRequestMessagesAsync(
        persona: freshPersona,
        memories: freshMemories,
        history: freshHistory,
        contextLimit: provider.contextMessageLimit,
        contextSummaries: freshSummaries,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
        onMemoriesSelected: (ids) => selectedMemoryIds = ids,
      );
    }

    late final Persona latestPersona;
    var payload = <Map<String, dynamic>>[];

    Future<void> executeRequest(
      List<Map<String, dynamic>> requestPayload,
    ) async {
      final requestAbort = Completer<void>();
      _activeRequestAbort = requestAbort;
      if (latestPersona.humanizedPacing) {
        final fullText = await _chatService.completeChat(
          provider: provider,
          messages: requestPayload,
          abortTrigger: requestAbort.future,
          onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
        );
        if (token != _generationToken || _disposed) return;

        final segments = PacingEngine.splitReply(fullText, enabled: true);
        if (segments.isEmpty) {
          _finishGeneration();
          return;
        }

        _pendingPacingSegments = List<String>.from(segments);
        _isPacingBubbles = segments.length > 1;
        _skipPacingCompleter = Completer<void>();
        _safeNotifyListeners();

        for (var i = 0; i < segments.length; i++) {
          if (token != _generationToken || _disposed) return;
          final delay = PacingEngine.computeTypingDelay(segments[i], index: i);
          if (!_skipPacingCompleter!.isCompleted) {
            await Future.any([
              Future<void>.delayed(delay),
              _skipPacingCompleter!.future,
            ]);
          }
          if (token != _generationToken || _disposed) return;

          if (_pendingPacingSegments.isNotEmpty) {
            _pendingPacingSegments.removeAt(0);
          }

          final bubble = ChatMessage(
            id: _uuid.v4(),
            personaId: persona.id,
            role: MessageRole.assistant,
            content: segments[i],
            createdAt: DateTime.now(),
            groupId: groupId,
          );
          await _store.insertMessage(bubble);
          if (token == _generationToken && _activePersonaId == persona.id) {
            _messages = [..._messages, bubble];
          }
          _safeNotifyListeners();
        }
        _finishGeneration();
      } else {
        final buffer = StringBuffer();
        final streamDone = Completer<void>();
        _streamDoneCompleter = streamDone;

        _streamSub = _chatService
            .streamChatCompletion(
              provider: provider,
              messages: requestPayload,
              abortTrigger: requestAbort.future,
              onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
            )
            .listen(
          (chunk) {
            if (token != _generationToken || _disposed) return;
            buffer.write(chunk);
            _pushStreamingContent(buffer.toString());
          },
          onError: (Object err) {
            if (!streamDone.isCompleted) streamDone.completeError(err);
          },
          onDone: () {
            if (!streamDone.isCompleted) streamDone.complete();
          },
          cancelOnError: true,
        );

        try {
          await streamDone.future;
        } finally {
          if (identical(_streamDoneCompleter, streamDone)) {
            _streamDoneCompleter = null;
          }
        }
        if (token != _generationToken || _disposed) return;

        final finalText = buffer.toString().trim();
        if (finalText.isNotEmpty) {
          final reply = ChatMessage(
            id: _uuid.v4(),
            personaId: persona.id,
            role: MessageRole.assistant,
            content: finalText,
            createdAt: DateTime.now(),
            groupId: groupId,
          );
          await _store.insertMessage(reply);
          if (_activePersonaId == persona.id) {
            _messages = [..._messages, reply];
          }
        }
        _finishGeneration();
      }
    }

    try {
      latestPersona = await _store.getPersona(persona.id) ?? persona;
      payload = await buildFreshPayload();
      if (token != _generationToken || _disposed) return;
      try {
        await executeRequest(payload);
      } catch (e) {
        if (token != _generationToken || _disposed) return;
        // Automatic emergency compaction & single retry on context-window overflow.
        if (ContextCompressor.isContextLengthExceededError(e) &&
            _streamingContent.isEmpty) {
          final outcome = await compressContextForPersona(
            persona.id,
            emergency: true,
            silent: true,
          );
          if (token != _generationToken || _disposed) return;
          if (outcome.didCompress) {
            payload = await buildFreshPayload();
            if (token != _generationToken || _disposed) return;
            await executeRequest(payload);
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      if (token != _generationToken || _disposed) return;
      // Increment turn counter and optionally trigger background compression/memory.
      await _recordTurnAndMaybeExtractMemory(persona.id, provider);
    } catch (e) {
      if (token != _generationToken || _disposed) return;
      final l10n = AppL10n.of(_language);
      final errorContent = switch (e) {
        ContextBudgetExceeded() =>
          l10n.contextBudgetExceeded(e.requiredTokens, e.inputBudget),
        ApiEndpointPolicyException() => l10n.apiEndpointError(e.security),
        _ when _payloadHasImagePart(payload) &&
            ChatImageStore.isVisionUnsupportedError(e) =>
          '${l10n.visionModelUnsupportedHint}\n\n${l10n.replyFailedPrefix(e)}',
        _ => l10n.replyFailedPrefix(e),
      };
      final errorBubble = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: errorContent,
        createdAt: DateTime.now(),
        groupId: groupId,
        isError: true,
      );
      await _store.insertMessage(errorBubble);
      if (_activePersonaId == persona.id) {
        _messages = [..._messages, errorBubble];
      }
      _finishGeneration();
    }
  }

  void _finishGeneration() {
    _streamSub = null;
    _streamDoneCompleter = null;
    _activeRequestAbort = null;
    _skipPacingCompleter = null;
    _generatingPersonaId = null;
    _generatingGroupId = null;
    _pendingPacingSegments = <String>[];
    _isGenerating = false;
    _isPacingBubbles = false;
    _resetStreamingContent();
    _safeNotifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Long-Term Memories
  // ---------------------------------------------------------------------------
  Future<bool> saveMemory(MemoryItem item, {MemoryItem? expected}) async {
    final bool changed;
    if (expected == null) {
      if (item.source != null) {
        final message = await _store.getMemoryOriginal(item);
        if (message == null || !message.isModelContextAllowed) return false;
      }
      await _store.upsertMemory(item);
      changed = true;
    } else {
      changed = await _store.editMemory(expected, item);
    }
    await _refreshMemories(item.personaId);
    return changed;
  }

  Future<void> _refreshMemories(String personaId) async {
    if (_disposed || personaId != _activePersonaId) return;
    final updated = await _store.getMemories(personaId);
    if (_disposed || personaId != _activePersonaId) return;
    _memories = updated;
    _safeNotifyListeners();
  }

  Future<void> _markMemoriesUsed(String personaId, List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await _store.recordMemoryUse(personaId, ids, clock());
      await _refreshMemories(personaId);
    } catch (_) {
      // Usage telemetry must not interfere with a reply already in progress.
    }
  }

  Future<void> toggleMemoryEnabled(MemoryItem item) async {
    await saveMemory(item.copyWith(enabled: !item.enabled), expected: item);
  }

  Future<ChatMessage?> getMemoryOriginal(MemoryItem item) =>
      _store.getMemoryOriginal(item);

  Future<bool> resolveMemoryConflict(
    MemoryItem proposed, MemoryItem? reviewedOld, {required bool accept}
  ) async {
    final changed = await _store.resolveMemoryConflict(
      proposed, reviewedOld, accept: accept,
    );
    await _refreshMemories(proposed.personaId);
    return changed;
  }

  Future<void> deleteMemory(String id) async {
    await _store.deleteMemory(id);
    _memories = _memories.where((m) => m.id != id).toList();
    _safeNotifyListeners();
  }

  Future<void> updateConversationSummary(String summary) async {
    final p = activePersona;
    if (p == null) return;
    final latest = await _store.getPersona(p.id) ?? p;
    final updated = latest.copyWith(
      conversationSummary: summary.trim(), rollingSummaryAt: DateTime.now(),
      rollingSummaryBarrier: ChatContextPolicy.newestBarrier(
          latest.modelContextBarrier, await _store.inferredModelContextBarrier(p.id)),
    );
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }
  }

  Future<int> extractMemoriesNow({bool silent = false}) async {
    final id = _activePersonaId;
    if (id == null) return 0;
    return extractMemoriesForPersona(id, silent: silent);
  }

  /// Extracts long-term memories and updates the rolling summary for a specific
  /// persona independently of whichever persona is currently active in the UI.
  Future<int> extractMemoriesForPersona(
    String personaId, {
    bool silent = false,
  }) async {
    if (_disposed || _extractingPersonaIds.contains(personaId)) return 0;

    Persona? persona;
    try {
      persona = await _store.getPersona(personaId);
    } catch (_) {
      if (!silent) rethrow;
      return 0;
    }
    if (persona == null || _disposed) return 0;

    final provider = resolveCompressionProviderFor(persona);
    if (provider == null) {
      if (!silent) {
        throw OpenAiApiException(AppL10n.of(_language).needApiForMemoryError);
      }
      return 0;
    }

    _extractingPersonaIds.add(personaId);
    _safeNotifyListeners();

    try {
      final startEpoch = _conversationEpochFor(personaId);
      final barrier = ChatContextPolicy.newestBarrier(persona.modelContextBarrier,
          await _store.inferredModelContextBarrier(personaId));
      final safePersona = ChatContextPolicy.persona(persona, const [], barrier);
      final existingMemories = await _store.getModelMemories(personaId,
          contextInvalidated: barrier != null);
      final recentMessages = await _store.getRecentMessageTurns(
        personaId,
        turnLimit: MemoryExtractor.recentTurnLimit,
        forModel: true,
      );
      final capturedTurns = persona.turnsSinceMemoryExtract;

      final result = await _memoryExtractor.extract(
        provider: provider,
        persona: safePersona,
        existingMemories: existingMemories,
        recentMessages: recentMessages,
      );

      if (_disposed || _conversationEpochFor(personaId) != startEpoch) {
        return 0;
      }

      // Verify the persona still exists before writing to avoid FK failures if
      // the user deleted it while extraction was in flight.
      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null ||
          _conversationEpochFor(personaId) != startEpoch) {
        return 0;
      }

      final inserted = await _store.insertExtractedMemories(
        personaId, result.newMemories,
      );

      if (result.parsed) {
        final remainingTurns =
            (latestPersona.turnsSinceMemoryExtract - capturedTurns)
                .clamp(0, 1 << 30);
        final proposedIds = result.newMemories.map((m) => m.id).toSet();
        final hasNewConflict = proposedIds.isNotEmpty &&
            (await _store.getMemories(personaId)).any(
              (m) => proposedIds.contains(m.id) && m.isPendingConflict,
            );
        final nextSummary = !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
            ? result.updatedSummary! : latestPersona.conversationSummary;
        final updatedPersona = latestPersona.copyWith(
          conversationSummary: nextSummary,
          rollingSummaryAt: !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
              ? DateTime.now() : latestPersona.rollingSummaryAt,
          rollingSummaryBarrier: !hasNewConflict && (result.updatedSummary?.isNotEmpty ?? false)
              ? barrier : latestPersona.rollingSummaryBarrier,
          turnsSinceMemoryExtract: remainingTurns,
        );
        await _store.upsertPersona(updatedPersona);
      }

      _personas = await _store.getPersonas();
      if (_activePersonaId == personaId) {
        _memories = await _store.getMemories(personaId);
      }
      return inserted;
    } catch (_) {
      if (!silent) rethrow;
      return 0;
    } finally {
      _extractingPersonaIds.remove(personaId);
      _safeNotifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Context Compression (Sliding-Window Compaction & Hierarchical Archiving)
  // ---------------------------------------------------------------------------
  Future<ContextCompressionOutcome> compressContextNow({
    bool silent = false,
  }) async {
    final id = _activePersonaId;
    if (id == null) {
      return const ContextCompressionOutcome(
        compressedTurns: 0,
        compressedMessages: 0,
      );
    }
    return compressContextForPersona(id, manual: true, silent: silent);
  }

  /// Compresses older uncompressed turns for [personaId] into a chronological
  /// [ContextSummaryChunk], advances the persona's compression watermark, and
  /// triggers level-2 archiving when chunk count exceeds the threshold.
  Future<ContextCompressionOutcome> compressContextForPersona(
    String personaId, {
    bool manual = false,
    bool emergency = false,
    bool silent = false,
  }) async {
    const emptyOutcome = ContextCompressionOutcome(
      compressedTurns: 0,
      compressedMessages: 0,
    );
    if (_disposed || _compressingPersonaIds.contains(personaId)) {
      return emptyOutcome;
    }

    Persona? persona;
    try {
      persona = await _store.getPersona(personaId);
    } catch (_) {
      if (!silent) rethrow;
      return emptyOutcome;
    }
    if (persona == null || _disposed) return emptyOutcome;

    final chatProvider = resolveProviderFor(persona);
    final compressProvider = resolveCompressionProviderFor(persona);
    if (compressProvider == null) {
      if (!silent) {
        throw OpenAiApiException(AppL10n.of(_language).needApiForMemoryError);
      }
      return emptyOutcome;
    }

    _compressingPersonaIds.add(personaId);
    _safeNotifyListeners();

    try {
      final startEpoch = _conversationEpochFor(personaId);
      final allMessages = await _store.getMessages(personaId);
      final barrier = ChatContextPolicy.barrier(persona, allMessages);
      final existingSummaries = ChatContextPolicy.summaries(
          await _store.getContextSummaries(personaId), barrier);
      final existingMemories = await _store.getModelMemories(personaId,
          contextInvalidated: barrier != null);
      final safePersona = ChatContextPolicy.persona(persona, existingSummaries, barrier);
      final uncompressed = PromptBuilder.sliceUncompressedHistory(
        allMessages,
        safePersona,
      );
      final turns = PromptBuilder.mergeIntoLogicalTurns(
        uncompressed,
        humanizedPacing: persona.humanizedPacing,
      );

      final minRequiredTurns = emergency ? 4 : (manual ? 6 : 16);
      if (turns.length < minRequiredTurns) {
        return emptyOutcome;
      }

      // Compute how many recent turns remain hot (uncompressed).
      final int keepHotTurns;
      if (emergency) {
        keepHotTurns = math.min(6, math.max(2, turns.length ~/ 3));
      } else if (manual) {
        keepHotTurns = math.min(12, math.max(2, turns.length ~/ 3));
      } else {
        final msgLimit = chatProvider?.contextMessageLimit ??
            ApiProviderConfig.defaultContextMessageLimit;
        keepHotTurns = msgLimit > 0
            ? (msgLimit * 0.65).round().clamp(10, 120)
            : math.min(24, math.max(10, turns.length ~/ 2));
      }

      final availableToCompress = turns.length - keepHotTurns;
      if (availableToCompress < (emergency ? 2 : 4)) {
        return emptyOutcome;
      }

      final batchTurnCount = math.min(
        availableToCompress,
        maxTurnsPerCompressionBatch,
      );
      final batchTurns = turns.sublist(0, batchTurnCount);
      final batchMessages = <ChatMessage>[
        for (final t in batchTurns) ...t.messages,
      ];
      if (batchMessages.isEmpty) return emptyOutcome;

      final result = await _contextCompressor.compressBatch(
        provider: compressProvider,
        persona: safePersona,
        messagesToCompress: batchMessages,
        existingSummaries: existingSummaries,
        existingMemories: existingMemories,
        extractMemories: _autoMemoryEnabled && !emergency,
      );

      if (_disposed || _conversationEpochFor(personaId) != startEpoch) {
        return emptyOutcome;
      }
      final summaryText = result.summary.trim();
      if (summaryText.isEmpty) return emptyOutcome;

      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null ||
          _conversationEpochFor(personaId) != startEpoch) {
        return emptyOutcome;
      }

      final lastIndex = batchMessages.indexWhere(
        (message) => message.id == result.coveredThroughMessageId,
      );
      if (lastIndex < 0) return emptyOutcome;
      final compressedBatch = batchMessages.sublist(0, lastIndex + 1);
      final firstMsg = compressedBatch.first;
      final lastMsg = compressedBatch.last;
      final chunk = ContextSummaryChunk(
        id: _uuid.v4(),
        personaId: personaId,
        summary: summaryText,
        fromMessageId: firstMsg.id,
        toMessageId: lastMsg.id,
        fromCreatedAt: firstMsg.createdAt,
        toCreatedAt: lastMsg.createdAt,
        messageCount: compressedBatch.length,
        estimatedTokens: TokenEstimator.estimateText(summaryText),
        level: 0,
        createdAt: DateTime.now(),
        modelContextBarrier: barrier,
      );
      await _store.upsertContextSummary(chunk);

      final inserted = await _store.insertExtractedMemories(
        personaId, result.newMemories,
      );

      final updatedPersona = latestPersona.copyWith(
        compressedUntilMessageId: lastMsg.id,
        compressedUntilTime: lastMsg.createdAt,
        turnsSinceMemoryExtract:
            inserted > 0 ? 0 : latestPersona.turnsSinceMemoryExtract,
      );
      await _store.upsertPersona(updatedPersona);

      // Level-2 hierarchical archive merge when summary chunks pile up.
      var archived = false;
      final freshChunks = ChatContextPolicy.summaries(
          await _store.getContextSummaries(personaId), barrier);
      if (freshChunks.length > maxSummaryChunksBeforeArchive &&
          !_disposed &&
          _conversationEpochFor(personaId) == startEpoch) {
        try {
          final oldest = freshChunks.take(archiveMergeBatchSize).toList();
          final merged = await _contextCompressor.archiveChunks(
            provider: compressProvider,
            persona: updatedPersona.copyWith(modelContextBarrier: barrier),
            chunksToMerge: oldest,
          );
          if (!_disposed && _conversationEpochFor(personaId) == startEpoch) {
            await _store.replaceContextSummaries(
              deleteIds: oldest.map((e) => e.id).toList(),
              mergedChunk: merged,
            );
            archived = true;
          }
        } catch (_) {
          // Archiving is opportunistic; keep newly created chunk intact if it fails.
        }
      }

      _personas = await _store.getPersonas();
      if (_activePersonaId == personaId) {
        _contextSummaries = await _store.getContextSummaries(personaId);
        if (inserted > 0) {
          _memories = await _store.getMemories(personaId);
        }
      }

      return ContextCompressionOutcome(
        compressedTurns: PromptBuilder.mergeIntoLogicalTurns(
          compressedBatch, humanizedPacing: persona.humanizedPacing,
        ).length,
        compressedMessages: compressedBatch.length,
        newMemoriesCount: inserted,
        archivedOldChunks: archived,
      );
    } catch (_) {
      if (!silent) rethrow;
      return emptyOutcome;
    } finally {
      _compressingPersonaIds.remove(personaId);
      _safeNotifyListeners();
    }
  }

  Future<void> updateContextSummaryChunk(ContextSummaryChunk chunk) async {
    final trimmed = chunk.summary.trim();
    if (trimmed.isEmpty) return;
    final updated = chunk.copyWith(
      summary: trimmed,
      estimatedTokens: TokenEstimator.estimateText(trimmed),
    );
    await _store.upsertContextSummary(updated);
    if (chunk.personaId == _activePersonaId) {
      _contextSummaries = await _store.getContextSummaries(chunk.personaId);
      _safeNotifyListeners();
    }
  }

  Future<void> deleteContextSummaryChunk(String chunkId) async {
    final personaId = _activePersonaId;
    if (personaId == null) return;
    await _store.deleteContextSummary(chunkId);
    final remaining = await _store.getContextSummaries(personaId);
    final latestPersona = await _store.getPersona(personaId);
    if (latestPersona != null) {
      if (remaining.isEmpty) {
        await _store.upsertPersona(
          latestPersona.copyWith(clearCompressionWatermark: true),
        );
      } else {
        final tail = remaining.last;
        await _store.upsertPersona(
          latestPersona.copyWith(
            compressedUntilMessageId: tail.toMessageId,
            compressedUntilTime: tail.toCreatedAt,
          ),
        );
      }
      _personas = await _store.getPersonas();
    }
    if (_activePersonaId == personaId) {
      _contextSummaries = remaining;
    }
    _safeNotifyListeners();
  }

  Future<void> resetContextCompression() async {
    final persona = activePersona;
    if (persona == null) return;
    _bumpConversationEpoch(persona.id);
    await _store.clearContextSummaries(persona.id);
    final latest = await _store.getPersona(persona.id) ?? persona;
    await _store.upsertPersona(latest.copyWith(clearCompressionWatermark: true));
    _personas = await _store.getPersonas();
    if (_activePersonaId == persona.id) {
      _contextSummaries = [];
    }
    _safeNotifyListeners();
  }

  Future<bool> _shouldAutoCompress(
    Persona persona,
    ApiProviderConfig provider,
  ) async {
    if (!_autoCompressEnabled || _compressingPersonaIds.contains(persona.id)) {
      return false;
    }
    final allMessages = await _store.getMessages(persona.id);
    final summaries = await _store.getContextSummaries(persona.id);
    final memories = await _store.getMemories(persona.id);

    final usage = PromptBuilder.inspectContextUsage(
      persona: persona,
      memories: memories,
      history: allMessages,
      contextLimit: provider.contextMessageLimit,
      contextSummaries: summaries,
      contextTokenLimit: provider.contextTokenLimit,
      maxOutputTokens: provider.maxTokens,
    );

    if (usage.rawTurnCount < 16) return false;

    // Trigger when raw turns exceed the turn limit + buffer, or token budget
    // reaches 80%, or turns are already being clipped.
    if (usage.droppedTurnCount > 0) return true;
    if (provider.contextTokenLimit > 0 && usage.usageRatio >= 0.80) {
      return true;
    }
    if (provider.contextMessageLimit > 0) {
      final keepHot =
          (provider.contextMessageLimit * 0.65).round().clamp(10, 120);
      final triggerAt = math.max(provider.contextMessageLimit, keepHot + 12);
      if (usage.rawTurnCount >= triggerAt) return true;
    }
    return false;
  }

  Future<void> _maybeExtractMemoryOnLeave(String personaId) async {
    if (_disposed ||
        !_autoMemoryEnabled ||
        _extractingPersonaIds.contains(personaId)) {
      return;
    }
    try {
      final persona = await _store.getPersona(personaId);
      if (_disposed || persona == null || persona.turnsSinceMemoryExtract <= 0) {
        return;
      }
      if (resolveCompressionProviderFor(persona) == null) return;
      await extractMemoriesForPersona(personaId, silent: true);
    } catch (_) {
      // Silent background extraction should never surface uncaught errors.
    }
  }

  Future<void> _recordTurnAndMaybeExtractMemory(
    String personaId,
    ApiProviderConfig provider,
  ) async {
    final current = await _store.getPersona(personaId);
    if (current == null) return;

    final nextTurns = current.turnsSinceMemoryExtract + 1;
    final updated = current.copyWith(
      turnsSinceMemoryExtract: nextTurns,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    if (await _shouldAutoCompress(updated, provider)) {
      unawaited(compressContextForPersona(personaId, silent: true));
      return;
    }

    if (_autoMemoryEnabled &&
        nextTurns >= _autoMemoryInterval &&
        !_extractingPersonaIds.contains(personaId)) {
      unawaited(extractMemoriesForPersona(personaId, silent: true));
    }
  }

  // ---------------------------------------------------------------------------
  // External IM Channels (QQ Official Bot / OneBot v11 / future WeChat)
  // ---------------------------------------------------------------------------
  Future<void> saveImChannel(ImChannelBinding binding) async {
    _imManager.clearChannelError(binding.id);
    var toSave = binding;
    final existingIdx = _imChannels.indexWhere((c) => c.id == binding.id);
    if (existingIdx >= 0) {
      final existing = _imChannels[existingIdx];
      if (existing.type == binding.type) {
        toSave = binding.copyWith(
          lastSenderId: binding.lastSenderId.trim().isNotEmpty
              ? binding.lastSenderId
              : existing.lastSenderId,
          lastContextToken: binding.lastContextToken.trim().isNotEmpty
              ? binding.lastContextToken
              : existing.lastContextToken,
        );
      }
    }
    await _store.upsertImChannel(toSave);
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  Future<void> toggleImChannelEnabled(String channelId, bool enabled) async {
    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0) return;
    _imManager.clearChannelError(channelId);
    final updated = _imChannels[idx].copyWith(
      enabled: enabled,
      updatedAt: DateTime.now(),
    );
    await saveImChannel(updated);
  }

  Future<void> _handleImChannelAutoDisabled(
    String channelId,
    String? reason,
  ) async {
    if (_disposed) return;
    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0 || !_imChannels[idx].enabled) return;
    final updated = _imChannels[idx].copyWith(
      enabled: false,
      updatedAt: DateTime.now(),
    );
    await _store.upsertImChannel(updated);
    if (_disposed) return;
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  Future<void> deleteImChannel(String channelId) async {
    _cancelImDebouncesWhere((entry) => entry.binding.id == channelId);
    await _store.deleteImChannel(channelId);
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
  }

  void _cancelImDebouncesWhere(bool Function(_PendingImDebounce entry) test) {
    final toRemove = <String>[];
    for (final entry in _pendingImDebounces.entries) {
      if (test(entry.value)) {
        entry.value.timer.cancel();
        toRemove.add(entry.key);
      }
    }
    for (final key in toRemove) {
      _pendingImDebounces.remove(key);
    }
  }

  Future<void> _enqueueImReply(
    String personaId,
    Future<void> Function() task,
  ) {
    final prev = _imReplyQueues[personaId] ?? Future<void>.value();
    late final Future<void> next;
    next = prev.then((_) async {
      if (_disposed) return;
      try {
        await task();
      } catch (_) {
        // Errors are already surfaced safely inside _processIncomingImReply.
      }
    }).whenComplete(() {
      if (identical(_imReplyQueues[personaId], next)) {
        _imReplyQueues.remove(personaId);
      }
    });
    _imReplyQueues[personaId] = next;
    return next;
  }

  Future<ImConnectionTestResult> testImChannelConnection(
    ImChannelBinding binding,
  ) {
    return _imManager.testConnection(binding);
  }

  Future<void> _handleIncomingImMessage(
    ImChannelBinding binding,
    ImChannelAdapter adapter,
    ImInboundMessage message,
  ) async {
    if (_disposed) return;
    final text = message.text.trim();
    if (text.isEmpty && !message.hasImages) return;

    final persona = await _store.getPersona(message.personaId);
    if (persona == null || _disposed) return;

    final storedImagePaths = <String>[];
    if (message.hasImages) {
      for (final url
          in message.imageUrls.take(ChatImageStore.maxImagesPerMessage)) {
        final bytes = await _downloadRemoteImageSafely(url);
        if (bytes == null || bytes.isEmpty || _disposed) continue;
        try {
          final stored = await _imageStore.saveImageBytes(
            personaId: persona.id,
            bytes: bytes,
            originalFileName: Uri.tryParse(url)?.pathSegments.lastOrNull,
          );
          storedImagePaths.add(stored);
        } catch (_) {
          // Skip unsupported or corrupt external images without failing chat.
        }
      }
    }
    if (text.isEmpty && storedImagePaths.isEmpty) return;

    // If the user is actively chatting with this exact persona inside the app,
    // flush any in-progress local reply first so turns remain strictly ordered.
    if (_generatingPersonaId == persona.id &&
        (_isGenerating || _isPacingBubbles)) {
      await _flushAndStopGeneration(savePartial: true, recordTurn: true);
    }

    final sourceTag = message.channelType.messageSource;
    final userMsg = ChatMessage(
      id: _uuid.v4(),
      personaId: persona.id,
      role: MessageRole.user,
      content: text,
      imagePaths: storedImagePaths,
      createdAt: message.receivedAt,
      source: sourceTag,
    );
    await _store.insertMessage(userMsg);
    if (_activePersonaId == persona.id) {
      _messages = [..._messages, userMsg];
    }

    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    final touchedPersona = latestPersona.copyWith(updatedAt: DateTime.now());
    await _store.upsertPersona(touchedPersona);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
    if (cloudSyncSchedulerEnabled) {
      _cloudSync.scheduleAutoSyncAfterTurn();
    }

    // Persist the latest private chat sender & context token so proactive
    // outreach can deliver to this IM conversation even after app restarts.
    if (!message.target.isGroup) {
      await _recordLatestImTarget(
        channelId: binding.id,
        senderId: message.target.senderId,
        contextToken: message.target.contextToken,
      );
    }

    if (_messageDebounceEnabled) {
      final key =
          '${binding.id}|${message.target.senderId}|${message.target.groupId ?? ''}';
      _pendingImDebounces.remove(key)?.timer.cancel();
      final timer = Timer(
        _effectiveDebounceDelay,
        () {
          final pending = _pendingImDebounces.remove(key);
          if (pending == null || _disposed) return;
          unawaited(
            _enqueueImReply(
              pending.binding.personaId,
              () => _processIncomingImReply(
                binding: pending.binding,
                adapter: pending.adapter,
                message: pending.message,
              ),
            ),
          );
        },
      );
      _pendingImDebounces[key] = _PendingImDebounce(
        binding: binding,
        adapter: adapter,
        message: message,
        timer: timer,
      );
      return;
    }

    await _enqueueImReply(
      binding.personaId,
      () => _processIncomingImReply(
        binding: binding,
        adapter: adapter,
        message: message,
      ),
    );
  }

  Future<void> _processIncomingImReply({
    required ImChannelBinding binding,
    required ImChannelAdapter adapter,
    required ImInboundMessage message,
  }) async {
    if (_disposed) return;
    final persona = await _store.getPersona(message.personaId);
    if (persona == null || _disposed) return;
    final sourceTag = message.channelType.messageSource;
    final touchedPersona = persona;

    final provider = resolveProviderFor(touchedPersona);
    if (provider == null) {
      final errText = AppL10n.of(_language).noApiRuntimeError;
      final errMsg = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: errText,
        createdAt: DateTime.now(),
        isError: true,
        source: sourceTag,
      );
      await _store.insertMessage(errMsg);
      if (_activePersonaId == persona.id) {
        _messages = [..._messages, errMsg];
      }
      _safeNotifyListeners();
      try {
        await _imManager.sendThrottledSegment(
          binding: binding,
          adapter: adapter,
          target: message.target,
          text: errText,
          sequence: 1,
        );
      } catch (_) {}
      return;
    }

    var selectedMemoryIds = const <String>[];
    Future<List<Map<String, dynamic>>> buildFreshPayload() async {
      final freshPersona = await _store.getPersona(persona.id) ?? touchedPersona;
      final freshMemories = await _store.getMemories(persona.id);
      final freshHistory = await _store.getMessages(persona.id);
      final freshSummaries = await _store.getContextSummaries(persona.id);
      if (_activePersonaId == persona.id) {
        _memories = freshMemories;
        _contextSummaries = freshSummaries;
      }
      return PromptBuilder.buildRequestMessagesAsync(
        persona: freshPersona,
        memories: freshMemories,
        history: freshHistory,
        contextLimit: provider.contextMessageLimit,
        contextSummaries: freshSummaries,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
        imageDataUrlResolver: _imageStore.encodeAsDataUrl,
        onMemoriesSelected: (ids) => selectedMemoryIds = ids,
      );
    }

    final groupId = _uuid.v4();
    final epoch = _conversationEpochFor(persona.id);
    bool contextChanged() => _disposed || _conversationEpochFor(persona.id) != epoch;
    unawaited(adapter.sendTyping(message.target, isTyping: true));
    try {
      var payload = await buildFreshPayload();
      if (contextChanged()) return;

      String fullText;
      try {
        fullText = await _chatService.completeChat(
          provider: provider,
          messages: payload,
          onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
        );
      } catch (e) {
        if (_disposed) return;
        if (ContextCompressor.isContextLengthExceededError(e)) {
          final outcome = await compressContextForPersona(
            persona.id,
            emergency: true,
            silent: true,
          );
          if (_disposed) return;
          if (outcome.didCompress) {
            payload = await buildFreshPayload();
            if (contextChanged()) return;
            fullText = await _chatService.completeChat(
              provider: provider,
              messages: payload,
              onAccepted: () => _markMemoriesUsed(persona.id, selectedMemoryIds),
            );
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      if (contextChanged()) return;
      final freshPersona = await _store.getPersona(persona.id) ?? touchedPersona;
      if (contextChanged()) return;
      final segments = ImPacingScheduler.planSegments(
        fullText,
        personaHumanizedPacing: freshPersona.humanizedPacing,
        binding: binding,
      );
      if (segments.isEmpty) return;

      for (var i = 0; i < segments.length; i++) {
        if (contextChanged()) return;
        final seg = segments[i];
        if (i > 0) {
          unawaited(adapter.sendTyping(message.target, isTyping: true));
        }
        await _imManager.sendThrottledSegment(
          binding: binding,
          adapter: adapter,
          target: message.target,
          text: seg.text,
          sequence: seg.sequence,
          plannedDelay: seg.delay,
        );

        final bubble = ChatMessage(
          id: _uuid.v4(),
          personaId: persona.id,
          role: MessageRole.assistant,
          content: seg.text,
          createdAt: DateTime.now(),
          groupId: groupId,
          source: sourceTag,
        );
        await _store.insertMessage(bubble);
        if (_activePersonaId == persona.id) {
          _messages = [..._messages, bubble];
        }
        _safeNotifyListeners();
      }

      await _recordTurnAndMaybeExtractMemory(persona.id, provider);
    } catch (e) {
      if (_disposed) return;
      final safeErr = ImSecretSanitizer.redact(
        e,
        secrets: [binding.secret, provider.apiKey],
      );
      final errorBubble = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: e is ContextBudgetExceeded
            ? AppL10n.of(_language).contextBudgetExceeded(e.requiredTokens, e.inputBudget)
            : AppL10n.of(_language).replyFailedPrefix(safeErr),
        createdAt: DateTime.now(),
        groupId: groupId,
        isError: true,
        source: sourceTag,
      );
      await _store.insertMessage(errorBubble);
      if (_activePersonaId == persona.id) {
        _messages = [..._messages, errorBubble];
      }
      _safeNotifyListeners();
    } finally {
      unawaited(adapter.sendTyping(message.target, isTyping: false));
    }
  }

  bool _payloadHasImagePart(List<Map<String, dynamic>> payload) {
    for (final msg in payload) {
      final content = msg['content'];
      if (content is List) {
        for (final part in content) {
          if (part is Map && part['type'] == 'image_url') return true;
        }
      }
    }
    return false;
  }

  Future<Uint8List?> _downloadRemoteImageSafely(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasAuthority) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') return null;

    if (remoteImageDownloader != null) {
      try {
        final data = await remoteImageDownloader!(url);
        if (data != null &&
            data.isNotEmpty &&
            data.length <= ChatImageStore.maxRawFileBytes) {
          return data;
        }
      } catch (_) {}
      return null;
    }

    final client = http.Client();
    try {
      final resp = await client.get(uri).timeout(const Duration(seconds: 15));
      if (resp.statusCode >= 200 &&
          resp.statusCode < 300 &&
          resp.bodyBytes.isNotEmpty &&
          resp.bodyBytes.length <= ChatImageStore.maxRawFileBytes) {
        return resp.bodyBytes;
      }
    } catch (_) {
      // Ignore failed external media downloads without breaking chat.
    } finally {
      client.close();
    }
    return null;
  }

  Future<void> _recordLatestImTarget({
    required String channelId,
    required String senderId,
    String? contextToken,
  }) async {
    final cleanSender = senderId.trim();
    final cleanToken = (contextToken ?? '').trim();
    if (cleanSender.isEmpty && cleanToken.isEmpty) return;

    final idx = _imChannels.indexWhere((c) => c.id == channelId);
    if (idx < 0) return;
    final current = _imChannels[idx];
    final nextSender =
        cleanSender.isNotEmpty ? cleanSender : current.lastSenderId;
    final nextToken =
        cleanToken.isNotEmpty ? cleanToken : current.lastContextToken;
    if (nextSender == current.lastSenderId &&
        nextToken == current.lastContextToken) {
      return;
    }

    final updated = current.copyWith(
      lastSenderId: nextSender,
      lastContextToken: nextToken,
    );
    await _store.upsertImChannel(updated);
    if (_disposed) return;
    _imChannels = [
      for (final c in _imChannels) c.id == channelId ? updated : c,
    ];
  }

  // ---------------------------------------------------------------------------
  // Proactive Check-ins & Commitment Reminders (Local Scheduler)
  // ---------------------------------------------------------------------------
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

  /// Evaluates all opted-in personas and triggers gentle proactive check-ins
  /// for those due outside quiet hours. Returns how many check-ins were sent.
  Future<int> runProactiveCheckCycle({DateTime? now}) async {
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

  /// Generates and delivers a single gentle proactive check-in for [personaId].
  ///
  /// When [manual] is `true` (user tapped "Send a check-in now"), quiet hours
  /// and idle cooldown checks are bypassed and errors are rethrown for UI toast.
  Future<ProactiveCheckinOutcome> triggerProactiveCheckin(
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

  // ---------------------------------------------------------------------------
  // Cloud Sync (OneDrive & WebDAV)
  // ---------------------------------------------------------------------------
  Future<void> _handleCloudSyncAppliedLocally() async {
    if (_disposed) return;
    await _reloadAll();
    _safeNotifyListeners();
  }

  Future<void> setCloudSyncBackend(CloudSyncBackend backend) {
    return _cloudSync.updateBackend(backend);
  }

  Future<void> setCloudSyncOptions({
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

  Future<void> saveWebDavSyncConfig({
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

  Future<void> saveOneDriveCustomClientId(String clientId) {
    return _cloudSync.saveOneDriveCustomClientId(clientId);
  }

  Future<void> saveCloudE2eeSettings({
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

  Future<CloudAccountInfo> signInOneDriveWithBrowser({
    String? customClientId,
  }) {
    return _cloudSync.signInOneDriveWithBrowser(
      customClientId: customClientId,
    );
  }

  Future<OneDriveDeviceCodeSession> startOneDriveDeviceCodeSignIn({
    String? customClientId,
  }) {
    return _cloudSync.startOneDriveDeviceCodeSignIn(
      customClientId: customClientId,
    );
  }

  Future<CloudAccountInfo> completeOneDriveDeviceCodeSignIn(
    OneDriveDeviceCodeSession session,
  ) {
    return _cloudSync.completeOneDriveDeviceCodeSignIn(session);
  }

  void cancelOneDriveSignIn() {
    _cloudSync.cancelOneDriveSignIn();
  }

  Future<void> signOutOneDrive() {
    return _cloudSync.signOutOneDrive();
  }

  Future<CloudAccountInfo> testCloudSyncConnection({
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

  Future<CloudSyncOutcome> syncCloudNow({
    bool silent = false,
    bool forcePush = false,
  }) {
    return _cloudSync.syncNow(silent: silent, forcePush: forcePush);
  }

  Future<List<CloudHistoryEntry>> listCloudSyncHistory() {
    return _cloudSync.listHistory();
  }

  Future<CloudSyncOutcome> restoreCloudHistorySnapshot(
    String historyRelativePath,
  ) async {
    _cancelInAppDebounce();
    _cancelImDebouncesWhere((_) => true);
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    return _cloudSync.restoreHistorySnapshot(historyRelativePath);
  }

  // ---------------------------------------------------------------------------
  // Backup Import / Export
  // ---------------------------------------------------------------------------
  Future<BackupBundle> buildBackup({bool includeProviders = false}) {
    return _store.exportBackup(includeProviders: includeProviders);
  }

  Future<ImportResult> restoreBackup(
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
