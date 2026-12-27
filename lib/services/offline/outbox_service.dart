import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sembast/sembast_io.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:video_compress/video_compress.dart';

import '../pb_data_service.dart';
import '../pocketbase_service.dart';
import '../pb_media_service.dart';
import 'backoff.dart';
import 'connectivity_service.dart';
import 'local_store.dart';
import 'memory_media_refs.dart';
import '../../fork/outbox_attempt.dart'; // fork (PLAN 1.7)
import '../centrifugo_service.dart'; // fork (PLAN 1.7)
import '../../models/memory_reaction.dart';
import '../note_send_status.dart';
import 'pending_merge.dart';

/// Очередь офлайн-записи (outbox).
///
/// Мутации сначала оптимистично попадают в локальный кэш (UI обновляется сразу),
/// затем кладутся СЮДА; при наличии сети очередь сливается на сервер по FIFO.
/// Хранится в том же sembast-файле, что и кэш (стор `outbox`, авто-инкрементный
/// ключ = порядок отправки), поэтому переживает перезапуск и чистится вместе с
/// кэшем при выходе/смене пользователя.
///
/// Идемпотентность: операции построены так, чтобы повтор после «ложного провала»
/// (ответ потерян, но сервер применил) не ломал данные — upsert по id, delete с
/// 404-как-успех, set-saved по желаемому состоянию. Исключение — counterInc
/// (инкремент счётчика-подсказки): возможен косметический дрейф, как и в текущем
/// онлайн-коде.
/// Предел на одну операцию очереди.
///
/// Двадцати секунд хватает любой записи в базу, но не кружку: его сперва
/// жмёт кодек (до трёх минут на слабом телефоне), потом он грузится. Пока
/// предел был общим, почти каждый кружок «проваливался» по таймауту, хотя
/// работа продолжалась, и очередь запускала вторую отправку поверх первой.
/// После пяти таких провалов кружок отравлялся — иногда уже доехав.
Duration outboxOpTimeout(String type) => switch (type) {
  'chatNote' => const Duration(minutes: 8),
  'chatVoice' => const Duration(minutes: 3),
  _ => const Duration(seconds: 20),
};

typedef StageOperation =
    Future<void> Function(String type, Map<String, dynamic> payload);

class _CancelledWrite implements Exception {
  const _CancelledWrite();
}

class OutboxService {
  OutboxService._();
  static final OutboxService instance = OutboxService._();
  factory OutboxService() => instance;

  final StoreRef<int, Map<String, Object?>> _store = intMapStoreFactory.store(
    'outbox',
  );
  final StoreRef<int, Map<String, Object?>> _poison = intMapStoreFactory.store(
    'outbox_poison',
  );
  // fork: лимит только для постоянных HTTP 4xx; сеть и 5xx ждут без лимита.
  static const int _maxAttempts = 5;

  /// Сколько раз очередь сама (по возврату сети и переподключению сокета)
  /// возвращает отравленную операцию. Дальше — только кнопкой «Повторить»:
  /// постоянный 4xx от повтора не исчезнет, а сеть дёргается постоянно.
  static const int _maxAutoPoisonRetries = 3;

  /// Пауза перед [n]-м авто-повтором отравленной операции (с момента её
  /// последнего отказа): 1, 4, 16 минут. 401 лимитом не ограничен (лечится
  /// перелогином), но и он не чаще раза в минуту.
  static Duration _autoPoisonPause(int n) =>
      Duration(minutes: 1 << (2 * (n.clamp(0, 5))));

  bool _flushing = false;

  /// Пока слив в полёте, пришли новые операции — значит нужен ещё один проход.
  /// Без этого флага хвост очереди ждал следующего действия человека.
  bool _rerunRequested = false;
  int _retryAttempt = 0;
  Timer? _retryTimer;

  /// Подключается MediaCache при старте. Ожидание файлов одной записи
  /// не занимает сетевую полосу и не задерживает другие виды правок.
  Future<void> Function()? resolveMemoryMedia;

  /// ТОЛЬКО для тестов: подменить применение операции, чтобы не ходить в сеть.
  @visibleForTesting
  Future<bool> Function(String type, Map<String, dynamic> payload)?
  applyOverride;

  /// ТОЛЬКО для тестов: подменить предел на операцию ([outboxOpTimeout]).
  @visibleForTesting
  Duration Function(String type)? timeoutOverride;

  /// Часы для паузы авто-повтора отравленных; тесты двигают время сами.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// Операции, ушедшие в таймаут, чей `apply` всё ещё идёт. `Future.timeout`
  /// работу не отменяет: без этой отметки следующий проход запускал ту же
  /// операцию второй раз поверх первой (кружок грузился дважды, счётчик
  /// прибавлялся дважды). Пока хвост жив, операцию не трогают ни слив, ни
  /// коалесинг; закончился успехом — запись снимается с очереди.
  final Map<int, Future<void>> _tails = <int, Future<void>>{};

  /// Когда очередь впервые перестала пустеть — чтобы отличить долгую отправку
  /// от залипания и один раз рассказать о нём в Bugsink.
  DateTime? _busySince;
  bool _stuckReported = false;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<void>? _reconnectSub;

  /// Число операций в очереди (для индикатора «ожидает синхронизации»).
  final ValueNotifier<int> pendingCount = ValueNotifier<int>(0);

  /// Число «живых» операций — свежих (attempts == 0), ещё ни разу не падавших.
  /// Плашка-спиннер «Синхронизация…» завязана на ЭТО, а не на pendingCount:
  /// запись, зависшая в backoff после провала, больше НЕ держит спиннер (иначе
  /// одна обречённая операция крутила «вечную синхронизацию» до отравления).
  final ValueNotifier<int> activeCount = ValueNotifier<int>(0);

  /// Число «ядовитых» операций (сервер упорно отвергает) — для UI повтора.
  final ValueNotifier<int> poisonCount = ValueNotifier<int>(0);

  /// Ключи записей (collection:id) с НЕотправленными правками. Кэш-слой
  /// ([PbRealtimeService]) не перезатирает их серверными данными до подтверждения
  /// отправки — иначе оптимистичная правка «откатывается» серверным стейлом
  /// (маскот телепортируется назад, настроение/статус возвращается).
  final Set<String> _pendingKeys = <String>{};

  /// Есть ли в очереди неотправленная правка записи [id] коллекции [collection].
  bool isPending(String collection, String id) =>
      id.isNotEmpty && _pendingKeys.contains('$collection:$id');

  /// Неотправленные операции записи [id] в порядке очереди — по ним кэш-слой
  /// знает, какие поля своя правка трогает, и сливает с ними дельту партнёра
  /// (RT-6, [mergeOverPending]). Снимок того же пересчёта, что [isPending].
  final Map<String, List<PendingOp>> _pendingOps = {};

  List<PendingOp> pendingOps(String collection, String id) =>
      _pendingOps['$collection:$id'] ?? const [];

  final StreamController<Set<String>> _settled =
      StreamController<Set<String>>.broadcast();

