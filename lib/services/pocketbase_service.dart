import 'dart:async';
import '../fork/battery/battery_share.dart'; // fork: M7
import 'live_location_service.dart';
import 'presence_service.dart';
import '../fork/push/fcm_wake.dart'; // fork: M9
import '../fork/own_name.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:pocketbase/pocketbase.dart';

import '../models/invite_code_state.dart';
import 'centrifugo_service.dart';
import 'widget_owner.dart';
import 'device_session.dart';
import '../fork/ui/session_note.dart';
import 'pb_data_service.dart';
import '../fork/config/endpoints.dart';
import '../fork/e2e/fork_e2e.dart';
import '../fork/http_gateway.dart';
import '../fork/secure_auth_store.dart';

/// Ядро клиента PocketBase — единая точка доступа к нашему self-hosted бэкенду
/// на VPS (миграция Firebase→PocketBase, Этап 6).
///
/// Никакого Firebase: данные/auth/realtime/медиа идут через этот клиент.
/// Сессию и ключ устройства хранит Keystore/Keychain.
class PocketBaseService {
  PocketBaseService._();
  static final PocketBaseService instance = PocketBaseService._();
  factory PocketBaseService() => instance;

  /// Базовый URL PocketBase (HTTPS, Let's Encrypt; домен держит DuckDNS).
  /// Переопределяется под свой бэкенд: `--dart-define=PB_URL=https://...`
  /// По умолчанию — прод-инстанс автора.
  static const String baseUrl = Endpoints.pbUrl; // fork: без дефолта на апстрим

  /// Ключ хранения сериализованной auth-сессии.
  static const String _authPrefsKey = 'pb_auth';

  PocketBase? _pb;
  bool _initialized = false;

  /// Клиент. До [init] обращаться нельзя.
  PocketBase get pb {
    final c = _pb;
    if (c == null) {
      throw StateError('PocketBaseService.init() ещё не вызван');
    }
    return c;
  }

  /// Поднимает клиент и восстанавливает сессию из Keystore/Keychain.
  /// Идемпотентно — повторные вызовы игнорируются.
  Future<void> init({bool background = false}) async {
    if (_initialized) return;
    // fork: сессия в Keystore, а не в SharedPreferences (lib/fork/secure_auth_store.dart).
    final authStore = await ForkSecureAuthStore.open(
      _authPrefsKey,
      server: baseUrl,
      background: background,
    );

    _pb = DevicePocketBase(
      baseUrl,
      store: authStore,
      onRevoked: () {
        if (background) {
          authStore.clear();
          return;
        }
        unawaited(ForkSessionEnd.revoked());
        signOut(revoke: false);
        _revoked.add(null);
      },
      httpClientFactory: ForkE2E.httpClient, // fork: шифрование полей (S9)
    );
    _initialized = true;
    ForkE2E.preload();
    ForkHttpGateway.install(); // fork: сторонние сайты — через свой сервер
    debugPrint('PocketBaseService: init, авторизован=$isLoggedIn');
  }

  /// Стереть сохранённую сессию до [init]: первая установка после удаления
  /// (Keychain на iOS его переживает). false — Keystore не стёрся: старт из-за
  /// этого не стоит, но после [init] надо [signOut], иначе поднимется прошлый
  /// аккаунт (заодно signOut повторит стирание).
  static Future<bool> forgetStoredSession() async {
    try {
      await ForkSecureAuthStore.wipe(_authPrefsKey);
      return true;
    } catch (e) {
      debugPrint('PocketBaseService: сессия не стёрта — $e');
      return false;
    }
  }

  /// Подставить клиент в тесте: сервер отвечает заглушкой.
  @visibleForTesting
  void debugUse(PocketBase client) {
    _pb = client;
    _initialized = true;
  }

  final _revoked = StreamController<void>.broadcast();
  Stream<void> get onRevoked => _revoked.stream;

  /// Для локального профиля достаточно сохранённого входа. За токен
  /// сетевого запроса отвечает DevicePocketBase.
  bool get isLoggedIn {
    final client = _pb;
    if (client is DevicePocketBase && client.remembered) return true;
    return client?.authStore.isValid ?? false;
  }

