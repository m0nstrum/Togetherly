import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:love_app/models/upload_failure.dart';
import 'package:love_app/services/live_photo.dart';
import 'package:love_app/services/photo_sender.dart';

const _channel = MethodChannel('tethered/live_photo');

img.Image _solid(int red, int blue, {int width = 256}) =>
    img.Image(width: width, height: 256)..clear(img.ColorRgb8(red, 0, blue));

final _frames = [img.encodeJpg(_solid(255, 0)), img.encodeJpg(_solid(0, 255))];

Uint8List _gif({int count = 2, int delay = 15, int width = 256}) {
  final encoder = img.GifEncoder();
  for (var i = 0; i < count; i++) {
    encoder.addFrame(
      _solid(i.isEven ? 255 : 0, i.isEven ? 0 : 255, width: width),
      duration: delay,
    );
  }
  return encoder.finish()!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late File clip;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('live-');
    clip = await File(
      '${dir.path}/clip.mp4',
    ).writeAsString('synthetic source file');
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(_channel, null);
    await dir.delete(recursive: true);
  });

  test('Java widget and Dart agree on which URL the file belongs to', () {
    expect(LivePhoto.cacheSuffix('pb://media/item/replaced.gif'), 'acae2baf');
  });

  test('only scoped Android halves keep animation, iOS gets a still', () async {
    final bytes = _gif();
    const ref = 'pb://media/item/live.gif';
    Future<({Uint8List bytes, String extension})?> payload(
      String key, {
      bool android = true,
    }) =>
        LivePhoto.forWidget(bytes: bytes, key: key, url: ref, android: android);
    for (final side in ['my', 'partner']) {
      final key = 'love_group_${side}_photo_path';
      final live = await payload(key);
      expect(live?.extension, 'gif');
      expect(live?.bytes, bytes);
      final still = await payload(key, android: false);
      expect(still?.extension, 'jpg');
      final frame = img.decodeJpg(still!.bytes)!;
      expect(frame.getPixel(20, 20).r, greaterThan(220));
    }
    for (final key in [
      'my_photo_path',
      'love_x_my_avatar_path',
      'love_../my_photo_path',
      'photo_day_path',
    ]) {
      expect(await payload(key), isNull, reason: key);
    }
  });

  test(
    'native JPEG frames become a bounded, silent GIF with the same order',
    () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        expect(call.method, 'frames');
        expect(call.arguments, clip.absolute.path);
        return {'frames': _frames, 'stepMs': 160};
      });
      final packed = await LivePhoto.encode(clip);
      expect(packed, isNotNull);
      expect(packed!.length, lessThan(2 * 1024 * 1024));
      expect(await LivePhoto.playable(packed), isTrue);
      final decoded = img.decodeGif(packed)!;
      expect(decoded.numFrames, 2);
      expect(decoded.frames.map((v) => v.frameDuration), [160, 160]);
      expect(decoded.frames.first.getPixel(40, 40).r, greaterThan(220));
      expect(decoded.frames.last.getPixel(40, 40).b, greaterThan(220));
      expect(String.fromCharCodes(packed), isNot(contains('synthetic')));
    },
  );

  test('eighteen camera frames stay within the three second budget', () async {
    messenger.setMockMethodCallHandler(
      _channel,
      (call) async => {
        'frames': List.generate(18, (i) => _frames[i % 2]),
        'stepMs': 166,
      },
    );
    final packed = await LivePhoto.encode(clip);
    expect(packed, isNotNull);
    expect(await LivePhoto.playable(packed!), isTrue);
    final gif = img.decodeGif(packed)!;
    expect(gif.numFrames, 18);
    expect(
      gif.frames.fold<int>(0, (sum, f) => sum + f.frameDuration),
      lessThanOrEqualTo(3000),
    );
  });

  test(
    'animated imports are decoded locally and cropped to a square',
    () async {
      final gif = await File(
        '${dir.path}/a.GIF',
      ).writeAsBytes(_gif(width: 384));
      final result = await LivePhoto.encode(gif);
      expect(result, isNotNull);
      expect(await LivePhoto.playable(result!), isTrue);
      final decoded = img.decodeGif(result)!;
      expect([decoded.width, decoded.height, decoded.numFrames], [256, 256, 2]);
    },
  );

  test(
    'static, truncated, too fast and oversized images cannot start a player',
    () async {
      expect(await LivePhoto.playable(_gif(count: 1)), isFalse);
      expect(await LivePhoto.playable(_gif().sublist(0, 60)), isFalse);
      expect(await LivePhoto.playable(_gif(delay: 5)), isFalse);
      expect(await LivePhoto.playable(_gif(width: 300)), isFalse);
      expect(await LivePhoto.playable(_gif(delay: 160)), isFalse);
      expect(await LivePhoto.playable(Uint8List(2097153)), isFalse);
      expect(LivePhoto.isReference('https://outside.invalid/x.gif'), isFalse);
      expect(LivePhoto.isReference('pb://media/item/file.gif'), isTrue);
      expect(LivePhoto.isReference('pb://media/item/file.jpg'), isFalse);
    },
  );

  test(
    'bad input, missing codec, and malformed native replies fail locally',
    () async {
      expect(await LivePhoto.encode(clip), isNull);
      var calls = 0;
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls++;
        return {
          'frames': <Uint8List>[Uint8List(2)],
          'stepMs': 100,
        };
      });
      expect(await LivePhoto.encode(clip), isNull);
      final big = await clip.open(mode: FileMode.write);
      await big.truncate(25 * 1024 * 1024 + 1);
      await big.close();
      expect(await LivePhoto.encode(clip), isNull);
      expect(calls, 1);
      final broken = await File('${dir.path}/x.gif').writeAsBytes([1, 2, 3]);
      expect(await LivePhoto.encode(broken), isNull);
    },
  );

  test(
    'the original clip is never uploaded for a widget-only selection',
    () async {
      var originals = 0;
      var writes = 0;
      final result = await deliverPhoto(
        destinations: const PhotoDestinations(
          toMemories: false,
          toPairWidget: true,
          toPartnerWidget: false,
        ),
        active: () => true,
        upload: () async {
          originals++;
          return const UploadOutcome.ok('pb://media/item/raw.mp4');
        },
        addMemory: (_) async => throw StateError('unexpected'),
        publish: (_) async => ++writes > 0,
        widgetUpload: () async =>
            const UploadOutcome.failed(UploadFailure.other),
      );
      expect(result!.failed, isTrue);
      expect([originals, writes], [0, 0]);
    },
  );

  test(
    'a clip and its animation use distinct references for feed and widget',
    () async {
      final refs = <String>[];
      final result = await deliverPhoto(
        destinations: const PhotoDestinations(
          toMemories: true,
          toPairWidget: true,
          toPartnerWidget: false,
        ),
        active: () => true,
        upload: () async => const UploadOutcome.ok('pb://media/item/raw.mp4'),
        widgetUpload: () async =>
            const UploadOutcome.ok('pb://media/item/live.gif'),
        addMemory: (ref) async {
          refs.add(ref);
          return true;
        },
        publish: (ref) async {
          refs.add(ref);
          return true;
        },
      );
      expect(result!.failed, isFalse);
      expect(refs, ['pb://media/item/raw.mp4', 'pb://media/item/live.gif']);
    },
  );
}
