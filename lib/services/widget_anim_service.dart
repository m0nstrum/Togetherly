import 'package:flutter/foundation.dart';

/// Legacy frame layout used by older builds. Parsing stays local so cached
/// manifests remain readable. New live photos use the regular image pipeline.
@immutable
class WidgetAnimManifest {
  final int cols;
  final int rows;
  final int cell;
  final int frames;
  final int stepMs;
  final String source;

  const WidgetAnimManifest({
    required this.cols,
    required this.rows,
    required this.cell,
    required this.frames,
    required this.stepMs,
    required this.source,
  });

  /// Разбор ответа сервера. Числа приходят как `num`, поэтому приводим сами:
  /// json из JSVM отдаёт целые то int, то double.
  static WidgetAnimManifest? tryParse(Object? raw) {
    if (raw is! Map) return null;
    int? pick(String key) {
      final v = raw[key];
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v);
      return null;
    }

    final cols = pick('cols');
    final rows = pick('rows');
    final cell = pick('cell');
    final frames = pick('frames');
    final step = pick('step_ms');
    if (cols == null || rows == null || cell == null) return null;
    if (cols <= 0 || rows <= 0 || cell <= 0) return null;
    return WidgetAnimManifest(
      cols: cols,
      rows: rows,
      cell: cell,
      frames: frames ?? cols * rows,
      stepMs: (step == null || step <= 0) ? 100 : step,
      source: (raw['source'] as String?) ?? 'video',
    );
  }

  Map<String, Object> toJson() => {
    'cols': cols,
    'rows': rows,
    'cell': cell,
    'frames': frames,
    'step_ms': stepMs,
    'source': source,
  };
}

abstract final class WidgetAnimService {
  /// Bound local decoding before loading the picked file into memory.
  static const int maxSourceBytes = 25 * 1024 * 1024;

  static const List<String> videoExt = [
    '.mp4',
    '.mov',
    '.m4v',
    '.webm',
    '.3gp',
  ];
  static const List<String> animExt = ['.gif', '.webp'];

  static bool isSupportedSource(String path) {
    final name = path.toLowerCase();
    return videoExt.any(name.endsWith) || animExt.any(name.endsWith);
  }

  static bool isVideoSource(String path) {
    final name = path.toLowerCase();
    return videoExt.any(name.endsWith);
  }

  /// Какой кадр показывать в момент [elapsedMs]. Держим здесь, чтобы правило
  /// было одно и под тестом: нативная сторона считает так же.
  static int frameAt(WidgetAnimManifest m, int elapsedMs) {
    final total = m.frames <= 0 ? 1 : m.frames;
    final step = m.stepMs <= 0 ? 100 : m.stepMs;
    final index = (elapsedMs ~/ step) % total;
    return index < 0 ? 0 : index;
  }

  /// Границы клетки в атласе: слева, сверху, ширина, высота.
  static ({int left, int top, int size}) cellRect(
    WidgetAnimManifest m,
    int index,
  ) {
    final i = m.cols <= 0 ? 0 : index % (m.cols * m.rows);
    return (
      left: (i % m.cols) * m.cell,
      top: (i ~/ m.cols) * m.cell,
      size: m.cell,
    );
  }
}
