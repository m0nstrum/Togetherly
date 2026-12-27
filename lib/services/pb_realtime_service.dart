import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:pocketbase/pocketbase.dart';

import '../models/scope_reconcile.dart';
import 'centrifugo_service.dart';
import 'offline/connectivity_service.dart';
import 'offline/local_store.dart';
import 'offline/outbox_service.dart';
import 'offline/record_scope.dart';
import 'offline/scope_reconciler.dart';
import 'offline/scope_sync.dart';
import 'pocketbase_service.dart';
import 'rt_overlay.dart';
import 'sync_coordinator.dart';

/// Realtime-слой (миграция Firebase→PB, Этап 6; транспорт перенесён с SSE PB на
/// Centrifugo, см. [CentrifugoService] и серверный хук centrifugo.pb.js).
///
/// Начальная загрузка и инкрементальная синхронизация остаются на REST PB (чтения
/// на self-hosted БЕСПЛАТНЫ → списки без лимитов/пагинации; кнопки «обновить» не
/// нужны, см. memory togetherly_pb_realtime_no_limits). А ЖИВЫЕ ДЕЛЬТЫ теперь
/// приходят через Centrifugo (WebSocket): PB на изменение записи публикует дельту
/// в канал пары, клиент её получает. ЗАЧЕМ перенос: SSE PB держал долгоживущие
/// read-транзакции SQLite → WAL не чекпойнтился, PB упирался в CPU.
///
/// Дженерики:
///  • [watchList]   — начальная полная загрузка (`getFullList`) + дельты Centrifugo
///    (create/update/delete мёржатся в локальный список → `Stream<List>`).
///  • [watchRecord] — один документ по id (напр. группа) → `Stream<RecordModel?>`.
///  Обёртки передают `rtChannel` (канал Centrifugo) и `rtMatch` (клиентский фильтр
///  дельт: канал `pair:<id>` несёт изменения всей пары, лишнее отсекаем).
///
/// Ограничение (RT-10): события, пропущенные за время обрыва WebSocket, не
/// переигрываются (history каналов выключен ради экономии RAM). Это закрывает
/// догон (RT-2): каждая живая подписка стоит в [SyncCoordinator] и по
/// переподключению сокета, возврату приложения и возвращению ключа подписи
/// дотягивает пропущенное — кэш-варианты `syncOnce`, in-memory — перечитыванием
/// списка. Плюс ре-синхронизация по возврату сети (`conn.onOnlineChanged`).
/// Означает ли `null` из кэша, что записи нет и на сервере.
///
/// Sembast отвечает на отсутствующую запись сразу, ещё до первого ответа
/// сервера, и этот `null` раньше уходил слушателю наравне с настоящим
/// удалением. Для группы он читался как «пару распустили»: связь обнулялась и
/// исчезала с экрана при живой паре в базе (жалобы 22.08.2026). Настоящее
/// исчезновение приходит либо 404 на getOne, либо delete-дельтой, либо тем, что
/// запись в кэше была и пропала.
bool cacheAbsenceIsReal({
  required bool sawRecord,
  required bool serverSaysGone,
}) => sawRecord || serverSaysGone;

class PbRealtimeService {
  PbRealtimeService._();
  static final PbRealtimeService instance = PbRealtimeService._();
  factory PbRealtimeService() => instance;

  PocketBase get _pb => PocketBaseService().pb;

  /// Есть ли живая сессия: без неё токен канала не выдадут, и подписка лишь
  /// заводит клиент сокета, который крутит переподключения впустую. Тогда
  /// подписку откладываем до следующей попытки ([_noSession]).
  bool get _liveSession {
    try {
      return PocketBaseService().isLoggedIn;
    } catch (_) {
      return false; // тихо: клиент PocketBase ещё не поднят — сессии нет
    }
  }

  /// Подписка отложена до появления сессии: попытка считается неудавшейся,
  /// её повторит обычный backoff.
  static final Exception _noSession = Exception('нет сессии: подписка позже');

  // RT-3 / Фикс #1: общий джиттер-backoff для авто-ретрая подписок. Джиттер
  // критичен — без него после рестарта/моргания PB все клиенты ломятся
  // переподключаться синхронно (thundering herd). 429 (сервер просит
  // притормозить) обрабатывается отдельным длинным полом в самих start().
  static final _rnd = Random();
  static int _backoffMs(int attempt) {
    final base = 1000 * (1 << (attempt > 5 ? 5 : attempt)); // 1,2,4,…,32с
    return base ~/ 2 +
        _rnd.nextInt(base ~/ 2 + 1); // равный джиттер: [base/2, base]
  }

  // ── сравнители для сортировки ───────────────────────────────────────────
  /// ISO-строки сравниваются лексикографически = хронологически.
  static int _strAsc(dynamic a, dynamic b) =>
      (a ?? '').toString().compareTo((b ?? '').toString());
  static int _strDesc(dynamic a, dynamic b) => _strAsc(b, a);

