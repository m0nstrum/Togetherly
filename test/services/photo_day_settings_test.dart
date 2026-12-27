import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/photo_day_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const prefix = 'photo_day_widget_42_';
  const original = 'pb://media/aaaaaaaaaaaaaaa/before.jpg';
  const updated = 'pb://media/bbbbbbbbbbbbbbb/after.jpg';
  late SharedPreferences prefs;
  late PhotoDaySettings initial;
  late Map<String, Object?> shared;

  setUp(() async {
    shared = {
      '${prefix}rotation_type': 'unlock',
      '${prefix}rotation_interval': 30,
    };
    SharedPreferences.setMockInitialValues({
      ...shared.cast<String, Object>(),
      '${prefix}mode': 'custom',
      '${prefix}custom_path': '/private/old.jpg',
      '${prefix}urls': jsonEncode([original]),
      'photo_day_widget_7_urls': jsonEncode([original]),
    });
    prefs = await SharedPreferences.getInstance();
    initial = await PhotoDaySettings.read(42);
  });

  Future<bool> write({
    List<String> urls = const [updated, original],
    bool Function()? active,
    Future<bool> Function()? stillBound,
    Future<bool> Function(String key, Object? value)? mirror,
  }) => initial.save(
    urls: urls,
    rotation: urls.length > 1 ? 'time' : 'none',
    minutes: 60,
    active: active ?? () => true,
    stillBound: stillBound ?? () async => true,
    mirror:
        mirror ??
        (key, value) async {
          shared[key] = value;
          return true;
        },
  );

  void unchanged() {
    expect(prefs.getString('${prefix}custom_path'), '/private/old.jpg');
    expect(prefs.getString('${prefix}urls'), jsonEncode([original]));
    expect(prefs.getString('${prefix}rotation_type'), 'unlock');
    expect(prefs.getInt('${prefix}rotation_interval'), 30);
    expect(shared['${prefix}rotation_type'], 'unlock');
    expect(shared['${prefix}rotation_interval'], 30);
  }

  test('сохраняет порядок только у выбранного экземпляра', () async {
    expect(initial.urls, [original]);
    expect(await write(), isTrue);
    final after = await PhotoDaySettings.read(42);
    expect(after.urls, [updated, original]);
    expect(after.rotation, 'time');
    expect(after.minutes, 60);
    expect(shared['${prefix}rotation_type'], 'time');
    expect(shared['${prefix}rotation_interval'], 60);
    expect((await PhotoDaySettings.read(7)).urls, [original]);
  });

  test('очистка не оставляет для solo запасной прежний кадр', () async {
    expect(await write(urls: []), isTrue);
    expect((await PhotoDaySettings.read(42)).urls, isEmpty);
    expect(prefs.getString('${prefix}custom_path'), isNull);
    expect(shared['${prefix}rotation_type'], 'none');
  });

  test('местный путь или отложенный файл не заменяет подборку', () async {
    for (final url in ['/local.jpg', 'localfile:///offline.jpg', '']) {
      expect(await write(urls: [updated, url]), isFalse);
      unchanged();
    }
  });

  test('отказ канала ротации откатывает обе копии настроек', () async {
    expect(
      await write(
        mirror: (key, value) async {
          shared[key] = value;
          return value != 60;
        },
      ),
      isFalse,
    );
    unchanged();
    expect(await write(), isTrue);
  });

  test('перепривязка перед публикацией оставляет старые ссылки', () async {
    var count = 0;
    expect(await write(stillBound: () async => ++count == 1), isFalse);
    unchanged();
  });

  test(
    'закрытие листа во время ответа платформы отменяет публикацию',
    () async {
      var active = true;
      expect(
        await write(
          active: () => active,
          mirror: (key, value) async {
            shared[key] = value;
            active = false;
            return true;
          },
        ),
        isFalse,
      );
      unchanged();
    },
  );

  test('две отправки со старым снимком не перезаписывают первую', () async {
    final resume = Completer<bool>();
    final first = write(stillBound: () => resume.future);
    expect(await write(urls: []), isFalse);
    resume.complete(true);
    expect(await first, isTrue);
    expect(await write(urls: []), isFalse);
    expect((await PhotoDaySettings.read(42)).urls, [updated, original]);
  });
}
