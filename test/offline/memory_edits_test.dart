import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/offline/local_store.dart';
import 'package:love_app/services/offline/memory_edits.dart';
import 'package:love_app/services/offline/memory_media_refs.dart';
import 'package:love_app/services/offline/outbox_service.dart';
import 'package:love_app/services/offline/pending_memory_media.dart';
import 'package:sembast/sembast.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final cache = LocalStore.instance;
  final queue = OutboxService.instance;
  final mem = PendingMemoryMedia.memories;
  final ops = intMapStoreFactory.store('outbox');
  final files = PendingMemoryMedia.files;
  late Database db;
  String? user;
  late MemoryEdits edits;
  final sent = <Map<String, dynamic>>[];
  const owner = 'alice', group = 'group', id = 'record';
  const path = '/sandbox/offline/pending_media/abc123456789012.webp';
  const local = 'localfile://$path',
      remote = 'pb://media/abc123456789012/test.webp';

  setUpAll(() async {
    await cache.initWith(databaseFactoryMemory, 'memory-writes');
  });
  setUp(() async {
    await cache.clearAll();
    await cache.ensureOwner(owner);
    db = (await cache.database())!;
    user = owner;
    edits = MemoryEdits(() => user);
    sent.clear();
    queue.resolveMemoryMedia = null;
    queue.applyOverride = (type, payload) async {
      sent.add({'type': type, ...payload});
      return true;
    };
  });

  Future<void> idle() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      if (await ops.count(db) == 0) return;
    }
    fail('Операция осталась в очереди');
  }

  tearDown(() async {
    await queue.dispose();
    await queue.clear();
    queue.resolveMemoryMedia = null;
    queue.applyOverride = null;
  });

  Future<void> attach() => files.record(path).put(db, {
    'uid': owner,
    'path': path,
    'groupId': group,
    'kind': 'memories',
  });

  Map<String, dynamic> row(String url) => {
    'id': id,
    'group_id': group,
    'author_uid': owner,
    'data': {
      'groupId': group,
      'authorUid': owner,
      'imageUrl': url,
      'imageUrls': [url],
      'caption': 'вчера',
    },
  };
  Future<bool> save(String url) =>
      edits.save(id: id, groupId: group, build: (_) => row(url));

  test('отмена откатывает и изменение кэша, и добавленную операцию', () async {
    final changed = await queue.commit((tx, stage) async {
      await mem.record(id).put(tx, row(remote));
      await stage('memoryUpsert', {
        'id': id,
        'groupId': group,
        'data': row(remote)['data'],
      });
      return false;
    });
    expect(changed, false);
    expect(await mem.record(id).get(db), isNull);
    expect(await ops.count(db), 0);
    expect(sent, isEmpty);
  });

  test('нет своей регистрации файла — нет битой записи и отправки', () async {
    expect(await save(local), false);
    await attach();
    await files.record(path).update(db, {'groupId': 'other'});
    expect(await save(local), false);
    await files.record(path).update(db, {'groupId': group, 'uid': 'bob'});
    expect(await save(local), false);
    expect(await mem.record(id).get(db), isNull);
    expect(await ops.count(db), 0);
    expect(sent, isEmpty);
  });

  test('старый лист не возвращает путь после удачной отправки фото', () async {
    await attach();
    expect(await save(local), true);
    final old = await mem.record(id).get(db);
    final media = PendingMemoryMedia(db, owner, () => user == owner);
    expect(
      await media.publish(path: path, remote: remote, ids: {id}, group: group),
      true,
    );
    expect(
      await edits.save(
        id: id,
        groupId: group,
        build: (latest) {
          latest!['data'] = {...old!['data'] as Map, 'caption': 'сегодня'};
          return latest;
        },
      ),
      true,
    );
    await queue.flush();
    await idle();
    final saved = await mem.record(id).get(db);
    final data = saved!['data'] as Map;
    expect(data['imageUrl'], remote);
    expect(data['imageUrls'], [remote]);
    expect(data['caption'], 'сегодня');
    expect(sent, isNotEmpty);
    for (final op in sent) {
      expect(MemoryMediaRefs.local(op['data']), isEmpty);
      expect(op.toString(), isNot(contains('localfile://')));
      expect(op.containsKey('_uploadedMedia'), isFalse);
    }
    expect((sent.last['data'] as Map)['caption'], 'сегодня');
  });

  test(
    'обновление из ленты во время отправки сохраняет порядок и подпись',
    () async {
      await attach();
      expect(await save(local), true);
      final media = PendingMemoryMedia(db, owner, () => user == owner);
      Future<bool> edit() => edits.save(
        id: id,
        groupId: group,
        build: (latest) {
          final current = Map<String, dynamic>.from(latest!['data'] as Map);
          current['caption'] = 'закат';
          latest['data'] = current;
          return latest;
        },
      );
      final result = await Future.wait([
        edit(),
        media.publish(path: path, remote: remote, ids: {id}, group: group),
        edits.patch(
          id: id,
          groupId: group,
          type: 'memorySetSaved',
          edit: (data) {
            data['savedBy'] = [owner];
            return {'uid': owner, 'saved': true};
          },
        ),
      ]);
      expect(result, everyElement(true));
      await queue.flush();
      await idle();
      final data = (await mem.record(id).get(db))!['data'] as Map;
      expect(data['imageUrl'], remote);
      expect(data['caption'], 'закат');
      expect(data['savedBy'], [owner]);
      expect(sent.any((r) => r['type'] == 'memorySetSaved'), true);
      expect(sent.toString(), isNot(contains('localfile://')));
    },
  );

  test('отложенный снимок и отправка убраны при явном удалении', () async {
    await attach();
    expect(await save(local), true);
    expect(await edits.remove(id: id, groupId: group, media: [local]), true);
    await queue.flush();
    await idle();
    expect(await mem.record(id).get(db), isNull);
    expect(sent.single['type'], 'memoryDelete');
    expect(sent.single['mediaRefs'], isEmpty);
    expect(
      await PendingMemoryMedia(
        db,
        owner,
        () => true,
      ).publish(path: path, remote: remote, ids: {id}, group: group),
      false,
    );
  });

  test(
    'смена владельца до завершения не оставляет ни записи, ни операции',
    () async {
      final result = await edits.save(
        id: id,
        groupId: group,
        build: (_) {
          user = 'bob';
          return row(remote);
        },
      );
      expect(result, false);
      expect(await mem.record(id).get(db), isNull);
      expect(await ops.count(db), 0);
      expect(sent, isEmpty);
      final bob = MemoryEdits(() => user);
      expect(
        await bob.save(id: id, groupId: group, build: (_) => row(remote)),
        false,
      );
      expect(await mem.record(id).get(db), isNull);
    },
  );

  test('комментарий и число ответов обновляются согласованно', () async {
    await mem.record(id).put(db, row(remote));
    Future<bool> comment(int n) => edits.comment(
      id: 'c$n',
      memoryId: id,
      groupId: group,
      row: {'id': 'c$n', 'group_id': group},
      data: {'text': 'comment $n', 'authorUid': owner},
    );
    expect(await Future.wait([comment(1), comment(2)]), everyElement(true));
    await idle();
    expect(
      ((await mem.record(id).get(db))!['data'] as Map)['commentsCount'],
      2,
    );
    expect(
      await stringMapStoreFactory.store('col_memory_comments').count(db),
      2,
    );
    expect(sent.where((r) => r['type'] == 'commentUpsert'), hasLength(2));
    expect(
      sent
          .where((r) => r['type'] == 'memoryBumpComments')
          .fold<int>(0, (sum, item) => sum + (item['by'] as int)),
      2,
    );
  });

  test(
    'снимок, добавленный в другую запись во время сети, не теряется',
    () async {
      await attach();
      expect(await save(local), true);
      final media = PendingMemoryMedia(db, owner, () => user == owner);
      final early = (await media.linkedIds())[local]!;
      expect(early, {id});
      expect(
        await edits.save(
          id: 'later',
          groupId: group,
          build: (_) => {...row(local), 'id': 'later'},
        ),
        true,
      );
      expect(
        await media.publish(
          path: path,
          remote: remote,
          ids: early,
          group: group,
        ),
        true,
      );
      await queue.flush();
      await idle();
      final data = (await mem.record('later').get(db))!['data'] as Map;
      expect(data['imageUrl'], remote);
      expect(data['imageUrls'], [remote]);
      expect(sent.map((r) => r['id']).toSet(), {id, 'later'});
      expect(sent.toString(), isNot(contains('localfile://')));
    },
  );

  test(
    'смена пары при записи откатывает и привязку локального файла',
    () async {
      await attach();
      var allowed = true;
      final guarded = MemoryEdits(() => user, allowed: () => allowed);
      final result = await guarded.save(
        id: id,
        groupId: group,
        build: (_) {
          allowed = false;
          return row(local);
        },
      );
      expect(result, false);
      expect((await files.record(path).get(db))!['memoryIds'], isNull);
      expect(await mem.record(id).get(db), isNull);
      expect(await ops.count(db), 0);
      expect(sent, isEmpty);
    },
  );

  test(
    'ответ сервера, опоздавший после локального удаления, не создаёт запись',
    () async {
      await ops.add(db, {
        'type': 'memoryDelete',
        'payload': {'id': id, 'groupId': group},
        'attempts': 1,
      });
      expect(await save(remote), false);
      expect(await mem.record(id).get(db), isNull);
      expect(await ops.count(db), 1);
      expect(sent, isEmpty);
    },
  );
}
