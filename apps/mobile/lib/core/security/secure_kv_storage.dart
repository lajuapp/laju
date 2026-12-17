import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Hardware-backed secure key/value storage using Android Keystore & iOS Keychain.
/// Automatically migrates legacy plaintext entries from SharedPreferences on first read.
class SecureKvStorage {
  SecureKvStorage._();
  static final SecureKvStorage instance = SecureKvStorage._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('[SecureKvStorage] read($key) error: $e');
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } on MissingPluginException {
      return;
    } catch (e) {
      debugPrint('[SecureKvStorage] write($key) error: $e');
    }
  }

  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      return;
    } catch (e) {
      debugPrint('[SecureKvStorage] delete($key) error: $e');
    }
  }

  /// Reads [key] from hardware-backed secure storage. If absent, checks legacy
  /// SharedPreferences, migrates it into secure storage, and deletes the plaintext
  /// copy from SharedPreferences (unless [keepLegacyCopy] is true, e.g. for native services).
  Future<String?> readWithLegacyMigration(
    String key, {
    bool keepLegacyCopy = false,
  }) async {
    final secureVal = await read(key);
    if (secureVal != null && secureVal.isNotEmpty) {
      return secureVal;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final legacyVal = prefs.getString(key);
      if (legacyVal != null && legacyVal.isNotEmpty) {
        await write(key, legacyVal);
        if (!keepLegacyCopy) {
          await prefs.remove(key);
        }
        return legacyVal;
      }
    } catch (e) {
      debugPrint('[SecureKvStorage] migration($key) error: $e');
    }
    return null;
  }
}
