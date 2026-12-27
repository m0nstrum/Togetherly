import 'dart:async';

import 'package:exif/exif.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/screens/home/photo_location.dart';

void main() {
  const shot = (lat: 12.5, lng: -35.25);
  const phone = (lat: -11.0, lng: 8.0);
  final operations = <String>[];
  late PhotoLocationResolver resolver;
  var active = true;
  bool current() => active;

  setUp(() {
    operations.clear();
    active = true;
    resolver = PhotoLocationResolver(
      metadata: (path) async {
        operations.add(path);
        return shot;
      },
      current: (_) async {
        operations.add('gps');
        return phone;
      },
      describe: (point) async {
        operations.add('describe');
        return 'Город';
      },
    );
  });

  test('widget-only photos skip the file, GPS and reverse lookup', () async {
    expect(
      await resolver.resolve('shot', toMemories: false, isCurrent: current),
      isNull,
    );
    expect(operations, isEmpty);
  });

  test('a previous pair never triggers any location work', () async {
    active = false;
    expect(
      await resolver.resolve('shot', toMemories: true, isCurrent: current),
      isNull,
    );
    expect(operations, isEmpty);
  });

  test('stored coordinates take precedence over a fresh GPS read', () async {
    final result = await resolver.resolve(
      'shot',
      toMemories: true,
      isCurrent: current,
    );
    expect(operations, ['shot', 'describe']);
    expect(result, (lat: shot.lat, lng: shot.lng, name: 'Город'));
  });

  test('damaged EXIF and unavailable geocoder do not lose the photo', () async {
    resolver = PhotoLocationResolver(
      metadata: (_) async => throw const FormatException(),
      current: (active) async => active() ? phone : null,
      describe: (_) async => throw StateError('offline'),
    );
    final result = await resolver.resolve(
      'shot',
      toMemories: true,
      isCurrent: current,
    );
    expect(result, (lat: phone.lat, lng: phone.lng, name: null));
  });

  test('refused permission yields a photo without a location', () async {
    resolver = PhotoLocationResolver(
      metadata: (_) async => null,
      current: (_) async => null,
      describe: (p) async {
        operations.add('describe');
        return null;
      },
    );
    expect(
      await resolver.resolve('shot', toMemories: true, isCurrent: current),
      isNull,
    );
    expect(operations, isEmpty);
  });

  test('invalid metadata cannot generate a geocoder request', () async {
    resolver = PhotoLocationResolver(
      metadata: (_) async => (lat: double.nan, lng: 0.0),
      current: (_) async => (lat: 0.0, lng: 181.0),
      describe: (p) async {
        operations.add('describe');
        return null;
      },
    );
    expect(
      await resolver.resolve('shot', toMemories: true, isCurrent: current),
      isNull,
    );
    expect(operations, isEmpty);
  });

  test('a change of pair prevents late queries for the previous one', () async {
    resolver = PhotoLocationResolver(
      metadata: (_) async {
        active = false;
        return null;
      },
      current: (_) async {
        operations.add('gps');
        return phone;
      },
      describe: (p) async {
        operations.add('describe');
        return null;
      },
    );
    expect(
      await resolver.resolve('shot', toMemories: true, isCurrent: current),
      isNull,
    );
    expect(operations, isEmpty);
  });

  testWidgets('a slow file cannot initiate GPS work after timeout', (
    tester,
  ) async {
    final slow = Completer<PhotoPoint?>();
    resolver = PhotoLocationResolver(
      metadata: (_) => slow.future,
      current: (_) async {
        operations.add('gps');
        return phone;
      },
      describe: (p) async {
        operations.add('describe');
        return null;
      },
    );
    final result = resolver.resolve(
      'shot',
      toMemories: true,
      isCurrent: current,
    );
    await tester.pump(const Duration(seconds: 4));
    expect(await result, isNull);
    slow.complete(null);
    await tester.pump();
    expect(operations, isEmpty);
  });

  testWidgets('a slow geocoder does not discard an existing valid fix', (
    tester,
  ) async {
    final slow = Completer<String?>();
    resolver = PhotoLocationResolver(
      metadata: (_) async => shot,
      current: (_) async => null,
      describe: (_) => slow.future,
    );
    final result = resolver.resolve(
      'shot',
      toMemories: true,
      isCurrent: current,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(await result, (lat: shot.lat, lng: shot.lng, name: null));
    slow.complete('Город');
    await tester.pump();
  });

  test('EXIF direction, bounds and missing components are checked', () {
    final values = IfdRatios([Ratio(12, 1), Ratio(30, 1), Ratio(0, 1)]);
    const read = PhotoLocationResolver.degrees;
    expect(read(values, 'S', latitude: true), -12.5);
    expect(read(values, 'E', latitude: false), 12.5);
    expect(read(values, 'W', latitude: false), -12.5);
    expect(read(values, 'W', latitude: true), isNull);
    expect(read(values, null, latitude: true), isNull);
    expect(read(const IfdRatios([]), 'N', latitude: true), isNull);
    expect(
      read(
        IfdRatios([Ratio(1, 0), Ratio(0, 1), Ratio(0, 1)]),
        'N',
        latitude: true,
      ),
      isNull,
    );
    expect(
      read(
        IfdRatios([Ratio(90, 1), Ratio(0, 1), Ratio(1, 1)]),
        'S',
        latitude: true,
      ),
      isNull,
    );
  });
}
