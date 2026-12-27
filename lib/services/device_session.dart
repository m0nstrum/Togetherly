import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:pocketbase/pocketbase.dart';

import '../fork/secure_auth_store.dart';

const _remember = {'X-Remember-Device': '1'};
const _restore = '/api/auth/device/restore';
const _forget = '/api/auth/device/forget';
const _refresh = '/api/collections/users/auth-refresh';
const _password = '/api/collections/users/auth-with-password';

/// Сохранённый вход открывает локальные данные даже без сети. Сетевые
/// запросы получают обычный JWT PocketBase. Ключ устройства передаётся
/// только двум маршрутам сессии, в теле POST.
class DevicePocketBase extends PocketBase {
  DevicePocketBase(
    super.baseURL, {
    required DeviceAuthStore store,
    required this.onRevoked,
    super.httpClientFactory,
  }) : _store = store,
       super(authStore: store);

  final DeviceAuthStore _store;
  final void Function() onRevoked;
  Future<void>? _pending;
  bool get remembered => _store.deviceKey.isNotEmpty;

  @override
  Future<T> send<T extends dynamic>(
    String path, {
    String method = 'GET',
    Map<String, String> headers = const {},
    Map<String, dynamic> query = const {},
    Map<String, dynamic> body = const {},
    List<http.MultipartFile> files = const [],
  }) async {
    final sessionRequest =
        path == _restore ||
        path == _forget ||
        path == _refresh ||
        path == _password;
    if (!sessionRequest && remembered && !authStore.isValid) {
      // Не отправляем чтение или запись гостем, пока идёт восстановление.
      final key = _store.deviceKey;
      try {
        await renew();
      } catch (_) {
        // Отказ шлюза на восстановлении не относится к самой операции.
        // В частности, очередь не должна считать её невыполнимой.
        throw ClientException(statusCode: remembered ? 0 : 401);
      }
      if (_store.deviceKey != key || !authStore.isValid) {
        throw ClientException(statusCode: 401);
      }
    }
    final token = authStore.token;
    try {
      return await super.send<T>(
        path,
        method: method,
        headers: headers,
        query: query,
        body: body,
        files: files,
      );
    } on ClientException catch (e) {
      // 401 отдельного API сам по себе не означает выход. Проверяем
      // сессию один раз, не повторяя потенциально неидемпотентную запись.
      if (!sessionRequest &&
          e.statusCode == 401 &&
          remembered &&
          token == authStore.token) {
        await renew();
      }
      rethrow;
    }
  }

  Future<void> renew() =>
      _pending ??= _renew().whenComplete(() => _pending = null);

  Future<void> _renew() async {
    final key = _store.deviceKey;
    final token = authStore.token;
    final uid = authStore.record?.id ?? '';
    if (token.isEmpty) throw ClientException(statusCode: 401);
    bool current() => token == authStore.token && key == _store.deviceKey;
    try {
      final json = await send<Map<String, dynamic>>(
        key.isEmpty ? _refresh : _restore,
        method: 'POST',
        headers: key.isNotEmpty
            ? const {'Authorization': ''}
            : _store.background
            ? const {}
            : _remember,
        body: key.isEmpty ? const {} : {'deviceKey': key},
      ).timeout(const Duration(seconds: 8));
      final auth = RecordAuth.fromJson(json);
      if (!current() ||
          auth.token.isEmpty ||
          auth.record.id.isEmpty ||
          (uid.isNotEmpty && uid != auth.record.id)) {
        throw StateError('Сессия изменилась во время восстановления');
      }
      _store.saveSession(
        auth.token,
        auth.record,
        key.isEmpty ? auth.meta['deviceKey'] as String? ?? '' : key,
      );
    } on ClientException catch (e) {
      final rejected = key.isEmpty
          ? e.response['status'] == 401
          : e.response['code'] == 'device_revoked';
      if (current() && e.statusCode == 401 && rejected) onRevoked();
      rethrow;
    }
  }

  Future<void> forget() async {
    if (!remembered) return;
    try {
      await send<void>(
        _forget,
        method: 'POST',
        headers: const {'Authorization': ''},
        body: {'deviceKey': _store.deviceKey},
      ).timeout(const Duration(seconds: 8));
    } catch (_) {
      // Выход на телефоне работает и без связи.
    }
  }
}

extension DeviceLogin on PocketBase {
  /// Запоздалый ответ действует только для той же учётной записи.
  /// Плановое продление сеанса не меняет владельца.
  bool Function() sessionGuard() {
    final store = authStore;
    if (store is DeviceAuthStore) {
      final revision = store.revision;
      return () => store.revision == revision;
    }
    final before = store.token;
    return () => store.token == before;
  }

  Future<void> refreshSession({bool after401 = false}) async {
    final client = this;
    if (client is DevicePocketBase) {
      // send уже восстановил вход по ключу перед тем, как вернуть 401.
      if (after401 && client.remembered) return;
      return client.renew();
    }
    await collection('users').authRefresh().timeout(const Duration(seconds: 8));
  }

  Future<void> authWithPassword(String email, String password) async {
    final current = sessionGuard();
    final before = authStore.token;
    final json = await send<Map<String, dynamic>>(
      _password,
      method: 'POST',
      headers: _remember,
      body: {'identity': email, 'password': password},
    ).timeout(const Duration(seconds: 20));
    if (!current() || before != authStore.token) {
      throw StateError('Сессия изменилась');
    }
    final auth = RecordAuth.fromJson(json);
    if (auth.token.isEmpty || auth.record.id.isEmpty) {
      throw const FormatException('Нет данных входа');
    }
    final store = authStore;
    if (store is DeviceAuthStore) {
      store.saveSession(
        auth.token,
        auth.record,
        auth.meta['deviceKey'] as String? ?? '',
      );
    } else {
      store.save(auth.token, auth.record);
    }
  }
}