  /// Ключи (collection:id), чьи правки только что покинули очередь: доехали
  /// или отравлены. Кэш-слой перечитывает такие записи с сервера, а не считает
  /// свою версию окончательной.
  Stream<Set<String>> get settled => _settled.stream;

  /// Открытые окна [watchPending]: каждое копит ключи всех записей, что
  /// побывали в очереди, пока окно открыто.
  final List<PendingWatch> _watches = [];

  /// Открыть окно наблюдения за очередью. [isPending] отвечает только про
  /// «сейчас»: запись может встать в очередь и уехать на сервер целиком между
  /// двумя такими вопросами, и сверка ленты удаляла её как лишнюю (14.10.2026).
  /// Окно помнит её до [PendingWatch.close].
  PendingWatch watchPending() {
    final w = PendingWatch._(this, _pendingKeys);
    _watches.add(w);
    return w;
  }

  /// Ключи записей, чья отправка сдалась после [_maxAttempts] постоянных HTTP-отказов. Без них
  /// такая запись выглядела отправленной: из очереди она пропадает, а на
  /// сервер так и не доехала.
  final Set<String> _poisonKeys = <String>{};

  /// Отправка записи [id] сдалась и ждёт повтора руками.
  bool isPoisoned(String collection, String id) =>
      id.isNotEmpty && _poisonKeys.contains('$collection:$id');

  /// Вернуть в очередь только операции одной записи (кнопка «Повторить» у
  /// конкретного сообщения), остальные отравленные не трогаем.
  Future<void> retryPoisonFor(String collection, String id) async {
    final db = await LocalStore.instance.database();
    if (db == null) return;
    final key = '$collection:$id';
    for (final s in await _poison.find(db)) {
      if (_parseOp(s.value)?.rkey != key) continue;
      await _store.add(db, {
        'type': s.value['type'],
        'payload': s.value['payload'],
        'attempts': 0,
      });
      await _poison.record(s.key).delete(db);
    }
    await _updatePending();
    unawaited(flush());
  }

  /// Ключи операций, которые прямо сейчас обрабатывает flush (сетевые вызовы
  /// параллельных полос) — коалесинг в них НЕ мёржит (иначе гонка: применилось
  /// бы старое, а новое потерялось при delete).
  final Set<int> _inflightKeys = <int>{};

  /// Максимум одновременных «полос» слива. Полоса = FIFO-цепочка операций одной
  /// записи (rkey); операции без rkey — каждая своя полоса. Полосы независимы по
  /// порядку → сливаем параллельно: очередь после офлайна уходит в ~K раз быстрее
  /// (N×RTT → N/K×RTT), а завистая операция тормозит только свою полосу. K
  /// маленькое, чтобы не штормить сервер (писатель SQLite всё равно один).
  static const int _maxParallelLanes = 4;

  Future<void> init({
    Stream<bool>? onlineChanges,
    Stream<void>? reconnected,
  }) async {
    _connSub ??= (onlineChanges ?? ConnectivityService.instance.onOnlineChanged)
        .listen((online) {
          if (online) unawaited(_autoRetryPoison());
        });
    _reconnectSub ??= (reconnected ?? CentrifugoService.instance.reconnected)
        .listen((_) {
          unawaited(_autoRetryPoison());
        });
    await _updatePending();
    unawaited(flush()); // дослать то, что осталось с прошлой офлайн-сессии
  }

  Future<void> dispose() async {
    await _connSub?.cancel();
    await _reconnectSub?.cancel();
    _connSub = null;
    _reconnectSub = null;
    _retryTimer?.cancel();
  }

  /// Очередь также читает приложение после возвращения из фона.
  /// Поиск и слияние не должны разминуться у двух параллельных правок.
  Future<void> enqueue(String type, Map<String, dynamic> payload) async {
    await commit((_, stage) async {
      await stage(type, payload);
      return true;
    });
  }

  /// Изменение кэша и постановка операций видны либо вместе, либо никак.
  /// Внутри [write] используются только данные этой транзакции, без сети.
  /// Возврат false отменяет даже уже подготовленные записи.
  Future<bool> commit(
    Future<bool> Function(Transaction tx, StageOperation stage) write,
  ) async {
    final db = await LocalStore.instance.database();
    if (db == null) return false;
    try {
      await db.transaction((tx) async {
        Future<void> stage(String type, Map<String, dynamic> payload) async {
          if (!await _coalesce(tx, type, payload)) {
            await _store.add(tx, {
              'type': type,
              'payload': payload,
              'attempts': 0,
            });
          }
        }

        if (!await write(tx, stage)) throw const _CancelledWrite();
      });
    } on _CancelledWrite {
      return false;
    }
    await _updatePending();
    if (ConnectivityService.instance.isOnline) unawaited(flush());
    return true;
  }

  /// Слить очередь. Защищён от параллельного запуска.
  ///
  /// Очередь раскладывается на «полосы»: операции ОДНОЙ записи (rkey) образуют
  /// FIFO-цепочку (позднюю правку нельзя применить раньше ранней), операции без
  /// rkey ни с чем не конфликтуют — каждая в своей полосе. Полосы независимы →
  /// сливаются ПАРАЛЛЕЛЬНО (кап [_maxParallelLanes]): очередь после офлайна
  /// уходит в ~K раз быстрее, а упавшая/зависшая операция придерживает только
  /// СВОЮ полосу (раньше одна медленная операция — напр. группа через patch-map
  /// под нагрузкой — держала за собой настроение/чат/воспоминания, и плашка
  /// «Синхронизация…» залипала).
  Future<void> flush() async {
    if (_flushing) {
      // Слив уже идёт: операции, поставленные прямо сейчас, в текущий проход не
      // попадут (полосы разложены в начале). Запоминаем, что нужен ещё один.
      _rerunRequested = true;
      return;
    }
    if (!ConnectivityService.instance.isOnline) return;
    // Флаг ставим синхронно, до первого await: иначе два почти одновременных
    // вызова (enqueue, повтор по сети, init) оба проходили проверку выше и
    // слали одни и те же операции параллельно — counterInc и
    // memoryBumpComments считались дважды. Ранние выходы ниже — внутри try,
    // флаг отпускает finally.
    _flushing = true;
    var anyFailed = false;
    try {
      final db = await LocalStore.instance.database();
      if (db == null) return;
      final all = await _store.find(
        db,
        finder: Finder(sortOrders: [SortOrder(Field.key)]),
      );
      // Раскладка на полосы. Разбор записи ЗАЩИЩЁН: одна повреждённая запись
      // (например, payload иной формы из старой версии приложения) не должна
      // абортить весь flush. Раньше брошенное здесь исключение вылетало во
      // внешний catch → НИ ОДНА операция не обрабатывалась, очередь замораживалась
      // навсегда. Битую запись просто выбрасываем — она невосстановима.
      final lanes = <List<int>>[]; // полоса = ключи операций в FIFO-порядке
      final laneByRkey = <String, List<int>>{};
      for (final snap in all) {
        final parsed = _parseOp(snap.value);
        if (parsed == null) {
          debugPrint(
            'Outbox: повреждённая запись ${snap.key} удалена из очереди',
          );
          await _store.record(snap.key).delete(db);
          continue;
        }
        final rkey = parsed.rkey;
        if (rkey == null) {
          lanes.add([snap.key]);
        } else {
          final lane = laneByRkey[rkey];
          if (lane != null) {
            lane.add(snap.key);
          } else {
            final l = [snap.key];
            laneByRkey[rkey] = l;
            lanes.add(l);
          }
        }
      }
      // Пул воркеров: до _maxParallelLanes полос одновременно. Dart однопоточен —
      // между await нет гонок по общему стейту, «параллелится» только ожидание
      // сети (K сетевых вызовов в полёте).
      var next = 0;
      Future<void> worker() async {
        while (next < lanes.length) {
          final lane = lanes[next++];
          if (await _flushLane(db, lane)) anyFailed = true;
        }
      }

      final n = lanes.length < _maxParallelLanes
          ? lanes.length
          : _maxParallelLanes;
      await Future.wait([for (var i = 0; i < n; i++) worker()]);
      if (anyFailed) {
        _scheduleRetry();
      } else {
        _retryAttempt = 0;
      }
    } catch (e) {
      debugPrint('Outbox.flush error: $e');
      _scheduleRetry();
    } finally {
      _inflightKeys.clear();
      _flushing = false;
      await _updatePending();
      // Хвост, приехавший во время прохода, досылаем сразу: иначе он лежит с
      // attempts == 0, держит счётчик «живых» операций и плашку до следующего
      // действия человека.
      if (_rerunRequested) {
        _rerunRequested = false;
        if (ConnectivityService.instance.isOnline && pendingCount.value > 0) {
          unawaited(flush());
        }
      }
    }
  }

