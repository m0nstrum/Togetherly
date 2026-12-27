import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';

typedef SharedStill = ({Uint8List bytes, String extension});

/// Quick photos can go to the widget and the feed in one upload. Rebuild the
/// pixels even when WebP is larger or the native compressor fails. Location,
/// if explicitly chosen, belongs only to the memory record, never to the file.
Future<SharedStill?> prepareSharedStill(
  File source, {
  Future<Uint8List> Function(Uint8List) compress = _webp,
}) async {
  try {
    if (await source.length() > 40 * 1024 * 1024) return null;
    final png = await _render(source).timeout(const Duration(seconds: 20));
    if (png == null || png.isEmpty) return null;
    try {
      final webp = await compress(png);
      if (webp.length > 12 &&
          webp.length < png.length &&
          String.fromCharCodes(webp, 0, 4) == 'RIFF' &&
          String.fromCharCodes(webp, 8, 12) == 'WEBP') {
        return (bytes: webp, extension: 'webp');
      }
    } catch (_) {
      // The PNG was built from the decoded pixels and is already safe.
    }
    return (bytes: png, extension: 'png');
  } catch (_) {
    return null;
  }
}

Future<Uint8List> _webp(Uint8List png) => FlutterImageCompress.compressWithList(
  png,
  format: CompressFormat.webp,
  quality: 87,
  keepExif: false,
).timeout(const Duration(seconds: 20));

Future<Uint8List?> _render(File source) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(source.path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width;
    final h = descriptor.height;
    if (w < 1 || h < 1 || w * h > 64 * 1024 * 1024) return null;
    final ratio = math.min(1.0, 1920 / math.max(w, h));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (w * ratio).round()),
      targetHeight: math.max(1, (h * ratio).round()),
    );
    image = (await codec.getNextFrame()).image;
    final out = await image.toByteData(format: ui.ImageByteFormat.png);
    return out?.buffer.asUint8List(out.offsetInBytes, out.lengthInBytes);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
