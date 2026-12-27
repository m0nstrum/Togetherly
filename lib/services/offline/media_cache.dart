import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast_io.dart';

import '../pb_media_service.dart';
import '../pocketbase_service.dart';
import 'connectivity_service.dart';
import 'local_store.dart';
import 'memory_media_refs.dart';
import 'outbox_service.dart';
import 'pending_memory_media.dart';
import 'pb_id.dart';

/// Офлайн-медиа: отложенная заливка созданного без сети.
///
/// Когда сети нет, [MediaService.uploadFile] прячет уже СЖАТЫЙ файл сюда и
/// возвращает ссылку схемы `localfile://<абсолютный путь>`. UI ([StorageImage])
/// рисует её прямо с диска (`Image.file`), поэтому своё фото видно сразу и
/// офлайн. При появлении сети [flushPending] заливает файл в PocketBase, получает
/// `pb://`-ссылку и подменяет `localfile://`→`pb://` в кэше воспоминаний и на
/// сервере (через очередь) — после чего партнёр видит настоящее медиа.
///
/// Покрывает медиа ВОСПОМИНАНИЙ (kind memories/music). Аватары/маскоты/холст
/// офлайн пока не откладываются (заливаются только онлайн).

class MediaCache {
  MediaCache._();
  static final MediaCache instance = MediaCache._();
  factory MediaCache() => instance;

  static const String scheme = MemoryMediaRefs.scheme;
  static final _localFile = RegExp(
    r'/offline/pending_media/([a-z0-9]{15}\.[a-zA-Z0-9]{1,10})$',
  );
  static final _pbFile = RegExp(r'^pb://media/[^/?#]+/[^/?#]+$');
  static final _ext = RegExp(r'^[a-zA-Z0-9]{1,10}$');

  Future<void>? _running;
  String? _pendingDirectory;
  StreamSubscription<bool>? _connSub;
  int _revision = 0;
  final _pending = PendingMemoryMedia.files;

  @visibleForTesting
  String? Function()? accountOverride;
  @visibleForTesting
  Future<Directory> Function()? directoryOverride;
  @visibleForTesting
  Future<String?> Function(
    List<int> bytes,
    String name,
    String uid,
    String group,
    String kind,
    bool Function() active,
  )?
  uploadOverride;

  String? get _uid {
    final account = accountOverride;
    return account != null ? account() : PocketBaseService().userId;
  }

  Future<void> init() async {
    OutboxService.instance.resolveMemoryMedia = flushPending;
    _connSub ??= ConnectivityService.instance.onOnlineChanged.listen((online) {
      if (online) unawaited(flushPending());
    });
    try {
      await _dir();
    } catch (_) {
      // Сбой каталога не мешает синхронизировать остальную очередь.
    }
    unawaited(flushPending());
  }

  bool isLocalRef(String? ref) => ref != null && ref.startsWith(scheme);

  String? localPath(String? ref) {
    if (!isLocalRef(ref)) return null;
    final path = ref!.substring(scheme.length);
    final directory = _pendingDirectory;
    final name = _localFile.firstMatch(path)?.group(1);
    // Даже для просмотра не доверяем пути из чужого JSON. На iPhone
    // каталог после восстановления мог получить другой UUID.
    if (directory == null ||
        name == null ||
        !path.startsWith('/') ||
        path.contains('/../') ||
        path.contains('/./')) {
      return null;
    }
    final local = '$directory/$name';
    if (FileSystemEntity.isLinkSync(local)) return null;
    return local;
  }

  Future<Directory> _dir() async {
    final base = await (directoryOverride ?? getApplicationSupportDirectory)();
    final dir = Directory('${base.path}/offline/pending_media');
    if (!await dir.exists()) await dir.create(recursive: true);
    _pendingDirectory = dir.path;
    return dir;
  }

