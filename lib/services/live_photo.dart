import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../models/upload_failure.dart';
import 'pb_media_service.dart';
import 'widget_anim_service.dart';

typedef _Frame = ({Uint8List pixels, int delay, bool jpeg});

/// A regular, encrypted widget photo. Older phone clients can read the GIF as
/// an image. Android widgets get bounded playback and iOS gets a still.
final class LivePhoto {
  const LivePhoto._(this.bytes, this.poster);
  final Uint8List bytes;
  final Uint8List poster;

  static const edge = 256;
  static const maxFrames = 18;
  static const maxMs = 3000;
  static const maxGifBytes = 2 * 1024 * 1024;
  static const _channel = MethodChannel('tethered/live_photo');

  static bool isReference(String? value) =>
      value != null &&
      value.startsWith('pb://media/') &&
      value.toLowerCase().endsWith('.gif');

  /// Same UTF-16 filename suffix as Integer.toHexString(url.hashCode()) on
  /// Android. The URL and the decoded file arrive in separate widget writes.
  static String cacheSuffix(String url) {
    var value = 0;
    for (final unit in url.codeUnits) {
      value = (31 * value + unit).toUnsigned(32);
    }
    return value.toRadixString(16);
  }

  static Future<LivePhoto?> prepare(String path) async {
    try {
      final bytes = await encode(
        File(path),
      ).timeout(const Duration(seconds: 35));
      if (bytes == null || !await playable(bytes)) return null;
      final poster = await compute(_firstFrame, bytes);
      return poster == null ? null : LivePhoto._(bytes, poster);
    } catch (_) {
      return null;
    }
  }

  /// Send exactly the previewed pixels. No fallback to a video or external
  /// renderer when a decoder or the network is unavailable.
  Future<UploadOutcome> upload({
    required String uid,
    required String groupId,
    required bool Function() active,
  }) async {
    if (!active()) return const UploadOutcome.failed(UploadFailure.other);
    return PbMediaService().uploadBytesWithReason(
      bytes,
      'live.gif',
      uid: uid,
      groupId: groupId,
      kind: 'widget',
      active: active,
    );
  }

  static Future<Uint8List?> encode(File file) async {
    try {
      final size = await file.length();
      if (size == 0 ||
          size > WidgetAnimService.maxSourceBytes ||
          !WidgetAnimService.isSupportedSource(file.path)) {
        return null;
      }
      final frames = WidgetAnimService.isVideoSource(file.path)
          ? await _video(file)
          : await _animatedImage(await file.readAsBytes());
      if (frames.length < 2 || frames.length > maxFrames) return null;
      return await compute(_pack, frames);
    } catch (_) {
      return null;
    }
  }

  static Future<List<_Frame>> _video(File file) async {
    final raw = await _channel.invokeMapMethod<String, Object?>(
      'frames',
      file.absolute.path,
    );
    final list = raw?['frames'];
    final step = raw?['stepMs'];
    if (list is! List ||
        step is! int ||
        list.length < 2 ||
        list.length > maxFrames ||
        step < 90 ||
        step > 200) {
      return [];
    }
    final delay = (step / 10).round().clamp(9, maxMs ~/ (10 * list.length));
    return [
      for (final item in list)
        (pixels: item as Uint8List, delay: delay, jpeg: true),
    ];
  }

