import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/offline/local_store.dart';
import 'package:love_app/services/offline/media_cache.dart';
import 'package:love_app/services/offline/memory_media_refs.dart';
import 'package:love_app/services/offline/outbox_service.dart';
import 'package:love_app/services/offline/pending_memory_media.dart';
import 'package:sembast/sembast.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final cache = LocalStore.instance;
  final media = MediaCache.instance;
  final queue = OutboxService.instance;
  final store = intMapStoreFactory.store('outbox');
  final files = PendingMemoryMedia.files;
  const remote = 'pb://media/aaaaaaaaaaaaaaa/image.jpg';
  const sound = 'pb://media/bbbbbbbbbbbbbbb/voice.aac';
  const group = 'group';
  late Directory dir;
  late Database db;
  String? user;
  final sent = <Map<String, dynamic>>[];

  setUpAll(() async {
    await cache.initWith(databaseFactoryMemory, 'offline-media');
    dir = await Directory.systemTemp.createTemp('media-test-');
  });

  setUp(() async {
    user = 'owner';
    await cache.clearAll();
    await cache.ensureOwner(user);
    db = (await cache.database())!;
    media.accountOverride = () => user;
    media.directoryOverride = () async => dir;
    media.uploadOverride = (bytes, name, uid, g, kind, active) async => remote;
    sent.clear();
    queue.applyOverride = (type, payload) async {
      sent.add({'type': type, ...payload});
      return true;
    };
    queue.resolveMemoryMedia = null;
  });

  tearDown(() async {
    await queue.dispose();
    await queue.clear();
    await media.clearPending();
    queue.applyOverride = null;
    queue.resolveMemoryMedia = null;
    media.accountOverride = null;
    media.directoryOverride = null;
    media.uploadOverride = null;
  });

  tearDownAll(() async {
    await dir.delete(recursive: true);
  });

  Future<String> stash({bool audio = false}) async {
    final ref = await media.stash(
      audio ? [4, 5, 6] : [1, 2, 3],
      audio ? 'name.aac' : 'name.jpg',
      kind: audio ? 'music' : 'memories',
      groupId: group,
    );
    expect(ref, isNotNull);
    return ref!;
  }

  Future<void> put(
    String id,
    Map<String, dynamic> data, {
    String owner = 'owner',
    String target = group,
    bool queued = true,
  }) async {
    await cache.upsertRaw('memories', id, {
      'id': id,
      'group_id': target,
      'author_uid': owner,
      'data': data,
    });
    if (queued) {
      await store.add(db, {
        'type': 'memoryUpsert',
        'attempts': 0,
        'payload': {'groupId': target, 'id': id, 'data': data},
      });
    }
  }

  Future<void> settle(int count) async {
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 2)) {
      if (sent.length >= count && await store.count(db) == 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(sent, hasLength(count));
    expect(await store.count(db), 0);
    for (final data in sent) {
      expect(MemoryMediaRefs.local(data['data']), isEmpty);
    }
    await queue.flush();
  }

  test(
    'сначала файлы, затем запись, а чужая полоса не заблокирована',
    () async {
      final a = await stash();
      final b = await stash(audio: true);
      final gallery = {
        'imageUrl': a,
        'imageUrls': [a, remote, a],
        'sound': {'url': b, 'duration': 42},
        'caption': 'Море',
      };
      await put('one', gallery);
      await put('two', {'title': 'Список'});
      await queue.flush();
      expect(sent.single['id'], 'two');
      expect(await store.count(db), 1);
      var photoCalls = 0;
      var ready = false;
      media.uploadOverride = (bytes, name, uid, g, kind, active) async {
        expect(uid, user);
        expect(g, group);
        expect(active(), isTrue);
        if (kind == 'music') return ready ? sound : null;
        photoCalls++;
        return remote;
      };
      await media.flushPending();
      await queue.flush();
      expect(sent, hasLength(1));
      expect((await files.find(db)).single.key, media.localPath(b));
      ready = true;
      await media.flushPending();
      await settle(2);
      expect(photoCalls, 1);
      final data = sent.last['data'] as Map;
      expect(data['imageUrls'], [remote, remote, remote]);
      expect(data['sound'], {'url': sound, 'duration': 42});
      expect(data['caption'], 'Море');
      expect((await cache.getRecord('memories', 'one'))!.data['data'], data);
      expect(await files.count(db), 0);
    },
  );

  test(
    'новая подпись во время отправки сохраняется, второй запрос не дублирует фото',
    () async {
      final ref = await stash();
      await put('one', {'imageUrl': ref, 'caption': 'Старое'});
      final entered = Completer<void>();
      final done = Completer<String?>();
      var uploads = 0;
      media.uploadOverride = (bytes, name, uid, g, kind, active) {
        uploads++;
        entered.complete();
        return done.future;
      };
      final first = media.flushPending();
      await entered.future.timeout(const Duration(seconds: 2));
      final next = media.flushPending();
      expect(identical(first, next), isTrue);
      final update = {'imageUrl': ref, 'caption': 'Свежее'};
      await put('one', update, queued: false);
      await queue.enqueue('memoryUpsert', {
        'groupId': group,
        'id': 'one',
        'data': update,
      });
      done.complete(remote);
      await first;
      await settle(1);
      expect((sent.single['data'] as Map)['caption'], 'Свежее');
      expect(uploads, 1);
    },
  );

  test('потеря сети десять раз не удаляет единственную копию', () async {
    final ref = await stash();
    final file = File(media.localPath(ref)!);
    await put('one', {'imageUrl': ref});
    var uploads = 0;
    media.uploadOverride = (bytes, name, uid, g, kind, active) async {
      if (++uploads <= 10) return null;
      return remote;
    };
    for (var i = 0; i < 10; i++) {
      await media.flushPending();
    }
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(await files.count(db), 1);
    expect(sent, isEmpty);
    await media.flushPending();
    await settle(1);
    expect(await file.exists(), isFalse);
    expect((sent.single['data'] as Map)['imageUrl'], remote);
  });

  test(
    'без пользователя, без записи или в другой группе ничего не загружается',
    () async {
      var attempts = 0;
      media.uploadOverride = (_, __, ___, ____, _____, ______) async {
        attempts++;
        return remote;
      };
      user = null;
      expect(
        await media.stash([1], 'a.jpg', kind: 'memories', groupId: group),
        isNull,
      );
      user = 'owner';
      final ref = await stash();
      await media.flushPending();
      await put('two', {'imageUrl': ref}, target: 'other');
      await media.flushPending();
      await put('one', {'imageUrl': ref});
      user = 'other';
      await media.flushPending();
      expect(attempts, 0);
      expect(sent, isEmpty);
    },
  );

  test(
    'ответ после смены аккаунта не попадает в базу другого владельца',
    () async {
      final ref = await stash();
      await put('one', {'imageUrl': ref});
      media.uploadOverride = (bytes, name, uid, g, kind, active) async {
        user = 'other';
        await cache.ensureOwner(user);
        expect(active(), isFalse);
        return remote;
      };
      await media.flushPending();
      expect(await cache.getRecord('memories', 'one'), isNull);
      expect(sent, isEmpty);
    },
  );

  test('удаление во время отправки не воскрешает запись', () async {
    final ref = await stash();
    await put('one', {'imageUrl': ref});
    media.uploadOverride = (bytes, name, uid, g, kind, active) async {
      await cache.deleteRecord('memories', 'one');
      await queue.enqueue('memoryDelete', {'groupId': group, 'id': 'one'});
      return remote;
    };
    await media.flushPending();
    await settle(1);
    expect(sent.single['type'], 'memoryDelete');
    expect(await cache.getRecord('memories', 'one'), isNull);
  });

  test(
    'медиа старого клиента восстанавливается из своей записи без очереди',
    () async {
      final ref = await stash();
      final key = media.localPath(ref)!;
      final value = Map<String, Object?>.from(
        (await files.record(key).get(db))!,
      );
      value.remove('uid');
      await files.record(key).put(db, value);
      await put('one', {'videoUrl': ref}, queued: false);
      await media.flushPending();
      await settle(1);
      expect((sent.single['data'] as Map)['videoUrl'], remote);
    },
  );

  test(
    'путь из удалённой записи не является командой прочитать файл',
    () async {
      const ref = 'localfile:///outside.jpg';
      expect(media.localPath(ref), isNull);
      await put('one', {'imageUrl': ref});
      await media.flushPending();
      await queue.flush();
      expect(sent, isEmpty);
      expect(await store.count(db), 1);
    },
  );

  test(
    'старый контейнер iOS открывает только текущую локальную копию',
    () async {
      final ref = await stash();
      final path = media.localPath(ref)!;
      final old = ref.replaceFirst(dir.path, '/previous/container');
      expect(media.localPath(old), path);
      expect(
        media.localPath(ref.replaceFirst(dir.path, '/tmp/../other')),
        isNull,
      );
      expect(File(path).readAsBytesSync(), [1, 2, 3]);
      final saved = await File(path).rename('$path.copy');
      await Link(path).create(saved.path);
      expect(media.localPath(ref), isNull);
      await put('symlink', {'imageUrl': ref});
      await media.flushPending();
      expect(sent, isEmpty);
    },
  );
}
