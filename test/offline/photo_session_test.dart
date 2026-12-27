import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/services/offline/connectivity_service.dart';
import 'package:love_app/services/offline/local_store.dart';
import 'package:love_app/services/offline/media_cache.dart';
import 'package:love_app/services/offline/outbox_service.dart';
import 'package:love_app/services/offline/pending_memory_media.dart';
import 'package:love_app/services/photo_sender.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:love_app/services/widget_service.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const original = (owner: 'me', group: 'pair', partners: 'partner');
  const feed = PhotoDestinations(
    toMemories: true,
    toPairWidget: false,
    toPartnerWidget: false,
  );
  const network = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const events = MethodChannel('dev.fluttercommunity.plus/connectivity_status');
  const codec = MethodChannel('video_compress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final cache = LocalStore.instance;
  final media = MediaCache.instance;
  final queue = intMapStoreFactory.store('outbox');
  late Directory dir;
  late Database db;
  late File clip;
  late ValueNotifier<PhotoAudience> audience;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(network, (_) async => ['none']);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(codec, (_) async => null);
    await ConnectivityService.instance.init();
    expect(ConnectivityService.instance.isOnline, isFalse);
    PocketBaseService().debugUse(
      PocketBase(
        'https://fixture.invalid',
        authStore: AuthStore()..save('fixture', RecordModel({'id': 'me'})),
        httpClientFactory: () =>
            MockClient((_) async => http.Response('{}', 404)),
      ),
    );
    await cache.initWith(databaseFactoryMemory, 'offline-photo-session');
    dir = await Directory.systemTemp.createTemp('photo-session-');
    media.directoryOverride = () async => dir;
  });

  setUp(() async {
    audience = ValueNotifier(original);
    await cache.clearAll();
    await cache.ensureOwner(original.owner);
    db = (await cache.database())!;
    clip = await File('${dir.path}/clip.mp4').writeAsBytes([1, 2, 3, 4]);
  });

  tearDown(() async {
    audience.dispose();
    await OutboxService.instance.dispose();
    await OutboxService.instance.clear();
    await media.clearPending();
  });

  tearDownAll(() async {
    ConnectivityService.instance.dispose();
    for (final channel in [network, events, codec]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    media.directoryOverride = null;
    await dir.delete(recursive: true);
  });

  Future<PhotoDelivery?> send() async {
    final widgets = WidgetService();
    addTearDown(widgets.dispose);
    PhotoDelivery? result;
    await PhotoSession.listen(
      changes: audience,
      mounted: () => true,
      read: () => audience.value,
      action: (session) async {
        result = await session.send(
          widgets: widgets,
          destinations: feed,
          path: clip.path,
          video: true,
          title: 'Парус',
          caption: 'До заката',
        );
      },
    );
    return result;
  }

  test('offline video stores the original in one queued memory', () async {
    final result = await send();
    expect(result?.memory, DeliveryState.offline);
    expect(result?.widgets, DeliveryState.skipped);
    final row = (await PendingMemoryMedia.memories.find(db)).single;
    final data = row.value['data'] as Map;
    expect(row.value['author_uid'], original.owner);
    expect(row.value['group_id'], original.group);
    expect(data['type'], 'video');
    expect(data['imageUrl'], isNull);
    expect(data['title'], 'Парус');
    expect(data['caption'], 'До заката');
    final file = (await PendingMemoryMedia.files.find(db)).single;
    expect(file.value['memoryIds'], [row.key]);
    expect(file.key, endsWith('.mp4'));
    expect(data['videoUrl'], 'localfile://${file.key}');
    expect(await File(file.key).readAsBytes(), await clip.readAsBytes());
    final operation = (await queue.find(db)).single.value;
    expect(operation['type'], 'memoryUpsert');
    final payload = operation['payload'] as Map;
    expect(payload['id'], row.key);
    expect(payload['groupId'], original.group);
    expect(payload['data'], data);
  });

  test(
    'switching partners and back rolls back a staged offline video',
    () async {
      var staged = 0;
      // Sembast runs this hook inside the transaction, before it commits.
      void switchPartner(Transaction tx, List<RecordChange> changes) {
        if (!changes.any((c) => c.newValue?['type'] == 'memoryUpsert')) return;
        staged++;
        audience.value = (owner: 'me', group: 'pair', partners: 'other');
        audience.value = original;
      }

      queue.addOnChangesListener(db, switchPartner);
      addTearDown(() => queue.removeOnChangesListener(db, switchPartner));
      final result = await send();
      expect(staged, 1);
      expect(result, isNull);
      expect(
        (
          memories: await PendingMemoryMedia.memories.count(db),
          queued: await queue.count(db),
        ),
        (memories: 0, queued: 0),
      );
      for (final file in await PendingMemoryMedia.files.find(db)) {
        expect(file.value['memoryIds'], isNull);
      }
    },
  );
}
