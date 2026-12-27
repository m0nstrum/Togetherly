import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:love_app/services/shared_still.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File input;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('private-still-');
    input = File('${dir.path}/fixture.jpg');
  });
  tearDown(() => dir.delete(recursive: true));

  for (final fail in [true, false]) {
    test(
      'only decoded pixels survive a WebP failure or larger file ($fail)',
      () async {
        final image = img.Image(width: 40, height: 20);
        img.fill(image, color: img.ColorRgb8(233, 45, 70));
        image.exif.imageIfd
          ..model = 'SyntheticCamera'
          ..orientation = 6;
        image.exif.gpsIfd
          ..gpsLatitudeRef = 'S'
          ..gpsLatitude = 12.25
          ..gpsLongitudeRef = 'W'
          ..gpsLongitude = 23.45;
        final data = img.encodeJpg(image);
        expect(img.decodeJpgExif(data)!.gpsIfd.gpsLatitudeRef, 'S');
        expect(latin1.decode(data), contains('SyntheticCamera'));
        await input.writeAsBytes(data);
        final output = await prepareSharedStill(
          input,
          compress: (pixels) async {
            if (fail) throw StateError('codec unavailable');
            return Uint8List(pixels.length + 100);
          },
        );
        expect(output!.extension, 'png');
        expect(latin1.decode(output.bytes), isNot(contains('SyntheticCamera')));
        expect(latin1.decode(output.bytes), isNot(contains('eXIf')));
        final decoded = img.decodePng(output.bytes)!;
        expect(decoded.exif.gpsIfd.gpsLatitudeRef, isNull);
        expect((decoded.width, decoded.height), (20, 40));
        expect(decoded.getPixel(5, 5).r, greaterThan(200));
        expect(await input.readAsBytes(), data);
      },
    );
  }

  test(
    'large pictures stay proportional and corrupt files fail closed',
    () async {
      await input.writeAsBytes(
        img.encodePng(img.Image(width: 24, height: 3840)),
      );
      final output = await prepareSharedStill(
        input,
        compress: (data) async => data,
      );
      final decoded = img.decodePng(output!.bytes)!;
      expect((decoded.width, decoded.height), (12, 1920));
      await input.writeAsBytes([1, 2, 3]);
      expect(await prepareSharedStill(input), isNull);
      await input.delete();
      expect(await prepareSharedStill(input), isNull);
    },
  );
}
