import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/fork/secure_auth_store.dart';
import 'package:love_app/models/connection.dart';
import 'package:love_app/models/invite_code_state.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:love_app/services/pb_data_service.dart';
import 'package:love_app/services/device_session.dart';
import 'package:love_app/services/invite_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fork/secure_auth_store_test.dart' show fakeKeystore;

const _base = 'https://example.invalid';
const _user = {'id': 'alice'};
const _record = {
  'id': 'newcode',
  'code': 'ABC234',
  'owner_uid': 'alice',
  'group_id': 'g',
};
const _restore = '/api/auth/device/restore';
String _token(int exp) {
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'exp': exp, 'id': 'alice'})),
  );
  return 'test.$payload.test';
}

http.Response _reply(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'Content-Type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceAuthStore store;
  late InviteRegistry registry;
  late List<http.Request> sent;
  late Future<http.Response> Function(http.Request) respond;
  late List<String> codes;
  String? owner;

  Future<void> start({bool expired = false}) async {
    final disk = fakeKeystore();
    disk['session'] = jsonEncode({
      'token': _token(expired ? 1 : 4102444800),
      'model': _user,
      'server': _base,
      'deviceKey': 'sample-device',
    });
    store = await ForkSecureAuthStore.open('session', server: _base);
    final client = DevicePocketBase(
      _base,
      store: store,
      onRevoked: store.clear,
      httpClientFactory: () => MockClient((request) {
        sent.add(request);
        return respond(request);
      }),
    );
    PocketBaseService().debugUse(client);
    registry = InviteRegistry(
      client,
      () => owner,
      next: () => codes.removeAt(0),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ConfirmedInviteCodes.clear();
    owner = 'alice';
    sent = [];
    codes = ['ABC234', 'DEF567'];
    respond = (_) async => _reply(_record);
    await start();
  });

  tearDown(ConfirmedInviteCodes.clear);

  test('выдача использует один POST без проверки кода в списке', () async {
    final issued = await registry.create(ownerUid: 'alice', groupId: 'g');
    expect(issued, 'ABC234');
    expect(sent.single.method, 'POST');
    expect(ConfirmedInviteCodes.contains(issued, ownerUid: 'alice'), isTrue);
  });

  test('устройство после перерыва восстанавливается перед проверкой', () async {
    await start(expired: true);
    respond = (r) async => r.url.path == _restore
        ? _reply({'token': _token(4102444800), 'record': _user})
        : _reply({
            'items': [_record],
            'totalItems': 1,
          });
    expect(await registry.isMine('ABC234', ownerUid: 'alice'), isTrue);
    expect(sent.length, 2);
    expect(sent.first.url.path, _restore);
    expect(sent.last.method, 'GET');
    expect(sent.last.body, isNot(contains('sample-device')));
  });

  test(
    'отказ сети при восстановлении не объявляет код недействительным',
    () async {
      await start(expired: true);
      respond = (_) async => _reply({'status': 503}, 503);
      expect(await registry.isMine('ABC234', ownerUid: 'alice'), isNull);
      expect(sent.single.url.path, _restore);
      expect(store.deviceKey, isNotEmpty);
    },
  );

  test('отказ сервера на POST проверяется по тому же коду', () async {
    respond = (r) async => r.method == 'POST'
        ? _reply({'status': 503}, 503)
        : _reply({
            'items': [_record],
            'totalItems': 1,
          });
    expect(await registry.create(ownerUid: 'alice', groupId: 'g'), 'ABC234');
    expect(sent.map((r) => r.method), ['POST', 'GET']);
    expect(sent.last.url.queryParameters['filter'], contains('ABC234'));
    expect(codes, ['DEF567']);
  });

  test(
    'при неопределённом ответе код другой группы не подставляется',
    () async {
      respond = (r) async => r.method == 'POST'
          ? _reply({'status': 502}, 502)
          : _reply({
              'items': [
                {..._record, 'group_id': 'other'},
              ],
              'totalItems': 1,
            });
      expect(
        await registry.create(
          ownerUid: 'alice',
          groupId: 'g',
          oldCode: 'OLD123',
        ),
        '',
      );
      expect(sent.map((r) => r.method), ['POST', 'GET']);
      expect(
        ConfirmedInviteCodes.contains('ABC234', ownerUid: 'alice'),
        isFalse,
      );
    },
  );

  test(
    'коллизия уникального индекса даёт новую попытку с другим кодом',
    () async {
      respond = (r) async => sent.length == 1
          ? _reply({
              'status': 400,
              'data': {
                'code': {'code': 'validation_not_unique'},
              },
            }, 400)
          : _reply({..._record, 'code': 'DEF567'});
      expect(await registry.create(ownerUid: 'alice', groupId: 'g'), 'DEF567');
      expect(sent.map((r) => r.method), ['POST', 'POST']);
      expect(sent.map((r) => jsonDecode(r.body)['code']), ['ABC234', 'DEF567']);
    },
  );

  for (final status in [400, 403, 409, 429]) {
    test('HTTP $status без коллизии не запускает цикл перевыпуска', () async {
      respond = (_) async => _reply({'status': status}, status);
      expect(await registry.create(ownerUid: 'alice', oldCode: 'OLD123'), '');
      expect(sent, hasLength(1));
      expect(store.deviceKey, isNotEmpty);
    });
  }

  test('только подтверждённая замена снимает предыдущий код', () async {
    respond = (r) async => switch (r.method) {
      'POST' => _reply(_record),
      'GET' => _reply({
        'items': [
          {..._record, 'id': 'old', 'code': 'OLD123'},
        ],
        'totalItems': 1,
      }),
      _ => http.Response('', 204),
    };
    expect(
      await registry.create(ownerUid: 'alice', groupId: 'g', oldCode: 'OLD123'),
      'ABC234',
    );
    expect(sent.map((r) => r.method), ['POST', 'GET', 'DELETE']);
    expect(sent.last.url.path, endsWith('/old'));
  });

  test('ответ прежнего владельца не меняет чужой код', () async {
    final entered = Completer<void>();
    final gate = Completer<http.Response>();
    respond = (r) {
      entered.complete();
      return gate.future;
    };
    final next = registry.create(
      ownerUid: 'alice',
      groupId: 'g',
      oldCode: 'OLD123',
    );
    await entered.future.timeout(const Duration(seconds: 2));
    owner = 'bob';
    gate.complete(_reply(_record));
    expect(await next, '');
    expect(ConfirmedInviteCodes.contains('ABC234', ownerUid: 'alice'), isFalse);
    expect(sent, hasLength(1));
  });

  test(
    'гостевой список не может опровергнуть код и не запрашивается',
    () async {
      store.clear();
      ConfirmedInviteCodes.confirm('ABC234', ownerUid: 'alice');
      expect(await registry.isMine('ABC234', ownerUid: 'alice'), isNull);
      expect(await registry.create(ownerUid: 'alice'), isEmpty);
      expect(sent, isEmpty);
      expect(
        ConfirmedInviteCodes.contains('ABC234', ownerUid: 'alice'),
        isTrue,
      );
    },
  );

  test('только собственный код этой связи может стать доступным', () async {
    respond = (_) async => _reply({
      'items': [_record],
    });
    final c = Connection(
      id: 'c',
      pairId: 'g',
      inviteCode: 'ABC234',
      isPaired: true,
    );
    expect(c.shareableInviteCode, isEmpty);
    await Future.wait([c.ensureInviteCodeIsReal(), c.ensureInviteCodeIsReal()]);
    expect(c.shareableInviteCode, 'ABC234');
    await c.ensureInviteCodeIsReal();
    expect(sent, hasLength(1));
    c.pairId = 'another';
    expect(c.shareableInviteCode, isEmpty);
    expect(
      await registry.isMine('ABC234', ownerUid: 'alice', groupId: 'another'),
      isFalse,
    );
    expect(c.shareableInviteCode, isEmpty);
    expect(sent.map((r) => r.method), ['GET', 'GET']);
  });

  test('временный 404 маршрута не запускает замену кода', () async {
    respond = (_) async => _reply({'status': 404}, 404);
    final c = Connection(
      id: 'c',
      pairId: 'g',
      inviteCode: 'ABC234',
      isPaired: true,
    );
    await c.ensureInviteCodeIsReal();
    expect(c.inviteCode, 'ABC234');
    expect(c.shareableInviteCode, isEmpty);
    expect(sent.single.method, 'GET');
  });

  test('пустой ответ владельцу переводит проверку в одну выдачу', () async {
    respond = (r) async => r.method == 'GET'
        ? _reply({'items': []})
        : _reply({..._record, 'code': jsonDecode(r.body)['code']});
    var events = 0;
    final c = Connection(
      id: 'c',
      pairId: 'g',
      inviteCode: 'OLD123',
      isPaired: true,
      onChanged: () => events++,
    );
    await Future.wait([c.ensureInviteCodeIsReal(), c.ensureInviteCodeIsReal()]);
    expect(c.inviteCode, hasLength(6));
    expect(c.shareableInviteCode, c.inviteCode);
    expect(events, 1);
    expect(sent.map((r) => r.method), ['GET', 'POST']);
  });

  test('две выдачи в одном окне используют один POST', () async {
    respond = (r) async =>
        _reply({..._record, 'code': jsonDecode(r.body)['code']});
    final c = Connection(id: 'c', pairId: 'g', isPaired: true);
    await Future.wait([
      c.regenerateCode(),
      c.regenerateCode(),
      c.generateInviteForGroup(),
    ]);
    expect(sent, hasLength(1));
    expect(c.shareableInviteCode, hasLength(6));
  });

  test(
    'один 401 восстанавливает устройство и повторяет тот же запрос',
    () async {
      var failed = false;
      respond = (r) async {
        if (r.url.path == _restore) {
          return _reply({'token': _token(4102444799), 'record': _user});
        }
        if (!failed) {
          failed = true;
          return _reply({'status': 401}, 401);
        }
        return _reply(_record);
      };
      expect(await registry.create(ownerUid: 'alice', groupId: 'g'), 'ABC234');
      expect(sent, hasLength(3));
      expect(sent[1].url.path, _restore);
      expect(sent.first.body, sent.last.body);
      expect(store.deviceKey, isNotEmpty);
    },
  );

  for (final step in ['pair', 'code', 'dispose', 'signOut']) {
    test(
      'изменение во время ответа не даёт удалить прежний код: $step',
      () async {
        final entered = Completer<http.Request>();
        final gate = Completer<http.Response>();
        final c = Connection(
          id: 'c',
          pairId: 'g',
          inviteCode: 'OLD123',
          isPaired: true,
        );
        respond = (r) {
          entered.complete(r);
          return gate.future;
        };
        final action = c.regenerateCode();
        final request = await entered.future.timeout(
          const Duration(seconds: 2),
        );
        switch (step) {
          case 'pair':
            c.pairId = 'other';
          case 'code':
            c.inviteCode = 'ABC123';
          case 'dispose':
            c.dispose();
          case 'signOut':
            store.clear();
        }
        final code = jsonDecode(request.body)['code'] as String;
        gate.complete(_reply({..._record, 'code': code}));
        await action;
        expect(c.inviteCode, step == 'code' ? 'ABC123' : 'OLD123');
        expect(ConfirmedInviteCodes.contains(code, ownerUid: 'alice'), isFalse);
        expect(sent, hasLength(1));
      },
    );
  }

  test('ответ начальной сверки не гонится за ручным перевыпуском', () async {
    final entered = Completer<void>();
    final gate = Completer<http.Response>();
    final c = Connection(
      id: 'c',
      pairId: 'g',
      inviteCode: 'OLD123',
      isPaired: true,
    );
    respond = (r) async {
      if (!entered.isCompleted) {
        entered.complete();
        return gate.future;
      }
      if (r.method == 'POST') {
        return _reply({..._record, 'code': jsonDecode(r.body)['code']});
      }
      return _reply({'items': []});
    };
    final checking = c.ensureInviteCodeIsReal();
    await entered.future.timeout(const Duration(seconds: 2));
    await c.regenerateCode();
    final actual = c.shareableInviteCode;
    expect(actual, hasLength(6));
    gate.complete(_reply({'items': []}));
    await checking;
    expect(c.shareableInviteCode, actual);
    expect(sent.where((r) => r.method == 'POST'), hasLength(1));
  });

  test('401 при проверке кода восстанавливается без ручного входа', () async {
    respond = (r) async {
      if (sent.length == 1) return _reply({'status': 401}, 401);
      if (r.url.path == _restore) {
        return _reply({'token': _token(4102444799), 'record': _user});
      }
      return _reply({
        'items': [_record],
      });
    };
    expect(
      await registry.isMine('ABC234', ownerUid: 'alice', groupId: 'g'),
      isTrue,
    );
    expect(sent.map((r) => r.method), ['GET', 'POST', 'GET']);
    expect(sent[1].url.path, _restore);
  });

  test('при отказе маршрута живой вход не объявляется потерянным', () async {
    respond = (r) async => r.url.path == _restore
        ? _reply({'token': _token(4102444799), 'record': _user})
        : _reply({'status': 401}, 401);
    final result = await PbDataService().acceptInviteCode(
      'ABC234',
      myUid: 'alice',
    );
    expect(result['success'], false);
    expect(result['authExpired'], isNot(true));
    expect(store.deviceKey, isNotEmpty);
    expect(sent.where((r) => r.url.path == '/api/invite/accept'), hasLength(2));
  });

  test(
    'отмена приглашения после выхода не отправляет код от нового владельца',
    () async {
      final result = await PbDataService().acceptInviteCode(
        'ABC234',
        myUid: 'bob',
      );
      expect(result['success'], false);
      expect(sent, isEmpty);
    },
  );

  test('смена владельца до ответа не открывает запись другой пары', () async {
    final gate = Completer<http.Response>();
    final sentFirst = Completer<void>();
    respond = (r) {
      sentFirst.complete();
      return gate.future;
    };
    final result = PbDataService().acceptInviteCode('ABC234', myUid: 'alice');
    await sentFirst.future.timeout(const Duration(seconds: 2));
    store.clear();
    gate.complete(_reply({'success': true, 'pairId': 'g'}));
    expect((await result)['success'], false);
    expect(sent, hasLength(1));
  });
}