  /// Нельзя давать ленте ссылку, пока нет и файла, и записи о нём.
  Future<String?> stash(
    List<int> bytes,
    String filename, {
    String? kind,
    String? groupId,
    bool Function()? stillCurrent,
  }) async {
    final uid = _uid;
    if (uid == null ||
        uid.isEmpty ||
        bytes.isEmpty ||
        groupId == null ||
        groupId.isEmpty ||
        (kind != 'memories' && kind != 'music'))
      return null;
    final generation = LocalStore.instance.generation;
    final revision = _revision;
    bool active() =>
        uid == _uid &&
        generation == LocalStore.instance.generation &&
        revision == _revision &&
        (stillCurrent?.call() ?? true);
    File? file;
    var registered = false;
    try {
      final db = await LocalStore.instance.database();
      if (db == null || !active()) return null;
      final rows = PendingMemoryMedia(db, uid, active);
      if (!await rows.claimIfEmpty()) return null;
      final dir = await _dir();
      final candidate = filename.contains('.') ? filename.split('.').last : '';
      final ext = _ext.hasMatch(candidate) ? candidate.toLowerCase() : 'bin';
      final name = '${newPbId()}.$ext';
      final path = '${dir.path}/$name';
      if (!active()) return null;
      file = File(path);
      await file.writeAsBytes(bytes, flush: true);
      if (!active()) return null;
      await _pending.record(path).put(db, {
        'path': path,
        'filename': name,
        'kind': kind,
        'groupId': groupId,
        'uid': uid,
      });
      registered = true;
      return active() ? '$scheme$path' : null;
    } catch (_) {
      debugPrint('MediaCache: отложить файл не удалось');
      return null;
    } finally {
      if (file != null && !registered) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  /// Все вызовы до завершения делят одну загрузку, включая init и восстановление
  /// соединения в один момент. Ставим защиту до первого await.
  Future<void> flushPending() =>
      _running ??= _flush().whenComplete(() => _running = null);

  Future<void> _flush() async {
    final uid = _uid;
    if (uid == null || uid.isEmpty || !ConnectivityService.instance.isOnline)
      return;
    final generation = LocalStore.instance.generation;
    final revision = _revision;
    bool active() =>
        uid == _uid &&
        generation == LocalStore.instance.generation &&
        revision == _revision &&
        ConnectivityService.instance.isOnline;
    var changed = false;
    try {
      final db = await LocalStore.instance.database();
      if (db == null || !active()) return;
      final rows = PendingMemoryMedia(db, uid, active);
      if (!await rows.ownsCache(db)) return;
      final items = await _pending.find(db);
      if (items.isEmpty) return;
      final linked = await rows.linkedIds();
      final dir = await _dir();
      for (final item in items) {
        if (!active()) break;
        try {
          final path = item.key;
          final value = item.value;
          final ids = linked['$scheme$path'];
          if (ids == null || ids.isEmpty || value['path'] != path) continue;
          final group = value['groupId'];
          final kind = value['kind'];
          if (group is! String ||
              group.isEmpty ||
              kind is! String ||
              (kind != 'memories' && kind != 'music'))
            continue;
          final legacy = value['uid'] == null;
          if (!legacy && value['uid'] != uid) continue;
          final name = _localFile.firstMatch(path)?.group(1);
          if (name == null || path.contains('/../')) continue;
          final ref = '$scheme$path';
          if (!await rows.attached(ref, ids, group, legacy: legacy) ||
              !active())
            continue;

          // Читается только своё хранилище, даже если изменился абсолютный
          // путь контейнера iOS. Путь из содержимого воспоминания не открываем.
          final file = File('${dir.path}/$name');
          var remote = value['remote'] as String?;
          if (remote == null) {
            final type = await FileSystemEntity.type(
              file.path,
              followLinks: false,
            );
            if (type != FileSystemEntityType.file) continue;
            final bytes = await file.readAsBytes();
            if (bytes.isEmpty || !active()) continue;
            if (!await rows.attached(ref, ids, group, legacy: legacy) ||
                !active())
              continue;
            final upload = uploadOverride ?? _upload;
            remote = await upload(bytes, name, uid, group, kind, active);
            if (remote == null || !_pbFile.hasMatch(remote) || !active())
              continue;
            // После успеха повтор локальной транзакции не заливает файл снова.
            await _pending.record(path).update(db, {'remote': remote});
          }
          if (!_pbFile.hasMatch(remote) || !active()) continue;
          final done = await rows.publish(
            path: path,
            remote: remote,
            ids: ids,
            group: group,
          );
          if (done) {
            changed = true;
            if (active() && await file.exists()) await file.delete();
          }
        } catch (_) {
          // Единственная копия нужна и после восьмой потери связи. Повтор
          // запустит очередь. Один сбой не задерживает другие вложения.
          debugPrint('MediaCache: вложение пока не синхронизировано');
        }
      }
    } catch (_) {
      debugPrint('MediaCache: не удалось прочитать очередь');
    } finally {
      if (changed && active()) unawaited(OutboxService.instance.flush());
    }
  }

  Future<String?> _upload(
    List<int> bytes,
    String name,
    String uid,
    String group,
    String kind,
    bool Function() active,
  ) async {
    final result = await PbMediaService().uploadBytesWithReason(
      bytes,
      name,
      uid: uid,
      groupId: group,
      kind: kind,
      active: active,
    );
    return result.ref;
  }

  /// Рекурсивная замена строкового значения [from]→[to] в Map/List. Возвращает
  /// true, если что-то заменили.
  @visibleForTesting
  static bool deepReplaceRefs(dynamic node, String from, String to) {
    var changed = false;
    if (node is Map) {
      for (final k in node.keys.toList()) {
        final v = node[k];
        if (v == from) {
          node[k] = to;
          changed = true;
        } else if (v is Map || v is List) {
          if (deepReplaceRefs(v, from, to)) changed = true;
        }
      }
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        final v = node[i];
        if (v == from) {
          node[i] = to;
          changed = true;
        } else if (v is Map || v is List) {
          if (deepReplaceRefs(v, from, to)) changed = true;
        }
      }
    }
    return changed;
  }

  /// Очистка после явного выхода. Сначала отменяем старые загрузки и
  /// отделяем каталог, чтобы уборка не затронула файлы нового входа.
  Future<void> clearPending() async {
    _revision++;
    try {
      final db = await LocalStore.instance.database();
      if (db != null) await _pending.delete(db);
      final dir = await _dir();
      if (await dir.exists()) {
        final trash = await dir.rename('${dir.path}_${newPbId()}');
        await trash.delete(recursive: true);
      }
    } catch (_) {
      debugPrint('MediaCache: не удалось очистить отложенные файлы');
    }
  }
}
