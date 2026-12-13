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

  bool _initialized = false;
  ThemeMode _themeMode = ThemeMode.system;
  AppLanguage _language = AppLanguage.zhHans;
  bool _autoMemoryEnabled = true;
  int _autoMemoryInterval = 12;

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
  bool _isExtractingMemory = false;

  int _generationToken = 0;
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
  bool get isExtractingMemory => _isExtractingMemory;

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
    _autoMemoryInterval = prefs.getInt(_prefAutoMemoryInterval) ?? 12;

    await _reloadAll();
    _initialized = true;
    notifyListeners();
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
    if (id == null) {
      _messages = [];
      _memories = [];
      return;
    }
    _messages = await _store.getMessages(id);
    _memories = await _store.getMemories(id);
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
    _autoMemoryInterval = interval.clamp(4, 50);
    notifyListeners();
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
    if (_activePersonaId == personaId) return;
    stopGeneration();
    _activePersonaId = personaId;
    await _loadActivePersonaData();
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefActivePersonaId, personaId);
  }

  Future<void> savePersona(Persona persona, {bool isNew = false}) async {
    await _store.upsertPersona(persona);
    if (isNew && persona.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: persona.id,
          role: MessageRole.assistant,
          content: persona.greeting.trim(),
          createdAt: DateTime.now(),
        ),
      );
    }
    _personas = await _store.getPersonas();
    if (isNew || _activePersonaId == null) {
      _activePersonaId = persona.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefActivePersonaId, persona.id);
    }
    await _loadActivePersonaData();
    notifyListeners();
  }

  Future<void> toggleHumanizedPacingForActive() async {
    final p = activePersona;
    if (p == null) return;
    final updated = p.copyWith(
      humanizedPacing: !p.humanizedPacing,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    notifyListeners();
  }

  Future<void> deletePersona(String personaId) async {
    if (_activePersonaId == personaId) {
      stopGeneration();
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
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Chatting & Humanized Pacing
  // ---------------------------------------------------------------------------
  Future<void> sendMessage(String rawText) async {
    final text = rawText.trim();
    final persona = activePersona;
    if (text.isEmpty || persona == null) return;

    // If previous bubbles are still pacing in, flush them immediately so the
    // conversation feels natural when the user replies early.
    if (_isPacingBubbles) {
      skipPacing();
    } else if (_isGenerating) {
      stopGeneration();
    }

    final userMsg = ChatMessage(
      id: _uuid.v4(),
      personaId: persona.id,
      role: MessageRole.user,
      content: text,
      createdAt: DateTime.now(),
    );

    await _store.insertMessage(userMsg);
    _messages = [..._messages, userMsg];

    final touchedPersona = persona.copyWith(updatedAt: DateTime.now());
    await _store.upsertPersona(touchedPersona);
    _personas = await _store.getPersonas();
    notifyListeners();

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
      notifyListeners();
    }

    if (_messages.isEmpty || _messages.last.role != MessageRole.user) return;
    await _generateAssistantReply(persona);
  }

  Future<void> deleteMessage(ChatMessage message) async {
    await _store.deleteMessage(message.id);
    _messages = _messages.where((m) => m.id != message.id).toList();
    notifyListeners();
  }

  Future<void> clearCurrentConversation() async {
    final persona = activePersona;
    if (persona == null) return;
    stopGeneration();
    await _store.clearMessages(persona.id);
    final updated = persona.copyWith(
      conversationSummary: '',
      turnsSinceMemoryExtract: 0,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    if (persona.greeting.trim().isNotEmpty) {
      await _store.insertMessage(
        ChatMessage(
          id: _uuid.v4(),
          personaId: persona.id,
          role: MessageRole.assistant,
          content: persona.greeting.trim(),
          createdAt: DateTime.now(),
        ),
      );
    }
    _personas = await _store.getPersonas();
    _messages = await _store.getMessages(persona.id);
    notifyListeners();
  }

  void skipPacing() {
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
  }

  void stopGeneration() {
    _generationToken++;
    _streamSub?.cancel();
    _streamSub = null;
    if (_skipPacingCompleter != null && !_skipPacingCompleter!.isCompleted) {
      _skipPacingCompleter!.complete();
    }
    _skipPacingCompleter = null;
    _isGenerating = false;
    _isPacingBubbles = false;
    _streamingContent = '';
    notifyListeners();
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
      _messages = [..._messages, errMsg];
      notifyListeners();
      return;
    }

    final token = ++_generationToken;
    _isGenerating = true;
    _isPacingBubbles = false;
    _streamingContent = '';
    notifyListeners();

    final payload = PromptBuilder.buildRequestMessages(
      persona: persona,
      memories: _memories,
      history: _messages,
      contextLimit: provider.contextMessageLimit,
    );

    final groupId = _uuid.v4();

    try {
      if (persona.humanizedPacing) {
        final fullText = await _chatService.completeChat(
          provider: provider,
          messages: payload,
        );
        if (token != _generationToken) return;

        final segments = PacingEngine.splitReply(fullText, enabled: true);
        if (segments.isEmpty) {
          _finishGeneration();
          return;
        }

        _isPacingBubbles = segments.length > 1;
        _skipPacingCompleter = Completer<void>();
        notifyListeners();

        for (var i = 0; i < segments.length; i++) {
          if (token != _generationToken) return;
          final delay = PacingEngine.computeTypingDelay(segments[i], index: i);
          if (!_skipPacingCompleter!.isCompleted) {
            await Future.any([
              Future<void>.delayed(delay),
              _skipPacingCompleter!.future,
            ]);
          }
          if (token != _generationToken) return;

          final bubble = ChatMessage(
            id: _uuid.v4(),
            personaId: persona.id,
            role: MessageRole.assistant,
            content: segments[i],
            createdAt: DateTime.now(),
            groupId: groupId,
          );
          await _store.insertMessage(bubble);
          if (_activePersonaId == persona.id) {
            _messages = [..._messages, bubble];
          }
          notifyListeners();
        }
        _finishGeneration();
      } else {
        final buffer = StringBuffer();
        final streamDone = Completer<void>();

        _streamSub = _chatService
            .streamChatCompletion(provider: provider, messages: payload)
            .listen(
          (chunk) {
            if (token != _generationToken) return;
            buffer.write(chunk);
            _streamingContent = buffer.toString();
            notifyListeners();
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
        if (token != _generationToken) return;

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
      if (token != _generationToken) return;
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
    _isGenerating = false;
    _isPacingBubbles = false;
    _streamingContent = '';
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Long-Term Memories
  // ---------------------------------------------------------------------------
  Future<void> saveMemory(MemoryItem item) async {
    await _store.upsertMemory(item);
    if (item.personaId == _activePersonaId) {
      _memories = await _store.getMemories(item.personaId);
      notifyListeners();
    }
  }

  Future<void> toggleMemoryEnabled(MemoryItem item) async {
    await saveMemory(item.copyWith(enabled: !item.enabled));
  }

  Future<void> deleteMemory(String id) async {
    await _store.deleteMemory(id);
    _memories = _memories.where((m) => m.id != id).toList();
    notifyListeners();
  }

  Future<void> updateConversationSummary(String summary) async {
    final p = activePersona;
    if (p == null) return;
    final updated = p.copyWith(conversationSummary: summary.trim());
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    notifyListeners();
  }

  Future<int> extractMemoriesNow({bool silent = false}) async {
    final persona = activePersona;
    if (persona == null || _isExtractingMemory) return 0;

    final provider = resolveProviderFor(persona);
    if (provider == null) {
      if (!silent) {
        throw OpenAiApiException(AppL10n.of(_language).needApiForMemoryError);
      }
      return 0;
    }

    _isExtractingMemory = true;
    notifyListeners();

    try {
      final result = await _memoryExtractor.extract(
        provider: provider,
        persona: persona,
        existingMemories: _memories,
        recentMessages: _messages,
      );

      for (final mem in result.newMemories) {
        await _store.upsertMemory(mem);
      }

      final updatedPersona = persona.copyWith(
        conversationSummary:
            result.updatedSummary ?? persona.conversationSummary,
        turnsSinceMemoryExtract: 0,
      );
      await _store.upsertPersona(updatedPersona);

      _personas = await _store.getPersonas();
      if (_activePersonaId == persona.id) {
        _memories = await _store.getMemories(persona.id);
      }
      return result.newMemories.length;
    } catch (_) {
      if (!silent) rethrow;
      return 0;
    } finally {
      _isExtractingMemory = false;
      notifyListeners();
    }
  }

  Future<void> _recordTurnAndMaybeExtractMemory(
    String personaId,
    ApiProviderConfig provider,
  ) async {
    final idx = _personas.indexWhere((p) => p.id == personaId);
    if (idx < 0) return;

    final current = _personas[idx];
    final nextTurns = current.turnsSinceMemoryExtract + 1;
    final updated = current.copyWith(
      turnsSinceMemoryExtract: nextTurns,
      updatedAt: DateTime.now(),
    );
    await _store.upsertPersona(updated);
    _personas = await _store.getPersonas();
    notifyListeners();

    if (_autoMemoryEnabled &&
        nextTurns >= _autoMemoryInterval &&
        _activePersonaId == personaId &&
        !_isExtractingMemory) {
      unawaited(extractMemoriesNow(silent: true));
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
    stopGeneration();
    final res = await _store.importBackup(
      bundle,
      mode: mode,
      importProviders: importProviders,
    );
    await _reloadAll();
    notifyListeners();
    return res;
  }

  @override
  void dispose() {
    stopGeneration();
    _chatService.dispose();
    super.dispose();
  }
}