  /// Слить одну полосу (FIFO-цепочку операций одной записи). true → полоса
  /// не дослана (провал/обрыв сети) и нужен retry-проход.
  Future<bool> _flushLane(Database db, List<int> lane) async {
    for (var i = 0; i < lane.length; i++) {
      if (!ConnectivityService.instance.isOnline) {
        return true; // сеть пропала — остальное дошлём при возврате сети
      }
      final key = lane[i];
      // Прошлый запуск этой операции ушёл в таймаут, но ещё работает. Второй
      // не стартуем, остаток полосы ждёт: по завершении хвост сам позовёт flush.
      if (_tails.containsKey(key)) return false;
      // Чтение и резервирование одного ключа сериализованы с coalescing.
      // Иначе правка между чтением и _inflightKeys.add теряется, когда
      // сервер подтвердит старую версию. Сеть всегда вне транзакции.
      final claim = await db.transaction((tx) async {
        final value = await _store.record(key).get(tx);
        if (value == null) return null;
        final parsed = _parseOp(value);
        if (parsed == null) {
          await _store.record(key).delete(tx);
          return null;
        }
        final pendingMedia =
            parsed.type == 'memoryUpsert' &&
            MemoryMediaRefs.local(parsed.payload['data']).isNotEmpty;
        if (pendingMedia) {
          if (parsed.attempts == 0) {
            await _store.record(key).update(tx, {'attempts': 1});
          }
        } else {
          _inflightKeys.add(key);
        }
        return (value: value, parsed: parsed, pendingMedia: pendingMedia);
      });
      if (claim == null) continue;
      if (claim.pendingMedia) {
        final resolve = resolveMemoryMedia;
        if (resolve != null) unawaited(resolve());
        return true;
      }
      final value = claim.value;
      final parsed = claim.parsed;
      try {
        bool ok;
        final attempt = ForkOutboxAttempt();
        try {
          // Жёсткий потолок на операцию: ни один зависший сетевой вызов не должен
          // заморозить полосу (был баг «Синхронизация…(N)» не уходила, пока flush
          // вечно ждал повисший без таймаута запрос). По таймауту/исключению →
          // как провал → ретрай; сама работа при этом продолжается — её
          // дожидается хвост ([_trackTail]), повтор до его конца не стартует.
          final apply = applyOverride ?? _apply;
          // async-обёртка даёт Future<bool> и в рантайме: подменённый apply
          // может вернуть Future<Never>, и onTimeout с bool на нём падал бы.
          final run = attempt.run<bool>(
            () async => apply(parsed.type, parsed.payload),
          );
          ok = await run.timeout(
            (timeoutOverride ?? outboxOpTimeout)(parsed.type),
            onTimeout: () {
              attempt.transient();
              _trackTail(db, key, run);
              return false;
            },
          );
        } catch (error) {
          attempt.error(error);
          ok = false;
        }
        if (ok) {
          await _store.record(key).delete(db);
          continue;
        }
        // fork: false без HTTP-кода не доказывает постоянный отказ.
        final next = parsed.attempts + 1;
        if (attempt.permanent && next >= _maxAttempts) {
          await _poison.add(db, {
            ...value,
            'attempts': next,
            'failedAt': clock().toIso8601String(),
            // Код отказа решает, повторять ли операцию самим (см. _autoRetryPoison).
            'status': attempt.status,
          });
          await _store.record(key).delete(db);
          // Следующие правки этой записи идут тем же проходом и спрашивают
          // [isPoisoned]: без отметки сейчас они сочли бы запись пропавшей.
          if (parsed.rkey case final rkey?) _poisonKeys.add(rkey);
          debugPrint(
            'Outbox: операция «${parsed.type}» отравлена после $next попыток',
          );
          continue; // запись разблокирована — даём ход следующим её правкам
        }
        await _store.record(key).update(db, {'attempts': next});
        // Не применяем позднюю правку раньше ранней: остаток полосы ждёт
        // следующего flush.
        return true;
      } finally {
        _inflightKeys.remove(key);
      }
    }
    return false;
  }

  /// Дождаться конца операции, ушедшей в таймаут (см. [_tails]).
  void _trackTail(Database db, int key, Future<bool> run) {
    late final Future<void> tail;
    tail = run.then((ok) => ok, onError: (Object _) => false).then((ok) async {
      // Очередь успели очистить (выход из аккаунта) — ключ уже чужой.
      if (!identical(_tails[key], tail)) return;
      try {
        // Операция всё-таки доехала: второй раз её слать не нужно.
        if (ok) await _store.record(key).delete(db);
      } catch (e) {
        debugPrint('Outbox: хвост операции $key: $e');
      } finally {
        _tails.remove(key);
      }
      await _updatePending();
      if (ConnectivityService.instance.isOnline) unawaited(flush());
    });
    _tails[key] = tail;
  }

  /// Операцию нельзя трогать коалесингом: её прямо сейчас шлёт слив или
  /// ещё не закончил запуск, ушедший в таймаут.
  bool _busy(int key) => _inflightKeys.contains(key) || _tails.containsKey(key);

