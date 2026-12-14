import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/backup_bundle.dart';
import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/im_channel_binding.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import '../data/repositories/local_store.dart';
import '../services/app_update_service.dart';
import '../services/context_compressor.dart';
import '../services/desktop_window_service.dart';
import '../services/im/im_channel_adapter.dart';
import '../services/im/im_channel_manager.dart';
import '../services/im/im_pacing_scheduler.dart';
import '../services/memory_extractor.dart';
import '../services/openai_chat_service.dart';
import '../services/pacing_engine.dart';
import '../services/prompt_builder.dart';
import '../services/token_estimator.dart';
import 'app_info.dart';
import 'app_l10n.dart';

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

class AppState extends ChangeNotifier {
  AppState({
    required this._store,
    required this._chatService,
    ImChannelManager? imChannelManager,
    AppUpdateService? updateService,
    Future<AppVersionInfo> Function()? versionLoader,
    this.autoUpdateCheckEnabled = false,
    this.updateCheckInterval = defaultUpdateCheckInterval,
  })  : _memoryExtractor = MemoryExtractor(_chatService),
        _contextCompressor = ContextCompressor(_chatService),
        _imManager = imChannelManager ?? ImChannelManager(),
        _updateService = updateService ?? AppUpdateService(),
        _ownsUpdateService = updateService == null,
        _versionLoader = versionLoader ?? AppInfo.loadVersion {
    _imManager.onInboundMessage = _handleIncomingImMessage;
    _imManager.onStatusChanged = _safeNotifyListeners;
    _imManager.onChannelAutoDisabled = _handleImChannelAutoDisabled;
  }

  final LocalStore _store;
  final OpenAiChatService _chatService;
  final MemoryExtractor _memoryExtractor;
  final ContextCompressor _contextCompressor;
  final ImChannelManager _imManager;
  final AppUpdateService _updateService;
  final bool _ownsUpdateService;
  final Future<AppVersionInfo> Function() _versionLoader;
  final bool autoUpdateCheckEnabled;
  final Duration updateCheckInterval;
  final _uuid = const Uuid();

  static const _prefThemeMode = 'theme_mode';
  static const _prefLanguage = 'app_language';
  static const _prefDefaultProviderId = 'default_provider_id';
  static const _prefActivePersonaId = 'active_persona_id';
  static const _prefAutoMemoryEnabled = 'auto_memory_enabled';
  static const _prefAutoMemoryInterval = 'auto_memory_interval';
  static const _prefAutoCompressEnabled = 'auto_compress_enabled';
  static const _prefCompressProviderId = 'compress_provider_id';
  static const _prefMinimizeToTrayOnClose = 'minimize_to_tray_on_close';
  static const _prefMigratedDefaultDaFeiYu = 'migrated_default_dafeiyu_v1';

  static const int defaultAutoMemoryInterval = 6;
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

  List<ApiProviderConfig> _providers = [];
  String? _defaultProviderId;

  List<Persona> _personas = [];
  String? _activePersonaId;

  List<ChatMessage> _messages = [];
  List<MemoryItem> _memories = [];
  List<ContextSummaryChunk> _contextSummaries = [];
  List<ImChannelBinding> _imChannels = [];

  // Active reply state
  bool _isGenerating = false;
  bool _isPacingBubbles = false;
  String _streamingContent = '';
  final Set<String> _extractingPersonaIds = <String>{};
  final Set<String> _compressingPersonaIds = <String>{};