  static Future<List<_Frame>> _animatedImage(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w <= 0 || h <= 0 || w > 4096 || h > 4096 || w * h > 8 * 1024 * 1024) {
        return [];
      }
      final ratio = (768 / (w > h ? w : h)).clamp(0.0, 1.0);
      codec = await descriptor.instantiateCodec(
        targetWidth: (w * ratio).round().clamp(1, 768),
        targetHeight: (h * ratio).round().clamp(1, 768),
      );
      if (codec.frameCount < 2) return [];
      final frames = <_Frame>[];
      var elapsed = 0;
      var next = 0;
      // Preserve timing for high frame rates without decoding a whole movie.
      for (
        var i = 0;
        i < codec.frameCount &&
            i < 120 &&
            elapsed < maxMs &&
            frames.length < maxFrames;
        i++
      ) {
        final info = await codec.getNextFrame();
        try {
          elapsed += info.duration.inMilliseconds.clamp(20, 1500);
          if (elapsed < next) continue;
          final delay = ((elapsed - next).clamp(0, maxMs - next) ~/ 10);
          if (delay < 9 && frames.isNotEmpty && i + 1 != codec.frameCount) {
            continue;
          }
          final remaining = (maxMs - next) ~/ 10;
          if (remaining < 9) break;
          final duration = delay.clamp(9, remaining);
          final pixels = await _square(info.image);
          frames.add((pixels: pixels, delay: duration, jpeg: false));
          next += duration * 10;
        } finally {
          info.image.dispose();
        }
      }
      return frames;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  static Future<Uint8List> _square(ui.Image raw) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    const dst = ui.Rect.fromLTWH(0, 0, edge * 1.0, edge * 1.0);
    final center = ui.Offset(raw.width / 2, raw.height / 2);
    final side = (raw.width < raw.height ? raw.width : raw.height).toDouble();
    canvas.drawColor(const ui.Color(0xff000000), ui.BlendMode.src);
    canvas.drawImageRect(
      raw,
      ui.Rect.fromCenter(center: center, width: side, height: side),
      dst,
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(edge, edge);
      try {
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        return bytes!.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  /// Quantization runs off the UI isolate. Each frame has its own palette.
  static Uint8List? _pack(List<_Frame> frames) {
    final encoder = img.GifEncoder(dither: img.DitherKernel.none);
    for (final frame in frames) {
      final image = frame.jpeg
          ? img.decodeJpg(frame.pixels)
          : img.Image.fromBytes(
              width: edge,
              height: edge,
              bytes: frame.pixels.buffer,
              bytesOffset: frame.pixels.offsetInBytes,
              numChannels: 4,
            );
      if (image == null || image.width != edge || image.height != edge) {
        return null;
      }
      encoder.addFrame(image, duration: frame.delay);
    }
    final result = encoder.finish();
    return result != null && result.length <= maxGifBytes ? result : null;
  }

  /// Keep animations only in pair-specific Android files.
  static Future<({Uint8List bytes, String extension})?> forWidget({
    required Uint8List bytes,
    required String key,
    required String url,
    required bool android,
  }) async {
    if (!isReference(url) ||
        !RegExp(
          r'^love_[a-zA-Z0-9_-]+_(my|partner)_photo_path$',
        ).hasMatch(key) ||
        !await playable(bytes)) {
      return null;
    }
    if (android) return (bytes: bytes, extension: 'gif');
    final still = await compute(_firstFrame, bytes);
    return still == null ? null : (bytes: still, extension: 'jpg');
  }

  static Uint8List? _firstFrame(Uint8List bytes) {
    final image = img.decodeGif(bytes, frame: 0);
    return image == null ? null : img.encodeJpg(image, quality: 90);
  }

  /// Do not turn arbitrary GIF attachments into a playable widget. Check the
  /// format, dimensions and frame budget before handing a file to Android.
  static Future<bool> playable(Uint8List data) async {
    if (data.length < 14 ||
        data.length > maxGifBytes ||
        data.last != 0x3b ||
        String.fromCharCodes(data.take(6)) != 'GIF89a') {
      return false;
    }
    final header = ByteData.sublistView(data);
    if (header.getUint16(6, Endian.little) != edge ||
        header.getUint16(8, Endian.little) != edge) {
      return false;
    }
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(data);
      if (codec.frameCount < 2 || codec.frameCount > maxFrames) return false;
      var duration = 0;
      for (var i = 0; i < codec.frameCount; i++) {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
        final ms = frame.duration.inMilliseconds;
        if (ms < 90) return false;
        duration += ms;
        if (duration > maxMs) return false;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      codec?.dispose();
    }
  }
}