  /// Очередь, которая не пустеет минутами, — это дефект, а не «медленная сеть»:
  /// человек видит вечную плашку «Синхронизация…». Один раз сообщаем, что
  /// именно висит, иначе причину не найти.
  Future<void> _reportIfStuck() async {
    final active = activeCount.value;
    if (active == 0) {
      _busySince = null;
      _stuckReported = false;
      return;
    }
    _busySince ??= DateTime.now();
    if (_stuckReported) return;
    if (DateTime.now().difference(_busySince!) < const Duration(minutes: 2)) {
      return;
    }
    _stuckReported = true;

    final types = <String, int>{};
    try {
      final db = await LocalStore.instance.database();
      if (db == null) return;
      for (final snap in await _store.find(db)) {
        final t = (snap.value['type'] ?? '?').toString();
        types[t] = (types[t] ?? 0) + 1;
      }
    } catch (_) {}

    unawaited(
      Sentry.captureMessage(
        'outbox stuck: $active операций не уходят',
        withScope: (scope) {
          scope.level = SentryLevel.warning;
          scope.setExtra('active', active.toString());
          scope.setExtra('poison', poisonCount.value.toString());
          scope.setExtra('types', types.toString());
        },
      ),
    );
  }

  /// Запись (collection:id), которую затрагивает операция — для сохранения
  /// порядка правок одной записи при не-блокирующем сливе. null → операция ни с
  /// чем не конфликтует по порядку (можно слать независимо).
  String? _recordKeyOf(String type, Map<String, dynamic> p) {
    String? k(String col, Object? id) {
      final s = id?.toString() ?? '';
      return s.isEmpty ? null : '$col:$s';
    }

    switch (type) {
      case 'memoryUpsert':
      case 'memoryDelete':
        return k('memories', p['id']);
      case 'memorySetSaved':
      case 'memorySetReaction':
      case 'memoryBumpComments':
      case 'memorySticker':
        return k('memories', p['memoryId']);
      case 'commentUpsert':
      case 'commentDelete':
        return k('memory_comments', p['id']);
      case 'moodUpsert':
        return k('mood_entries', (p['entry'] as Map?)?['id']);
      case 'moodDelete':
        return k('mood_entries', p['id']);
      case 'strokeAdd':
      case 'strokeDelete':
        return k('canvas_strokes', p['id']);
      case 'cycleUpsert':
        return k('cycle_entries', (p['entry'] as Map?)?['id']);
      case 'cycleDelete':
        return k('cycle_entries', p['id']);
      // Переключение видимости и стирание трогают все записи разом, поэтому
      // делят один ключ с самими записями — иначе порядок разъедется.
      case 'cycleShareAll':
      case 'cycleWipe':
        return k('cycle_entries', p['groupId']);
      case 'wishUpsert':
        return k('wishes', (p['wish'] as Map?)?['id']);
      case 'wishMark':
      case 'wishDelete':
        return k('wishes', p['id']);
      case 'wishReserve':
        return k('wish_reservations', (p['res'] as Map?)?['id']);
      case 'wishReserveDelete':
        return k('wish_reservations', p['id']);
      case 'wishCategoryUpsert':
        return k('wish_categories', (p['kind'] as Map?)?['id']);
      case 'wishCategoryDelete':
        return k('wish_categories', p['id']);
      case 'wishCommentUpsert':
        return k('wish_comments', (p['comment'] as Map?)?['id']);
      case 'wishCommentDelete':
        return k('wish_comments', p['id']);
      case 'chatUpsert':
      case 'chatVoice':
      case 'chatNote':
      case 'chatUpdate':
      case 'chatSetReaction':
        return k('chat_messages', p['id']);
      case 'mascotUpsert':
        return k('mascots', (p['mascot'] as Map?)?['id']);
      case 'mascotDelete':
      case 'mascotUpdateFields':
        return k('mascots', p['mascotId']);
      // все правки полей самой группы делят один ключ — их порядок важен.
      case 'counterInc':
      case 'groupUpdateFields':
      case 'groupSetMemberMood':
      case 'groupSetMemberAilment':
      case 'groupSetStatus':
        return k('groups', p['groupId']);
      default:
        return null;
    }
  }

  /// Безопасный разбор записи очереди. Возвращает null, если запись повреждена
  /// (payload не Map / неожиданная форма у moodUpsert/mascotUpsert и т.п.) —
  /// тогда вызывающий её выбрасывает, а не роняет весь проход очереди.
  _ParsedOp? _parseOp(Map<String, Object?> value) {
    try {
      final type = value['type'] as String? ?? '';
      final payload = Map<String, dynamic>.from(
        (value['payload'] as Map?) ?? const {},
      );
      final attempts = (value['attempts'] as num?)?.toInt() ?? 0;
      return _ParsedOp(type, payload, attempts, _recordKeyOf(type, payload));
    } catch (_) {
      return null;
    }
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    final ms = backoffMs(_retryAttempt);
    _retryAttempt++;
    _retryTimer = Timer(Duration(milliseconds: ms), () {
      if (ConnectivityService.instance.isOnline) unawaited(flush());
    });
  }

  Future<void> _updatePending() async {
    final db = await LocalStore.instance.database();
    if (db == null) {
      pendingCount.value = 0;
      activeCount.value = 0;
      poisonCount.value = 0;
      _pendingKeys.clear();
      _pendingOps.clear();
      _poisonKeys.clear();
      return;
    }
    final snaps = await _store.find(db);
    pendingCount.value = snaps.length;
    // «Живые» = ещё не падавшие: спиннер должен реагировать на реальный синк, а
    // не на записи, застрявшие в backoff (attempts > 0).
    var active = 0;
    for (final s in snaps) {
      if (((s.value['attempts'] as num?)?.toInt() ?? 0) == 0) active++;
    }
    activeCount.value = active;
    unawaited(_reportIfStuck());
    final poison = await _poison.find(db);
    _poisonKeys
      ..clear()
      ..addAll([
        for (final s in poison)
          if (_parseOp(s.value)?.rkey case final k?) k,
      ]);
    poisonCount.value = poison.length;
    // Пересчитываем «грязные» ключи: записи с неотправленными правками, которые
    // кэш-слой не должен перезатирать серверным стейлом. Разбор защищён
    // (_parseOp) — битая запись не должна ронять пересчёт счётчика.
    final keys = <String>{};
    final ops = <String, List<PendingOp>>{};
    for (final s in snaps) {
      final op = _parseOp(s.value);
      final k = op?.rkey;
      if (op == null || k == null) continue;
      keys.add(k);
      (ops[k] ??= []).add((type: op.type, payload: op.payload));
    }
    final gone = _pendingKeys.difference(keys);
    _pendingKeys
      ..clear()
      ..addAll(keys);
    _pendingOps
      ..clear()
      ..addAll(ops);
    if (gone.isNotEmpty) _settled.add(gone);
    for (final w in _watches) {
      w._seen.addAll(keys);
    }
  }

