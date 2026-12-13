import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/backup_bundle.dart';
import '../data/models/chat_message.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import '../data/repositories/local_store.dart';
import '../services/memory_extractor.dart';
import '../services/openai_chat_service.dart';
import '../services/pacing_engine.dart';
import '../services/prompt_builder.dart';
import 'app_l10n.dart';

class AppState extends ChangeNotifier {
  AppState({
    required this._store,
    required this._chatService,
  }) : _memoryExtractor = MemoryExtractor(_chatService);

  final LocalStore _store;
  final OpenAiChatService _chatService;
  final MemoryExtractor _memoryExtractor;
  final _uuid = const Uuid();

  static const _prefThemeMode = 'theme_mode';
  static const _prefLanguage = 'app_language';
  static const _prefDefaultProviderId = 'default_provider_id';
  static const _prefActivePersonaId = 'active_persona_id';
  static const _prefAutoMemoryEnabled = 'auto_memory_enabled';
  static const _prefAutoMemoryInterval = 'auto_memory_interval';
  static const _prefMigratedDefaultDaFeiYu = 'migrated_default_dafeiyu_v1';

  static const int defaultAutoMemoryInterval = 6;

  bool _initialized = false;
  bool _disposed = false;
  ThemeMode _themeMode = ThemeMode.system;
  AppLanguage _language = AppLanguage.zhHans;
  bool _autoMemoryEnabled = true;
  int _autoMemoryInterval = defaultAutoMemoryInterval;

  List<ApiProviderConfig> _providers = [];
  String? _defaultProviderId;

  List<Persona> _personas = [];
  String? _activePersonaId;

  List<ChatMessage> _messages = [];
  List<MemoryItem> _memories = [];

  // Active reply state
  bool _isGenerating = false;
  bool _isPacingBubbles = false;
  String _streamingContent = '';
  final Set<String> _extractingPersonaIds = <String>{};

  int _personaLoadSeq = 0;
  int _generationToken = 0;
  String? _generatingPersonaId;
  String? _generatingGroupId;
  List<String> _pendingPacingSegments = <String>[];
  StreamSubscription<String>? _streamSub;
  Completer<void>? _skipPacingCompleter;

  // Getters
  bool get initialized => _initialized;
  ThemeMode get themeMode => _themeMode;
  AppLanguage get language => _language;
  bool get autoMemoryEnabled => _autoMemoryEnabled;
  int get autoMemoryInterval => _autoMemoryInterval;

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

  bool get isGenerating => _isGenerating;
  bool get isPacingBubbles => _isPacingBubbles;
  String get streamingContent => _streamingContent;
  bool get isExtractingMemory =>
      _activePersonaId != null &&
      _extractingPersonaIds.contains(_activePersonaId);

  bool isExtractingMemoryFor(String personaId) =>
      _extractingPersonaIds.contains(personaId);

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

    await _reloadAll();
    _initialized = true;
    _safeNotifyListeners();
  }

  Future<void> _reloadAll() async {
    _providers = await _store.getProviders();
    if (_providers.isNotEmpty &&
        !_providers.any((p) => p.id == _defaultProviderId)) {
      _defaultProviderId = _providers.first.id;
    }

    _personas = await _store.getPersonas();
    if (_personas.isEmpty) {
      _activePersonaId = null;
      _messages = [];
      _memories = [];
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
      return;
    }
    final msgs = await _store.getMessages(id);
    final mems = await _store.getMemories(id);
    if (_disposed || seq != _personaLoadSeq || _activePersonaId != id) {
      return;
    }
    _messages = msgs;
    _memories = mems;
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLanguage, lang.code);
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
    final latest = await _store.getPersona(persona.id) ?? persona;
    final updated = latest.copyWith(
      conversationSummary: '',
      turnsSinceMemoryExtract: 0,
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
    _streamingContent = '';
    _safeNotifyListeners();

    // Always read the freshest persona summary, memories, and history from
    // SQLite so context stays 100% consistent across persona switches and
    // background memory extractions.
    final latestPersona = await _store.getPersona(persona.id) ?? persona;
    final latestMemories = await _store.getMemories(persona.id);
    final latestHistory = await _store.getMessages(persona.id);
    if (token != _generationToken || _disposed) return;

    if (_activePersonaId == persona.id) {
      _memories = latestMemories;
    }

    final payload = PromptBuilder.buildRequestMessages(
      persona: latestPersona,
      memories: latestMemories,
      history: latestHistory,
      contextLimit: provider.contextMessageLimit,
    );

    try {
      if (latestPersona.humanizedPacing) {
        final fullText = await _chatService.completeChat(
          provider: provider,
          messages: payload,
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
            .streamChatCompletion(provider: provider, messages: payload)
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

      // Increment turn counter and optionally trigger background memory extract.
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

    final provider = resolveProviderFor(persona);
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
      if (resolveProviderFor(persona) == null) return;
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

    if (_autoMemoryEnabled &&
        nextTurns >= _autoMemoryInterval &&
        !_extractingPersonaIds.contains(personaId)) {
      unawaited(extractMemoriesForPersona(personaId, silent: true));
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
    _generationToken++;
    _streamSub?.cancel();
    _streamSub = null;
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
    _skipPacingCompleter = null;
    _chatService.dispose();
    super.dispose();
  }
}
