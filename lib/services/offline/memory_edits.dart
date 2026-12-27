import 'package:sembast/sembast.dart';

import 'local_store.dart';
import 'memory_media_refs.dart';
import 'outbox_service.dart';
import 'pending_memory_media.dart';

typedef _Map = Map<String, dynamic>;

/// Локальные правки воспоминания. Чтение последней версии, запись в ленту
/// и постановка в очередь происходят в одной транзакции. Подмена localfile
/// после отправки файла пользуется той же базой и не перезаписывает правки.
final class MemoryEdits {
  MemoryEdits(this._owner, {bool Function()? allowed})
    : _uid = _owner() ?? '',
      _generation = LocalStore.instance.generation,
      _allowed = allowed;
  final bool Function()? _allowed;
  final String? Function() _owner;
  final String _uid;
  final int _generation;
  final _queue = OutboxService.instance;

  bool get active =>
      _uid.isNotEmpty &&
      _owner() == _uid &&
      _generation == LocalStore.instance.generation &&
      (_allowed?.call() ?? true);

  Future<bool> _write(
    Future<bool> Function(Transaction, StageOperation) action,
  ) {
    if (!active) return Future.value(false);
    return _queue.commit((tx, stage) async {
      final owner = PendingMemoryMedia.meta.record('_owner');
      final previous = await owner.get(tx);
      if (!active || previous != null && previous['uid'] != _uid) return false;
      if (previous == null) await owner.put(tx, {'uid': _uid});
      final changed = await action(
        tx,
        (type, payload) => stage(type, {...payload, '_owner': _uid}),
      );
      // commit откатывает все накопленные изменения при false.
      return changed && active;
    });
  }

  /// Если лист открыт дольше загрузки, он может вернуть путь уже отправленного
  /// файла. Подставляем его результат только для этого же воспоминания.
  /// Без соответствия или своей регистрации не публикуем локальный путь.
  Future<_Map?> _resolve(Transaction tx, _Map row, String group) async {
    final raw = row['data'];
    if (raw is! Map) return null;
    var data = _Map.from(raw);
    final aliases = row['_uploadedMedia'];
    for (final ref in MemoryMediaRefs.local(data)) {
      final path = ref.substring(MemoryMediaRefs.scheme.length);
      final file = await PendingMemoryMedia.files.record(path).get(tx);
      if (file != null &&
          file['path'] == path &&
          file['groupId'] == group &&
          (file['uid'] == _uid ||
              (file['uid'] == null && row['author_uid'] == _uid))) {
        final links = file['memoryIds'];
        final ids = {if (links is List) ...links.whereType<String>()};
        if (ids.add(row['id'] as String)) {
          await PendingMemoryMedia.files.record(path).update(tx, {
            'memoryIds': ids.toList(),
          });
        }
        continue;
      }
      final alias = aliases is List
          ? aliases
                .whereType<Map>()
                .where((entry) => entry['local'] == ref)
                .firstOrNull
          : null;
      final remote = alias?['remote'];
      if (remote is! String || !remote.startsWith('pb://media/')) return null;
      data = MemoryMediaRefs.replace(data, ref, remote);
    }
    return data;
  }

  Future<bool> save({
    required String id,
    required String groupId,
    required _Map? Function(_Map? current) build,
  }) => _write((tx, stage) async {
    if (id.isEmpty || groupId.isEmpty) return false;
    final ref = PendingMemoryMedia.memories.record(id);
    final original = await ref.get(tx);
    if (original != null &&
        (original['group_id'] != groupId || original['deleted'] == true))
      return false;
    if (original == null && await PendingMemoryMedia.deleting(tx, id, groupId))
      return false;
    final row = build(original == null ? null : _Map.from(original));
    if (row == null ||
        row['group_id'] != groupId ||
        row['id'] != id ||
        row['deleted'] == true)
      return false;
    final data = await _resolve(tx, row, groupId);
    if (data == null || (data['groupId'] != null && data['groupId'] != groupId))
      return false;
    await ref.put(tx, {...row, 'data': data});
    await stage('memoryUpsert', {'id': id, 'groupId': groupId, 'data': data});
    return true;
  });

  /// Закладки, реакции и стикеры уходят отдельно. Меняется только нужное
  /// поле текущей версии, без отправки старого снимка целиком.
  Future<bool> patch({
    required String id,
    String? groupId,
    required String type,
    required _Map Function(_Map data) edit,
  }) => _write((tx, stage) async {
    if (id.isEmpty) return false;
    final ref = PendingMemoryMedia.memories.record(id);
    final row = await ref.get(tx);
    if (row == null ||
        row['deleted'] == true ||
        (groupId != null && row['group_id'] != groupId))
      return false;
    final raw = row['data'];
    final data = raw is Map ? _Map.from(raw) : <String, dynamic>{};
    final payload = edit(data);
    await ref.put(tx, {...row, 'data': data});
    await stage(type, {'memoryId': id, ...payload});
    return true;
  });

  Future<bool> remove({
    required String id,
    required String groupId,
    required List<String> media,
  }) => _write((tx, stage) async {
    if (id.isEmpty || groupId.isEmpty) return false;
    final ref = PendingMemoryMedia.memories.record(id);
    final row = await ref.get(tx);
    if (row != null && row['group_id'] != groupId) return false;
    await ref.delete(tx);
    await stage('memoryDelete', {
      'id': id,
      'groupId': groupId,
      'mediaRefs': media.where((v) => v.startsWith('pb://media/')).toList(),
    });
    return true;
  });

  Future<bool> comment({
    required String id,
    required String memoryId,
    required String groupId,
    required _Map row,
    required _Map data,
  }) => _write((tx, stage) async {
    if (id.isEmpty || memoryId.isEmpty || groupId.isEmpty) return false;
    final ref = PendingMemoryMedia.memories.record(memoryId);
    final memory = await ref.get(tx);
    if (memory != null) {
      if (memory['deleted'] == true || memory['group_id'] != groupId)
        return false;
      final raw = memory['data'];
      final current = raw is Map ? _Map.from(raw) : <String, dynamic>{};
      current['commentsCount'] =
          ((current['commentsCount'] as num?)?.toInt() ?? 0) + 1;
      await ref.put(tx, {...memory, 'data': current});
    }
    await stringMapStoreFactory
        .store('col_memory_comments')
        .record(id)
        .put(tx, row);
    await stage('commentUpsert', {
      'groupId': groupId,
      'memoryId': memoryId,
      'id': id,
      'data': data,
    });
    await stage('memoryBumpComments', {
      'groupId': groupId,
      'memoryId': memoryId,
      'by': 1,
    });
    return true;
  });
}