  /// id текущего юзера = канонический идентификатор в данных (`author_uid`,
  /// `user_uid`, `members[]` ссылаются на него строкой). У мигрированных юзеров
  /// `id` = их прежний uid (через override поля id при импорте), у новых —
  /// авто-id PocketBase. null, если не вошёл.
  String? get userId {
    final id = _pb?.authStore.record?.id;
    if (id != null && id.isNotEmpty) return id;
    // «Полумёртвая» сессия: токен восстановлен и валиден (isValid=true), запросы
    // авторизуются им — загрузка медиа и правки виджета проходят, — но
    // authStore.record не десериализовался (напр. после рестарта/рефреша). Код,
    // гейтящий на userId (в первую очередь MemoryRepository.add), в этом
    // состоянии молча ронял запись: «фото ушло в виджет, но не в воспоминания»,
    // без ошибки. id зашит в payload JWT-токена (claim `id` — тем же полем PB
    // SDK сверяет запись при рефреше), поэтому достаём его оттуда как фолбэк.
    return _uidFromToken();
  }

  /// id из payload JWT-токена сессии (claim `id`), либо null. Fallback для
  /// [userId], когда authStore.record не восстановился, но токен ещё валиден.
  String? _uidFromToken() {
    final token = _pb?.authStore.token;
    if (token == null || token.isEmpty) return null;
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload =
          jsonDecode(utf8.decode(base64Decode(base64.normalize(parts[1]))))
              as Map<String, dynamic>;
      final id = payload['id'];
      return (id is String && id.isNotEmpty) ? id : null;
    } catch (_) {
      return null;
    }
  }

  String? get userEmail => _pb?.authStore.record?.data['email'] as String?;

  /// Своё имя из профиля. Пусто, пока профиль не подтянулся: подставлять почту
  /// вместо имени нельзя — она уедет в чат комнаты просмотра.
  String get userName {
    final rec = _pb?.authStore.record;
    if (rec == null) return '';
    for (final key in const ['display_name', 'name']) {
      final v = rec.data[key];
      // fork: шифр (ключ ещё не открылся) — не имя.
      if (v is String && ForkOwnName.usable(v)) return v.trim();
    }
    return ForkOwnName.value; // fork: имя из локального профиля
  }

  /// Запись текущего юзера (профиль из коллекции users) или null.
  RecordModel? get currentUser => _pb?.authStore.record;

  /// Кто сейчас в сессии: uid при входе и обновлении токена, пустая строка при
  /// выходе, `null` — «не знаю». Слушают те, кому надо реагировать на смену
  /// человека, не дожидаясь перезапуска (данные виджетов рабочего стола).
  ///
  /// Читать `record?.id` напрямую нельзя: он бывает пустым при живом токене
  /// (полумёртвая сессия, см. [userId]). 18.08.2026 на этом стёрлись виджеты у
  /// тестера — пустая запись прочиталась как выход. Правило и разбор токена —
  /// `sessionUidOf` в widget_owner.dart, под тестами.
  Stream<String?> get authChanges =>
      _pb?.authStore.onChange.map(
        (e) => sessionUidOf(token: e.token, recordId: e.record?.id),
      ) ??
      const Stream<String?>.empty();

  /// Сбрасывает сессию (выход). Чистит и persisted-копию (через DeviceAuthStore)
  /// и рвёт WebSocket-соединение Centrifugo (иначе оно бы зациклилось на
  /// рефреше токена с 401 после очистки сессии).
  void signOut({bool revoke = true}) {
    final client = _pb;
    if (revoke && client is DevicePocketBase) unawaited(client.forget());
    // fork: invalidate producers before clearing credentials or switching account.
    ConfirmedInviteCodes.clear();
    ForkPushToken.resetRegistration();
    ForkBattery.instance.stop();
    LiveLocationService.instance.stopForLogout();
    PresenceService.instance.stop();
    _pb?.authStore.clear();
    unawaited(CentrifugoService.instance.reset());
    // Записи, которые мы обновляем по запомненному id (гео, присутствие,
    // «печатает»), принадлежали прошлому аккаунту — забываем их вместе с сессией.
    try {
      PbDataService().forgetCachedRecordIds();
    } catch (_) {
      /* сервис мог быть ещё не создан */
    }
  }
}
