part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ProviderActions on AppState {
  ApiProviderConfig? _resolveProviderForImpl(Persona? persona) =>
      _providerRegistry.forChat(persona?.providerId);

  ApiProviderConfig? get _activeProviderImpl => resolveProviderFor(activePersona);

  ApiProviderConfig? _resolveCompressionProviderForImpl(Persona? persona) =>
      _providerRegistry.compressionProvider ?? resolveProviderFor(persona);

  Future<void> _saveProviderImpl(ApiProviderConfig provider) async {
    await _store.upsertProvider(provider);
    if (provider.endpointSecurity != ApiEndpointSecurity.lanHttp) {
      await _chatService.clearLanHttpConsent(provider.id);
    }
    _providerRegistry.entries = await _store.getProviders();
    if (_providerRegistry.defaultId == null || _providerRegistry.entries.length == 1) {
      await setDefaultProvider(provider.id);
    } else {
      _safeNotifyListeners();
    }
  }

  Future<void> _setDefaultProviderImpl(String id) async {
    _providerRegistry.defaultId = id;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefDefaultProviderId, id);
  }

  Future<void> _deleteProviderImpl(String id) async {
    await _store.deleteProvider(id);
    await _chatService.clearLanHttpConsent(id);
    _providerRegistry.entries = await _store.getProviders();
    if (_providerRegistry.defaultId == id) {
      _providerRegistry.defaultId = _providerRegistry.entries.isNotEmpty ? _providerRegistry.entries.first.id : null;
      final prefs = await SharedPreferences.getInstance();
      if (_providerRegistry.defaultId != null) {
        await prefs.setString(AppState._prefDefaultProviderId, _providerRegistry.defaultId!);
      } else {
        await prefs.remove(AppState._prefDefaultProviderId);
      }
    }
    if (_providerRegistry.compressionId == id) {
      _providerRegistry.compressionId = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppState._prefCompressProviderId);
    }
    _roster.entries = await _store.getPersonas();
    _safeNotifyListeners();
  }

  Future<bool> _hasLanHttpConsentImpl(ApiProviderConfig provider) =>
      _chatService.hasLanHttpConsent(provider);

  Future<bool> _confirmLanHttpImpl(ApiProviderConfig provider) =>
      _chatService.confirmLanHttp(provider);

  Future<List<String>> _fetchModelsImpl(ApiProviderConfig provider) {
    return _chatService.fetchModels(provider);
  }

  Future<ConnectionTestResult> _testConnectionImpl(ApiProviderConfig provider) {
    return _chatService.testConnection(provider);
  }
}

/// Owns the provider list and routing preferences. Persistence and endpoint
/// consent are intentionally kept in the actions that use the repository.
class _ProviderRegistry {
  List<ApiProviderConfig> entries = [];
  String? defaultId;
  String? compressionId;
  List<ApiProviderConfig> get snapshot => List.unmodifiable(entries);

  ApiProviderConfig? byId(String? id) {
    if (id == null) return null;
    for (final provider in entries) {
      if (provider.id == id) return provider;
    }
    return null;
  }

  ApiProviderConfig? forChat(String? personaProviderId) =>
      byId(personaProviderId) ?? byId(defaultId) ?? entries.firstOrNull;

  ApiProviderConfig? get compressionProvider => byId(compressionId);

  void reload(List<ApiProviderConfig> loaded) {
    entries = loaded;
    if (entries.isNotEmpty && byId(defaultId) == null) {
      defaultId = entries.first.id;
    }
    if (compressionId != null && compressionProvider == null) {
      compressionId = null;
    }
  }
}
