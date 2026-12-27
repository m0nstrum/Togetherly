import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/models/upload_failure.dart';
import 'package:love_app/services/photo_sender.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:love_app/services/widget_service.dart';
import 'package:love_app/widgets/photo_progress.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

const image = 'pb://media/item/media.jpg';
const everything = PhotoDestinations(
  toMemories: true,
  toPairWidget: true,
  toPartnerWidget: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'all three destinations use the same picture and one widget write',
    () async {
      final calls = <String>[];
      final result = await deliverPhoto(
        destinations: everything,
        active: () => true,
        upload: () async {
          calls.add('send');
          return const UploadOutcome.ok(image);
        },
        addMemory: (ref) async {
          calls.add('memory $ref');
          return true;
        },
        publish: (ref) async {
          calls.add('both $ref');
          return true;
        },
      );
      expect(calls, ['send', 'memory $image', 'both $image']);
      expect(result!.failed, isFalse);
    },
  );

  test(
    'a file waiting for connectivity is only stored in the local feed',
    () async {
      const local = 'localfile:///app/pending/item.jpg';
      var widgetWrites = 0;
      final result = await deliverPhoto(
        destinations: everything,
        active: () => true,
        upload: () async => const UploadOutcome.ok(local),
        addMemory: (ref) async => ref == local,
        publish: (_) async {
          widgetWrites++;
          return true;
        },
      );
      expect(widgetWrites, 0);
      expect(result!.memory, DeliveryState.offline);
      expect(result.widgets, DeliveryState.failed);
      expect(photoDeliveryText(result), isNot(contains('localfile')));
    },
  );

  for (final memory in [true, false]) {
    test(
      'a failure on one side leaves the other side intact (memory $memory)',
      () async {
        final result = await deliverPhoto(
          destinations: everything,
          active: () => true,
          upload: () async => const UploadOutcome.ok(image),
          addMemory: (_) async {
            if (!memory) throw StateError('drop');
            return true;
          },
          publish: (_) async => !memory,
        );
        expect(result!.memorySaved, memory);
        expect(result.widgets == DeliveryState.added, !memory);
        expect(result.failed, isTrue);
      },
    );
  }

  test('an upload failure cannot produce a memory or an update', () async {
    var writes = 0;
    final result = await deliverPhoto(
      destinations: everything,
      active: () => true,
      upload: () async => const UploadOutcome.failed(UploadFailure.network),
      addMemory: (_) async => ++writes > 0,
      publish: (_) async => ++writes > 0,
    );
    expect(writes, 0);
    expect(result!.error, UploadFailure.network);
    expect(result.memorySaved, isFalse);
  });

  for (final phase in ['upload', 'memory', 'publish']) {
    test('target changed while awaiting $phase', () async {
      var active = true;
      final calls = <String>[];
      void mark(String step) {
        calls.add(step);
        if (phase == step) active = false;
      }

      final result = await deliverPhoto(
        destinations: everything,
        active: () => active,
        upload: () async {
          mark('upload');
          return const UploadOutcome.ok(image);
        },
        addMemory: (_) async {
          mark('memory');
          return true;
        },
        publish: (_) async {
          mark('publish');
          return true;
        },
      );
      expect(result, isNull);
      expect(calls.last, phase);
    });
  }

  test('switching back does not revive an old camera session', () async {
    const value = (owner: 'me', group: 'g', partners: 'you');
    final target = ValueNotifier<PhotoAudience>(value);
    for (final changed in [
      (owner: 'other', group: 'g', partners: 'you'),
      (owner: 'me', group: 'h', partners: 'you'),
      (owner: 'me', group: 'g', partners: 'new'),
    ]) {
      await PhotoSession.listen(
        changes: target,
        mounted: () => true,
        read: () => target.value,
        action: (session) async {
          expect(session.active(), isTrue);
          target.value = changed;
          target.value = value;
          expect(session.active(), isFalse);
        },
      );
    }
    target.dispose();
  });

  group('real WidgetService, simulated PocketBase', () {
    final saved = <String>[];
    final writes = <Map<String, dynamic>>[];
    late WidgetService widgets;
    late AuthStore auth;
    late String group;
    var nonce = 0;
    var reject = false;
    void Function()? duringLookup;
    void Function()? duringUpdate;
    Future<bool> publish([String url = image]) => widgets.publishPhoto(
      groupId: group,
      uid: 'me',
      url: url,
      toPair: true,
      toPartner: true,
    );

    setUp(() async {
      group = 'group${++nonce}';
      reject = false;
      duringLookup = duringUpdate = null;
      saved.clear();
      writes.clear();
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel('home_widget'), (
        call,
      ) async {
        if (call.method == 'saveWidgetData') {
          saved.add((call.arguments as Map)['id'] as String);
        }
        if (call.method == 'getWidgetData') return null;
        return true;
      });
      auth = AuthStore();
      PocketBaseService().debugUse(
        PocketBase(
          'https://fixture.invalid',
          authStore: auth,
          httpClientFactory: () => MockClient((request) async {
            http.Response response(Object data, [int status = 200]) =>
                http.Response(
                  jsonEncode(data),
                  status,
                  headers: {'content-type': 'application/json'},
                );
            if (!request.url.path.contains('/widget_data/')) {
              return response({}, 404);
            }
            if (request.method == 'GET') {
              duringLookup?.call();
              return response({
                'page': 1,
                'perPage': 1,
                'totalPages': 1,
                'totalItems': 1,
                'items': [
                  {'id': 'item$group', 'user_uid': 'me', 'group_id': group},
                ],
              });
            }
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            duringUpdate?.call();
            return reject
                ? response({'message': 'refused'}, 403)
                : response({'id': 'item$group'});
          }),
        ),
      );
      widgets = WidgetService();
      await widgets.bindToGroup(group);
      auth.save('fixture', RecordModel({'id': 'me'}));
      saved.clear();
    });
    tearDown(() {
      widgets.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('home_widget'), null);
    });

    for (final pauseAt in ['my_photo_url', 'love_widget_group_id']) {
      test(
        'a rebind at $pauseAt cannot copy data into the next pair',
        () async {
          final stopped = Completer<void>();
          final resume = Completer<void>();
          final log = <String>[];
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(
            const MethodChannel('home_widget'),
            (call) async {
              if (call.method == 'saveWidgetData') {
                final key = (call.arguments as Map)['id'] as String;
                log.add(key);
                if (key == pauseAt && !stopped.isCompleted) {
                  stopped.complete();
                  await resume.future;
                }
              }
              if (call.method == 'getWidgetData') return null;
              return true;
            },
          );
          final waiting = publish();
          await stopped.future.timeout(const Duration(seconds: 3));
          auth.clear();
          await widgets.bindToGroup('another');
          log.clear();
          resume.complete();
          expect(await waiting, isFalse);
          expect(log.where((key) => key.startsWith('love_another_')), isEmpty);
        },
      );
    }

    test('403 leaves both the previous photo and native store alone', () async {
      reject = true;
      expect(await publish(), isFalse);
      expect(writes, hasLength(1));
      expect(writes.single['photo_url'], image);
      expect(writes.single['photo_for_partner_url'], image);
      expect(writes.single['photo_for_partner_urls'], [image]);
      expect(widgets.myData, isNull);
      expect(saved, isEmpty);
    });

    test('reject a local path without contacting the server', () async {
      expect(await publish('localfile:///pending/photo'), isFalse);
      expect(writes, isEmpty);
    });

    test('switching accounts during lookup prevents the write', () async {
      duringLookup = () => auth.save('other', RecordModel({'id': 'other'}));
      expect(await publish(), isFalse);
      expect(writes, isEmpty);
      expect(saved, isEmpty);
    });

    test('late confirmation cannot update another account', () async {
      duringUpdate = auth.clear;
      expect(await publish(), isFalse);
      expect(writes, hasLength(1));
      expect(widgets.myData, isNull);
      expect(saved, isEmpty);
    });
  });

  testWidgets('a newer route stays open when the upload finishes', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const Scaffold(body: Text('start'));
          },
        ),
      ),
    );
    final done = Completer<void>();
    final waiting = withPhotoProgress(
      context,
      () => done.future,
      label: 'sending',
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('sending'), findsOneWidget);
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('later')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    done.complete();
    await waiting;
    await tester.pumpAndSettle();
    expect(find.text('later'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(find.text('start'), findsOneWidget);
  });
}
