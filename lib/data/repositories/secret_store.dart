import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Platform-backed secret storage abstraction for sensitive credentials such as
/// API keys, keeping them out of the plaintext SQLite database.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production implementation backed by Android KeyStore (AES-GCM) on Android
/// and Windows DPAPI Credential Storage on Windows.
class SecureSecretStore implements SecretStore {
  SecureSecretStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                resetOnError: true,
                migrateWithBackup: false,
              ),
              wOptions: WindowsOptions(),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    if (value.isEmpty) {
      await delete(key);
      return;
    }
    await _storage.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // Ignore missing-key errors cleanly.
    }
  }
}

/// Lightweight in-memory implementation for unit tests.
class InMemorySecretStore implements SecretStore {
  final Map<String, String> _data = {};

  Map<String, String> get debugSnapshot => Map.unmodifiable(_data);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    if (value.isEmpty) {
      _data.remove(key);
      return;
    }
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}