  int _personaLoadSeq = 0;
  int _generationToken = 0;
  String? _generatingPersonaId;
  String? _generatingGroupId;
  List<String> _pendingPacingSegments = <String>[];
  StreamSubscription<String>? _streamSub;
  Completer<void>? _skipPacingCompleter;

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
  ContextUsageSnapshot? get activeContextUsage {
    final persona = activePersona;
    if (persona == null) return null;
    final provider = resolveProviderFor(persona);
    return PromptBuilder.inspectContextUsage(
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
    );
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
    _defaultProviderId = prefs.getString(_prefDefaultProviderId);
    _activePersonaId = prefs.getString(_prefActivePersonaId);
    _autoMemoryEnabled = prefs.getBool(_prefAutoMemoryEnabled) ?? true;
    _autoMemoryInterval =
        (prefs.getInt(_prefAutoMemoryInterval) ?? defaultAutoMemoryInterval)
            .clamp(2, 50);
    _autoCompressEnabled = prefs.getBool(_prefAutoCompressEnabled) ?? true;
    _compressProviderId = prefs.getString(_prefCompressProviderId);
    _minimizeToTrayOnClose = prefs.getBool(_prefMinimizeToTrayOnClose) ?? true;
    unawaited(_syncDesktopTray());

    await _reloadAll();
    _initialized = true;
    _safeNotifyListeners();

    if (autoUpdateCheckEnabled) {
      _startAutoUpdateChecks();
    } else {
      unawaited(ensureAppVersionLoaded());
    }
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
    final msgs = await _store.getMessages(id);
    final mems = await _store.getMemories(id);
    final chunks = await _store.getContextSummaries(id);
    if (_disposed || seq != _personaLoadSeq || _activePersonaId != id) {
      return;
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
    notifyListeners();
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
    notifyListeners();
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

  // ---------------------------------------------------------------------------
  // API Providers
  // ---------------------------------------------------------------------------
  Future<void> saveProvider(ApiProviderConfig provider) async {
    await _store.upsertProvider(provider);
    _providers = await _store.getProviders();
    if (_defaultProviderId == null || _providers.length == 1) {
      await setDefaultProvider(provider.id);
    } else {
      notifyListeners();
    }
  }

  Future<void> setDefaultProvider(String id) async {
    _defaultProviderId = id;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefDefaultProviderId, id);
  }

  Future<void> deleteProvider(String id) async {
    await _store.deleteProvider(id);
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
    notifyListeners();
  }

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

    // Persist any already-generated bubbles or streamed partial text before
    // leaving the current persona so nothing is lost on switch.
    await _flushAndStopGeneration(savePartial: true, recordTurn: true);

    _activePersonaId = personaId;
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
    var toSave = persona;
    if (!isNew) {
      final latest = await _store.getPersona(persona.id);
      if (latest != null) {
        toSave = persona.copyWith(
          conversationSummary: latest.conversationSummary,
          turnsSinceMemoryExtract: latest.turnsSinceMemoryExtract,
          compressedUntilMessageId: latest.compressedUntilMessageId,
          compressedUntilTime: latest.compressedUntilTime,
        );
      }
    }
    await _store.upsertPersona(toSave);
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
  }