  /// Полная очистка очереди (logout/смена пользователя).
  Future<void> clear() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryAttempt = 0;
    _tails.clear();
    final db = await LocalStore.instance.database();
    if (db != null) {
      await _store.delete(db);
      await _poison.delete(db);
    }
    pendingCount.value = 0;
    activeCount.value = 0;
    poisonCount.value = 0;
  }

  /// Возврат сети или переподключение сокета: дослать очередь и вернуть в неё
  /// те отравленные операции, которым пора (см. [_autoPoisonPause]).
  ///
  /// Раньше здесь звался [retryPoison] — и операция, которую сервер отверг
  /// постоянным 4xx, крутилась вечно: каждая смена сети обнуляла ей попытки.
  /// Теперь самих повторов не больше [_maxAutoPoisonRetries], с растущей
  /// паузой, и каждый — одна попытка, а не пять. Сеть и 5xx до отравления
  /// не доходят вовсе и ждут в очереди как раньше; 401 повторяется без
  /// лимита (после перелогина он проходит).
  Future<void> _autoRetryPoison() async {
    _retryTimer?.cancel();
    _retryAttempt = 0;
    final db = await LocalStore.instance.database();
    if (db == null) return;
    final now = clock();
    await db.transaction((txn) async {
      for (final s in await _poison.find(txn)) {
        final done = (s.value['autoRetries'] as num?)?.toInt() ?? 0;
        final unauthorized = s.value['status'] == 401;
        if (!unauthorized && done >= _maxAutoPoisonRetries) continue;
        final failedAt = DateTime.tryParse(
          s.value['failedAt'] as String? ?? '',
        );
        final pause = _autoPoisonPause(unauthorized ? 0 : done);
        if (failedAt != null && now.difference(failedAt) < pause) continue;
        await _store.add(txn, {
          'type': s.value['type'],
          'payload': s.value['payload'],
          // Одна попытка: снова отвергнут — сразу обратно в отравленные.
          'attempts': _maxAttempts - 1,
          'autoRetries': done + 1,
        });
        await _poison.record(s.key).delete(txn);
      }
    });
    await _updatePending();
    unawaited(flush());
  }

  /// Повторить «ядовитые» операции (тап в индикаторе): вернуть в очередь со
  /// сбросом попыток и слить. Явное действие человека обнуляет и счёт
  /// авто-повторов.
  Future<void> retryPoison() async {
    _retryTimer?.cancel();
    _retryAttempt = 0;
    final db = await LocalStore.instance.database();
    if (db == null) return;
    await db.transaction((txn) async {
      final items = await _poison.find(txn);
      for (final s in items) {
        await _store.add(txn, {
          'type': s.value['type'],
          'payload': s.value['payload'],
          'attempts': 0,
        });
        await _poison.record(s.key).delete(txn);
      }
    });
    await _updatePending();
    unawaited(flush());
  }

  // ── коалесинг очереди ───────────────────────────────────────────────────────
  /// Склеить новую операцию с уже стоящей (если совместимы). true — смержили в
  /// существующую (новую добавлять не нужно). Операции, обрабатываемые flush
  /// (`_inflightKeys`), не трогаем.
  Future<bool> _coalesce(
    DatabaseClient db,
    String type,
    Map<String, dynamic> p,
  ) async {
    switch (type) {
      // Человек отменил штрих, который ещё не улетел на сервер. Задача на его
      // добавление снимается прямо здесь: иначе очередь пришлёт штрих позже, и
      // он вернётся на холст сам собой — та самая жалоба «отменённые штрихи
      // восстанавливаются», только с другого конца.
      case 'strokeCancel':
        return _dropQueued(db, 'strokeAdd', p, (a, b) => a['id'] == b['id']);
      case 'counterInc':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['groupId'] == b['groupId'] && a['field'] == b['field'],
          merge: (o, n) => {
            ...o,
            'by':
                ((o['by'] as num?)?.toInt() ?? 0) +
                ((n['by'] as num?)?.toInt() ?? 0),
          },
        );
      case 'groupUpdateFields':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['groupId'] == b['groupId'],
          merge: (o, n) => {
            ...o,
            'cols': {
              ...?(o['cols'] as Map?)?.cast<String, dynamic>(),
              ...?(n['cols'] as Map?)?.cast<String, dynamic>(),
            },
          },
        );
      case 'chatUpdate':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['id'] == b['id'],
          merge: (o, n) => {
            ...o,
            'fields': {
              ...?(o['fields'] as Map?)?.cast<String, dynamic>(),
              ...?(n['fields'] as Map?)?.cast<String, dynamic>(),
            },
          },
        );
      case 'groupSetMemberMood':
      case 'groupSetMemberAilment':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['groupId'] == b['groupId'] && a['uid'] == b['uid'],
        );
      case 'groupSetStatus':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['groupId'] == b['groupId'],
        );
      case 'chatSetReaction':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['id'] == b['id'] && a['uid'] == b['uid'],
        );
      case 'memorySetSaved':
      case 'memorySetReaction':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['memoryId'] == b['memoryId'] && a['uid'] == b['uid'],
        );
      case 'memoryUpsert':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['id'] == b['id'] && a['groupId'] == b['groupId'],
        );
      // Наклейку двигают и убирают подряд: серверу нужно последнее
      // состояние. Убрать ещё не улетевшую — удаление незнакомой наклейки
      // сервер принимает молча.
      case 'memorySticker':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['memoryId'] == b['memoryId'] && a['sid'] == b['sid'],
        );
      // Желание правят и отмечают подряд — в очередь нужна только последняя
      // версия записи, промежуточные состояния серверу не интересны.
      case 'wishUpsert':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => (a['wish'] as Map?)?['id'] == (b['wish'] as Map?)?['id'],
        );
      // Партнёр шлёт только свои поля (отметка, «я тоже», порядок): поля
      // двух заданий складываются, иначе перестановка стёрла бы отметку.
      case 'wishMark':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => a['id'] == b['id'],
          merge: (o, n) => {
            ...o,
            'fields': {
              ...?(o['fields'] as Map?)?.cast<String, dynamic>(),
              ...?(n['fields'] as Map?)?.cast<String, dynamic>(),
            },
          },
        );
      case 'wishCategoryUpsert':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => (a['kind'] as Map?)?['id'] == (b['kind'] as Map?)?['id'],
        );
      // «Дарю» нажимают туда-обратно: серверу нужно последнее состояние.
      case 'wishReserve':
        return _replaceOrMerge(
          db,
          type,
          p,
          (a, b) => (a['res'] as Map?)?['id'] == (b['res'] as Map?)?['id'],
        );
      case 'memoryDelete':
        // create+delete аннигиляция: убрать ещё не отправленный memoryUpsert того
        // же id (создавать-затем-удалять на сервере не нужно). Сам delete ставим
        // (404 = успех, если записи на сервере уже/ещё нет).
        final pend = await _store.find(db);
        for (final s in pend) {
          if (_busy(s.key)) continue;
          if (s.value['type'] == 'memoryUpsert') {
            final pp = _parseOp(s.value)?.payload;
            if (pp != null &&
                pp['id'] == p['id'] &&
                pp['groupId'] == p['groupId']) {
              await _store.record(s.key).delete(db);
            }
          }
        }
        return false;
      default:
        return false;
    }
  }

  /// Убрать из очереди ещё не улетевшую задачу [type], опознав её по [sameKey].
  /// Возвращает true, если что-то сняли (или снимать было нечего): вызывающая
  /// операция сама в очередь не попадает — она гасит чужую, а не создаёт свою.
  Future<bool> _dropQueued(
    DatabaseClient db,
    String type,
    Map<String, dynamic> payload,
    bool Function(Map<String, dynamic> existing, Map<String, dynamic> incoming)
    sameKey,
  ) async {
    final pend = await _store.find(
      db,
      finder: Finder(sortOrders: [SortOrder(Field.key)]),
    );
    for (final s in pend) {
      if (_busy(s.key) || s.value['type'] != type) continue;
      final parsed = _parseOp(s.value);
      if (parsed == null) continue;
      if (sameKey(parsed.payload, payload)) {
        await _store.record(s.key).delete(db);
        return true;
      }
    }
    return true;
  }

  Future<bool> _replaceOrMerge(
    DatabaseClient db,
    String type,
    Map<String, dynamic> payload,
    bool Function(Map<String, dynamic> existing, Map<String, dynamic> incoming)
    sameKey, {
    Map<String, dynamic> Function(
      Map<String, dynamic> old,
      Map<String, dynamic> incoming,
    )?
    merge,
  }) async {
    final pend = await _store.find(
      db,
      finder: Finder(sortOrders: [SortOrder(Field.key)]),
    );
    for (final s in pend) {
      if (_busy(s.key) || s.value['type'] != type) continue;
      final parsed = _parseOp(s.value);
      if (parsed == null) continue; // битую запись пропускаем (flush её удалит)
      final existing = parsed.payload;
      if (sameKey(existing, payload)) {
        final next = merge != null ? merge(existing, payload) : payload;
        await _store.record(s.key).update(db, {'payload': next});
        return true;
      }
    }
    return false;
  }

  // ── исполнение операций ────────────────────────────────────────────────────
  Future<bool> _apply(String type, Map<String, dynamic> p) async {
    final data = PbDataService();
    // Идентификатор сессии проверяем до любого обращения к серверу.
    // Это поле служебное, в тело записи воспоминания не попадает.
    final owner = p['_owner'];
    if (owner != null && owner != PocketBaseService().userId) return false;
    switch (type) {
      case 'memoryUpsert':
        return data.upsertMemory(
          p['groupId'] as String? ?? '',
          p['id'] as String? ?? '',
          Map<String, dynamic>.from(p['data'] as Map? ?? const {}),
        );
      case 'memoryDelete':
        final media = PbMediaService();
        for (final ref in (p['mediaRefs'] as List? ?? const [])) {
          if (ref is String && media.isPbRef(ref)) {
            try {
              await media.delete(ref);
            } catch (_) {}
          }
        }
        return data.deleteMemory(p['id'] as String? ?? '', hard: true);
      case 'strokeDelete':
        // Отмена штриха в общей раскраске. Раньше она уходила прямым запросом,
        // и отказ сервера возвращал штрих на холст — жалоба «отменённые штрихи
        // могут восстановиться». Очередь доводит удаление до конца сама и
        // переживает перезапуск приложения.
        return data.deleteStroke(p['id'] as String? ?? '');
      case 'strokeAdd':
        // Коммит штриха, который не дошёл с первого раза. В пиксельной
        // раскраске клетка — отдельный штрих, их десятки в секунду, и отказ
        // сети стирал нарисованное прямо из-под руки. Очередь досылает штрих
        // сама; повторная доставка не страшна — экран сопоставляет свой штрих
        // с серверным по автору и порядковому номеру.
        final rec = await data.createStroke(
          p['groupId'] as String? ?? '',
          p['canvasId'] as String? ?? '',
          Map<String, dynamic>.from(p['stroke'] as Map? ?? const {}),
        );
        return rec != null;
      case 'memorySetSaved':
        return _applySetSaved(
          p['memoryId'] as String? ?? '',
          p['uid'] as String? ?? '',
          p['saved'] == true,
        );
      case 'memorySetReaction':
        return _applySetReaction(
          p['memoryId'] as String? ?? '',
          p['uid'] as String? ?? '',
          p['reaction'] as String? ?? '',
        );
      case 'memorySticker':
        return _applySticker(p);
      case 'counterInc':
        return data.incrementGroupCounter(
          p['groupId'] as String? ?? '',
          p['field'] as String? ?? '',
          (p['by'] as num?)?.toInt() ?? 0,
        );
      // ── настроения ──
      case 'moodUpsert':
        return data.upsertMood(
          p['groupId'] as String? ?? '',
          p['uid'] as String? ?? '',
          Map<String, dynamic>.from(p['entry'] as Map? ?? const {}),
        );
      case 'moodDelete':
        return data.deleteMood(p['id'] as String? ?? '');
      // ── календарь цикла ──
      case 'cycleUpsert':
        return data.upsertCycle(
          p['groupId'] as String? ?? '',
          p['uid'] as String? ?? '',
          Map<String, dynamic>.from(p['entry'] as Map? ?? const {}),
        );
      case 'cycleDelete':
        return data.deleteCycle(p['id'] as String? ?? '');
      case 'cycleShareAll':
        return data.setCycleShared(
          p['groupId'] as String? ?? '',
          p['uid'] as String? ?? '',
          (p['shared'] as bool?) ?? false,
        );
      case 'cycleWipe':
        return data.wipeCycle(
          p['groupId'] as String? ?? '',
          p['uid'] as String? ?? '',
        );
      // ── общие желания ──
      case 'wishUpsert':
        return data.upsertWish(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['wish'] as Map? ?? const {}),
        );
      case 'wishMark':
        return data.markWish(
          p['id'] as String? ?? '',
          Map<String, dynamic>.from(p['fields'] as Map? ?? const {}),
        );
      case 'wishDelete':
        return data.deleteWish(p['id'] as String? ?? '');
      case 'wishReserve':
        return data.upsertWishReservation(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['res'] as Map? ?? const {}),
        );
      case 'wishReserveDelete':
        return data.deleteWishReservation(p['id'] as String? ?? '');
      case 'wishCategoryUpsert':
        return data.upsertWishCategory(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['kind'] as Map? ?? const {}),
        );
      case 'wishCategoryDelete':
        return data.deleteWishCategory(p['id'] as String? ?? '');
      case 'wishCommentUpsert':
        return data.upsertWishComment(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['comment'] as Map? ?? const {}),
        );
      case 'wishCommentDelete':
        return data.deleteWishComment(p['id'] as String? ?? '');
      // ── комментарии ──
      case 'commentUpsert':
        return data.upsertComment(
          p['groupId'] as String? ?? '',
          p['memoryId'] as String? ?? '',
          p['id'] as String? ?? '',
          Map<String, dynamic>.from(p['data'] as Map? ?? const {}),
        );
      case 'commentDelete':
        return data.deleteComment(p['id'] as String? ?? '');
      case 'memoryBumpComments':
        return _applyBumpComments(
          p['groupId'] as String? ?? '',
          p['memoryId'] as String? ?? '',
          (p['by'] as num?)?.toInt() ?? 0,
        );
      // ── чат ──
      case 'chatUpsert':
        return data.chatSend(
          p['groupId'] as String? ?? '',
          p['id'] as String? ?? '',
          Map<String, dynamic>.from(p['msg'] as Map? ?? const {}),
        );
      case 'chatVoice':
        return _applyChatVoice(p);
      case 'chatNote':
        return _applyChatNote(p);
      // Сообщения нет на сервере: править нечего, операция выполнена. Если же
      // его создание лежит в «отравленных», правка ждёт повтора вместе с ним.
      case 'chatUpdate':
        final id = p['id'] as String? ?? '';
        return data.chatUpdate(
          id,
          Map<String, dynamic>.from(p['fields'] as Map? ?? const {}),
          missingIsDone: !isPoisoned('chat_messages', id),
        );
      case 'chatSetReaction':
        final id = p['id'] as String? ?? '';
        return data.setChatReaction(
          id,
          p['uid'] as String? ?? '',
          p['emoji']
              as String?, // null/'' → снять (setChatReaction идемпотентен)
          missingIsDone: !isPoisoned('chat_messages', id),
        );
      // ── маскоты ──
      case 'mascotUpsert':
        return data.upsertMascot(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['mascot'] as Map? ?? const {}),
        );
      case 'mascotDelete':
        return data.deleteMascot(
          p['groupId'] as String? ?? '',
          p['mascotId'] as String? ?? '',
        );
      case 'mascotUpdateFields':
        return data.updateMascotFields(
          p['groupId'] as String? ?? '',
          p['mascotId'] as String? ?? '',
          Map<String, dynamic>.from(p['cols'] as Map? ?? const {}),
        );
      // ── поля группы (настроение/самочувствие/статус/маскот) ──
      case 'groupSetMemberMood':
        final gid = p['groupId'] as String? ?? '';
        final uid = p['uid'] as String? ?? '';
        final mood = p['mood'];
        return mood == null
            ? data.clearMemberMood(gid, uid)
            : data.setMemberMood(gid, uid, mood);
      case 'groupSetMemberAilment':
        final gid = p['groupId'] as String? ?? '';
        final uid = p['uid'] as String? ?? '';
        final ail = p['ailment'];
        return ail == null
            ? data.clearMemberAilment(gid, uid)
            : data.setMemberAilment(
                gid,
                uid,
                Map<String, dynamic>.from(ail as Map),
              );
      case 'groupSetStatus':
        final gid = p['groupId'] as String? ?? '';
        final st = p['status'];
        return st == null
            ? data.clearGroupStatus(gid)
            : data.setGroupStatus(gid, Map<String, dynamic>.from(st as Map));
      case 'groupUpdateFields':
        return data.updateGroupFields(
          p['groupId'] as String? ?? '',
          Map<String, dynamic>.from(p['cols'] as Map? ?? const {}),
        );
      default:
        debugPrint('Outbox: неизвестный тип «$type» — пропускаю');
        return true; // не зацикливаем неизвестное
    }
  }

  /// RMW счётчика комментариев в json `data` воспоминания (бейдж в ленте).
  /// Не идемпотентен (как и counterInc) — возможен косметический дрейф бейджа.
  /// Голосовое: сперва файл в `media`, следом само сообщение.
  ///
  /// Двухшаговость нужна из-за очереди: она возит json, а голос — блоб. Файл
  /// лежит в постоянной папке приложения (не во временной, её чистит система),
  /// и удаляется только после того, как ссылка `pb://` записана в кэш. Пропал
  /// файл — операция снимается с очереди: возить нечего, а вечно повторять
  /// нельзя, иначе очередь встанет колом и утянет за собой весь чат.
  Future<bool> _applyChatVoice(Map<String, dynamic> p) async {
    final id = p['id'] as String? ?? '';
    final groupId = p['groupId'] as String? ?? '';
    if (id.isEmpty || groupId.isEmpty) return true;
    final msg = Map<String, dynamic>.from(p['msg'] as Map? ?? const {});
    final path = p['path'] as String? ?? '';

    var url = (msg['voiceUrl'] as String?) ?? '';
    if (!url.startsWith('pb://')) {
      final file = File(path);
      if (path.isEmpty || !await file.exists()) {
        debugPrint('outbox.chatVoice: файла нет ($path), операция снимается');
        return true;
      }
      final uploaded = await PbMediaService.instance.uploadFile(
        path,
        uid: msg['uid'] as String?,
        groupId: groupId,
        kind: 'voice',
      );
      if (uploaded == null) return false; // сеть/сервер — повторим позже
      url = uploaded;
      msg['voiceUrl'] = url;
      // Кэш переводим на серверную ссылку сразу: файл на устройстве вот-вот
      // исчезнет, а пузырь должен продолжать играть.
      await LocalStore.instance.patchRecordFields('chat_messages', id, {
        'voice_url': url,
      });
    }

    final ok = await PbDataService().chatSend(groupId, id, msg);
    if (ok && path.isNotEmpty) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {
        /* не удалился — уберёт система */
      }
    }
    return ok;
  }

  /// Фигурка: обложка, потом видео, потом сама запись.
  ///
  /// Порядок не случаен. Обложка весит десятки килобайт и доезжает почти
  /// мгновенно, поэтому у партнёра фигурка появляется картинкой, а не пустой
  /// формой. Видео перед заливкой сжимается тем же кодеком устройства, что и
  /// воспоминания: тридцать секунд с камеры весят 8–15 МБ, после сжатия
  /// 2–4 МБ. Сжатие иногда виснет на кодеке намертво — поэтому таймаут, а по
  /// нему грузим оригинал: лучше тяжёлый файл, чем застрявшая очередь.
  Future<bool> _applyChatNote(Map<String, dynamic> p) async {
    final id = p['id'] as String? ?? '';
    final groupId = p['groupId'] as String? ?? '';
    if (id.isEmpty || groupId.isEmpty) return true;
    final msg = Map<String, dynamic>.from(p['msg'] as Map? ?? const {});
    final path = p['path'] as String? ?? '';
    final thumbPath = p['thumbPath'] as String? ?? '';

    // ── обложка ──
    var thumb = (msg['noteThumb'] as String?) ?? '';
    if (thumb.isNotEmpty && !thumb.startsWith('pb://')) {
      final f = File(thumbPath);
      if (thumbPath.isNotEmpty && await f.exists()) {
        final up = await PbMediaService.instance.uploadFile(
          thumbPath,
          uid: msg['uid'] as String?,
          groupId: groupId,
          kind: 'note_thumb',
        );
        if (up != null) {
          thumb = up;
          msg['noteThumb'] = up;
          await LocalStore.instance.patchRecordFields('chat_messages', id, {
            'note_thumb': up,
          });
        }
        // Не залилась — не беда: фигурка подождёт видео. Дальше не повторяем,
        // иначе обложка держала бы всё сообщение.
      } else {
        msg['noteThumb'] = '';
      }
    }

    // ── видео ──
    var url = (msg['noteUrl'] as String?) ?? '';
    if (!url.startsWith('pb://')) {
      final file = File(path);
      if (path.isEmpty || !await file.exists()) {
        debugPrint('outbox.chatNote: файла нет ($path), операция снимается');
        return true;
      }
      var toUpload = path;
      File? shrunk;
      final status = NoteSendStatus.instance;
      status.set(id, const NoteSendState(NoteSendPhase.compressing));
      // Доля готовности кодека — чтобы под кружком шли проценты, а не
      // безликое «отправляется» на минуту.
      final progressSub = VideoCompress.compressProgress$.subscribe((v) {
        status.set(
          id,
          NoteSendState(NoteSendPhase.compressing, (v / 100).clamp(0.0, 1.0)),
        );
      });
      try {
        final info = await VideoCompress.compressVideo(
          path,
          // 540p: фигурка на экране занимает около 230 dp, это ~700 px на
          // плотном экране — 720p там не видно, а весит вдвое больше. Тридцать
          // секунд выходят примерно в 3,5 МБ, обычная фигурка на 10 секунд —
          // около мегабайта. Место в бакете дороже незаметной разницы.
          quality: VideoQuality.Res960x540Quality,
          deleteOrigin: false,
          includeAudio: true,
          // Минута видео на слабом телефоне жмётся дольше двух минут.
        ).timeout(const Duration(minutes: 3));
        final out = info?.file;
        if (out != null && await out.exists()) {
          shrunk = out;
          toUpload = out.path;
        }
      } catch (e) {
        debugPrint('outbox.chatNote: сжатие не вышло, грузим как есть: $e');
      } finally {
        progressSub.unsubscribe();
      }
      status.set(id, const NoteSendState(NoteSendPhase.uploading));
      final uploaded = await PbMediaService.instance.uploadFile(
        toUpload,
        uid: msg['uid'] as String?,
        groupId: groupId,
        kind: 'note',
      );
      try {
        if (shrunk != null && await shrunk.exists()) await shrunk.delete();
      } catch (_) {
        /* уберёт система */
      }
      if (uploaded == null) {
        status.clear(id); // подождёт в очереди, подпись станет «ждёт»
        return false; // сеть/сервер — повторим позже
      }
      url = uploaded;
      msg['noteUrl'] = url;
      // Файл на устройстве вот-вот исчезнет, а фигурка должна продолжать
      // играть — переводим кэш на серверную ссылку сразу.
      await LocalStore.instance.patchRecordFields('chat_messages', id, {
        'note_url': url,
      });
    }

    final ok = await PbDataService().chatSend(groupId, id, msg);
    NoteSendStatus.instance.clear(id);
    if (ok) {
      for (final path in [path, thumbPath]) {
        if (path.isEmpty) continue;
        try {
          final f = File(path);
          if (await f.exists()) await f.delete();
        } catch (_) {
          /* не удалился — уберёт система */
        }
      }
    }
    return ok;
  }

  Future<bool> _applyBumpComments(
    String groupId,
    String memoryId,
    int by,
  ) async {
    if (memoryId.isEmpty || by == 0) return true;
    final data = PbDataService();
    final rec = await data.loadMemoryById(memoryId);
    if (rec == null) return true;
    final raw = rec.data['data'];
    final map = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    map['commentsCount'] = ((map['commentsCount'] as num?)?.toInt() ?? 0) + by;
    return data.upsertMemory(
      rec.data['group_id'] as String? ?? groupId,
      memoryId,
      map,
    );
  }

  /// Идемпотентный RMW «избранное»: читаем АКТУАЛЬНОЕ серверное состояние и
  /// приводим присутствие своего uid к желаемому [saved] (а не пишем стейл-список
  /// из кэша) — не затираем правку партнёра, и повтор операции безопасен.
  Future<bool> _applySetSaved(String memoryId, String uid, bool saved) async {
    if (memoryId.isEmpty || uid.isEmpty) return true;
    final data = PbDataService();
    final rec = await data.loadMemoryById(memoryId);
    if (rec == null) return true; // удалено на сервере — считаем выполненным
    final raw = rec.data['data'];
    final map = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final list = (map['savedBy'] is List)
        ? List<String>.from((map['savedBy'] as List).map((e) => e.toString()))
        : <String>[];
    final has = list.contains(uid);
    if (saved && !has) {
      list.add(uid);
    } else if (!saved && has) {
      list.remove(uid);
    } else {
      return true; // уже в нужном состоянии — идемпотентно
    }
    map['savedBy'] = list;
    return data.upsertMemory(
      rec.data['group_id'] as String? ?? '',
      memoryId,
      map,
    );
  }

  /// Реакция на сервере пересчитывается по свежей записи, а не затирает её
  /// целиком: пока операция лежала в очереди, партнёр мог отметить своё.
  Future<bool> _applySetReaction(
    String memoryId,
    String uid,
    String reaction,
  ) async {
    if (memoryId.isEmpty || uid.isEmpty) return true;
    final data = PbDataService();
    final rec = await data.loadMemoryById(memoryId);
    if (rec == null) return true; // удалено на сервере — считаем выполненным
    final raw = rec.data['data'];
    final map = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final current = parseReactions(map['reactions']);
    if ((current[uid] ?? '') == reaction) return true; // уже так — идемпотентно
    final next = Map<String, String>.from(current);
    if (reaction.isEmpty) {
      next.remove(uid);
    } else {
      next[uid] = reaction;
    }
    map['reactions'] = next;
    return data.upsertMemory(
      rec.data['group_id'] as String? ?? '',
      memoryId,
      map,
    );
  }

  /// Наклейка уходит своей операцией сервера (см. `memoryStickerOp`).
  ///
  /// Ответ в кэш не кладём: там уже стоит то же самое, а за этой операцией в
  /// очереди может ждать следующая наклейка той же записи — серверная копия
  /// на миг стёрла бы её с экрана. Отказ по сути (своих уже три, чужая,
  /// записи нет) с повтором не пройдёт: кэш возвращаем к серверной записи,
  /// иначе на экране висела бы наклейка, которой нет.
  Future<bool> _applySticker(Map<String, dynamic> p) async {
    final memoryId = p['memoryId'] as String? ?? '';
    if (memoryId.isEmpty) return true;
    final body = p['del'] == true
        ? <String, dynamic>{'sticker_del': p['sid']}
        : <String, dynamic>{
            'sticker_put': Map<String, dynamic>.from(
              p['put'] as Map? ?? const {},
            ),
          };
    final data = PbDataService();
    final res = await data.memoryStickerOp(memoryId, body);
    if (res.record != null) return true;
    if (!res.refused) return false;
    final fresh = await data.loadMemoryById(memoryId);
    if (fresh != null) await LocalStore.instance.upsert('memories', fresh);
    return true;
  }
}

/// Разобранная запись очереди (см. [OutboxService._parseOp]).
class _ParsedOp {
  final String type;
  final Map<String, dynamic> payload;
  final int attempts;
  final String? rkey;
  const _ParsedOp(this.type, this.payload, this.attempts, this.rkey);
}

/// Окно наблюдения за очередью (см. [OutboxService.watchPending]).
class PendingWatch {
  PendingWatch._(this._owner, Set<String> now) : _seen = {...now};

  final OutboxService _owner;
  final Set<String> _seen;

  /// Была ли запись в очереди хоть раз с открытия окна.
  bool saw(String collection, String id) =>
      id.isNotEmpty && _seen.contains('$collection:$id');

  void close() => _owner._watches.remove(this);
}
