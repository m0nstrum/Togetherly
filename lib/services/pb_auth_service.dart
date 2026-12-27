import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import '../models/session_restore.dart';
import '../utils/auth_failure.dart';
import 'home_widget_service.dart';
import 'device_session.dart';
import 'pocketbase_service.dart';
import '../fork/e2e/fork_e2e.dart';

/// Аутентификация через PocketBase (миграция Firebase→PB, Этап 6, слой Auth).
///
/// Заменяет Firebase Auth. Поддерживает:
///  • email/пароль (регистрация + вход). Входа через Google/Яндекс/Apple в
///    форке нет: только почта.
///
/// Идентичность в данных завязана на `users.id`: `author_uid`/`user_uid`/
/// `members[]` хранят его строкой. У мигрированных юзеров `id` = их прежний uid
/// (проставляется через override поля id при импорте, Этап 5), у НОВЫХ — обычный
/// авто-id PocketBase. Отдельного «uid»-поля нет — id и есть ключ.
class PbAuthService {
  PbAuthService._();
  static final PbAuthService instance = PbAuthService._();
  factory PbAuthService() => instance;

  final PocketBaseService _svc = PocketBaseService();
  PocketBase get _pb => _svc.pb;

  /// Коллекция аккаунтов.
  static const String _usersCol = 'users';

  /// «Мой uid» для слоя данных = `users.id`.
  String? get currentUid => _svc.userId;

  bool get isLoggedIn => _svc.isLoggedIn;

  // Ошибка клиента содержит URL и ответ сервера. Для диагностики достаточно
  // этапа и статуса. Оригинал передаём только вызывающему экрану.
  void _failure(String operation, Object error, {bool report = false}) {
    final status = error is ClientException
        ? 'HTTP ${error.statusCode}'
        : error is TimeoutException
        ? 'timeout'
        : 'failed';
    final message = 'PbAuth.$operation $status';
    debugPrint(message);
    if (report) {
      unawaited(Sentry.captureMessage(message, level: SentryLevel.warning));
    }
  }

  /// Регистрация по email и паролю с восстановлением потерянного ответа.
  Future<RecordModel?> signUpWithEmail({
    required String email,
    required String password,
    required String displayName,
  }) async {
    // Таймаут на сетевые вызовы: на iOS наблюдалась «бесконечная загрузка» —
    // если запрос повисал без таймаута, спиннер регистрации крутился вечно.
    // По таймауту бросаем → экран входа покажет ошибку (а не вечный спиннер).
    // Создание аккаунта тяжелее входа: сервер пишет запись и прогоняет свои
    // обработчики. В вечер 14.08.2026, когда людей набежало тридцать в минуту,
    // ответ шёл по двадцать пять секунд — клиент сдавался на двадцатой, а
    // аккаунт при этом создавался. Человек видел «Сервер не отвечает», жал
    // ещё раз и получал «почта занята»: 408 таких обрывов за десять минут.
    const createTimeout = Duration(seconds: 45);
    final client = _pb;
    final current = client.sessionGuard();
    void checkAccount() {
      if (!identical(client, _pb) || !current()) {
        throw StateError('Сессия изменилась');
      }
    }

    try {
      try {
        await _pb
            .collection(_usersCol)
            .create(
              body: {
                'email': email,
                'password': password,
                'passwordConfirm': password,
                // fork (E2E): имя — не здесь, а после входа шифром личного ключа
                // (_ensureProfile); при создании аккаунта ключей ещё нет.
                'emailVisibility': true,
              },
            )
            .timeout(createTimeout);
      } on TimeoutException catch (timeout, stack) {
        // Ответа не дождались, но запись могла лечь. Проверяем это входом: если
        // пускает — регистрация состоялась, и пугать человека нечем.
        debugPrint('PbAuth: создание не ответило вовремя, проверяем входом');
        try {
          checkAccount();
          await client.authWithPassword(email, password);
        } on ClientException catch (e) {
          // Вход не пустил: создание до сервера так и не дошло, аккаунта нет.
          // Это обрыв связи, а не неверная почта (TOG-16): отказ входа экран
          // регистрации показывал как «Некорректный email».
          if (AuthFailure.of(e) == AuthFailure.badCredentials) {
            Error.throwWithStackTrace(timeout, stack);
          }
          rethrow;
        }
        return await _ensureProfile(displayName: displayName);
      } on ClientException catch (e) {
        // «Почта занята» сразу после нашей же попытки — почти всегда наш
        // предыдущий запрос, который доехал до базы, но не вернулся. Пароль тот
        // же, поэтому пробуем войти; чужой аккаунт с этой почтой вход не пустит,
        // и человек увидит привычный разговор про занятую почту.
        if (AuthFailure.of(e) != AuthFailure.emailTaken) rethrow;
        debugPrint('PbAuth: почта занята, пробуем войти своим же паролем');
        checkAccount();
        await client.authWithPassword(email, password);
        return await _ensureProfile(displayName: displayName);
      }
      // Сразу входим (create не авторизует). Если сервер задумался, пробуем
      // ещё раз: аккаунт уже создан, и терять его из-за одной медленной минуты
      // нельзя — человек получал ошибку и уходил, а почта оставалась занятой.
      // За сутки таких обрывов 18.
      try {
        checkAccount();
        await client.authWithPassword(email, password);
      } on TimeoutException {
        debugPrint('PbAuth: вход после регистрации не успел, пробуем ещё раз');
        checkAccount();
        await client.authWithPassword(email, password);
      }
      return await _ensureProfile(displayName: displayName);
    } catch (e) {
      _failure('signUp', e, report: e is! ClientException && e is! StateError);
      rethrow;
    }
  }

