import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secret_storage.dart';

/// Сессия PocketBase в Keystore/Keychain, а не в SharedPreferences
/// (docs/history/PLAN.md, S6; AUDIT §1: токен лежал открытым текстом).
///
/// Токен, сохранённый прежней версией в SharedPreferences, переносится при
/// первом запуске и оттуда стирается.
abstract final class ForkSecureAuthStore {
  static const _storage = ForkSecretStorage.auth;

  /// Хранилище для [PocketBase]. [prefsKey] — ключ, под которым токен лежал в
  /// SharedPreferences у апстрима; под ним же он живёт и в Keystore.
  static Future<DeviceAuthStore> open(
    String prefsKey, {
    String server = '',
    bool background = false,
    @visibleForTesting FlutterSecureStorage storage = _storage,
  }) async {
    final initial = await _migrate(prefsKey, storage);
    return DeviceAuthStore(storage, prefsKey, server, initial, background);
  }

  /// Стереть сохранённую сессию, не поднимая клиент: первая установка
  /// чистится до [PocketBaseService.init] (аудит B-7), а Keychain на iOS
  /// переживает удаление приложения.
  static Future<void> wipe(
    String prefsKey, {
    @visibleForTesting FlutterSecureStorage storage = _storage,
  }) => ForkSecretStorage.delete(storage, prefsKey);

  static Future<String?> _migrate(
    String key,
    FlutterSecureStorage storage,
  ) async {
    String? secure;
    try {
      secure = await ForkSecretStorage.read(storage, key);
    } catch (_) {
      debugPrint('ForkSecureAuthStore: Keystore не прочитан');
    }
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(key);
    if (legacy == null) return secure;
    if (secure == null || secure.isEmpty) {
      try {
        await storage.write(key: key, value: legacy);
        secure = legacy;
      } catch (_) {
        // Не перенёсся — не стираем, иначе человек потеряет вход.
        debugPrint('ForkSecureAuthStore: перенос не удался');
        return legacy;
      }
    }
    await prefs.remove(key);
    return secure;
  }
}

/// Совместимо с прежним форматом AsyncAuthStore. Ключ устройства и токен
/// пишутся одной записью. Фоновые изоляты не могут затереть выход или
/// смену аккаунта в главном изоляте.
class DeviceAuthStore extends AuthStore {
  DeviceAuthStore(
    this._storage,
    this._key,
    this._server,
    String? initial,
    this.background,
  ) {
    if (initial == null || initial.isEmpty) return;
    try {
      final data = jsonDecode(initial) as Map<String, dynamic>;
      if (data['server'] != null && data['server'] != _server) return;
      final user = RecordModel.fromJson(
        data['model'] as Map<String, dynamic>? ?? {},
      );
      final access = data['token'] as String? ?? '';
      if (access.isEmpty) return;
      super.save(access, user);
      if (user.id.isNotEmpty && data['server'] == _server) {
        _deviceKey = data['deviceKey'] as String? ?? '';
      }
    } catch (_) {
      debugPrint('Не удалось прочитать сохранённую сессию');
    }
  }

  final FlutterSecureStorage _storage;
  final String _key;
  final String _server;
  final bool background;
  String _deviceKey = '';
  String get deviceKey => _deviceKey;
  // Инвалидирует запоздалый вход даже при выходе из ещё пустого хранилища.
  int _revision = 0;
  int get revision => _revision;
  Future<void> _writes = Future.value();

  void _enqueue(Future<void> Function() action) {
    if (background) return;
    _writes = _writes.then((_) => action()).catchError((Object _) {
      debugPrint('Не удалось обновить сессию в защищённом хранилище');
    });
  }

  void saveSession(String access, RecordModel? user, String key) {
    if (key != _deviceKey || user?.id != record?.id) _revision++;
    _deviceKey = key;
    super.save(access, user);
    final data = jsonEncode({
      'token': access,
      'model': user,
      'server': _server,
      if (key.isNotEmpty) 'deviceKey': key,
    });
    _enqueue(() => _storage.write(key: _key, value: data));
  }

  @override
  void save(String newToken, RecordModel? newRecord) {
    // Обновление профиля в SDK сохраняет ту же сессию.
    final same = newRecord?.id == record?.id && newToken == token;
    saveSession(newToken, newRecord, same ? deviceKey : '');
  }

  @override
  void clear() {
    _revision++;
    _deviceKey = '';
    super.clear();
    _enqueue(() => ForkSecretStorage.delete(_storage, _key));
  }

  @override
  bool get isValid {
    try {
      return super.isValid;
    } catch (_) {
      return false;
    }
  }
}
