import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/dict_strings.dart';
import 'package:love_app/models/mood_entry.dart';
import 'package:love_app/models/pair_data.dart';
import 'package:love_app/models/widget_data.dart';
import 'package:love_app/models/user_data.dart';
import 'package:love_app/models/widget_panels.dart';
import 'package:love_app/screens/widget_screen.dart';
import 'package:love_app/screens/widget_screen/controls.dart';
import 'package:love_app/screens/widget_screen/installed_widgets.dart';
import 'package:love_app/services/home_widget_service.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/mascot_service.dart';
import 'package:love_app/services/mood_service.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:love_app/services/timer_service.dart';
import 'package:love_app/services/widget_service.dart';
import 'package:love_app/theme/app_palettes.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Pair extends PairData {
  @override
  bool get isPaired => true;

  @override
  String get partnerName => 'Александра-Екатерина';
}

class _MutablePair extends _Pair {
  @override
  String pairId = 'a';

  void select(String id) {
    pairId = id;
    notifyListeners();
  }
}

class _PhotoStore extends Fake implements HomeWidgetService {
  final groups = <String>[];
  final preferences = <Completer<bool>>[];
  final snapshots = <Completer<List<int>>>[];
  final write = Completer<void>();
  String? writtenGroup;

  @override
  Future<bool> getPhotoDaySaveMemory(String groupId) {
    groups.add(groupId);
    preferences.add(Completer<bool>());
    return preferences.last.future;
  }

  @override
  Future<void> setPhotoDaySaveMemory(String groupId, bool save) {
    writtenGroup = groupId;
    return write.future;
  }

  @override
  Future<bool> getPartnerTaskPhotos() async => false;

  @override
  Future<List<int>> getPhotoDayWidgetIds() async => [];

  @override
  Future<List<int>> getSelfPhotoWidgetIds() {
    snapshots.add(Completer<List<int>>());
    return snapshots.last.future;
  }

  @override
  Future<List<int>> getPartnerPhotoWidgetIds() async => [];

  @override
  Future<String?> getPhotoDayWidgetGroupId(int widgetId) async => null;
}

class _FilledService extends WidgetService {
  @override
  WidgetData get myData => WidgetData(
    uid: 'demo',
    moodEmoji: MoodOption.all.first.imagePath,
    message: 'Увидимся вечером!',
  );
}

const _installed = [
  {'androidClassName': '.LoveWidgetProvider', 'widgetId': 12},
  {'androidClassName': 'app.SelfPhotoWidgetProvider', 'widgetId': 13},
  {'androidClassName': '.SelfPhotoWidgetProvider', 'widgetId': 14},
  {'androidClassName': '.TimerWidgetProvider', 'widgetId': 15},
];

const _preview = bool.fromEnvironment('WIDGET_HUB_PREVIEW');
final _key = GlobalKey();

