part of 'app_state.dart';

// Compatibility slice: AppState keeps its public API and notification owner.
extension _ProviderActions on AppState {
  ApiProviderConfig? _resolveProviderForImpl(Persona? persona) {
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

  ApiProviderConfig? get _activeProviderImpl => resolveProviderFor(activePersona);

  ApiProviderConfig? _resolveCompressionProviderForImpl(Persona? persona) {
    if (_compressProviderId != null) {
      for (final p in _providers) {
        if (p.id == _compressProviderId) return p;
      }
    }
    return resolveProviderFor(persona);
  }

  Future<void> _saveProviderImpl(ApiProviderConfig provider) async {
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

  Future<void> _setDefaultProviderImpl(String id) async {
    _defaultProviderId = id;
    _safeNotifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppState._prefDefaultProviderId, id);
  }

  Future<void> _deleteProviderImpl(String id) async {
    await _store.deleteProvider(id);
    await _chatService.clearLanHttpConsent(id);
    _providers = await _store.getProviders();
    if (_defaultProviderId == id) {
      _defaultProviderId = _providers.isNotEmpty ? _providers.first.id : null;
      final prefs = await SharedPreferences.getInstance();
      if (_defaultProviderId != null) {
        await prefs.setString(AppState._prefDefaultProviderId, _defaultProviderId!);
      } else {
        await prefs.remove(AppState._prefDefaultProviderId);
      }
    }
    if (_compressProviderId == id) {
      _compressProviderId = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppState._prefCompressProviderId);
    }
    _personas = await _store.getPersonas();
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
