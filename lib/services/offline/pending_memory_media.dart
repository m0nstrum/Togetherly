import 'package:sembast/sembast_io.dart';

import 'memory_media_refs.dart';

/// Очередь и локальная лента живут в одной базе. После загрузки медиа
/// меняем все ссылки в одной транзакции, сохраняя самые свежие правки.
final class PendingMemoryMedia {
  PendingMemoryMedia(this.db, this.uid, this.active);

  final Database db;
  final String uid;
  final bool Function() active;

  static final files = stringMapStoreFactory.store('pending_media');
  static final meta = stringMapStoreFactory.store('sync_meta');
  static final memories = stringMapStoreFactory.store('col_memories');
  static final _outbox = intMapStoreFactory.store('outbox');

  static Future<bool> deleting(
    DatabaseClient tx,
    String id,
    String group,
  ) async {
    final hit = await _outbox.findFirst(
      tx,
      finder: Finder(
        filter: Filter.and([
          Filter.equals('type', 'memoryDelete'),
          Filter.equals('payload.id', id),
          Filter.equals('payload.groupId', group),
        ]),
      ),
    );
    return hit != null;
  }

  Future<bool> ownsCache(DatabaseClient client) async {
    final owner = await meta.record('_owner').get(client);
    return active() && uid.isNotEmpty && owner?['uid'] == uid;
  }

  /// После первого входа до перезапуска у кэша могло ещё не быть владельца.
  /// Никогда не переназначаем здесь базу с другим uid и ничего не очищаем.
  Future<bool> claimIfEmpty() => db.transaction((tx) async {
    final owner = await meta.record('_owner').get(tx);
    if (!active() || uid.isEmpty) return false;
    if (owner == null) {
      await meta.record('_owner').put(tx, {'uid': uid});
      return active();
    }
    return owner['uid'] == uid;
  });

  /// Берём только те вложения, которые действительно попали в воспоминание.
  /// Выбор в галерее может закончиться отменой или записью позже.
  Future<Map<String, Set<String>>> linkedIds() async {
    final ids = <String, Set<String>>{};
    final records = await memories.find(db);
    for (final record in records) {
      if (record.value['deleted'] == true) continue;
      for (final ref in MemoryMediaRefs.local(record.value['data'])) {
        (ids[ref] ??= <String>{}).add(record.key);
      }
    }
    return ids;
  }

  Future<bool> attached(
    String ref,
    Set<String> ids,
    String group, {
    required bool legacy,
  }) async {
    for (final id in ids) {
      final current = await memories.record(id).get(db);
      if (current != null && _matches(current, ref, group, legacy: legacy))
        return true;
    }
    return false;
  }

  bool _matches(Map row, String ref, String group, {required bool legacy}) {
    if (row['deleted'] == true || row['group_id'] != group) return false;
    final data = row['data'];
    if (data is! Map || data['deleted'] == true) return false;
    // Старые pending_media ещё без владельца. Одной ссылки на диске для
    // переноса мало, нужна запись текущего пользователя в его базе.
    if (legacy && (row['author_uid'] ?? data['authorUid']) != uid) return false;
    if (data['groupId'] != null && data['groupId'] != group) return false;
    return MemoryMediaRefs.local(data).contains(ref);
  }

  /// Повторное чтение выполняется после сети. Если за это время человек
  /// убрал фото, отредактировал подпись или удалил запись, не восстанавливаем
  /// старый вариант из снимка, сделанного перед загрузкой.
  Future<bool> publish({
    required String path,
    required String remote,
    required Set<String> ids,
    required String group,
  }) async => db.transaction((tx) async {
    if (!await ownsCache(tx)) return false;
    final saved = await files.record(path).get(tx);
    if (saved == null ||
        saved['path'] != path ||
        saved['groupId'] != group ||
        (saved['uid'] != null && saved['uid'] != uid))
      return false;
    final ref = '${MemoryMediaRefs.scheme}$path';
    final operations = await _outbox.find(tx);
    var changed = false;
    // Снимок очереди сделан до сети. За это время пользователь мог добавить
    // этот же кадр во вторую запись или заменить его другой фотографией.
    final links = saved['memoryIds'];
    final targets = {...ids, if (links is List) ...links.whereType<String>()};
    for (final id in targets) {
      final row = await memories.record(id).get(tx);
      if (row == null ||
          !_matches(row, ref, group, legacy: saved['uid'] == null)) {
        continue;
      }
      final data = MemoryMediaRefs.replace(row['data'] as Map, ref, remote);
      final current = operations.where((op) {
        final payload = op.value['payload'];
        return payload is Map &&
            payload['id'] == id &&
            payload['groupId'] == group;
      }).toList();
      if (current.any((op) => op.value['type'] == 'memoryDelete')) continue;
      for (final op in current) {
        final owner = (op.value['payload'] as Map)['_owner'];
        if (owner != null && owner != uid)
          throw StateError('Offline account changed');
      }
      var queued = false;
      for (final op in current) {
        if (op.value['type'] != 'memoryUpsert') continue;
        final payload = Map<String, dynamic>.from(op.value['payload'] as Map);
        final queuedData = payload['data'];
        if (queuedData is! Map) continue;
        queued = true;
        if (!MemoryMediaRefs.local(queuedData).contains(ref)) continue;
        payload['data'] = MemoryMediaRefs.replace(queuedData, ref, remote);
        payload['_owner'] = uid;
        await _outbox.record(op.key).put(tx, {
          ...op.value,
          'payload': payload,
          'attempts': 0,
        });
      }
      if (!queued) {
        // Прежняя версия могла уже отправить запись с путём без самого файла.
        await _outbox.add(tx, {
          'type': 'memoryUpsert',
          'attempts': 0,
          'payload': {'groupId': group, 'id': id, 'data': data, '_owner': uid},
        });
      }
      // Открытый до синхронизации редактор может вернуть прежнюю ссылку.
      // Держим соответствие только в кэше этой записи, вне поля data.
      final previous = row['_uploadedMedia'];
      final aliases = [
        if (previous is List)
          for (final item in previous.whereType<Map>())
            if (item['local'] != ref) item,
        {'local': ref, 'remote': remote},
      ];
      await memories.record(id).put(tx, {
        ...row,
        'data': data,
        '_uploadedMedia': aliases.length > 32
            ? aliases.sublist(aliases.length - 32)
            : aliases,
      });
      changed = true;
    }
    if (!active()) throw StateError('Offline account changed');
    if (changed) await files.record(path).delete(tx);
    return changed;
  });
}
