import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/fork/secure_auth_store.dart';
import 'package:love_app/services/device_session.dart';
import 'package:love_app/services/pb_auth_service.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fork/secure_auth_store_test.dart' show fakeKeystore;

const server = 'https://test.invalid';
const user = {'id': 'alice', 'name': 'Alice'};
const restore = '/api/auth/device/restore';
String token(int exp) {
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'exp': exp, 'id': 'alice'})),
  );
  return 'test.$payload.test';
}

final fresh = token(4102444800);
final expired = token(1);
http.Response reply(Object data, [int status = 200]) => http.Response(
  jsonEncode(data),
  status,
  headers: {'Content-Type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, String> disk;
  late DeviceAuthStore store;
  late DevicePocketBase client;
  late Future<http.Response> Function(http.Request) respond;
  late List<http.Request> sent;
  late int revocations;

  Future<void> start({bool background = false}) async {
    store = await ForkSecureAuthStore.open(
      'session',
      server: server,
      background: background,
    );
    client = DevicePocketBase(
      server,
      store: store,
      onRevoked: () {
        revocations++;
        store.clear();
      },
      httpClientFactory: () => MockClient((req) {
        sent.add(req);
        return respond(req);
      }),
    );
    PocketBaseService().debugUse(client);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    disk = fakeKeystore();
    sent = [];
    revocations = 0;
    respond = (_) async => reply({'token': fresh, 'record': user});
    disk['session'] = jsonEncode({
      'token': expired,
      'model': user,
      'server': server,
      'deviceKey': 'secret',
    });
    await start();
  });

  test(
    'после долгого перерыва профиль доступен офлайн, сеть оживает сама',
    () async {
      respond = (_) async => throw http.ClientException('offline');
      expect(store.isValid, false);
      expect(PocketBaseService().isLoggedIn, true);
      expect((await PbAuthService().signInSilently())?.id, 'alice');
      expect(store.deviceKey, 'secret');
      expect(revocations, 0);
      respond = (req) async => req.url.path == restore
          ? reply({'token': fresh, 'record': user})
          : reply({'ok': true});
      await client.send('/api/data');
      expect(sent.last.headers['authorization'], fresh);
      expect(sent.last.body, isNot(contains('secret')));
      expect(store.isValid, true);
      await Future<void>.delayed(Duration.zero);
      await start();
      sent.clear();
      await PbAuthService().signInSilently();
      expect(sent, isEmpty);
      expect(client.remembered, true);
    },
  );

  test(
    'запросы ждут одно восстановление, запись уходит ровно один раз',
    () async {
      final response = Completer<http.Response>();
      respond = (req) async =>
          req.url.path == restore ? response.future : reply({});
      final calls = [
        client.send('/api/read'),
        client.send('/api/write', method: 'POST'),
        client.refreshSession(),
      ];
      await Future<void>.delayed(Duration.zero);
      expect(sent.single.url.path, restore);
      expect(jsonDecode(sent.single.body), {'deviceKey': 'secret'});
      response.complete(reply({'token': fresh, 'record': user}));
      await Future.wait(calls);
      expect(sent.length, 3);
      expect(sent.skip(1).map((r) => r.headers['authorization']), [
        fresh,
        fresh,
      ]);
    },
  );

  test(
    'вход паролем и обновление старой сессии запоминают устройство',
    () async {
      store.clear();
      respond = (_) async => reply({
        'token': fresh,
        'record': user,
        'meta': {'deviceKey': 'new'},
      });
      await client.authWithPassword('alice@example.org', 'pw');
      expect(sent.single.headers['x-remember-device'], '1');
      expect(store.deviceKey, 'new');
      store.saveSession(fresh, RecordModel.fromJson(user), '');
      await PbAuthService().signInSilently();
      expect(sent.last.url.path, '/api/collections/users/auth-refresh');
      expect(sent.last.headers['x-remember-device'], '1');
      expect(store.deviceKey, 'new');
      await Future<void>.delayed(Duration.zero);
      final other = await ForkSecureAuthStore.open(
        'session',
        server: 'https://other.invalid',
      );
      expect(other.deviceKey, isEmpty);
      expect(other.token, isEmpty);
    },
  );

  test('ошибка входа не отправляет пароль на второй адрес', () async {
    store.clear();
    respond = (_) async => reply({'status': 400}, 400);
    await expectLater(
      PbAuthService().signInWithEmail(
        email: 'alice@example.org',
        password: 'pw',
      ),
      throwsA(isA<ClientException>()),
    );
    expect(sent.single.url.path, '/api/collections/users/auth-with-password');
  });

  test('сбой шлюза не стирает вход, подтверждённый отзыв стирает', () async {
    for (final status in [401, 403, 429, 502]) {
      respond = (_) async => reply({'status': status}, status);
      await PbAuthService().signInSilently();
      expect(revocations, 0);
      expect(client.remembered, true);
    }
    respond = (_) async => reply({'code': 'device_revoked'}, 401);
    await PbAuthService().signInSilently();
    expect(revocations, 1);
    expect(PocketBaseService().isLoggedIn, false);
    expect(store.deviceKey, isEmpty);
  });

  test('поздний успех не возвращает сессию после ручного выхода', () async {
    final response = Completer<http.Response>();
    respond = (req) async =>
        req.url.path == restore ? response.future : reply({});
    final loading = PbAuthService().signInSilently();
    await Future<void>.delayed(Duration.zero);
    final forget = client.forget();
    store.clear();
    response.complete(reply({'token': fresh, 'record': user}));
    await forget;
    await loading;
    expect(sent.last.url.path, '/api/auth/device/forget');
    expect(jsonDecode(sent.last.body), {'deviceKey': 'secret'});
    await Future<void>.delayed(Duration.zero);
    expect(disk, isEmpty);
    expect(store.token, isEmpty);
  });

  test('отзыв старой сессии не выбрасывает нового пользователя', () async {
    final response = Completer<http.Response>();
    respond = (_) => response.future;
    final loading = PbAuthService().signInSilently();
    store.saveSession(fresh, RecordModel.fromJson({'id': 'bob'}), 'other');
    response.complete(reply({'code': 'device_revoked'}, 401));
    await loading;
    expect(revocations, 0);
    expect(store.record!.id, 'bob');
    expect(store.deviceKey, 'other');
  });

  test('фоновый изолят не воскрешает вход на диске', () async {
    await start(background: true);
    disk.clear();
    await client.refreshSession();
    await Future<void>.delayed(Duration.zero);
    expect(disk, isEmpty);
    expect(store.isValid, true);
  });

  test('сведения из тела отказа не попадают в отладочный вывод', () async {
    store.clear();
    final lines = <String?>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => lines.add(message);
    try {
      respond = (_) async =>
          reply({'message': 'private_marker_55', 'status': 400}, 400);
      for (final operation in [
        () => PbAuthService().signInWithEmail(
          email: 'email@example.invalid',
          password: 'fake',
        ),
        () => PbAuthService().sendPasswordReset('email@example.invalid'),
        () => PbAuthService().signUpWithEmail(
          email: 'email@example.invalid',
          password: 'fake',
          displayName: 'test',
        ),
      ]) {
        await expectLater(operation(), throwsA(isA<ClientException>()));
      }
      expect(lines.join(), isNot(contains('private_marker_55')));
      expect(lines.join(), isNot(contains('example.invalid')));
    } finally {
      debugPrint = original;
    }
  });
  test('выход отменяет запоздалый вход даже из пустой сессии', () async {
    store.clear();
    final gate = Completer<http.Response>();
    respond = (_) => gate.future;
    final result = client.authWithPassword('alice@example.invalid', 'fake');
    await pumpEventQueue();
    store.clear();
    gate.complete(reply({'token': fresh, 'record': user}));
    await expectLater(result, throwsStateError);
    expect(store.token, isEmpty);
  });
  test('смена пароля не открывает старый аккаунт поверх нового', () async {
    store.saveSession(
      fresh,
      RecordModel.fromJson({...user, 'email': 'alice@example.invalid'}),
      'a',
    );
    final gate = Completer<http.Response>();
    respond = (r) async => r.method == 'PATCH'
        ? gate.future
        : reply({'token': fresh, 'record': user});
    final result = PbAuthService().changePassword(current: 'old', fresh: 'new');
    await pumpEventQueue();
    store.saveSession('other', RecordModel.fromJson({'id': 'bob'}), 'b');
    gate.complete(reply(user));
    await expectLater(result, throwsStateError);
    expect(sent.single.method, 'PATCH');
    expect(store.record!.id, 'bob');
    expect(store.deviceKey, 'b');
  });
  test(
    'поздняя регистрация не начинает вход, если уже выбран другой пользователь',
    () async {
      store.clear();
      final gate = Completer<http.Response>();
      respond = (r) async => r.url.path.endsWith('/records')
          ? gate.future
          : reply({'message': 'refused'}, 400);
      final result = PbAuthService().signUpWithEmail(
        email: 'alice@example.invalid',
        password: 'fake',
        displayName: 'a',
      );
      await pumpEventQueue();
      store.saveSession(fresh, RecordModel.fromJson({'id': 'bob'}), 'b');
      gate.complete(reply(user));
      await expectLater(result, throwsStateError);
      expect(sent, hasLength(1));
      expect(store.record!.id, 'bob');
    },
  );
}
