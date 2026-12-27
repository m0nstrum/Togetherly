import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'photo_batch.dart';

/// Снимок настроек одного экземпляра «Фото дня». Сравниваем с состоянием,
/// при котором открыли лист, в том числе после долгого выбора и загрузки.
final class PhotoDaySettings {
  const PhotoDaySettings._(this.id, this._saved);

  final int id;
  final Map<String, Object?> _saved;
  static const _fields = [
    'mode',
    'rotation_type',
    'rotation_interval',
    'custom_path',
    'urls',
  ];
  static final _writing = <int>{};

  static String _key(int id, String field) => 'photo_day_widget_${id}_$field';

  static Map<String, Object?> _snapshot(SharedPreferences prefs, int id) => {
    for (final field in _fields) field: prefs.get(_key(id, field)),
  };

  static Future<PhotoDaySettings> read(int id) async {
    final prefs = await SharedPreferences.getInstance();
    return PhotoDaySettings._(id, _snapshot(prefs, id));
  }

  String get rotation => _saved['rotation_type'] == 'time' ? 'time' : 'unlock';

  int get minutes => switch (_saved['rotation_interval']) {
    15 => 15,
    30 => 30,
    180 => 180,
    _ => 60,
  };

  List<String> get urls {
    final raw = _saved['urls'] as String?;
    if (raw == null || raw.isEmpty) return const [];
    final data = (jsonDecode(raw) as List).cast<String>();
    if (data.length > 10 || !data.every(PhotoBatch.remote)) {
      throw const FormatException('Invalid widget photos');
    }
    return List.unmodifiable(data);
  }

  /// Мост хранит только режим и интервал. Состав записывается последним
  /// одним JSON-массивом. Любой явный отказ возвращает предыдущие настройки.
  Future<bool> save({
    required List<String> urls,
    required String rotation,
    required int minutes,
    required bool Function() active,
    required Future<bool> Function() stillBound,
    Future<bool> Function(String key, Object? value) mirror = _mirror,
  }) async {
    if (urls.length > 10 ||
        !urls.every(PhotoBatch.remote) ||
        !const ['time', 'unlock', 'none'].contains(rotation) ||
        !const [15, 30, 60, 180].contains(minutes) ||
        !active() ||
        !_writing.add(id)) {
      return false;
    }

    final undo = <Future<void> Function()>[];
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await stillBound() ||
          !active() ||
          !mapEquals(_saved, _snapshot(prefs, id))) {
        return false;
      }
      final values = <String, Object?>{
        'mode': 'custom',
        'rotation_type': rotation,
        'rotation_interval': minutes,
        // После очистки в solo не должен вновь появиться первый старый снимок.
        // Временный путь из галереи не нужен, когда уже есть URL.
        'custom_path': null,
        'urls': jsonEncode(urls),
      };
      for (final entry in values.entries) {
        final field = entry.key;
        final key = _key(id, field);
        final old = _saved[field];
        final value = entry.value;
        if (field == 'urls' && !await stillBound()) {
          throw StateError('Widget unbound');
        }
        if (!active()) throw StateError('Editor closed');
        if (old != value) {
          // SharedPreferences обновляет кэш ДО ответа платформы. Поэтому и
          // отказавшую запись надо вернуть, включая случай false без ошибки.
          undo.add(() async {
            if (prefs.get(key) == value) await _put(prefs, key, old);
          });
          if (!await _put(prefs, key, value)) {
            throw StateError('Write rejected');
          }
        }
        if (field == 'rotation_type' || field == 'rotation_interval') {
          if (!active()) throw StateError('Editor closed');
          undo.add(() async {
            await mirror(key, old);
          });
          if (!await mirror(key, value)) throw StateError('Rotation rejected');
        }
      }
      return true;
    } catch (_) {
      for (final rollback in undo.reversed) {
        try {
          await rollback();
        } catch (_) {
          // Остальные ключи по-прежнему можно восстановить.
        }
      }
      return false;
    } finally {
      _writing.remove(id);
    }
  }

  static Future<bool> _put(
    SharedPreferences prefs,
    String key,
    Object? value,
  ) => switch (value) {
    int n => prefs.setInt(key, n),
    String s => prefs.setString(key, s),
    _ => prefs.remove(key),
  };

  static Future<bool> _mirror(String key, Object? value) async {
    final ok = value is int
        ? await HomeWidget.saveWidgetData<int>(key, value)
        : await HomeWidget.saveWidgetData<String>(key, value as String?);
    return ok == true;
  }
}