  /// Вход по email/паролю. Профиль возвращается только для этого аккаунта.
  Future<RecordModel?> signInWithEmail({
    required String email,
    required String password,
  }) async {
    // Таймаут: на iOS «бесконечная загрузка» при повисшем без таймаута запросе.
    try {
      await _pb.authWithPassword(email, password);
      return await _ensureProfile();
    } catch (e) {
      final expected =
          e is StateError ||
          (e is ClientException &&
              (e.statusCode == 400 || e.statusCode == 403));
      _failure('signIn', e, report: !expected);
      rethrow;
    }
  }

  /// Смена пароля вошедшим — без письма и без выхода из аккаунта.
  ///
  /// PocketBase требует текущий пароль (`oldPassword`) и после смены меняет
  /// `tokenKey`, то есть гасит ВСЕ выданные сессии, включая нашу. Поэтому
  /// сразу входим заново с новым паролем: иначе человек, сменивший пароль,
  /// оказывается выброшен на экран входа и решает, что что-то сломал.
  Future<void> changePassword({
    required String current,
    required String fresh,
  }) async {
    final client = _pb;
    final same = client.sessionGuard();
    final uid = _svc.userId ?? '';
    final email = (currentProfile()?['email'] ?? '').toString();
    if (uid.isEmpty || email.isEmpty) {
      throw StateError('нет сессии для смены пароля');
    }
    await _pb
        .collection(_usersCol)
        .update(
          uid,
          body: {
            'oldPassword': current,
            'password': fresh,
            'passwordConfirm': fresh,
          },
        );
    if (!identical(client, _pb) || !same() || _svc.userId != uid) {
      throw StateError('Сессия изменилась');
    }
    await client.authWithPassword(email, fresh);
  }

  /// Письмо для сброса пароля.
  ///
  /// Идёт через свой маршрут `/api/auth/password-reset`
  /// (server/internal/handler/email.go): штатный `request-password-reset` ищет почту с
  /// точностью до буквы, и «Anna@gmail.com» с заглавной от клавиатуры не
  /// находил аккаунт «anna@gmail.com» — сервер отвечал «отправлено», а письмо
  /// не уходило (18.09.2026). Штатный путь остаётся запасным на случай сервера
  /// без маршрута.
  Future<void> sendPasswordReset(String email) async {
    try {
      try {
        await _pb.send(
          '/api/auth/password-reset',
          method: 'POST',
          body: {'email': email.trim()},
        );
        return;
      } on ClientException catch (e) {
        if (e.statusCode != 404) rethrow;
      }
      await _pb.collection(_usersCol).requestPasswordReset(email.trim());
    } catch (e) {
      _failure('sendPasswordReset', e);
      rethrow;
    }
  }

  /// Профиль текущего юзера в формате camelCase — совместимо с прежним
  /// `FirebaseService.loadUserProfile` (чтобы экраны входа почти не менялись).
  /// null, если сессии нет. gender может быть null (новый OAuth-юзер до setup).
  Map<String, dynamic>? currentProfile() {
    final rec = _svc.currentUser;
    if (rec == null) return null;
    final d = rec.data;
    String s(dynamic v) => v is String ? v : '';
    final name = s(d['display_name']).isNotEmpty
        ? s(d['display_name'])
        : s(d['name']);
    return {
      'displayName': name,
      'email': s(d['email']).isNotEmpty
          ? s(d['email'])
          : (_svc.userEmail ?? ''),
      'gender': d['gender'],
      'avatarUrl': s(d['avatar_url']),
      // Togetherly+ — серверный флаг: подделать на устройстве нельзя, и он
      // переезжает вместе с аккаунтом на новый телефон.
      'plus': d['plus'] == true,
    };
  }

  int _profileRestoreAt = 0;
  Future<void>? _profileRestoreInflight;

