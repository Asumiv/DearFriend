part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ProviderActions on AppState {
  ApiProviderConfig? _resolveProviderForImpl(Persona? persona) =>
      _ProviderRoutingActions(this)._effectiveProvider(_providerRegistry.forChat(persona?.providerId));

  ApiProviderConfig? get _activeProviderImpl => resolveProviderFor(activePersona);

  ApiProviderConfig? _resolveCompressionProviderForImpl(Persona? persona) =>
      _ProviderRoutingActions(this)._effectiveProvider(_providerRegistry.compressionProvider) ?? resolveProviderFor(persona);

  Future<void> _saveProviderImpl(ApiProviderConfig provider) =>
      _withProviderMutation(() async {
        final previous = _providerRegistry.byId(provider.id);
        if (previous != null && !_ProviderRoutingActions(this)._providerStillMatches(previous, provider)) {
          await _providerPolicy.forgetRoutesFor(provider.id);
        }
        await _store.upsertProvider(provider);
        if (provider.endpointSecurity != ApiEndpointSecurity.lanHttp) {
          await _chatService.clearLanHttpConsent(provider.id);
        }
        _providerRegistry.entries = await _store.getProviders();
        final catalogResult = _providerRegistry.catalogResult(provider);
        if (catalogResult != null) {
          try {
            await _providerPolicy.saveDiscovered(
              providerRouteIdentity(provider), _ProviderRoutingActions._capabilityFrom(catalogResult),
            );
          } catch (_) {
            // The provider was saved. Metadata is auxiliary and can be detected again.
          }
        }
        if (_providerRegistry.defaultId == null || _providerRegistry.entries.length == 1) {
          await setDefaultProvider(provider.id);
        }
      });

  Future<void> _setDefaultProviderImpl(String id) async {
    _providerRegistry.defaultId = id;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefDefaultProviderId, id);
  }

  Future<void> _deleteProviderImpl(String id) =>
      _withProviderMutation(() async {
        await _providerPolicy.forgetRoutesFor(id);
        _providerRegistry.modelCatalogs.remove(id);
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
      });

  Future<T> _withProviderMutation<T>(Future<T> Function() action) async {
    try {
      return await _providerRegistry.withMutation(action);
    } finally {
      _safeNotifyListeners();
    }
  }

  Future<bool> _hasLanHttpConsentImpl(ApiProviderConfig provider) =>
      _chatService.hasLanHttpConsent(provider);

  Future<bool> _confirmLanHttpImpl(ApiProviderConfig provider) =>
      _chatService.confirmLanHttp(provider);

  Future<List<String>> _fetchModelsImpl(ApiProviderConfig provider) async {
    final models = await _chatService.fetchModelCapabilities(provider);
    _providerRegistry.rememberCatalog(provider, models);
    return models.map((model) => model.id).toList(growable: false);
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
  int _pendingMutations = 0;
  Future<void> _mutationTail = Future.value();
  bool get mutating => _pendingMutations > 0;

  // Credential writes and roster refresh are ordered together. New route
  // approvals and secondary dispatches stay closed for the entire queue.
  Future<T> withMutation<T>(Future<T> Function() write) {
    _pendingMutations++;
    final operation = _mutationTail.then((_) => write()).whenComplete(() {
      _pendingMutations--;
    });
    _mutationTail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
  final modelCatalogs = <String, (ApiProviderConfig, List<ProviderModelCapabilities>)>{};

  void rememberCatalog(ApiProviderConfig provider, List<ProviderModelCapabilities> models) {
    modelCatalogs.remove(provider.id);
    modelCatalogs[provider.id] = (provider, models);
    while (modelCatalogs.length > 4) {
      modelCatalogs.remove(modelCatalogs.keys.first);
    }
  }

  ProviderModelCapabilities? catalogResult(ApiProviderConfig provider) {
    final stored = modelCatalogs[provider.id];
    if (stored == null || stored.$1.apiKey != provider.apiKey ||
        stored.$1.protocol != provider.protocol ||
        stored.$1.normalizedBaseUrl != provider.normalizedBaseUrl) {
      return null;
    }
    return stored.$2.where((row) => row.id == provider.normalizedModelId).firstOrNull;
  }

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