  Future<void> deletePersona(String personaId) async {
    if (_activePersonaId == personaId) {
      await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    }
    await _store.deletePersona(personaId);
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
  Future<void> sendMessage(String rawText) async {
    final text = rawText.trim();
    final persona = activePersona;
    if (text.isEmpty || persona == null) return;

    // If previous bubbles are still pacing in or streaming, flush already
    // received text cleanly into SQLite before appending the new user turn.
    if (_isPacingBubbles || _isGenerating) {
      await _flushAndStopGeneration(savePartial: true, recordTurn: true);
    }

    final userMsg = ChatMessage(
      id: _uuid.v4(),
      personaId: persona.id,
      role: MessageRole.user,
      content: text,
      createdAt: DateTime.now(),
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

    await _generateAssistantReply(touchedPersona);
  }

  Future<void> regenerateLastReply() async {
    final persona = activePersona;
    if (persona == null || _messages.isEmpty || _isGenerating) return;

    // Remove trailing assistant messages belonging to the last turn.
    final lastMsg = _messages.last;
    if (lastMsg.role == MessageRole.assistant) {
      if (lastMsg.groupId != null) {
        await _store.deleteMessageGroup(persona.id, lastMsg.groupId!);
      } else {
        await _store.deleteMessage(lastMsg.id);
      }
      _messages = await _store.getMessages(persona.id);
      _safeNotifyListeners();
    }

    if (_messages.isEmpty || _messages.last.role != MessageRole.user) return;
    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    await _generateAssistantReply(latestPersona);
  }

  Future<void> deleteMessage(ChatMessage message) async {
    await _store.deleteMessage(message.id);
    _messages = _messages.where((m) => m.id != message.id).toList();
    _safeNotifyListeners();
  }

  Future<void> clearCurrentConversation() async {
    final persona = activePersona;
    if (persona == null) return;
    await _flushAndStopGeneration(savePartial: false, recordTurn: false);
    await _store.clearMessages(persona.id);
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
    _messages = await _store.getMessages(latest.id);
    _contextSummaries = [];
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
    _streamSub?.cancel();
    _streamSub = null;
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
    _skipPacingCompleter = null;
    _generatingPersonaId = null;
    _generatingGroupId = null;
    _pendingPacingSegments = <String>[];
    _isGenerating = false;
    _isPacingBubbles = false;
    _streamingContent = '';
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
    final provider = resolveCompressionProviderFor(persona);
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
    _streamingContent = '';
    _safeNotifyListeners();

    // Always read the freshest persona summary, memories, compressed chunks,
    // and history from SQLite so context stays 100% consistent across persona
    // switches and background tasks.
    Future<List<Map<String, String>>> buildFreshPayload() async {
      final freshPersona = await _store.getPersona(persona.id) ?? persona;
      final freshMemories = await _store.getMemories(persona.id);
      final freshHistory = await _store.getMessages(persona.id);
      final freshSummaries = await _store.getContextSummaries(persona.id);
      if (_activePersonaId == persona.id) {
        _memories = freshMemories;
        _contextSummaries = freshSummaries;
      }
      return PromptBuilder.buildRequestMessages(
        persona: freshPersona,
        memories: freshMemories,
        history: freshHistory,
        contextLimit: provider.contextMessageLimit,
        contextSummaries: freshSummaries,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
      );
    }

    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    var payload = await buildFreshPayload();
    if (token != _generationToken || _disposed) return;

    Future<void> executeRequest(List<Map<String, String>> requestPayload) async {
      if (latestPersona.humanizedPacing) {
        final fullText = await _chatService.completeChat(
          provider: provider,
          messages: requestPayload,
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

        _streamSub = _chatService
            .streamChatCompletion(provider: provider, messages: requestPayload)
            .listen(
          (chunk) {
            if (token != _generationToken || _disposed) return;
            buffer.write(chunk);
            _streamingContent = buffer.toString();
            _safeNotifyListeners();
          },
          onError: (Object err) {
            if (!streamDone.isCompleted) streamDone.completeError(err);
          },
          onDone: () {
            if (!streamDone.isCompleted) streamDone.complete();
          },
          cancelOnError: true,
        );

        await streamDone.future;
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
      final errorBubble = ChatMessage(
        id: _uuid.v4(),
        personaId: persona.id,
        role: MessageRole.assistant,
        content: AppL10n.of(_language).replyFailedPrefix(e),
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
    _skipPacingCompleter = null;
    _generatingPersonaId = null;
    _generatingGroupId = null;
    _pendingPacingSegments = <String>[];
    _isGenerating = false;
    _isPacingBubbles = false;
    _streamingContent = '';
    _safeNotifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Long-Term Memories
  // ---------------------------------------------------------------------------
  Future<void> saveMemory(MemoryItem item) async {
    await _store.upsertMemory(item);
    if (item.personaId == _activePersonaId) {
      _memories = await _store.getMemories(item.personaId);
      _safeNotifyListeners();
    }
  }

  Future<void> toggleMemoryEnabled(MemoryItem item) async {
    await saveMemory(item.copyWith(enabled: !item.enabled));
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
    final updated = latest.copyWith(conversationSummary: summary.trim());
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    _safeNotifyListeners();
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
      final existingMemories = await _store.getMemories(personaId);
      final recentMessages = await _store.getMessages(personaId);
      final capturedTurns = persona.turnsSinceMemoryExtract;

      final result = await _memoryExtractor.extract(
        provider: provider,
        persona: persona,
        existingMemories: existingMemories,
        recentMessages: recentMessages,
      );

      if (_disposed) return 0;

      // Verify the persona still exists before writing to avoid FK failures if
      // the user deleted it while extraction was in flight.
      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null) return 0;

      for (final mem in result.newMemories) {
        await _store.upsertMemory(mem);
      }

      if (result.parsed) {
        final remainingTurns =
            (latestPersona.turnsSinceMemoryExtract - capturedTurns)
                .clamp(0, 1 << 30);
        final nextSummary = (result.updatedSummary != null &&
                result.updatedSummary!.isNotEmpty)
            ? result.updatedSummary!
            : latestPersona.conversationSummary;
        final updatedPersona = latestPersona.copyWith(
          conversationSummary: nextSummary,
          turnsSinceMemoryExtract: remainingTurns,
        );
        await _store.upsertPersona(updatedPersona);
      }

      _personas = await _store.getPersonas();
      if (_activePersonaId == personaId) {
        _memories = await _store.getMemories(personaId);
      }
      return result.newMemories.length;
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
      final allMessages = await _store.getMessages(personaId);
      final existingSummaries = await _store.getContextSummaries(personaId);
      final existingMemories = await _store.getMemories(personaId);

      final uncompressed = PromptBuilder.sliceUncompressedHistory(
        allMessages,
        persona,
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
        persona: persona,
        messagesToCompress: batchMessages,
        existingSummaries: existingSummaries,
        existingMemories: existingMemories,
        extractMemories: _autoMemoryEnabled && !emergency,
      );

      if (_disposed) return emptyOutcome;
      final summaryText = result.summary.trim();
      if (summaryText.isEmpty) return emptyOutcome;

      final latestPersona = await _store.getPersona(personaId);
      if (latestPersona == null) return emptyOutcome;

      final firstMsg = batchMessages.first;
      final lastMsg = batchMessages.last;
      final chunk = ContextSummaryChunk(
        id: _uuid.v4(),
        personaId: personaId,
        summary: summaryText,
        fromMessageId: firstMsg.id,
        toMessageId: lastMsg.id,
        fromCreatedAt: firstMsg.createdAt,
        toCreatedAt: lastMsg.createdAt,
        messageCount: batchMessages.length,
        estimatedTokens: TokenEstimator.estimateText(summaryText),
        level: 0,
        createdAt: DateTime.now(),
      );
      await _store.upsertContextSummary(chunk);

      for (final mem in result.newMemories) {
        await _store.upsertMemory(mem);
      }

      final updatedPersona = latestPersona.copyWith(
        compressedUntilMessageId: lastMsg.id,
        compressedUntilTime: lastMsg.createdAt,
        turnsSinceMemoryExtract:
            result.newMemories.isNotEmpty ? 0 : latestPersona.turnsSinceMemoryExtract,
      );
      await _store.upsertPersona(updatedPersona);

      // Level-2 hierarchical archive merge when summary chunks pile up.
      var archived = false;
      final freshChunks = await _store.getContextSummaries(personaId);
      if (freshChunks.length > maxSummaryChunksBeforeArchive && !_disposed) {
        try {
          final oldest = freshChunks.take(archiveMergeBatchSize).toList();
          final merged = await _contextCompressor.archiveChunks(
            provider: compressProvider,
            persona: updatedPersona,
            chunksToMerge: oldest,
          );
          if (!_disposed) {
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
        if (result.newMemories.isNotEmpty) {
          _memories = await _store.getMemories(personaId);
        }
      }

      return ContextCompressionOutcome(
        compressedTurns: batchTurns.length,
        compressedMessages: batchMessages.length,
        newMemoriesCount: result.newMemories.length,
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
    _contextSummaries = remaining;
    _safeNotifyListeners();
  }

  Future<void> resetContextCompression() async {
    final persona = activePersona;
    if (persona == null) return;
    await _store.clearContextSummaries(persona.id);
    final latest = await _store.getPersona(persona.id) ?? persona;
    await _store.upsertPersona(latest.copyWith(clearCompressionWatermark: true));
    _personas = await _store.getPersonas();
    _contextSummaries = [];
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
    await _store.upsertImChannel(binding);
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
    await _store.deleteImChannel(channelId);
    _imChannels = await _store.getImChannels();
    await _imManager.syncBindings(_imChannels);
    _safeNotifyListeners();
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
    if (text.isEmpty) return;

    final persona = await _store.getPersona(message.personaId);
    if (persona == null || _disposed) return;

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

    Future<List<Map<String, String>>> buildFreshPayload() async {
      final freshPersona = await _store.getPersona(persona.id) ?? touchedPersona;
      final freshMemories = await _store.getMemories(persona.id);
      final freshHistory = await _store.getMessages(persona.id);
      final freshSummaries = await _store.getContextSummaries(persona.id);
      if (_activePersonaId == persona.id) {
        _memories = freshMemories;
        _contextSummaries = freshSummaries;
      }
      return PromptBuilder.buildRequestMessages(
        persona: freshPersona,
        memories: freshMemories,
        history: freshHistory,
        contextLimit: provider.contextMessageLimit,
        contextSummaries: freshSummaries,
        contextTokenLimit: provider.contextTokenLimit,
        maxOutputTokens: provider.maxTokens,
      );
    }

    final groupId = _uuid.v4();
    unawaited(adapter.sendTyping(message.target, isTyping: true));
    try {
      var payload = await buildFreshPayload();
      if (_disposed) return;

      String fullText;
      try {
        fullText = await _chatService.completeChat(
          provider: provider,
          messages: payload,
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
            if (_disposed) return;
            fullText = await _chatService.completeChat(
              provider: provider,
              messages: payload,
            );
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      if (_disposed) return;
      final freshPersona = await _store.getPersona(persona.id) ?? touchedPersona;
      final segments = ImPacingScheduler.planSegments(
        fullText,
        personaHumanizedPacing: freshPersona.humanizedPacing,
        binding: binding,
      );
      if (segments.isEmpty) return;

      for (var i = 0; i < segments.length; i++) {
        if (_disposed) return;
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
        content: AppL10n.of(_language).replyFailedPrefix(safeErr),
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
    _updateCheckTimer?.cancel();
    _updateCheckTimer = null;
    if (_ownsUpdateService) {
      _updateService.dispose();
    }
    _generationToken++;
    _streamSub?.cancel();
    _streamSub = null;
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
    _skipPacingCompleter = null;
    _chatService.dispose();
    unawaited(_imManager.dispose());
    super.dispose();
  }
}