  /// Дотягивает профиль, если сессия «полумёртвая»: токен живой, а записи нет.
  ///
  /// Правило и пауза между попытками — [needsProfileRestore] и
  /// [mayRetryProfileRestore] под тестами. Зовётся при старте и при каждом
  /// возврате в приложение: `signInSilently` бывает один раз за запуск, и его
  /// таймаут на медленной сети оставлял человека без имени и аватара до
  /// перезапуска.
  Future<void> ensureProfileLoaded() async {
    if (!needsProfileRestore(
      hasSession: _svc.isLoggedIn,
      recordId: _svc.currentUser?.id,
    )) {
      return;
    }
    final inflight = _profileRestoreInflight;
    if (inflight != null) return inflight;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!mayRetryProfileRestore(nowMs: now, lastTryMs: _profileRestoreAt)) {
      return;
    }
    _profileRestoreAt = now;
    final fut = () async {
      try {
        await _pb.refreshSession();
      } catch (e) {
        _failure('ensureProfileLoaded', e);
      } finally {
        _profileRestoreInflight = null;
      }
    }();
    _profileRestoreInflight = fut;
    return fut;
  }

  /// На знакомом телефоне с живым токеном запуск не требует сети.
  /// Старую действующую сессию один раз обмениваем на ключ устройства.
  Future<RecordModel?> signInSilently() async {
    if (!_svc.isLoggedIn) return null;
    final client = _pb;
    if (client is DevicePocketBase &&
        client.remembered &&
        client.authStore.isValid) {
      return _svc.currentUser;
    }
    try {
      await client.refreshSession();
    } catch (_) {
      // Сеть, прокси и временные ошибки не отзывают локальный вход.
      debugPrint('Не удалось обновить сессию в фоне');
    }
    return _svc.isLoggedIn ? _svc.currentUser : null;
  }

  /// Выход: рвём сессию и стираем данные виджетов рабочего стола.
  ///
  /// Виджеты хранят фото и подписи пары в общем хранилище устройства, и без
  /// очистки они остаются висеть на столе после смены аккаунта — человек с
  /// двумя аккаунтами видел в новой паре фото из прежней (14.08.2026).
  void signOut() {
    _svc.signOut();
    unawaited(HomeWidgetService.instance.wipeWidgetData());
    unawaited(ForkE2E.reset());
  }

  /// Дозаполняет имя/аватар в профиле, если там пусто (id юзер не трогает —
  /// им управляет PocketBase). Патчит только недостающее.
  Future<RecordModel?> _ensureProfile({
    String? displayName,
    String? avatarUrl,
  }) async {
    final cur = _svc.currentUser;
    if (cur == null) return null;
    final client = _pb;
    final same = client.sessionGuard();
    bool active() => identical(client, _pb) && same() && _svc.userId == cur.id;
    // fork (E2E): профиль — шифром личного ключа. Ключи поднимаем сейчас, а
    // запись из ответа входа (там ещё шифр) перечитываем уже открытой.
    await ForkE2E.ensure(cur.id);
    if (!active()) return null;
    var rec = cur;
    try {
      rec = await _pb.collection(_usersCol).getOne(cur.id);
      if (!active() || rec.id != cur.id) return null;
      _pb.authStore.save(_pb.authStore.token, rec);
    } catch (_) {}
    if (!active()) return null;
    final patch = <String, dynamic>{};

    final curName = rec.data['display_name'];
    if ((curName is! String || curName.isEmpty) &&
        displayName != null &&
        displayName.isNotEmpty) {
      patch['display_name'] = displayName;
    }
    final curAvatar = rec.data['avatar_url'];
    if ((curAvatar is! String || curAvatar.isEmpty) &&
        avatarUrl != null &&
        avatarUrl.isNotEmpty) {
      patch['avatar_url'] = avatarUrl;
    }
    if (patch.isEmpty) return _svc.currentUser;
    try {
      final updated = await _pb
          .collection(_usersCol)
          .update(rec.id, body: patch);
      // AUTH-8: update() возвращает свежую запись, но НЕ трогает authStore.record,
      // поэтому _svc.currentUser/currentProfile() продолжали отдавать старые
      // имя/аватар до следующего authRefresh. Кладём обновлённую запись в стор с
      // тем же токеном — профиль становится актуальным сразу.
      if (!active() || updated.id != cur.id) return null;
      _pb.authStore.save(_pb.authStore.token, updated);
    } catch (e) {
      // AUTH-3: глотание здесь НАМЕРЕННОЕ — дозаполнение имени/аватара это
      // best-effort обогащение, и сбой патча (напр. сетевой) не должен ронять
      // успешный вход. Профиль до-патчится при следующем входе (_ensureProfile
      // вызывается каждый раз). Ошибка видна в debug-логе.
      _failure('profile', e);
    }
    return active() ? _svc.currentUser : null;
  }
}