  /// RT-7: безопасное приведение к числу — PB-значение может прийти строкой
  /// (json-колонка, коэрсинг), поэтому жёсткий `as num?` падал. Не-числа → 0.
  static num _asNum(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v) ?? 0;
    return 0;
  }

  static int _numAsc(dynamic a, dynamic b) => _asNum(a).compareTo(_asNum(b));

  /// Живой список записей коллекции по [filter]: полная загрузка + SSE-дельты.
  /// [compare] — сортировка снапшота (по умолчанию без сортировки).
  Stream<List<RecordModel>> watchList(
    String collection, {
    String? filter,
    RecordScope? scope,
    int Function(RecordModel, RecordModel)? compare,
    String? rtChannel,
    bool Function(RecordModel)? rtMatch,
    int? windowLimit,
    String? windowSort,
    bool reconcile = false,
    bool pollWithoutSocket = false,
  }) {
    // Offline-first: при наличии [scope] поток обслуживается из локального кэша
    // (sembast), а сеть лишь досыпает изменения. Без [scope] — прежнее in-memory
    // поведение (не-переведённые обёртки + live-only коллекции).
    // [rtChannel]/[rtMatch] — канал Centrifugo и клиентский фильтр дельт (канал
    // pair:<id> несёт изменения всей пары, лишнее отсекаем по collection+match).
    // [windowLimit]/[windowSort] — «ленивый» режим (чат): начальная выборка лишь
    // новейших windowLimit записей (sort=windowSort), а не всей истории; догрузка
    // старых — повторная подписка с бо́льшим лимитом (см. chat_screen `_loadMore`).
    if (scope != null) {
      return _watchCached(
        collection,
        filter,
        scope,
        compare,
        rtChannel,
        rtMatch,
        windowLimit,
        windowSort,
        reconcile,
        pollWithoutSocket,
      );
    }
    final byId = <String, RecordModel>{};
    UnsubscribeFunc? unsub;
    // Гонка: слушатель может отписаться (onCancel), пока ещё идёт начальная
    // загрузка/подписка в start(). Тогда unsub ещё null → onCancel ничего не
    // отменяет, а subscribe() резолвится позже и оставляет живую SSE-подписку
    // навсегда (утечка). Флаг закрывает гонку: если отменили во время старта,
    // только что созданную подписку рвём и не сохраняем.
    var cancelled = false;
    var attempt = 0; // RT-3: счётчик попыток для backoff-ретрая
    SyncHandle? catchUp;
    var loaded = false; // первая загрузка удалась — догону есть что обновлять
    // RT-4: подписка ставится ДО загрузки. Дельты, пришедшие, пока загрузка
    // (первая или догон) ждёт ответа, копятся здесь и ложатся поверх снимка
    // сервера — только те, что не старее его ([overlayDeltas]).
    Map<String, BufferedDelta>? duringLoad;
    // Подписка подтвердилась сервером, пока шла первая загрузка: снимок мог
    // быть снят до неё — после загрузки дотягиваем ещё раз.
    var resyncAfterLoad = false;
    late StreamController<List<RecordModel>> ctrl;
    late Future<void> Function() refetch;

    List<RecordModel> snapshot() {
      final list = byId.values.toList();
      if (compare != null) list.sort(compare);
      return list;
    }

    Future<void> start() async {
      cancelled = false;
      try {
        // Дельты из Centrifugo (вместо SSE PB). Канал несёт изменения всей пары;
        // фильтр по collection+match делает CentrifugoService. Без rtChannel —
        // только загрузка (realtime не подключаем). Подписка — до загрузки
        // (RT-4): иначе изменение между ответом сервера и подпиской терялось.
        if (rtChannel != null && unsub == null && _liveSession) {
          final wasLive = CentrifugoService.instance.isSubscribed(rtChannel);
          final u = await CentrifugoService.instance.subscribeDelta(
            rtChannel,
            collection,
            (e) {
              final rec = e.record;
              if (rec == null) return;
              final buffer = duringLoad;
              if (buffer != null)
                buffer[rec.id] = (action: e.action, record: rec);
              if (!loaded) return; // ляжет поверх первой загрузки
              overlayDeltas(byId, [(action: e.action, record: rec)]);
              if (!ctrl.isClosed) ctrl.add(snapshot());
            },
            match: rtMatch,
          );
          if (cancelled) {
            await u(); // отменили, пока подписывались — рвём и не сохраняем
            return;
          }
          unsub = u;
          if (!wasLive) {
            unawaited(
              CentrifugoService.instance.whenSubscribed(rtChannel).then((ok) {
                if (!ok || cancelled) return;
                if (loaded) {
                  unawaited(refetch());
                } else {
                  resyncAfterLoad = true;
                }
              }),
            );
          }
        }
        // Фикс #1: начальную ПОЛНУЮ загрузку делаем только если снапшота ещё нет.
        // На ретрае (подписка отвалилась, но данные уже есть) НЕ перекачиваем весь
        // список заново — лишь переподписываемся. Убирает «перекачать всё» при
        // каждом обрыве и снимает часть нагрузки thundering herd после рестарта PB.
        if (!loaded) {
          final buffer = duringLoad ??= {};
          final initial = await _pb
              .collection(collection)
              .getFullList(filter: filter);
          if (cancelled) return;
          byId
            ..clear()
            ..addEntries(initial.map((r) => MapEntry(r.id, r)));
          overlayDeltas(byId, buffer.values);
          duringLoad = null;
          loaded = true;
          if (!ctrl.isClosed) ctrl.add(snapshot());
          if (resyncAfterLoad) {
            resyncAfterLoad = false;
            unawaited(refetch());
          }
        }
        if (rtChannel != null && unsub == null) throw _noSession;
        attempt = 0; // успех — сбрасываем backoff
      } catch (err) {
        // RT-3: вместо «застрять в ошибке навсегда» — авто-ретрай с экспоненциальным
        // backoff (1,2,4,…,32с), пока стрим жив и не отменён. Транзиентные сетевые
        // сбои/недоступность PB самовосстанавливаются без ручного «обновить».
        debugPrint(
          'PbRealtime.watchList($collection) failed (attempt $attempt): $err',
        );
        if (cancelled || ctrl.isClosed || !ctrl.hasListener) return;
        // Фикс #1: backoff с джиттером (не синхронно); на 429 — длинный пол 30–60с.
        final is429 = err is ClientException && err.statusCode == 429;
        final delayMs = is429
            ? 30000 + _rnd.nextInt(30000)
            : _backoffMs(attempt);
        attempt++;
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (!cancelled && !ctrl.isClosed && ctrl.hasListener) start();
        });
      }
    }

    // Подписка переживает обрыв сокета молча: события, случившиеся в разрыв,
    // не придут никогда. По поводам [SyncCoordinator] перечитываем список
    // целиком (RT-2). По одному: догон по подтверждению подписки и догон
    // координатора не идут вперехлёст ([singleFlight]).
    refetch = singleFlight(() async {
      if (cancelled || ctrl.isClosed || !ctrl.hasListener || !loaded) {
        return; // первая загрузка ещё идёт или упала — её добьёт ретрай start()
      }
      final live = duringLoad = {};
      try {
        final fresh = await _pb
            .collection(collection)
            .getFullList(filter: filter)
            .timeout(const Duration(seconds: 12));
        if (cancelled || ctrl.isClosed) return;
        byId
          ..clear()
          ..addEntries(fresh.map((r) => MapEntry(r.id, r)));
        overlayDeltas(byId, live.values);
        ctrl.add(snapshot());
      } catch (e) {
        debugPrint('PbRealtime.watchList($collection) догон: $e');
      } finally {
        if (identical(duringLoad, live)) duringLoad = null;
      }
    });

    ctrl = StreamController<List<RecordModel>>.broadcast(
      onListen: () {
        if (rtChannel != null) {
          catchUp = SyncCoordinator.instance.register(
            sync: refetch,
            channel: rtChannel,
          );
        }
        start();
      },
      onCancel: () async {
        cancelled = true;
        catchUp?.dispose();
        catchUp = null;
        await unsub?.call();
        unsub = null;
      },
    );
    return ctrl.stream;
  }

  /// Живой одиночный документ по id (напр. group-doc). delete → null.
  /// [useCache]=true → offline-first кэш-вариант (sembast + сеть в фоне).
  Stream<RecordModel?> watchRecord(
    String collection,
    String id, {
    bool useCache = false,
    String? rtChannel,
  }) {
    if (useCache) return _watchRecordCached(collection, id, rtChannel);
    UnsubscribeFunc? unsub;
    var cancelled =
        false; // та же гонка отписки-во-время-старта, что в watchList
    var attempt = 0; // RT-3: счётчик попыток для backoff-ретрая
    var loaded =
        false; // Фикс #1: начальный getOne уже сделан — на ретрае пропускаем
    SyncHandle? catchUp;
    // RT-4: последняя дельта, пришедшая, пока getOne ждёт ответа (первая
    // загрузка или догон). Ответ сервера мог быть снят раньше неё — побеждает
    // более свежая версия ([pickFresher]).
    var loading = false;
    BufferedDelta? duringLoad;
    var resyncAfterLoad = false;
    late StreamController<RecordModel?> ctrl;
    late Future<void> Function() refetch;

    /// getOne c наложением дельт, пришедших во время запроса. 404 → null.
    Future<({RecordModel? record, bool gone})?> load({
      Duration? timeout,
    }) async {
      loading = true;
      duringLoad = null;
      try {
        RecordModel? rec;
        try {
          final f = _pb.collection(collection).getOne(id);
          rec = await (timeout == null ? f : f.timeout(timeout));
        } on ClientException catch (e) {
          if (e.statusCode != 404) rethrow;
        }
        if (cancelled || ctrl.isClosed) return null;
        return pickFresher(loaded: rec, delta: duringLoad);
      } finally {
        loading = false;
        duringLoad = null;
      }
    }

    Future<void> start() async {
      cancelled = false;
      try {
        // Дельты одного документа из Centrifugo. match по id — на канале пары
        // может быть несколько записей коллекции, нам нужна ровно эта.
        // Подписка — до загрузки (RT-4): иначе правка между ответом getOne и
        // подпиской терялась.
        if (rtChannel != null && unsub == null && _liveSession) {
          final wasLive = CentrifugoService.instance.isSubscribed(rtChannel);
          final u = await CentrifugoService.instance.subscribeDelta(
            rtChannel,
            collection,
            (e) {
              final rec = e.record;
              if (loading && rec != null) {
                duringLoad = (action: e.action, record: rec);
              }
              if (!loaded) return; // решит первая загрузка
              if (e.action == 'delete') {
                if (!ctrl.isClosed) ctrl.add(null);
              } else if (rec != null && !ctrl.isClosed) {
                ctrl.add(rec);
              }
            },
            match: (r) => r.id == id,
          );
          if (cancelled) {
            await u();
            return;
          }
          unsub = u;
          if (!wasLive) {
            unawaited(
              CentrifugoService.instance.whenSubscribed(rtChannel).then((ok) {
                if (!ok || cancelled) return;
                if (loaded) {
                  unawaited(refetch());
                } else {
                  resyncAfterLoad = true;
                }
              }),
            );
          }
        }
        // Фикс #1: начальный getOne только если ещё не грузили. На ретрае
        // (подписка отвалилась, запись уже есть) — лишь переподписываемся.
        if (!loaded) {
          final got = await load();
          if (got == null) return;
          if (!ctrl.isClosed) ctrl.add(got.record);
          loaded = true;
          if (resyncAfterLoad) {
            resyncAfterLoad = false;
            unawaited(refetch());
          }
        }
        if (rtChannel != null && unsub == null) throw _noSession;
        attempt = 0; // успех — сбрасываем backoff
      } catch (err) {
        // RT-3: авто-ретрай с backoff (1,2,4,…,32с) вместо застревания в ошибке.
        debugPrint(
          'PbRealtime.watchRecord($collection/$id) failed (attempt $attempt): $err',
        );
        if (cancelled || ctrl.isClosed || !ctrl.hasListener) return;
        // Фикс #1: backoff с джиттером; на 429 — длинный пол 30–60с.
        final is429 = err is ClientException && err.statusCode == 429;
        final delayMs = is429
            ? 30000 + _rnd.nextInt(30000)
            : _backoffMs(attempt);
        attempt++;
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (!cancelled && !ctrl.isClosed && ctrl.hasListener) start();
        });
      }
    }

    // Догон пропущенного мимо сокета (RT-2): перечитываем документ.
    refetch = singleFlight(() async {
      if (cancelled || ctrl.isClosed || !ctrl.hasListener || !loaded) return;
      try {
        final got = await load(timeout: const Duration(seconds: 12));
        if (got != null && !ctrl.isClosed) ctrl.add(got.record);
      } catch (e) {
        debugPrint('PbRealtime.watchRecord($collection/$id) догон: $e');
      }
    });

    ctrl = StreamController<RecordModel?>.broadcast(
      onListen: () {
        if (rtChannel != null) {
          catchUp = SyncCoordinator.instance.register(
            sync: refetch,
            channel: rtChannel,
          );
        }
        start();
      },
      onCancel: () async {
        cancelled = true;
        catchUp?.dispose();
        catchUp = null;
        await unsub?.call();
        unsub = null;
      },
    );
    return ctrl.stream;
  }

  // ── offline-first: кэш-ориентированные варианты ───────────────────────────
  /// Кэш-бэкенд для [watchList]: поток из локального кэша (sembast) + фоновая
  /// инкрементальная синхронизация (дельта по `updated` — уже загруженное
  /// повторно НЕ качаем) + SSE-дельты прямо в кэш. UI всегда читает из кэша →
  /// мгновенно и офлайн. [networkFilter] — «контейнерный» фильтр (шире scope:
  /// без soft-delete-флагов), чтобы мягкие удаления долетали дельтой как
  /// надгробия; из выдачи их прячет [scope].
  Stream<List<RecordModel>> _watchCached(
    String collection,
    String? networkFilter,
    RecordScope scope,
    int Function(RecordModel, RecordModel)? compare,
    String? rtChannel,
    bool Function(RecordModel)? rtMatch,
    int? windowLimit,
    String? windowSort,
    bool reconcile,
    bool pollWithoutSocket,
  ) {
    final store = LocalStore.instance;
    final conn = ConnectivityService.instance;
    UnsubscribeFunc? unsub;
    StreamSubscription<List<RecordModel>>? cacheSub;
    StreamSubscription<bool>? connSub;
    SyncHandle? catchUp;
    var cancelled = false;
    var attempt = 0;
    // Дельты, пришедшие, пока идёт синхронизация: страница сервера могла быть
    // снята раньше них и записать в кэш старое. После синхронизации их
    // накладываем ещё раз.
    var syncing = 0;
    final duringSync = <String, RtEvent>{};
    // RT-6: записи, чья серверная версия пришла поверх неотправленной своей
    // правки и легла лишь слиянием. После отправки правки их перечитываем.
    final deferred = <String>{};
    void defer(String id) => deferred.add(id);
    StreamSubscription<Set<String>>? settledSub;
    late StreamController<List<RecordModel>> ctrl;

    // Инкрементальная синхронизация: при первом разе — постранично всё (по
    // `updated`), далее — только `updated > водяной_знак` (страницами). Каждую
    // страницу сразу применяем в кэш (прогрессивно, не одним блобом).
    Future<void> syncOnce() async {
      // Ленивый режим (чат): тянем ТОЛЬКО новейшие windowLimit записей (sort по
      // windowSort, напр. '-ts'), без пагинации всей истории и без водяного знака.
      // Догрузку старых делает UI повторной подпиской с бо́льшим лимитом
      // (chat_screen `_loadMore` → `_limit += _kPageSize`). Живые новые приходят
      // дельтой Centrifugo (подписка ниже). Кэш накапливает просмотренное.
      if (windowLimit != null) {
        // Per-request таймаут: если writer сервера придушен (столл до 30с — см.
        // p99-инцидент), getList не должен висеть на ПЕРВОЙ загрузке (пустой кэш).
        // По таймауту бросаем → ловит catch в startNetwork → backoff-ретрай; стрим
        // жив, а cache-first эмиссия уже показала кэш.
        final res = await _pb
            .collection(collection)
            .getList(
              page: 1,
              perPage: windowLimit,
              filter: networkFilter ?? '',
              sort: windowSort ?? '-updated',
            )
            .timeout(const Duration(seconds: 12));
        if (cancelled) return;
        final toApply = <RecordModel>[];
        for (final r in res.items) {
          if (OutboxService.instance.isPending(collection, r.id)) {
            await applyOverPending(
              store: store,
              outbox: OutboxService.instance,
              collection: collection,
              record: r,
            );
            defer(r.id);
          } else {
            toApply.add(r);
          }
        }
        if (toApply.isNotEmpty) {
          await store.applyDelta(collection, toApply, skipOlder: true);
        }
        return;
      }
      await syncScopeIncremental(
        store: store,
        outbox: OutboxService.instance,
        collection: collection,
        token: scope.token,
        baseFilter: networkFilter ?? '',
        afterWatermark: (wm) => _pb.filter('updated > {:w}', {'w': wm}),
        // Per-request таймаут (как выше): застрявший getList → таймаут → ретрай,
        // а не вечный hang страницы под серверным столлом.
        fetchPage: (filter, page) => _pb
            .collection(collection)
            .getList(page: page, perPage: 200, filter: filter, sort: 'updated')
            .timeout(const Duration(seconds: 12)),
        cancelled: () => cancelled,
        onDeferred: defer,
      );
    }

    /// Сверка состава: что есть на сервере, то и остаётся в кэше.
    ///
    /// Нужна там, где записи удаляются НАСОВСЕМ: инкремент по `updated`
    /// удалённую строку не приносит, а событие `delete` мимо оборванного
    /// сокета не догнать ничем. Пара удаляет воспоминание у себя, а у
    /// партнёра оно живёт вечно — жалоба 19 августа 2026.
    Future<void> reconcileOnce() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final last = await store.lastReconcileAt(scope.token);
      if (!mayReconcileScope(nowMs: now, lastAtMs: last)) return;
      final done = await reconcileWithServer(
        store: store,
        outbox: OutboxService.instance,
        collection: collection,
        scope: scope,
        fetchServer: () async {
          final serverRecords = <RecordModel>[];
          var page = 1;
          while (!cancelled) {
            final res = await _pb
                .collection(collection)
                .getList(
                  page: page,
                  perPage: 200,
                  filter: networkFilter ?? '',
                  sort: 'id',
                )
                .timeout(const Duration(seconds: 12));
            serverRecords.addAll(res.items);
            if (res.items.isEmpty || page >= res.totalPages) break;
            page++;
          }
          return cancelled ? null : serverRecords;
        },
      );
      if (done) await store.setReconcileAt(scope.token, now);
    }

    Future<void> syncGuarded() async {
      syncing++;
      try {
        await syncOnce();
      } finally {
        syncing--;
        final live = duringSync.values.toList();
        if (syncing == 0) duringSync.clear();
        for (final e in live) {
          await applyLiveDelta(
            store: store,
            outbox: OutboxService.instance,
            collection: collection,
            action: e.action,
            record: e.record!,
            onDeferred: defer,
          );
        }
      }
    }

    // Правка ушла из очереди: отложенные записи перечитываем с сервера, а не
    // считаем свою версию окончательной (RT-6).
    Future<void> refetchDeferred(Set<String> keys) async {
      for (final key in keys) {
        final sep = key.indexOf(':');
        if (sep < 0 || key.substring(0, sep) != collection) continue;
        final id = key.substring(sep + 1);
        if (!deferred.remove(id) || cancelled || !conn.isOnline) continue;
        try {
          await refetchSettled(
            store: store,
            outbox: OutboxService.instance,
            collection: collection,
            id: id,
            cancelled: () => cancelled,
            fetch: (id) async {
              try {
                return await _pb
                    .collection(collection)
                    .getOne(id)
                    .timeout(const Duration(seconds: 12));
              } on ClientException catch (e) {
                if (e.statusCode == 404) return null;
                rethrow;
              }
            },
          );
        } catch (e) {
          // Не вышло — следующий догон по водяному знаку не поможет (знак
          // запись уже миновал), поэтому оставляем её в отложенных.
          deferred.add(id);
          debugPrint(
            'PbRealtime._watchCached($collection/$id) после отправки: $e',
          );
        }
      }
    }

    Future<void> startNetwork() async {
      if (cancelled || !conn.isOnline) return;
      try {
        // Подписка — ДО синхронизации (RT-4): дельта, пришедшая между ответом
        // сервера и подпиской, иначе терялась до следующего догона. Пока идёт
        // синхронизация, дельты копятся в duringSync и ложатся поверх неё.
        Object? subscribeError;
        if (unsub == null && rtChannel != null && _liveSession) {
          try {
            final wasLive = CentrifugoService.instance.isSubscribed(rtChannel);
            final u = await CentrifugoService.instance.subscribeDelta(
              rtChannel,
              collection,
              (e) {
                final rec = e.record;
                if (rec == null) return;
                if (syncing > 0) duringSync[rec.id] = e;
                // Только в кэш: водяной знак двигает лишь syncOnce (RT-1).
                unawaited(
                  applyLiveDelta(
                    store: store,
                    outbox: OutboxService.instance,
                    collection: collection,
                    action: e.action,
                    record: rec,
                    onDeferred: defer,
                  ),
                );
              },
              match: rtMatch,
            );
            if (cancelled) {
              await u();
              return;
            }
            unsub = u;
            // Сервер подтвердит подписку позже: что случилось до этого, в
            // сокет не придёт — дотягиваем инкрементом (дёшево, по знаку).
            if (!wasLive) {
              unawaited(
                CentrifugoService.instance.whenSubscribed(rtChannel).then((
                  ok,
                ) async {
                  if (!ok || cancelled || !conn.isOnline) return;
                  try {
                    await syncGuarded();
                  } catch (e) {
                    debugPrint(
                      'PbRealtime._watchCached($collection) догон подписки: $e',
                    );
                  }
                }),
              );
            }
          } catch (err) {
            // Кэш всё равно досинхронизируем, а подписку повторит backoff ниже.
            subscribeError = err;
          }
        }
        await syncGuarded();
        if (cancelled) return;
        if (reconcile) await reconcileOnce();
        if (cancelled) return;
        if (subscribeError != null) throw subscribeError;
        if (rtChannel != null && unsub == null) throw _noSession;
        attempt = 0;
      } catch (err) {
        debugPrint(
          'PbRealtime._watchCached($collection) failed (attempt $attempt): $err',
        );
        if (cancelled || ctrl.isClosed || !ctrl.hasListener) return;
        final is429 = err is ClientException && err.statusCode == 429;
        final delayMs = is429
            ? 30000 + _rnd.nextInt(30000)
            : _backoffMs(attempt);
        attempt++;
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (!cancelled && !ctrl.isClosed && ctrl.hasListener) startNetwork();
        });
      }
    }

    ctrl = StreamController<List<RecordModel>>.broadcast(
      onListen: () {
        cancelled = false;
        cacheSub = store.watchScope(collection, scope, compare: compare).listen(
          (list) {
            if (!ctrl.isClosed) ctrl.add(list);
          },
        );
        settledSub = OutboxService.instance.settled.listen(
          (keys) => unawaited(refetchDeferred(keys)),
        );
        startNetwork();
        // Переподключение сети → догоняем пропущенные изменения (дельта) и при
        // необходимости пере-подписываемся (закрывает RT-10 на офлайн-окне).
        connSub = conn.onOnlineChanged.listen((online) {
          if (online && !cancelled) startNetwork();
        });
        // Открытый список дотягивает то, что прошло мимо сокета (TOG-17,
        // RT-2): после переподключения, по возврату приложения и когда снова
        // доступен ключ подписи. Без этого изменения партнёра, случившиеся в
        // разрыв, ждали смены сети устройства. Чат вдобавок, пока сокета нет,
        // дотягивает раз в 15 секунд ([pollWithoutSocket]).
        catchUp = SyncCoordinator.instance.register(
          sync: () async {
            if (cancelled || !conn.isOnline) return;
            await syncGuarded();
            if (reconcile && !cancelled) await reconcileOnce();
          },
          channel: rtChannel,
          pollWithoutSocket: pollWithoutSocket,
        );
      },
      onCancel: () async {
        cancelled = true;
        catchUp?.dispose();
        catchUp = null;
        await cacheSub?.cancel();
        cacheSub = null;
        await connSub?.cancel();
        connSub = null;
        await settledSub?.cancel();
        settledSub = null;
        await unsub?.call();
        unsub = null;
      },
    );
    return ctrl.stream;
  }

  /// Кэш-бэкенд для [watchRecord] (одиночный документ, напр. группа).
  Stream<RecordModel?> _watchRecordCached(
    String collection,
    String id,
    String? rtChannel,
  ) {
    final store = LocalStore.instance;
    final conn = ConnectivityService.instance;
    UnsubscribeFunc? unsub;
    StreamSubscription<RecordModel?>? cacheSub;
    StreamSubscription<bool>? connSub;
    var cancelled = false;
    var attempt = 0;
    // Пустой кэш ≠ «записи нет»: см. [cacheAbsenceIsReal].
    var sawRecord = false;
    var serverSaysGone = false;
    SyncHandle? catchUp;
    // Счётчики дельт: 404 на getOne старее дельты, пришедшей во время
    // запроса, а удаление во время запроса его ответ не воскрешает — сверять
    // `updated` с удалённой записью в кэше уже не с чем.
    var deltas = 0;
    var deletes = 0;
    // RT-6: серверная версия пришла поверх неотправленной своей правки —
    // после отправки запись перечитываем.
    var deferred = false;
    StreamSubscription<Set<String>>? settledSub;
    late StreamController<RecordModel?> ctrl;
    final outbox = OutboxService.instance;

    Future<void> fetchOnce() async {
      final seen = deltas;
      final seenDeletes = deletes;
      try {
        final rec = await _pb
            .collection(collection)
            .getOne(id)
            .timeout(const Duration(seconds: 12));
        if (cancelled || deletes != seenDeletes) return;
        // Ответ кладётся как живая дельта: не старее кэша (RT-4) и, пока своя
        // правка в очереди, слиянием по полям — оптимистичное изменение не
        // «откатывается» (маскот не телепортируется назад), а правка
        // партнёра в другом поле не теряется (RT-6).
        await applyLiveDelta(
          store: store,
          outbox: outbox,
          collection: collection,
          action: 'update',
          record: rec,
          onDeferred: (_) => deferred = true,
        );
      } on ClientException catch (e) {
        if (e.statusCode == 404) {
          if (deltas != seen) return;
          serverSaysGone = true;
          if (!outbox.isPending(collection, id)) {
            await store.deleteRecord(collection, id);
          } else {
            deferred = true;
            if (!ctrl.isClosed) ctrl.add(null);
          }
        } else {
          rethrow;
        }
      }
    }

    Future<void> startNetwork() async {
      if (cancelled || !conn.isOnline) return;
      try {
        // Подписка — до getOne (RT-4): правка между ответом и подпиской иначе
        // терялась. Ответ старее дельты кэш не откатит (applyLiveDelta).
        Object? subscribeError;
        if (unsub == null && rtChannel != null && _liveSession) {
          try {
            final wasLive = CentrifugoService.instance.isSubscribed(rtChannel);
            final u = await CentrifugoService.instance.subscribeDelta(
              rtChannel,
              collection,
              (e) {
                deltas++;
                if (e.action == 'delete') deletes++;
                final rec = e.record;
                if (rec == null) return;
                if (e.action == 'delete' && !outbox.isPending(collection, id)) {
                  serverSaysGone = true;
                }
                unawaited(
                  applyLiveDelta(
                    store: store,
                    outbox: outbox,
                    collection: collection,
                    action: e.action,
                    record: rec,
                    onDeferred: (_) => deferred = true,
                  ),
                );
              },
              match: (r) => r.id == id,
            );
            if (cancelled) {
              await u();
              return;
            }
            unsub = u;
            if (!wasLive) {
              unawaited(
                CentrifugoService.instance.whenSubscribed(rtChannel).then((
                  ok,
                ) async {
                  if (!ok || cancelled || !conn.isOnline) return;
                  try {
                    await fetchOnce();
                  } catch (e) {
                    debugPrint(
                      'PbRealtime._watchRecordCached($collection/$id) догон подписки: $e',
                    );
                  }
                }),
              );
            }
          } catch (err) {
            subscribeError = err; // getOne всё равно делаем, подписку — ретраем
          }
        }
        await fetchOnce();
        if (cancelled) return;
        if (subscribeError != null) throw subscribeError;
        if (rtChannel != null && unsub == null) throw _noSession;
        attempt = 0;
      } catch (err) {
        debugPrint(
          'PbRealtime._watchRecordCached($collection/$id) failed (attempt $attempt): $err',
        );
        if (cancelled || ctrl.isClosed || !ctrl.hasListener) return;
        final is429 = err is ClientException && err.statusCode == 429;
        final delayMs = is429
            ? 30000 + _rnd.nextInt(30000)
            : _backoffMs(attempt);
        attempt++;
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (!cancelled && !ctrl.isClosed && ctrl.hasListener) startNetwork();
        });
      }
    }

    ctrl = StreamController<RecordModel?>.broadcast(
      onListen: () {
        cancelled = false;
        cacheSub = store.watchRecord(collection, id).listen((rec) {
          if (rec != null) sawRecord = true;
          // Молчим, пока пустота в кэше ничего не доказывает: слушатель группы
          // читает `null` как роспуск пары.
          if (rec == null &&
              !cacheAbsenceIsReal(
                sawRecord: sawRecord,
                serverSaysGone: serverSaysGone,
              )) {
            return;
          }
          if (!ctrl.isClosed) ctrl.add(rec);
        });
        // Своя правка ушла из очереди, а серверную версию мы лишь сливали —
        // перечитываем документ, а не считаем свою версию окончательной.
        settledSub = outbox.settled.listen((keys) {
          if (!deferred || !keys.contains('$collection:$id')) return;
          if (cancelled ||
              !conn.isOnline ||
              outbox.isPoisoned(collection, id)) {
            return;
          }
          deferred = false;
          unawaited(
            fetchOnce().catchError((Object e) {
              deferred = true;
              debugPrint(
                'PbRealtime._watchRecordCached($collection/$id) после отправки: $e',
              );
            }),
          );
        });
        startNetwork();
        connSub = conn.onOnlineChanged.listen((online) {
          if (online && !cancelled) startNetwork();
        });
        // Догон пропущенного мимо сокета (RT-2): документ пары и прочие
        // одиночные записи перечитываются по поводам координатора.
        catchUp = SyncCoordinator.instance.register(
          sync: () async {
            if (cancelled || !conn.isOnline) return;
            await fetchOnce();
          },
          channel: rtChannel,
        );
      },
      onCancel: () async {
        cancelled = true;
        catchUp?.dispose();
        catchUp = null;
        await cacheSub?.cancel();
        cacheSub = null;
        await connSub?.cancel();
        connSub = null;
        await settledSub?.cancel();
        settledSub = null;
        await unsub?.call();
        unsub = null;
      },
    );
    return ctrl.stream;
  }

  // ── типизированные обёртки (фильтр+сортировка под каждую сущность) ───────
  /// Группа (метаданные пары) — live. Замена listenToPair.
  Stream<RecordModel?> watchGroup(String groupId) => watchRecord(
    'groups',
    groupId,
    useCache: true,
    rtChannel: 'pair:$groupId',
  );

  /// Живой список всех активных групп пользователя — замена Firestore user-doc
  /// листенера (pairIds). Членство в PB = массив `groups.members`, поэтому новые
  /// пары и выход партнёра приезжают как create/delete в этом отфильтрованном
  /// списке. Используется ConnectionsManager для обнаружения пар.
  Stream<List<RecordModel>> watchMyGroups(String uid) => watchList(
    'groups',
    // Сетевой фильтр шире scope: тянем и распущенные (как надгробия), чтобы
    // офлайн-роспуск долетал дельтой; из списка их прячет scope.
    filter: _pb.filter('members ~ {:u}', {'u': uid}),
    scope: RecordScope(
      'mygroups:u=$uid',
      contains: {'members': uid},
      equals: {'disbanded': false},
    ),
    // Изменения групп сервер шлёт в user:<member> (см. centrifugo.pb.js) →
    // появление новой пары/выход партнёра приезжает на свой user-канал.
    rtChannel: 'user:$uid',
  );

  /// Состояние co-watch сеанса (id=pairId) → запись|null (null = сеанс завершён).
  Stream<RecordModel?> watchSession(String pairId) =>
      watchRecord('live_sessions', pairId, rtChannel: 'pair:$pairId');

  /// Презенс сеанса — записи участников (свежесть оценивает вызывающий).
  Stream<List<RecordModel>> watchSessionPresence(String pairId) => watchList(
    'live_session_presence',
    filter: _pb.filter('pair_id = {:p}', {'p': pairId}),
    rtChannel: 'pair:$pairId',
  );

  /// Чат сеанса — старые сверху (по ts).
  Stream<List<RecordModel>> watchSessionChat(String pairId) => watchList(
    'live_session_chat',
    filter: _pb.filter('pair_id = {:p}', {'p': pairId}),
    compare: (a, b) => _numAsc(a.data['ts'], b.data['ts']),
    rtChannel: 'pair:$pairId',
  );

  /// Точка live-локации участника [uid] в канале пары → запись|null.
  Stream<RecordModel?> watchLivePoint(String channel, String uid) => watchList(
    'live_location',
    filter: _pb.filter('channel = {:c} && user_uid = {:u}', {
      'c': channel,
      'u': uid,
    }),
    rtChannel: 'loc:$channel',
    rtMatch: (r) => r.data['user_uid'] == uid,
  ).map((rows) => rows.isEmpty ? null : rows.first);

  /// Презенс «онлайн» пользователя [uid] → запись|null (seen_at, heartbeat+TTL).
  Stream<RecordModel?> watchPresence(String uid) => watchList(
    'user_presence',
    filter: _pb.filter('user_uid = {:u}', {'u': uid}),
    rtChannel: 'user:$uid',
  ).map((rows) => rows.isEmpty ? null : rows.first);

  /// Активное приглашение co-watch (json-поле `groups.active_session`) → Map|null.
  /// Де-дуп по сырому значению: group-док шлёт событие на любое изменение, а
  /// баннер приглашения должен реагировать только на смену active_session.
  Stream<Map<String, dynamic>?> watchActiveSession(String groupId) {
    String? prevSig;
    return watchGroup(groupId)
        .map((rec) => rec?.data['active_session'])
        .where((raw) {
          final sig = raw?.toString() ?? '';
          if (sig == prevSig) return false;
          prevSig = sig;
          return true;
        })
        .map((raw) => raw is Map ? Map<String, dynamic>.from(raw) : null);
  }

  /// Лента воспоминаний — БЕЗ лимита, новые сверху, soft-deleted скрыты.
  Stream<List<RecordModel>> watchMemories(String groupId) => watchList(
    'memories',
    // Шире scope (без deleted): мягкое удаление долетает дельтой как
    // надгробие, из ленты его прячет scope (deleted=false).
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope(
      'memories:g=$groupId',
      equals: {'group_id': groupId, 'deleted': false},
    ),
    compare: (a, b) => _strDesc(a.data['created_at'], b.data['created_at']),
    rtChannel: 'pair:$groupId',
    // Воспоминание удаляется насовсем: без сверки удалённое партнёром висит в
    // ленте второго телефона вечно, и убрать его оттуда нечем.
    reconcile: true,
  );

  /// Комментарии воспоминания — старые сверху. [groupId] нужен для канала пары
  /// (комменты группы летят на `pair:<groupId>`, нужный memory фильтруем клиентом).
  Stream<List<RecordModel>> watchComments(String groupId, String memoryId) =>
      watchList(
        'memory_comments',
        filter: _pb.filter('memory_id = {:m}', {'m': memoryId}),
        scope: RecordScope(
          'comments:m=$memoryId',
          equals: {'memory_id': memoryId, 'deleted': false},
        ),
        compare: (a, b) => _strAsc(a.data['created_at'], b.data['created_at']),
        rtChannel: 'pair:$groupId',
        rtMatch: (r) => r.data['memory_id'] == memoryId,
        reconcile: true,
      );

  /// Настроения пользователя в группе.
  Stream<List<RecordModel>> watchMoods(String groupId, String uid) => watchList(
    'mood_entries',
    filter: _pb.filter('group_id = {:g} && user_uid = {:u}', {
      'g': groupId,
      'u': uid,
    }),
    scope: RecordScope(
      'moods:g=$groupId:u=$uid',
      equals: {'group_id': groupId, 'user_uid': uid},
    ),
    compare: (a, b) => _strDesc(a.data['timestamp'], b.data['timestamp']),
    rtChannel: 'pair:$groupId',
    rtMatch: (r) => r.data['user_uid'] == uid,
  );

  /// Свои настроения пары (Togetherly+). Набор общий: завёл один — видят оба,
  /// поэтому фильтр по группе, а не по автору.
  Stream<List<RecordModel>> watchCustomMoods(String groupId) => watchList(
    'custom_moods',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope(
      'custom_moods:g=$groupId',
      equals: {'group_id': groupId},
    ),
    compare: (a, b) => _numAsc(a.data['sort'], b.data['sort']),
    rtChannel: 'pair:$groupId',
  );

  /// Отметки календаря цикла [uid] в группе. Свои приходят все, партнёрские —
  /// только разрешённые: их отсекает правило чтения коллекции на сервере.
  Stream<List<RecordModel>> watchCycle(String groupId, String uid) => watchList(
    'cycle_entries',
    filter: _pb.filter('group_id = {:g} && user_uid = {:u}', {
      'g': groupId,
      'u': uid,
    }),
    scope: RecordScope(
      'cycle:g=$groupId:u=$uid',
      equals: {'group_id': groupId, 'user_uid': uid},
    ),
    compare: (a, b) => _strAsc(a.data['day'], b.data['day']),
    rtChannel: 'pair:$groupId',
    rtMatch: (r) => r.data['user_uid'] == uid,
  );

  /// Общие желания пары — свежие сверху. Запись одна на двоих: отметку
  /// «сбылось» ставит любой из партнёров, и второму телефону она приезжает
  /// дельтой канала пары, без перезахода на экран.
  Stream<List<RecordModel>> watchWishes(String groupId) => watchList(
    'wishes',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope('wishes:g=$groupId', equals: {'group_id': groupId}),
    compare: (a, b) => _strDesc(a.data['created'], b.data['created']),
    rtChannel: 'pair:$groupId',
  );

  /// Свои ролики раздела «Смотрим» — свежие сверху.
  ///
  /// До 17.08.2026 коллекции не было в рассылке сборки PocketBase
  /// (`rtCollections` в `pocketbase/pb-cgo/main.go`), и список читался ровно
  /// один раз, при входе в раздел: пара сидела в «Смотрим» вдвоём, один
  /// заливал ролик, а у второго оставалось пусто — жалоба «поставил видео, а
  /// партнёр не видит его».
  Stream<List<RecordModel>> watchWatchVideos(String groupId) => watchList(
    'watch_videos',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope(
      'watch_videos:g=$groupId',
      equals: {'group_id': groupId},
    ),
    compare: (a, b) => _strDesc(a.data['updated'], b.data['updated']),
    rtChannel: 'pair:$groupId',
  );

  /// Комментарии ко всем желаниям пары — старые сверху. Одним потоком:
  /// карточкам нужны счётчики, листу желания — свои строки из того же списка.
  Stream<List<RecordModel>> watchWishComments(String groupId) => watchList(
    'wish_comments',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope(
      'wish_comments:g=$groupId',
      equals: {'group_id': groupId},
    ),
    compare: (a, b) => _strAsc(a.data['created'], b.data['created']),
    rtChannel: 'pair:$groupId',
  );

  /// Свои категории желаний — в порядке заведения.
  Stream<List<RecordModel>> watchWishCategories(String groupId) => watchList(
    'wish_categories',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope('wish_cats:g=$groupId', equals: {'group_id': groupId}),
    compare: (a, b) => _strAsc(a.data['created'], b.data['created']),
    rtChannel: 'pair:$groupId',
  );

  /// Чат группы — старые сверху (по ts). [limit] (ленивый режим): начальная
  /// выборка лишь новейших [limit] сообщений (по убыванию ts), а не всей истории;
  /// догрузка старых — повторный вызов с бо́льшим [limit] (UI: chat_screen
  /// `_loadMore`). null → вся история (прежнее поведение). Кэш накапливает
  /// просмотренное; живые новые сообщения приходят дельтой Centrifugo.
  Stream<List<RecordModel>> watchMessages(String groupId, {int? limit}) =>
      watchList(
        'chat_messages',
        filter: _pb.filter('group_id = {:g}', {'g': groupId}),
        scope: RecordScope('chat:g=$groupId', equals: {'group_id': groupId}),
        compare: (a, b) => _numAsc(a.data['ts'], b.data['ts']),
        rtChannel: 'pair:$groupId',
        windowLimit: limit,
        windowSort: '-ts',
        pollWithoutSocket: true,
      );

  /// Маскоты группы — дефолтные первыми, затем по дате.
  Stream<List<RecordModel>> watchMascots(String groupId) => watchList(
    'mascots',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope('mascots:g=$groupId', equals: {'group_id': groupId}),
    compare: (a, b) {
      final ad = a.data['is_default'] == true;
      final bd = b.data['is_default'] == true;
      if (ad != bd) return ad ? -1 : 1;
      return _strAsc(a.data['created_at'], b.data['created_at']);
    },
    rtChannel: 'pair:$groupId',
  );

  /// Штрихи холста — по order_index.
  Stream<List<RecordModel>> watchCanvasStrokes(
    String groupId,
    String canvasId,
  ) => watchList(
    'canvas_strokes',
    filter: _pb.filter('group_id = {:g} && canvas_id = {:c}', {
      'g': groupId,
      'c': canvasId,
    }),
    compare: (a, b) => _numAsc(a.data['order_index'], b.data['order_index']),
    rtChannel: 'pair:$groupId',
    // Пропуск события здесь виден сразу и обоим: у рисующих расходятся
    // рисунки. После обрыва список перечитывается, как у всех in-memory
    // списков с каналом (SyncCoordinator).
    rtMatch: (r) => r.data['canvas_id'] == canvasId,
  );

  /// Виджет-данные группы (оба слота: свой + партнёрский).
  Stream<List<RecordModel>> watchWidgetData(String groupId) => watchList(
    'widget_data',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    scope: RecordScope('widget:g=$groupId', equals: {'group_id': groupId}),
    rtChannel: 'pair:$groupId',
  );

  /// Виджет-данные ОДНОГО участника (свой слот или партнёрский) → запись|null.
  Stream<RecordModel?> watchWidgetOne(String groupId, String uid) => watchList(
    'widget_data',
    filter: _pb.filter('group_id = {:g} && user_uid = {:u}', {
      'g': groupId,
      'u': uid,
    }),
    scope: RecordScope(
      'widget:g=$groupId:u=$uid',
      equals: {'group_id': groupId, 'user_uid': uid},
    ),
    rtChannel: 'pair:$groupId',
    rtMatch: (r) => r.data['user_uid'] == uid,
  ).map((rows) => rows.isEmpty ? null : rows.first);

  /// Каталог холстов группы.
  Stream<List<RecordModel>> watchCanvasCatalogue(String groupId) => watchList(
    'canvas_catalogue',
    filter: _pb.filter('group_id = {:g}', {'g': groupId}),
    rtChannel: 'pair:$groupId',
  );

  /// Мета холста (bg/rotation/clear_version) — одна запись на (group,canvas).
  Stream<List<RecordModel>> watchCanvasMeta(String groupId, String canvasId) =>
      watchList(
        'canvas_meta',
        filter: _pb.filter('group_id = {:g} && canvas_id = {:c}', {
          'g': groupId,
          'c': canvasId,
        }),
        rtChannel: 'pair:$groupId',
        rtMatch: (r) => r.data['canvas_id'] == canvasId,
      );

  /// Live-штрихи (in-progress) на холсте — запись на участника, исключение
  /// своего uid делает вызывающий (как listenToLiveDrawingStrokes).
  Stream<List<RecordModel>> watchCanvasLive(String groupId, String canvasId) =>
      watchList(
        'canvas_live',
        filter: _pb.filter('group_id = {:g} && canvas_id = {:c}', {
          'g': groupId,
          'c': canvasId,
        }),
        rtChannel: 'pair:$groupId',
        rtMatch: (r) => r.data['canvas_id'] == canvasId,
      );

  /// Статусы прочтения чата {uid: lastReadTs} — live.
  Stream<Map<String, int>> watchChatReads(String groupId) =>
      watchList(
        'chat_reads',
        filter: _pb.filter('group_id = {:g}', {'g': groupId}),
        scope: RecordScope(
          'chatreads:g=$groupId',
          equals: {'group_id': groupId},
        ),
        rtChannel: 'pair:$groupId',
      ).map(
        (rows) => {
          for (final r in rows)
            (r.data['user_uid'] ?? '').toString():
                (r.data['last_read_ts'] as num?)?.toInt() ?? 0,
        },
      );

  /// Маркеры «печатает…» {uid: typing_at_ms} — live. Свежесть оценивает
  /// вызывающий (ChatService): партнёр печатает, если его метка моложе ~8с.
  Stream<Map<String, int>> watchTyping(String groupId) =>
      watchList(
        'chat_typing',
        filter: _pb.filter('group_id = {:g}', {'g': groupId}),
        rtChannel: 'pair:$groupId',
      ).map(
        (rows) => {
          for (final r in rows)
            (r.data['user_uid'] ?? '').toString():
                (r.data['typing_at'] as num?)?.toInt() ?? 0,
        },
      );

  /// Счётчики «Я скучаю» {uid: count} — live.
  Stream<Map<String, int>> watchMissYou(String groupId) =>
      watchMissYouRows(groupId).map(
        (rows) => {
          for (final row in rows)
            (row['user_uid'] ?? '').toString():
                (row['count'] as num?)?.toInt() ?? 0,
        },
      );

  /// Записи `miss_you` целиком: кроме счётчика в них лежат последний импульс и
  /// карта «день недели → сколько раз», на которых стоит экран «Скучаю».
  Stream<List<Map<String, dynamic>>> watchMissYouRows(String groupId) =>
      watchList(
        'miss_you',
        filter: _pb.filter('group_id = {:g}', {'g': groupId}),
        scope: RecordScope('missyou:g=$groupId', equals: {'group_id': groupId}),
        rtChannel: 'pair:$groupId',
      ).map((rows) => [for (final r in rows) r.data]);
}