Future<void> _capture(WidgetTester tester, String name) async {
  if (!_preview) return;
  await tester.runAsync(() async {
    final boundary =
        _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory('build/widget-hub')..createSync(recursive: true);
    File('${dir.path}/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    image.dispose();
  });
}

Future<void> _pump(
  WidgetTester tester, {
  Future<Object?> Function()? load,
  AppLanguage language = AppLanguage.ru,
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  double scale = 1,
  bool paired = true,
  bool filled = false,
  bool deepLink = false,
  PairData? pair,
  HomeWidgetService? photoStore,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  LocaleService.allLanguagesForTests = true;
  addTearDown(() => LocaleService.allLanguagesForTests = false);
  await LocaleService.instance.setLanguage(language);
  expect(LocaleService.instance.language, language);
  if (pair != null) {
    PocketBaseService().debugUse(
      PocketBase(
        'https://example.invalid',
        httpClientFactory: () => MockClient(
          (_) async => http.Response('{"items":[],"totalPages":1}', 200),
        ),
      ),
    );
  }
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('home_widget'),
    (call) async {
      if (call.method == 'getInstalledWidgets') {
        return load == null ? _installed : await load();
      }
      return null;
    },
  );
  final t = buildAppTheme(kPalettes[7], brightness);
  final mascot = MascotService();
  addTearDown(mascot.dispose);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ProfileTheme.themeFor(t),
      home: RepaintBoundary(
        key: _key,
        child: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: WidgetScreen(
              userData: UserData(),
              pairData: pair ?? (paired ? _Pair() : PairData()),
              photoStore: photoStore,
              widgetService: filled ? _FilledService() : WidgetService(),
              moodService: MoodService(),
              timerService: TimerService(),
              mascotService: mascot,
              theme: t,
              openPairEditorOnStart: deepLink,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final font in ['Onest', 'Unbounded', 'MaterialIcons']) {
      final path = font == 'MaterialIcons'
          ? 'fonts/MaterialIcons-Regular.otf'
          : 'assets/fonts/$font.ttf';
      await (FontLoader(font)..addFont(rootBundle.load(path))).load();
    }
  });
  setUp(
    () => SharedPreferences.setMockInitialValues({
      WidgetPanels.prefsKey: <String>[],
    }),
  );

  test('системные имена и размеры, включая iOS и старые фото', () {
    expect(
      countInstalled([
        HomeWidgetInfo(androidClassName: '.MascotWidget4x1Provider'),
        HomeWidgetInfo(iOSKind: 'MascotWidget'),
        HomeWidgetInfo(androidClassName: 'org.example.MascotWidget2x2Provider'),
        HomeWidgetInfo(iOSKind: 'PhotoDayWidgetProvider'),
        HomeWidgetInfo(iOSKind: 'LockDaysWidget'),
        HomeWidgetInfo(iOSKind: 'FutureWidget'),
      ]),
      {
        InstalledKind.mascot: 3,
        InstalledKind.dayPhoto: 1,
        InstalledKind.lockDays: 1,
        InstalledKind.unknown: 1,
      },
    );
  });

  testWidgets('установленные, редактор и сохранение по тапу на всю строку', (
    tester,
  ) async {
    await _pump(tester);
    final s = LocaleService.current;
    expect(find.text('${s.widgetModeMine} ×\u00a02'), findsOneWidget);
    expect(find.text(s.homeScreenWidgets), findsNothing);
    expect(find.byType(SwitchListTile), findsNWidgets(4));
    await _capture(tester, 'installed');
    await tester.tap(find.text(s.photoToMemoryLane));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('widget_autoSendPhotoToMemory'), isFalse);
    expect(prefs.getBool('widget_autoSendMessageToMemory'), isTrue);
    await tester.tap(find.text(s.pairWidgetTitle));
    await tester.pumpAndSettle();
    expect(find.text(s.myWidget), findsWidgets);
    await _capture(tester, 'editor');
    await tester.tap(find.widgetWithText(SlotRow, s.message));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('смена пары скрывает прежние фото и игнорирует позднюю запись', (
    tester,
  ) async {
    final pair = _MutablePair();
    final store = _PhotoStore();
    await _pump(tester, pair: pair, photoStore: store);
    final s = LocaleService.current;
    await tester.tap(find.text('${s.widgetModeMine} ×\u00a02'));
    store.snapshots.single.complete([1, 2]);
    await tester.pumpAndSettle();
    Switch setting() => tester.widget<Switch>(find.byType(Switch).first);
    expect(find.text(s.widgetSlotTitle(1)), findsOneWidget);
    expect(setting().value, isFalse);
    expect(setting().onChanged, isNull);

    // Уведомление в той же паре обновляет только список.
    pair.select('a');
    await tester.pump(const Duration(milliseconds: 510));
    expect(store.groups, ['a']);
    store.preferences.single.complete(false);
    await tester.pumpAndSettle();
    setting().onChanged!(true);
    expect(store.writtenGroup, 'a');
    pair.select('b');
    await tester.pump();
    expect(find.text(s.widgetSlotTitle(0)), findsNothing);
    expect(find.text(s.saveToMemoryLane), findsNothing);
    expect(store.groups, ['a', 'b']);

    store.snapshots.last.complete([3]);
    await tester.pumpAndSettle();
    expect(setting().onChanged, isNull);
    pair.select('a');
    await tester.pump();
    expect(find.text(s.widgetSlotTitle(0)), findsNothing);
    store.snapshots.last.complete([4]);
    store.preferences.last.complete(false);
    await tester.pumpAndSettle();
    expect(setting().onChanged, isNotNull);

    store.write.complete();
    store.preferences[1].complete(true);
    store.snapshots[1].complete([1, 2]);
    await tester.pumpAndSettle();
    expect(store.groups, ['a', 'b', 'a']);
    expect(setting().value, isFalse);
    expect(find.text(s.widgetSlotTitle(1)), findsNothing);
    expect(find.text(s.widgetSlotTitle(0)), findsOneWidget);
  });

  testWidgets('повторный вход в ту же пару до первого ответа настроек', (
    tester,
  ) async {
    final pair = _MutablePair();
    final store = _PhotoStore();
    await _pump(tester, pair: pair, photoStore: store);
    pair.select('b');
    pair.select('a');
    await tester.pump();
    expect(store.groups, ['a', 'b', 'a']);
    store.preferences.last.complete(false);
    store.snapshots.last.complete([3]);
    await tester.tap(
      find.text('${LocaleService.current.widgetModeMine} ×\u00a02'),
    );
    await tester.pumpAndSettle();
    for (final i in [1, 0]) {
      store.preferences[i].complete(true);
      store.snapshots[i].complete([1, 2]);
    }
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
    expect(find.text(LocaleService.current.widgetSlotTitle(1)), findsNothing);
  });

  testWidgets('пусто, каталог, возврат после установки и удаления', (
    tester,
  ) async {
    var items = <Map<String, Object>>[];
    await _pump(tester, load: () async => items, brightness: Brightness.dark);
    expect(find.text(trKey('widgetEmpty')), findsOneWidget);
    await _capture(tester, 'empty');
    await tester.tap(find.text(trKey('widgetBrowse')));
    await tester.pumpAndSettle();
    expect(find.text(LocaleService.current.homeScreenWidgets), findsOneWidget);
    await _capture(tester, 'catalog');
    items = _installed;
    await tester.tap(find.text(trKey('widgetMine')));
    await tester.pumpAndSettle();
    expect(find.text(LocaleService.current.pairWidgetTitle), findsOneWidget);
    items = [];
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(find.text(trKey('widgetEmpty')), findsOneWidget);
  });

  testWidgets('ошибка, повтор и отсутствие парных действий без пары', (
    tester,
  ) async {
    var failed = true;
    await _pump(
      tester,
      paired: false,
      load: () async {
        if (failed) throw PlatformException(code: 'unavailable');
        return _installed;
      },
    );
    final s = LocaleService.current;
    expect(find.text(trKey('widgetUnavailable')), findsOneWidget);
    expect(find.text(trKey('widgetEmpty')), findsNothing);
    await _capture(tester, 'retry');
    failed = false;
    await tester.tap(find.text(s.retry));
    await tester.pumpAndSettle();
    expect(find.byType(SwitchListTile), findsNothing);
    await tester.tap(find.text(s.pairWidgetTitle));
    await tester.pumpAndSettle();
    expect(find.text(s.myWidget), findsNothing);
  });

  testWidgets('320 dp и немецкий шрифт 150%', (tester) async {
    await _pump(
      tester,
      language: AppLanguage.de,
      scale: 1.5,
      size: const Size(320, 680),
      brightness: Brightness.dark,
    );
    await _capture(tester, 'narrow');
    final pair = find.text(LocaleService.current.pairWidgetTitle);
    await tester.tap(pair);
    await tester.pumpAndSettle();
    await _capture(tester, 'narrow-editor');
    await tester.tap(pair);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(LocaleService.current.moodToCalendar));
    await tester.pumpAndSettle();
    await _capture(tester, 'narrow-settings');
    await tester.tap(find.text(LocaleService.current.add));
    await tester.pumpAndSettle();
    await _capture(tester, 'narrow-catalog');
  });

  testWidgets('320 dp, 150%, заполненный редактор и длинное имя', (
    tester,
  ) async {
    await _pump(tester, filled: true, scale: 1.5, size: const Size(320, 680));
    final s = LocaleService.current;
    await tester.tap(find.text(s.pairWidgetTitle));
    await tester.pumpAndSettle();
    expect(find.text(s.resetWidget), findsOneWidget);
    expect(find.textContaining('Александра-Екатерина'), findsOneWidget);
    final mood = find.text(MoodOption.all.first.localizedLabel);
    expect(
      tester.widget<Text>(mood).style?.color,
      Theme.of(tester.element(mood)).colorScheme.onSurface,
    );
    await _capture(tester, 'filled');
    await tester.ensureVisible(find.text(s.resetWidget));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.resetWidget));
    await tester.pumpAndSettle();
    expect(find.text(s.resetWidgetConfirm), findsOneWidget);
  });

  testWidgets('задержка ОС не блокирует настройки и каталог', (tester) async {
    final pending = Completer<Object?>();
    await _pump(tester, load: () => pending.future);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNWidgets(4));
    await tester.tap(find.text(LocaleService.current.add));
    await tester.pumpAndSettle();
    pending.complete(_installed);
    await tester.pumpAndSettle();
    expect(find.text(LocaleService.current.homeScreenWidgets), findsOneWidget);
    expect(find.text(trKey('widgetInstalled')), findsNothing);
  });

  testWidgets('iOS различает рабочий стол и экран блокировки', (tester) async {
    await _pump(
      tester,
      language: AppLanguage.en,
      load: () async => [
        {'kind': 'LockMoodWidget'},
        {'kind': 'MoodWidgetProvider'},
      ],
    );
    expect(find.text('Lock screen'), findsOneWidget);
    expect(find.text(LocaleService.current.mood), findsNWidgets(2));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  });

  testWidgets('фото, таймер и счётчик на 320 dp', (tester) async {
    await _pump(
      tester,
      size: const Size(320, 680),
      scale: 1.5,
      load: () async => [
        for (final name in [
          'PhotoGrid',
          'PartnerPhoto',
          'DaysCounter',
          'PetalTimer',
        ])
          {'androidClassName': '.${name}WidgetProvider'},
      ],
    );
    final s = LocaleService.current;
    for (final (label, content) in [
      (s.daysTogetherStat, s.ourPhotosInsteadOfDrawing),
      (s.widgetPetalTimerTitle, s.noTimersAddHint),
      (s.widgetModePartner, s.selectPhotosForPartner),
      (s.photoGridWidget, s.photoGridCount),
    ]) {
      final tile = find.text(label);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text(content), findsOneWidget);
    }
  });

  testWidgets('первый вход в каталог на узком экране', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester, size: const Size(320, 680), scale: 1.5);
    final s = LocaleService.current;
    await tester.tap(find.text(s.add));
    await tester.pumpAndSettle();
    expect(find.text(s.pairWidgetTitle), findsOneWidget);
    await _capture(tester, 'catalog-first');
    final together = find.text(s.tgTogetherTitle);
    await tester.ensureVisible(together);
    await tester.pumpAndSettle();
    await _capture(tester, 'catalog-together');
  });

  testWidgets('тап с рабочего стола при свёрнутом разделе', (tester) async {
    await _pump(tester, deepLink: true);
    await tester.pumpAndSettle();
    expect(find.text(LocaleService.current.myWidget), findsWidgets);
    expect(find.text(trKey('widgetAutosave')), findsNothing);
    await _capture(tester, 'deep-link');
  });
}
