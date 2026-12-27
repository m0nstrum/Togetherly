import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:love_app/dict_strings.dart' show trKey;
import 'package:love_app/models/memory.dart';
import 'package:love_app/models/widget_data.dart';
import 'package:love_app/screens/home/widgets/memory_photo_picker.dart';
import 'package:love_app/screens/home/widgets/photo_day_carousel_editor.dart';
import 'package:love_app/screens/home/widgets/photo_selection_sheet.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/photo_batch.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:love_app/widgets/app_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mobile_preview.dart';

/// Небо и горы для проверки кадрирования. Никаких фото, сервера или камеры.
List<int> _scene(int seed) {
  final image = img.Image(width: 180, height: 128);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final sun =
          (x - 42 - seed * 20) * (x - 42 - seed * 20) + (y - 40) * (y - 40) <
          225;
      if (y > 90 + 12 * math.sin(x / 22 + seed)) {
        image.setPixelRgb(x, y, 28, 58 + seed * 9, 85);
      } else if (y > 77 + 20 * math.cos(x / 35 + 3 * seed)) {
        image.setPixelRgb(x, y, 84 + seed * 12, 105, 143);
      } else if (sun) {
        image.setPixelRgb(x, y, 255, 235, 180);
      } else {
        image.setPixelRgb(
          x,
          y,
          128 + y + seed * 10,
          163 + y / 2,
          211 - seed * 12,
        );
      }
    }
  }
  return img.encodePng(image);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final locale = LocaleService.instance;
  late Directory dir;
  late List<String> files;
  late ValueNotifier<bool> active;

  setUpAll(() async {
    await loadMobileFonts();
    dir = await Directory.systemTemp.createTemp('widget-collection-');
    files = [for (var i = 0; i < 3; i++) '${dir.path}/fixture-$i.png'];
    for (var i = 0; i < files.length; i++) {
      File(files[i]).writeAsBytesSync(_scene(i));
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await locale.setLanguage(AppLanguage.ru);
    active = ValueNotifier(true);
  });

  tearDown(() async {
    active.dispose();
    await locale.setLanguage(AppLanguage.en);
  });
  tearDownAll(() async {
    await dir.delete(recursive: true);
  });

  Future<MobilePreview> open(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
    bool dark = false,
    bool settling = true,
    bool partner = false,
    bool alsoFeed = false,
    Future<List<String>> Function(int remaining)? device,
    List<String>? initial,
    Future<void> Function(List<String> paths, String rotation)? onSave,
    Future<List<String>> Function(int remaining, List<String> selected)? pick,
    Widget? child,
  }) async {
    final preview = MobilePreview(t, size: size, scale: scale);
    final theme = dark ? AppThemes.warmRoseDark : AppThemes.pink;
    final sheet =
        child ??
        PhotoDayCarouselEditor(
          theme: theme,
          initialPaths: initial ?? files,
          initialRotationType: 'time',
          forPartner: partner,
          alsoFeed: alsoFeed,
          onPickFromDevice: device,
          onPickFromMemories: pick ?? (_, _) async => const [],
          onSave:
              ({
                required paths,
                required rotationType,
                required rotationInterval,
              }) async {
                if (onSave != null) await onSave(paths, rotationType);
              },
        );
    await t.pumpWidget(
      preview.app(
        locale: Locale(locale.language.code),
        theme: ProfileTheme.themeFor(theme),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showModalSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  topGap: 0,
                  backgroundColor: Colors.transparent,
                  builder: (_) => PhotoEditorScope(
                    active: () => active.value,
                    changes: active,
                    child: sheet,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    final app = t.element(find.text('open'));
    await t.runAsync(() async {
      for (final file in files) {
        await precacheImage(FileImage(File(file)), app);
      }
    });
    await t.tap(find.text('open'));
    if (settling) {
      await t.pumpAndSettle();
    } else {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    }
    expect(t.takeException(), isNull);
    return preview;
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  test('для старой записи с одной фотографией видим её в редакторе', () {
    final old = WidgetData(uid: 'me', photoForPartnerUrl: 'a');
    expect(old.sharedPhotos, ['a']);
    final multiple = WidgetData(
      uid: 'me',
      photoForPartnerUrl: 'a',
      photoForPartnerUrls: ['b', 'c'],
    );
    final snapshot = multiple.sharedPhotos;
    multiple.photoForPartnerUrls.clear();
    expect(snapshot, ['b', 'c']);
  });

  testWidgets('сбой оставляет лист и выбор, повтор закрывает один лист', (
    t,
  ) async {
    var count = 0;
    final preview = await open(
      t,
      onSave: (paths, rotation) async {
        expect(paths, files);
        expect(rotation, 'time');
        if (++count == 1) throw StateError('sensitive input: synthetic-ref');
      },
    );
    await preview.capture(t, 'gallery-own');
    await tap(t, find.text(LocaleService.current.save));
    expect(find.text(LocaleService.current.carouselSaveFailed), findsOneWidget);
    expect(find.textContaining('synthetic-ref'), findsNothing);
    await preview.capture(t, 'gallery-retry');
    await tap(t, find.text(LocaleService.current.retry));
    expect(count, 2);
    expect(find.byType(PhotoDayCarouselEditor), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('экран наложился на сохранение, закрывается только редактор', (
    t,
  ) async {
    final gate = Completer<void>();
    var sent = 0;
    await open(
      t,
      onSave: (_, _) {
        sent++;
        return gate.future;
      },
    );
    await t.tap(find.text(LocaleService.current.save));
    await t.pump();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    final context = t.element(find.byType(PhotoDayCarouselEditor));
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('other'))),
      ),
    );
    await t.pumpAndSettle();
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('other'), findsOneWidget);
    expect(sent, 1);
    Navigator.of(t.element(find.text('other'))).pop();
    await t.pumpAndSettle();
    expect(find.byType(PhotoDayCarouselEditor), findsNothing);
  });

  testWidgets('для партнёра скрыты настройки получателя', (t) async {
    late List<String> photos;
    final preview = await open(
      t,
      dark: true,
      partner: true,
      onSave: (paths, rotation) async {
        photos = paths;
        expect(rotation, 'none');
      },
    );
    expect(
      find.text(LocaleService.current.selectPhotosForPartner),
      findsOneWidget,
    );
    expect(find.text(LocaleService.current.changePhotosLabel), findsNothing);
    expect(find.byType(RadioListTile<String>), findsNothing);
    expect(find.text(trKey('widgetPhotosSharedHint')), findsOneWidget);
    expect(find.text(trKey('widgetPhotosCopyHint')), findsNothing);
    await preview.capture(t, 'gallery-partner');
    await tap(t, find.text(LocaleService.current.save));
    expect(photos, files);
  });

  testWidgets('удаление и возврат из ленты работают на текущей подборке', (
    t,
  ) async {
    final before = <String>[];
    var left = 0;
    late List<String> after;
    await open(
      t,
      initial: files.take(2).toList(),
      pick: (remaining, selected) async {
        before.addAll(selected);
        left = remaining;
        return [files.first];
      },
      onSave: (paths, _) async {
        after = paths;
      },
    );
    await tap(t, find.byIcon(Icons.delete_outline_rounded).first);
    await tap(t, find.text(LocaleService.current.fromFeed));
    expect(before, [files[1]]);
    expect(left, 9);
    await tap(t, find.text(LocaleService.current.save));
    expect(after, [files[1], files.first]);
  });

  testWidgets('пустой виджет не отправляет очистку', (t) async {
    final preview = await open(t, initial: const []);
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await preview.capture(t, 'gallery-empty');
  });

  testWidgets('удаляется только явно очищенная подборка', (t) async {
    List<String>? clear;
    final preview = await open(
      t,
      partner: true,
      initial: [files.first],
      onSave: (paths, _) async {
        clear = paths;
      },
    );
    await tap(t, find.byIcon(Icons.delete_outline_rounded));
    expect(clear, isNull);
    await preview.capture(t, 'gallery-clear');
    await tap(t, find.text(LocaleService.current.stopSharingPhotos));
    expect(clear, isEmpty);
  });

  testWidgets(
    'видно, что кадры с устройства попадают в ленту даже при частичном отказе',
    (t) async {
      final preview = await open(
        t,
        alsoFeed: true,
        onSave: (_, _) async =>
            throw const PhotoBatchFailure(addedToFeed: true),
      );
      final note = find.text(trKey('widgetPhotosCopyHint'));
      expect(note, findsOneWidget);
      expect(
        t.getRect(note).bottom,
        lessThan(t.getRect(find.byType(FilledButton)).top),
      );
      await preview.capture(t, 'gallery-also-feed');
      await tap(t, find.text(LocaleService.current.save));
      expect(find.text(trKey('widgetPhotosPartSaved')), findsOneWidget);
      expect(note, findsOneWidget);
      await preview.capture(t, 'gallery-feed-partial');
    },
  );

  testWidgets('нажатие на позицию меняет и фактический порядок', (t) async {
    late List<String> saved;
    final preview = await open(
      t,
      onSave: (paths, _) async {
        saved = paths;
      },
    );
    final strings = WidgetsLocalizations.of(
      t.element(find.byType(PhotoDayCarouselEditor)),
    );
    await tap(t, find.byKey(const ValueKey('move-2')));
    await preview.capture(t, 'gallery-order');
    await tap(t, find.text(strings.reorderItemToStart));
    await tap(t, find.text(LocaleService.current.save));
    expect(saved, [files.last, files.first, files[1]]);
  });

  testWidgets('перетаскивание и удаление меняют порядок тех же кадров', (
    t,
  ) async {
    late List<String> saved;
    await open(
      t,
      onSave: (paths, _) async {
        saved = paths;
      },
    );
    final handle = find.byIcon(Icons.drag_handle_rounded).first;
    final touch = await t.startGesture(t.getCenter(handle));
    await t.pump();
    await touch.moveBy(const Offset(0, 30));
    await t.pump(const Duration(milliseconds: 300));
    await touch.moveBy(const Offset(0, 127));
    await t.pump(const Duration(milliseconds: 300));
    await touch.up();
    await t.pumpAndSettle();
    await tap(t, find.byIcon(Icons.delete_outline_rounded).at(1));
    await tap(t, find.text(LocaleService.current.save));
    expect(saved, [files[1], files[0]]);
  });

  testWidgets(
    'системный выбор вернул лишние кадры: не берём произвольную часть',
    (t) async {
      late List<String> saved;
      final old = List.generate(9, (i) => files[i % 3]);
      var max = 0;
      final preview = await open(
        t,
        initial: old,
        device: (remaining) async {
          max = remaining;
          return files;
        },
        onSave: (paths, _) async {
          saved = paths;
        },
      );
      final source = find.text(LocaleService.current.fromDevice);
      await t.scrollUntilVisible(
        source,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(t, source);
      expect(max, 1);
      expect(find.text(trKey('widgetPhotosLimit')), findsOneWidget);
      await preview.capture(t, 'gallery-limit');
      await tap(t, find.text(LocaleService.current.save));
      expect(saved, old);
    },
  );

  for (final (language, partner) in [
    (AppLanguage.ru, true),
    (AppLanguage.de, false),
    (AppLanguage.fr, true),
  ]) {
    testWidgets('адресат при увеличенном тексте и повторе, $language', (
      t,
    ) async {
      LocaleService.allLanguagesForTests = true;
      addTearDown(() => LocaleService.allLanguagesForTests = false);
      await locale.setLanguage(language);
      final preview = await open(
        t,
        size: const Size(320, 640),
        scale: 2,
        partner: partner,
        alsoFeed: !partner,
        initial: List.generate(10, (i) => files[i % 3]),
        onSave: (_, _) async => throw StateError('offline'),
      );
      final label = find.text(
        trKey(partner ? 'widgetPhotosSharedHint' : 'widgetPhotosCopyHint'),
      );
      final scroll = find.byType(Scrollable).first;
      final button = find.text(LocaleService.current.save);
      await t.scrollUntilVisible(button, 240, scrollable: scroll);
      await t.pumpAndSettle();
      expect(t.getRect(label).top, greaterThanOrEqualTo(0));
      expect(t.getRect(button).bottom, lessThanOrEqualTo(640));
      await preview.capture(t, 'gallery-target-${language.code}');
      await t.tap(button);
      await t.pumpAndSettle();
      final error = find.text(LocaleService.current.carouselSaveFailed);
      expect(t.getRect(error).top, greaterThanOrEqualTo(0));
      expect(t.getRect(error).bottom, lessThanOrEqualTo(640));
      await preview.capture(t, 'gallery-target-${language.code}-error');
      final retry = find.text(LocaleService.current.retry);
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      expect(t.getRect(label).top, greaterThanOrEqualTo(0));
      expect(t.getRect(retry).bottom, lessThanOrEqualTo(640));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('смена пары скрывает старый редактор', (t) async {
    final preview = await open(t);
    active.value = false;
    await t.pumpAndSettle();
    expect(find.byType(PhotoDayCarouselEditor), findsNothing);
    expect(find.text(trKey('widgetPhotosPairChanged')), findsOneWidget);
    await preview.capture(t, 'gallery-switch');
    await tap(t, find.text(LocaleService.current.close));
  });

  for (final (name, size, scale) in [
    ('compact', const Size(320, 568), 1.0),
    ('large', const Size(320, 640), 2.0),
    ('landscape', const Size(640, 320), 2.0),
  ]) {
    testWidgets('кнопка сохранения доступна при $name', (t) async {
      final preview = await open(
        t,
        size: size,
        scale: scale,
        onSave: (_, _) async => throw StateError('offline'),
      );
      await preview.capture(t, 'gallery-$name');
      final button = find.text(LocaleService.current.save);
      final scroll = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      if (button.evaluate().isEmpty) {
        await t.scrollUntilVisible(button, 150, scrollable: scroll);
      }
      await tap(t, button);
      final error = find.text(LocaleService.current.carouselSaveFailed);
      expect(error, findsOneWidget);
      expect(t.getRect(error).top, greaterThanOrEqualTo(0));
      expect(t.getRect(error).bottom, lessThanOrEqualTo(size.height));
      await preview.capture(t, 'gallery-$name-error');
      expect(t.takeException(), isNull);
    });
  }

  Memory photo(String url, {String group = 'g'}) => Memory(
    id: 'sample',
    groupId: group,
    authorUid: 'me',
    authorName: 'Маша',
    type: MemoryType.photo,
    createdAt: DateTime.utc(2026, 1, 1),
    imageUrl: url,
  );

  for (final removed in [false, true]) {
    testWidgets(
      'сбой подписки и повторная сверка отмеченных кадров, скрыт один: $removed',
      (t) async {
        final first = StreamController<List<Memory>>();
        final second = StreamController<List<Memory>>();
        addTearDown(first.close);
        addTearDown(second.close);
        final urls = List.generate(6, (i) => 'pb://media/item$i/image.png');
        final feed = [
          for (var i = 0; i < urls.length; i++)
            photo(urls[i])..caption = 'Пейзаж $i',
        ];
        var subscribed = 0;
        final preview = await open(
          t,
          settling: false,
          child: MemoryPhotoPicker(
            groupId: 'g',
            theme: AppThemes.pink,
            maxCount: 2,
            alreadySelected: [urls[2]],
            thumbnail: (url) => Image.file(
              File(files[urls.indexOf(url) % 3]),
              fit: BoxFit.cover,
            ),
            observe: (_) => ++subscribed == 1 ? first.stream : second.stream,
          ),
        );
        first.add(feed);
        await t.pumpAndSettle();
        expect(find.bySemanticsLabel(RegExp('Пейзаж 0')), findsOneWidget);
        await tap(t, find.byKey(ValueKey(urls[2])));
        expect(
          t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await tap(t, find.byKey(ValueKey(urls[0])));
        await tap(t, find.byKey(ValueKey(urls[1])));
        expect(
          find.text(LocaleService.current.addWithCount(2)),
          findsOneWidget,
        );
        if (!removed) await preview.capture(t, 'gallery-feed');
        first.addError(StateError('sample'));
        await t.pumpAndSettle();
        expect(find.byKey(ValueKey(urls[0])), findsNothing);
        await t.tap(find.text(LocaleService.current.retry));
        await t.pump();
        expect(
          t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        feed.first.isSecret = removed;
        second.add(feed);
        await t.pumpAndSettle();
        expect(
          find.text(LocaleService.current.addWithCount(removed ? 1 : 2)),
          findsOneWidget,
        );
        if (removed) {
          expect(find.bySemanticsLabel(RegExp('Пейзаж 0')), findsNothing);
        }
      },
    );
  }

  testWidgets('скрытые, чужие и отложенные файлы не становятся миниатюрами', (
    t,
  ) async {
    final stream = StreamController<List<Memory>>();
    addTearDown(stream.close);
    final preview = await open(
      t,
      scale: 2,
      size: const Size(320, 640),
      child: MemoryPhotoPicker(
        groupId: 'g',
        theme: AppThemes.pink,
        maxCount: 5,
        observe: (_) => stream.stream,
      ),
      settling: false,
    );
    stream.add([
      photo('pb://media/aaaaaaaaaaaaaaa/private.jpg')..isSecret = true,
      photo('pb://media/bbbbbbbbbbbbbbb/other.jpg', group: 'wrong'),
      photo('pb://media/ccccccccccccccc/future.jpg')
        ..sealed = true
        ..openAt = DateTime.utc(2200),
      photo('localfile:///offline/pending_media/ddddddddddddddd.jpg'),
    ]);
    await t.pumpAndSettle();
    expect(find.text(trKey('widgetPhotosPending')), findsOneWidget);
    expect(find.byType(SliverGrid), findsNothing);
    await preview.capture(t, 'gallery-pending');
  });

  testWidgets('пустая лента отличается от ошибки, можно повторить', (t) async {
    var read = 0;
    final preview = await open(
      t,
      child: MemoryPhotoPicker(
        groupId: 'g',
        theme: AppThemes.pink,
        maxCount: 1,
        observe: (_) => ++read == 1
            ? Stream.error(StateError('sample private'))
            : Stream.value([]),
      ),
    );
    expect(
      find.text(LocaleService.current.failedToLoadMemories),
      findsOneWidget,
    );
    expect(find.textContaining('sample private'), findsNothing);
    await preview.capture(t, 'gallery-feed-error');
    await tap(t, find.text(LocaleService.current.retry));
    expect(read, 2);
    expect(
      find.text(LocaleService.current.noPhotosInMemoryLane),
      findsOneWidget,
    );
    await preview.capture(t, 'gallery-feed-empty');
  });
}
