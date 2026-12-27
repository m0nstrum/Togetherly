import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:camera/camera.dart' show CameraException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/dict_strings.dart';
import 'package:love_app/screens/home/snap_camera.dart';
import 'package:love_app/screens/snap_capture_screen.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mobile_preview.dart';

class _Camera implements SnapCamera {
  @override
  bool front = true;
  @override
  bool canSwitch = true;

  int starts = 0, stops = 0, closes = 0;
  bool failStart = false, failStop = false;
  Completer<void>? starting;
  Completer<String>? stopping;

  @override
  Future<void> start() async {
    starts++;
    if (failStart) throw StateError('unavailable');
    await starting?.future;
  }

  @override
  Future<String> stop() async {
    stops++;
    if (failStop) throw StateError('unavailable');
    return await stopping?.future ?? 'test-recording-does-not-exist.mp4';
  }

  @override
  Future<void> close() async => closes++;

  @override
  Widget preview() => ColoredBox(
    color: front ? Colors.white : const Color(0xff161111),
    child: const Center(
      child: Icon(Icons.landscape_outlined, size: 96, color: Color(0xffbbb8bb)),
    ),
  );
}

void main() {
  setUpAll(loadMobileFonts);
  late _Camera camera;
  final shutter = find.byKey(const ValueKey('snap-shutter'));
  final results = <String?>[];
  final opens = <bool>[];
  final locale = LocaleService.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    camera = _Camera();
    opens.clear();
    results.clear();
    LocaleService.allLanguagesForTests = true;
    await locale.setLanguage(AppLanguage.ru);
  });
  tearDown(() async {
    LocaleService.allLanguagesForTests = false;
    await locale.setLanguage(AppLanguage.en);
  });
  Future<MobilePreview> open(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
    bool reduceMotion = false,
    Future<SnapCamera> Function()? connect,
    Future<bool> Function()? settings,
  }) async {
    final view = MobilePreview(t, size: size, scale: scale);
    if (reduceMotion) {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    await t.pumpWidget(
      view.app(
        theme: ProfileTheme.themeFor(AppThemes.pink),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final path = await Navigator.of(context).push<String>(
                  MaterialPageRoute(
                    builder: (_) => SnapCaptureScreen(
                      theme: AppThemes.pink,
                      settings: settings ?? () async => true,
                      open: (front) async {
                        opens.add(front);
                        camera.front = front;
                        return await connect?.call() ?? camera;
                      },
                    ),
                  ),
                );
                results.add(path);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    return view;
  }

  Future<void> press(WidgetTester t) async {
    await t.tap(shutter);
    await t.pump();
  }

  for (final reduce in [false, true]) {
    testWidgets('one tap starts three real seconds, motion reduced $reduce', (
      t,
    ) async {
      final view = await open(t, reduceMotion: reduce);
      expect(camera.starts, 0);
      final node = t.getSemantics(shutter).getSemanticsData();
      expect(node.label, trKey('snapRecord'));
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      if (!reduce) await view.capture(t, 'camera-shutter');
      await press(t);
      expect(camera.starts, 1);
      expect(
        t.getSemantics(shutter).getSemanticsData().label,
        trKey('snapStopRecording'),
      );
      await t.pump(const Duration(milliseconds: 1530));
      if (!reduce) await view.capture(t, 'camera-recording');
      await t.pump(const Duration(milliseconds: 1469));
      expect(camera.stops, 0);
      await t.pump(const Duration(milliseconds: 1));
      await t.pumpAndSettle();
      expect(camera.stops, 1);
      expect(results.single, endsWith('.mp4'));
      expect(camera.closes, 1);
    });
  }

  testWidgets(
    'tap again to stop; no lens switch or duplicate stop while saving',
    (t) async {
      camera.stopping = Completer<String>();
      await open(t);
      await press(t);
      await t.pump(const Duration(seconds: 1));
      expect(find.byTooltip(trKey('snapChangeLens')), findsNothing);
      await press(t);
      await press(t);
      expect(camera.stops, 1);
      expect(camera.starts, 1);
      camera.stopping!.complete('test.mp4');
      await t.pumpAndSettle();
      expect(results.single, 'test.mp4');
    },
  );

  testWidgets(
    'releasing a hold while starting does not leave recording running',
    (t) async {
      camera.starting = Completer<void>();
      final view = await open(t);
      final finger = await t.startGesture(t.getCenter(shutter));
      await t.pump(const Duration(milliseconds: 550));
      expect(camera.starts, 1);
      expect(find.byTooltip(trKey('snapChangeLens')), findsNothing);
      await finger.up();
      await t.pump();
      camera.starting!.complete();
      await t.pumpAndSettle();
      expect(camera.stops, 1);
      expect(results, isEmpty);
      expect(find.text(trKey('snapShort')), findsOneWidget);
      await view.capture(t, 'camera-short');
      final second = await t.startGesture(t.getCenter(shutter));
      await t.pump(const Duration(milliseconds: 550));
      await t.pump(const Duration(milliseconds: 700));
      await second.up();
      await t.pumpAndSettle();
      expect(camera.stops, 2);
      expect(results.single, endsWith('.mp4'));
    },
  );

  testWidgets(
    'camera permission can be retried and a landscape shutter stays put',
    (t) async {
      await locale.setLanguage(AppLanguage.de);
      final view = await open(
        t,
        size: const Size(640, 260),
        scale: 2,
        connect: () async {
          if (opens.length == 1) {
            throw CameraException('CameraAccessDenied', 'blocked');
          }
          return camera;
        },
      );
      expect(shutter, findsNothing);
      expect(find.text(trKey('snapDenied')), findsOneWidget);
      expect(
        find.text(LocaleService.current.openSystemSettings),
        findsOneWidget,
      );
      await view.capture(t, 'camera-denied');
      expect(
        t.getBottomLeft(find.text(LocaleService.current.retry)).dy,
        lessThan(260),
      );
      await t.tap(find.text(LocaleService.current.retry));
      await t.pumpAndSettle();
      expect(opens, [true, true]);
      await t.tap(find.byTooltip(trKey('snapChangeLens')));
      await t.pumpAndSettle();
      expect(camera.closes, 1);
      expect(opens, [true, true, false]);
      final at = t.getCenter(shutter);
      await view.capture(t, 'camera-sideways');
      await press(t);
      await t.pump(const Duration(seconds: 1));
      expect(t.getCenter(shutter), at);
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(camera.stops, 1);
      expect(results.single, endsWith('.mp4'));
    },
  );

  for (final stage in ['open', 'start', 'record', 'stop']) {
    testWidgets('background during $stage discards the clip and returns idle', (
      t,
    ) async {
      final opening = Completer<SnapCamera>();
      if (stage == 'start') camera.starting = Completer<void>();
      if (stage == 'stop') camera.stopping = Completer<String>();
      final view = await open(
        t,
        connect: stage == 'open' ? () => opening.future : null,
      );
      if (stage != 'open') await press(t);
      if (stage == 'stop') {
        await t.pump(const Duration(seconds: 1));
        await press(t);
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      expect(shutter, findsNothing);
      if (stage == 'open') opening.complete(camera);
      camera.starting?.complete();
      camera.stopping?.complete('discarded-test-does-not-exist.mp4');
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(opens.length, 2);
      expect(camera.closes, 1);
      expect(results, isEmpty);
      expect(shutter, findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      expect(camera.starts, stage == 'open' ? 0 : 1);
      expect(camera.stops, stage == 'stop' ? 1 : 0);
      if (stage != 'open') {
        expect(find.text(trKey('snapInterrupted')), findsOneWidget);
      }
      if (stage == 'record') await view.capture(t, 'camera-resumed');
      await t.tap(find.byTooltip(LocaleService.current.close));
      await t.pumpAndSettle();
      expect(results.single, isNull);
      expect(camera.closes, 2);
      expect(t.takeException(), isNull);
    });
  }

  for (final stop in [false, true]) {
    testWidgets(
      'a failed ${stop ? 'stop' : 'start'} is recoverable and never returns a clip',
      (t) async {
        camera.failStart = !stop;
        camera.failStop = stop;
        await open(t);
        await press(t);
        if (stop) {
          await t.pump(const Duration(seconds: 1));
          await press(t);
        }
        await t.pumpAndSettle();
        expect(results, isEmpty);
        expect(shutter, findsNothing);
        expect(camera.closes, 1);
        expect(find.text(trKey('snapInterrupted')), findsOneWidget);
        await t.tap(find.text(LocaleService.current.retry));
        await t.pumpAndSettle();
        expect(shutter, findsOneWidget);
      },
    );
  }

  testWidgets('close while camera is starting ignores late native callbacks', (
    t,
  ) async {
    camera.starting = Completer<void>();
    await open(t);
    await press(t);
    await t.tap(find.byTooltip(LocaleService.current.close));
    await t.pumpAndSettle();
    expect(results.single, isNull);
    camera.starting!.complete();
    await t.pumpAndSettle();
    expect(camera.closes, 1);
    expect(camera.stops, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('a permission overlay does not trigger a repeat request', (
    t,
  ) async {
    final prompt = Completer<SnapCamera>();
    await open(t, connect: () => prompt.future);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    prompt.completeError(CameraException('CameraAccessDenied', 'blocked'));
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(opens.length, 1);
    expect(shutter, findsNothing);
    expect(find.text(LocaleService.current.openSystemSettings), findsOneWidget);
  });

  for (final granted in [true, false]) {
    testWidgets(
      'explicit settings roundtrip rechecks camera once, granted $granted',
      (t) async {
        var settings = 0;
        await open(
          t,
          settings: () async {
            settings++;
            return true;
          },
          connect: () async {
            if (opens.length == 1 || !granted) {
              throw CameraException('CameraAccessDenied', 'blocked');
            }
            return camera;
          },
        );
        await t.tap(find.text(LocaleService.current.openSystemSettings));
        await t.pump();
        expect(settings, 1);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await t.pump();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pumpAndSettle();
        expect(opens.length, 2);
        expect(shutter, granted ? findsOneWidget : findsNothing);
        expect(camera.starts, 0);
      },
    );
  }
}
