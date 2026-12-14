import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Platform-backed secret storage abstraction for sensitive credentials such as
/// API keys, keeping them out of the plaintext SQLite database.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production implementation backed by Android KeyStore (AES-GCM) on Android,
/// iOS Keychain on iOS, Windows DPAPI Credential Storage on Windows, and macOS
/// Login Keychain on macOS.
class SecureSecretStore implements SecretStore {
  SecureSecretStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                resetOnError: true,
                migrateWithBackup: false,
              ),
              // Keep API keys strictly local to this iOS device (never synced
              // via iCloud Keychain or migrated to another device via backups).
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
                synchronizable: false,
              ),
              wOptions: WindowsOptions(),
              // Use the standard macOS login keychain so ad-hoc signed DMG builds
              // (without a paid Apple Developer provisioning profile) do not fail
              // with OSStatus -34018 (errSecMissingEntitlement).
              mOptions: MacOsOptions(
                usesDataProtectionKeychain: false,
              ),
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
