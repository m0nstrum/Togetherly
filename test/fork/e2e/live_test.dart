// fork: обмен ключами пары против настоящего сервера (PLAN S8, критерий).
//
// Запускается из server/scripts/smoke.sh после того, как он завёл пару:
//   SMOKE_AFTER='flutter test test/fork/e2e/live_test.dart --tags fork-live' \
//     server/scripts/smoke.sh
@Tags(['fork-live'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:love_app/services/live_photo.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:love_app/fork/e2e/backup.dart';
import 'package:love_app/fork/e2e/crypto.dart';
import 'package:love_app/fork/e2e/device_link.dart';
import 'package:love_app/fork/e2e/e2e_service.dart';
import 'package:love_app/fork/e2e/key_store.dart';
import 'package:love_app/fork/e2e/media_cipher.dart';
import 'package:love_app/fork/e2e/media_proxy.dart';
import 'package:love_app/fork/e2e/http_client.dart';
import 'package:love_app/fork/e2e/pb_backend.dart';
import 'package:love_app/fork/e2e/record_codec.dart';
import 'package:love_app/fork/secure_auth_store.dart';
import 'package:love_app/services/device_session.dart';
import 'package:love_app/services/offline/pb_id.dart';
import 'package:love_app/services/invite_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocketbase/pocketbase.dart';

void main() {
  final env = Platform.environment;
  final base = env['SMOKE_BASE_URL'];

  test(
    'вход на устройстве переживает истечение JWT, выход отзывает ключ',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = await ForkSecureAuthStore.open('session', server: base!);
      final pb = DevicePocketBase(base, store: store, onRevoked: store.clear);
      final uid = env['SMOKE_AID']!;
      store.save(env['SMOKE_ATOK']!, RecordModel.fromJson({'id': uid}));
      await pb.refreshSession();
      expect(pb.remembered, true);
      final key = store.deviceKey;
      // Без пригодного JWT первый запрос должен восстановить вход.
      store.saveSession('expired', store.record, key);
      final group = await pb.collection('groups').getOne(env['SMOKE_PAIR']!);
      expect(group.id, env['SMOKE_PAIR']);
      expect(store.record!.id, uid);
      expect(store.isValid, true);
      await pb.forget();
      await expectLater(pb.refreshSession(), throwsA(isA<ClientException>()));
      expect(store.token, isEmpty);
    },
    skip: base == null,
  );

  test('приглашение после перерыва, коллизия и замена в своей паре', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final store = await ForkSecureAuthStore.open('invite', server: base!);
    final pb = DevicePocketBase(base, store: store, onRevoked: store.clear);
    final uid = env['SMOKE_AID']!;
    final group = env['SMOKE_PAIR']!;
    store.save(env['SMOKE_ATOK']!, RecordModel.fromJson({'id': uid}));
    await pb.refreshSession();
    final registry = InviteRegistry(pb, () => store.record?.id);
    try {
      final first = await registry.create(ownerUid: uid, groupId: group);
      expect(first, hasLength(6));
      store.saveSession('expired', store.record, store.deviceKey);
      expect(
        await registry.isMine(first, ownerUid: uid, groupId: group),
        isTrue,
      );
      expect(store.isValid, isTrue);
      // Вторая вставка с тем же кодом обязана попасть в уникальный индекс.
      var tries = 0;
      final repeat = InviteRegistry(
        pb,
        () => store.record?.id,
        next: () =>
            ++tries == 1 ? first : (first == 'HZ3456' ? 'HT3456' : 'HZ3456'),
      );
      final other = await repeat.create(ownerUid: uid, groupId: group);
      expect(tries, 2);
      expect(other, hasLength(6));
      expect(other, isNot(first));
      final fresh = await registry.create(
        ownerUid: uid,
        groupId: group,
        oldCode: first,
      );
      expect(fresh, hasLength(6));
      expect(
        await registry.isMine(first, ownerUid: uid, groupId: group),
        isFalse,
      );
      final partner = PocketBase(base)
        ..authStore.save(env['SMOKE_BTOK']!, null);
      final result = await partner.send<Map<String, dynamic>>(
        '/api/invite/accept',
        method: 'POST',
        body: {'code': fresh},
      );
      expect(result['success'], isTrue);
      expect(result['pairId'], group);
      await registry.delete(other);
      await registry.delete(fresh);
    } finally {
      await pb.forget();
    }
  }, skip: base == null);

  test(
    'две установки получают общий ключ пары через сервер; сверка эмодзи; бэкап',
    () async {
      final c = await E2ECrypto.init();
      final url = base!;
      E2EService install(String tok, String uid) {
        final pb = PocketBase(url)..authStore.save(tok, null);
        return E2EService(
          crypto: c,
          store: E2EKeyStore(c, MemoryVault()),
          backend: PbE2EBackend(pb),
          uid: uid,
        );
      }

      final pair = env['SMOKE_PAIR']!;
      final a = install(env['SMOKE_ATOK']!, env['SMOKE_AID']!);
      final b = install(env['SMOKE_BTOK']!, env['SMOKE_BID']!);
      await a.start();
      await b.start();
      for (var i = 0; i < 2; i++) {
        await a.syncGroup(pair);
        await b.syncGroup(pair);
      }
      expect(a.currentKey(pair), isNotNull);
      expect(
        a.currentKey(pair)!.key.extractBytes(),
        b.currentKey(pair)!.key.extractBytes(),
      );
      expect(a.status.value[pair], PairE2EStatus.unverified);

      // Чат (S9): сервер хранит шифртекст, партнёр читает текст. Длинное
      // кириллическое сообщение влезает в поле после шифрования.
      PocketBase chat(String tok, E2EService s) => PocketBase(
        url,
        httpClientFactory: () => E2EHttpClient(
          http.Client(),
          codec: () async => RecordCodec(c, s),
          context: (_, _, body) async {
            final m = pairChannelMembers(body['channel']);
            return {'group_id': m == null ? pair : s.groupWith(m)};
          },
          newId: newPbId,
        ),
      )..authStore.save(tok, null);
      final long = 'Ж' * 5000;
      final id = newPbId();
      final sent = await chat(env['SMOKE_ATOK']!, a)
          .collection('chat_messages')
          .create(
            body: {
              'id': id,
              'group_id': pair,
              'user_uid': a.uid,
              'user_name': 'Алиса',
              'text': long,
              'ts': DateTime.now().millisecondsSinceEpoch,
            },
          );
      expect(sent.getStringValue('text'), long);
      final raw =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('chat_messages')
              .getOne(id);
      expect(raw.getStringValue('text'), startsWith(e2eFieldPrefix));
      expect(raw.getStringValue('user_name'), isNot(contains('Алиса')));
      final bobChat = chat(env['SMOKE_BTOK']!, b);
      expect(
        (await bobChat.collection('chat_messages').getOne(id)).getStringValue(
          'text',
        ),
        long,
      );
      await chat(
        env['SMOKE_ATOK']!,
        a,
      ).collection('chat_messages').update(id, body: {'text': 'правка'});
      expect(
        (await bobChat.collection('chat_messages').getOne(id)).getStringValue(
          'text',
        ),
        'правка',
      );

      // Цикл и геопозиция (S9.2): дата отметки и координаты — только шифром.
      final cycleId = newPbId();
      await chat(env['SMOKE_ATOK']!, a)
          .collection('cycle_entries')
          .create(
            body: {
              'id': cycleId,
              'group_id': pair,
              'user_uid': a.uid,
              'day': '2026-10-01 00:00:00.000Z',
              'kind': 'period',
              'flow': 'heavy',
              'shared': true,
            },
          );
      final rawCycle =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('cycle_entries')
              .getOne(cycleId);
      expect(rawCycle.getStringValue('day'), e2eClearedDate);
      expect(rawCycle.getStringValue('kind'), startsWith(e2eFieldPrefix));
      expect(rawCycle.getStringValue('enc'), startsWith(e2eFieldPrefix));
      final bobCycle = await bobChat
          .collection('cycle_entries')
          .getOne(cycleId);
      expect(bobCycle.getStringValue('day'), '2026-10-01 00:00:00.000Z');
      expect(bobCycle.getStringValue('kind'), 'period');

      // Воспоминание (S9.3): служебные ключи открыты, содержимое — шифром.
      final mem = await chat(env['SMOKE_ATOK']!, a)
          .collection('memories')
          .create(
            body: {
              'group_id': pair,
              'type': 'photo',
              'author_uid': a.uid,
              'created_at': '2026-10-01 00:00:00.000Z',
              'data': {
                'type': 'photo',
                'commentsCount': 0,
                'caption': 'море',
                'latitude': 43.1,
              },
            },
          );
      final rawMem =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('memories')
              .getOne(mem.id);
      expect(rawMem.data['data']['type'], 'photo');
      expect(rawMem.data['data'], isNot(contains('caption')));
      expect(rawMem.data['data']['e2e'], startsWith(e2eFieldPrefix));
      final bobMem = await bobChat.collection('memories').getOne(mem.id);
      expect(bobMem.data['data']['caption'], 'море');

      // Файл (S9.3): на сервере шифр, партнёр получает открытые байты через
      // локальный прокси, перемотка (Range) работает.
      final photo = Uint8List.fromList(
        List.generate(150000, (i) => (i * 31 + 7) & 0xff),
      );
      final media = await chat(env['SMOKE_ATOK']!, a)
          .collection('media')
          .create(
            body: {'uid': a.uid, 'group_id': pair, 'kind': 'memory'},
            files: [
              http.MultipartFile.fromBytes('file', photo, filename: 'p.jpg'),
            ],
          );
      final bobPb = PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null);
      final fileUrl =
          '$url/api/files/media/${media.id}/${media.getStringValue('file')}'
          '?token=${await bobPb.files.getToken()}';
      final rawFile = await http.readBytes(Uri.parse(fileUrl));
      expect(rawFile.sublist(0, 8), mediaMagic);
      expect(rawFile.length, greaterThan(photo.length));
      final proxy = MediaProxy(codec: () async => RecordCodec(c, b));
      final viaProxy = await proxy.wrap(fileUrl);
      expect(await http.readBytes(Uri.parse(viaProxy)), photo);
      final part = await http.get(
        Uri.parse(viaProxy),
        headers: {'range': 'bytes=70000-70009'},
      );
      expect(part.statusCode, 206);
      expect(part.bodyBytes, photo.sublist(70000, 70010));
      // A regular encrypted GIF in the pair widget. The other phone learns
      // its URL from widget_data, not from a local preference on the sender.
      final encoder = img.GifEncoder();
      for (final red in [20, 230, 160]) {
        encoder.addFrame(
          img.Image(width: LivePhoto.edge, height: LivePhoto.edge)
            ..clear(img.ColorRgb8(red, 72, 196)),
          duration: 16,
        );
      }
      final gif = encoder.finish()!;
      final alice = chat(env['SMOKE_ATOK']!, a);
      final upload = await alice
          .collection('media')
          .create(
            body: {'uid': a.uid, 'group_id': pair, 'kind': 'widget'},
            files: [
              http.MultipartFile.fromBytes(
                'file',
                gif,
                filename: 'private-title.gif',
              ),
            ],
          );
      final name = upload.getStringValue('file');
      expect(name, endsWith('.gif'));
      expect(name, isNot(contains('private-title')));
      final ref = 'pb://media/${upload.id}/$name';
      final widget = await alice
          .collection('widget_data')
          .create(
            body: {'group_id': pair, 'user_uid': a.uid, 'photo_url': ref},
          );
      final rawWidget = await bobPb.collection('widget_data').getOne(widget.id);
      expect(rawWidget.getStringValue('photo_url'), startsWith(e2eFieldPrefix));
      final partnerWidget = await bobChat
          .collection('widget_data')
          .getOne(widget.id);
      final remote = partnerWidget.getStringValue('photo_url');
      expect(remote, ref);
      expect(LivePhoto.isReference(remote), isTrue);
      final link =
          '$url/api/files/${remote.substring(5)}?token=${await bobPb.files.getToken()}';
      final stored = await http.readBytes(Uri.parse(link));
      expect(stored.sublist(0, 8), mediaMagic);
      final received = await http.readBytes(Uri.parse(await proxy.wrap(link)));
      expect(received, gif);
      for (final android in [true, false]) {
        final payload = await LivePhoto.forWidget(
          bytes: received,
          key: 'love_${pair}_partner_photo_path',
          url: remote,
          android: android,
        );
        expect(payload?.extension, android ? 'gif' : 'jpg');
        expect(img.decodeImage(payload!.bytes)?.width, LivePhoto.edge);
      }
      await proxy.close();

      // Желание и «скучаю» через маршрут сервера (S9.4).
      final wish = await chat(env['SMOKE_ATOK']!, a)
          .collection('wishes')
          .create(
            body: {
              'group_id': pair,
              'author_uid': a.uid,
              'title': 'Плед',
              'price': 990,
              'place': '{"lat":55.7298,"lng":37.6011}',
              'due': '2026-11-14',
            },
          );
      final rawWish =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('wishes')
              .getOne(wish.id);
      expect(rawWish.getStringValue('title'), startsWith(e2eFieldPrefix));
      expect(rawWish.getStringValue('place'), startsWith(e2eFieldPrefix));
      expect(rawWish.getStringValue('due'), startsWith(e2eFieldPrefix));
      expect(
        (await bobChat.collection('wishes').getOne(wish.id)).getStringValue(
          'title',
        ),
        'Плед',
      );
      // Партнёр отмечает чужое желание: дата отметки уходит шифром в `enc`,
      // «я тоже хочу» — в `also`; сервер пускает не-автора в эти поля, а
      // цена автора в `enc` не теряется (docs/WISHLIST.md).
      // Контекст правки — расшифрованная запись, как у приложения (кэш или
      // сервер): из неё кодек добирает в `enc` чужие поля (цену).
      final bobFull = PocketBase(
        url,
        httpClientFactory: () => E2EHttpClient(
          http.Client(),
          codec: () async => RecordCodec(c, b),
          context: (col, id, _) async =>
              (await bobChat.collection(col).getOne(id)).toJson(),
          newId: newPbId,
        ),
      )..authStore.save(env['SMOKE_BTOK']!, null);
      await bobFull
          .collection('wishes')
          .update(
            wish.id,
            body: {
              'done': true,
              'done_at': DateTime.utc(2026, 10, 25).toIso8601String(),
              'done_by': b.uid,
              'also': b.uid,
            },
          );
      final marked = await chat(
        env['SMOKE_ATOK']!,
        a,
      ).collection('wishes').getOne(wish.id);
      expect(marked.getBoolValue('done'), isTrue);
      expect(marked.getStringValue('also'), b.uid);
      expect(marked.getIntValue('price'), 990);
      expect(marked.getStringValue('done_at'), startsWith('2026-10-25'));
      // «Другое желание недели» ставит и партнёр; срок «Дарю» — шифром.
      await bobFull
          .collection('wishes')
          .update(wish.id, body: {'skip': '2026-W43', 'memory': 'mem123'});
      final shared = await chat(
        env['SMOKE_ATOK']!,
        a,
      ).collection('wishes').getOne(wish.id);
      expect(shared.getStringValue('skip'), '2026-W43');
      expect(shared.getStringValue('memory'), 'mem123');
      final res = await bobChat
          .collection('wish_reservations')
          .create(
            body: {
              'group_id': pair,
              'wish_id': wish.id,
              'uid': b.uid,
              'until': '2026-11-03',
            },
          );
      expect(
        (await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
                .collection('wish_reservations')
                .getOne(res.id))
            .getStringValue('until'),
        startsWith(e2eFieldPrefix),
      );
      expect(
        (await bobChat.collection('wish_reservations').getOne(res.id))
            .getStringValue('until'),
        '2026-11-03',
      );
      // Комментарий партнёра — шифром; удалённое желание уносит его.
      final comment = await bobChat
          .collection('wish_comments')
          .create(
            body: {
              'group_id': pair,
              'wish_id': wish.id,
              'author_uid': b.uid,
              'text': 'в пятницу?',
            },
          );
      final rawComment =
          await (PocketBase(url)..authStore.save(env['SMOKE_ATOK']!, null))
              .collection('wish_comments')
              .getOne(comment.id);
      expect(rawComment.getStringValue('text'), startsWith(e2eFieldPrefix));
      expect(
        (await chat(
          env['SMOKE_ATOK']!,
          a,
        ).collection('wish_comments').getOne(comment.id)).getStringValue(
          'text',
        ),
        'в пятницу?',
      );
      await chat(env['SMOKE_ATOK']!, a).collection('wishes').delete(wish.id);
      await expectLater(
        bobChat.collection('wish_comments').getOne(comment.id),
        throwsA(isA<ClientException>()),
      );
      await chat(env['SMOKE_ATOK']!, a).send(
        '/api/group/miss-you',
        method: 'POST',
        body: {
          'groupId': pair,
          'uid': a.uid,
          'vibe': 'custom',
          'text': 'обнимаю',
          'weekday': 1,
        },
      );
      final miss = await bobChat
          .collection('miss_you')
          .getFirstListItem('group_id = "$pair" && user_uid = "${a.uid}"');
      expect(miss.getStringValue('last_vibe_text'), 'обнимаю');
      final rawMiss =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('miss_you')
              .getOne(miss.id);
      expect(
        rawMiss.getStringValue('last_vibe_text'),
        startsWith(e2eFieldPrefix),
      );

      // Запись пары: настроение участника через маршрут сервера.
      await chat(env['SMOKE_ATOK']!, a).send(
        '/api/group/patch-map',
        method: 'POST',
        body: {
          'groupId': pair,
          'field': 'member_moods',
          'uid': a.uid,
          'value': {'emoji': '😊'},
        },
      );
      final rawGroup =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('groups')
              .getOne(pair);
      expect(rawGroup.data['member_moods'][a.uid], startsWith(e2eFieldPrefix));
      final bobGroup = await bobChat.collection('groups').getOne(pair);
      expect(bobGroup.data['member_moods'][a.uid], {'emoji': '😊'});

      final ids = [a.uid, b.uid]..sort();
      final channel = 'pair_${ids[0]}_${ids[1]}';
      final loc = await chat(env['SMOKE_ATOK']!, a)
          .collection('live_location')
          .create(
            body: {
              'channel': channel,
              'user_uid': a.uid,
              'data': {'lat': 55.75, 'lng': 37.61},
            },
          );
      // D11: точку партнёра сервер отдаёт только тому, кто делится сам.
      await bobChat
          .collection('live_location')
          .create(body: {'channel': channel, 'user_uid': b.uid});
      final rawLoc =
          await (PocketBase(url)..authStore.save(env['SMOKE_BTOK']!, null))
              .collection('live_location')
              .getOne(loc.id);
      expect(rawLoc.data['data'], startsWith(e2eFieldPrefix));
      final bobLoc = await bobChat.collection('live_location').getOne(loc.id);
      expect(bobLoc.data['data'], {'lat': 55.75, 'lng': 37.61});

      // Главная проверка S9: в базе и файлах сервера нет открытого текста
      // из всего, что выше ушло шифром.
      final dataDir = env['SMOKE_DATA_DIR'] ?? '';
      if (dataDir.isNotEmpty) {
        final markers = <String, List<int>>{
          for (final m in [
            'Алиса',
            'правка',
            'море',
            'Плед',
            'обнимаю',
            'Ж' * 10,
          ])
            m: utf8.encode(m),
          'фото': photo.sublist(1000, 1032),
          'анимация': gif.sublist(0, 64),
          'ссылка на виджет': utf8.encode(ref),
        };
        final leaks = <String>[];
        for (final f in Directory(dataDir).listSync(recursive: true)) {
          if (f is! File) continue;
          final bytes = f.readAsBytesSync();
          for (final e in markers.entries) {
            if (_contains(bytes, e.value)) leaks.add('${e.key} в ${f.path}');
          }
        }
        expect(leaks, isEmpty);
      }

      await a.sasStart(pair, b.uid);
      await b.syncGroup(pair);
      await b.sasAccept();
      await a.syncGroup(pair);
      await b.syncGroup(pair);
      final ca = a.sas.value, cb = b.sas.value;
      expect(ca, isA<SasShowCode>());
      expect((ca as SasShowCode).code, (cb as SasShowCode).code);
      await a.sasConfirm(match: true);
      await b.sasConfirm(match: true);
      expect(a.status.value[pair], PairE2EStatus.verified);
      expect(b.status.value[pair], PairE2EStatus.verified);

      // Бэкап ключей через сервер и восстановление на «новом телефоне».
      await a.enableBackup(BackupMethod.password, 'Ябл0ко-Кит-Велик');
      final a2 = install(env['SMOKE_ATOK']!, env['SMOKE_AID']!);
      await a2.start();
      expect(a2.needsRestore.value, isTrue);
      await a2.restore('Ябл0ко-Кит-Велик');
      expect(
        a2.currentKey(pair)!.key.extractBytes(),
        b.currentKey(pair)!.key.extractBytes(),
      );

      // T3: третий телефон привязывается по QR с первого через e2e_links.
      final a3 = install(env['SMOKE_ATOK']!, env['SMOKE_AID']!);
      await a3.start();
      expect(a3.needsRestore.value, isTrue);
      final qr = await a3.linkStart();
      expect(await a3.linkPoll(), isFalse);
      // Чужой аккаунт запись привязки не видит.
      await expectLater(
        b.linkApprove(LinkQr(uid: b.uid, linkId: qr.linkId, secret: qr.secret)),
        throwsA(isA<E2ELinkExpired>()),
      );
      await a.linkApprove(qr);
      expect(await a3.linkPoll(), isTrue);
      expect(
        a3.currentKey(pair)!.key.extractBytes(),
        b.currentKey(pair)!.key.extractBytes(),
      );
      await b.syncGroup(pair);
      expect(
        b.status.value[pair],
        PairE2EStatus.verified,
        reason: 'новое устройство того же аккаунта — без смены ключа',
      );
    },
    skip: base == null
        ? 'нужен сервер: запускайте через server/scripts/smoke.sh'
        : false,
  );
}

bool _contains(List<int> hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
