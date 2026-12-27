import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:love_app/dict_strings.dart';
import 'package:love_app/models/upload_failure.dart';
import 'package:love_app/screens/widget_screen/photo_source_sheet.dart';
import 'package:love_app/services/live_photo.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/photo_sender.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:love_app/widgets/app_sheet.dart';
import 'package:love_app/widgets/photo_composer.dart';
import 'package:love_app/widgets/recorded_clip.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mobile_preview.dart';

/// Synthetic sunset and sailboat. No camera roll, permissions, or network.
img.Image _scene(int shift) {
  final frame = img.Image(width: 460, height: 320);
  for (var y = 0; y < 320; y++) {
    for (var x = 0; x < 460; x++) {
      final sky = y / 200;
      final wave = math.sin(y * 0.52 + x * 0.025 + shift * 0.2) * 8;
      if (y < 191) {
        frame.setPixelRgb(
          x,
          y,
          130 + sky * 135,
          143 + sky * 48,
          194 - sky * 65,
        );
        if (math.pow(x - 148, 2) + math.pow(y - 139, 2) < 960) {
          frame.setPixelRgb(x, y, 255, 242, 196);
        }
        if (y >
            161 + 26 * math.sin(0.018 * x - 1.6) + 10 * math.cos(x * 0.035)) {
          frame.setPixelRgb(x, y, 126, 105, 151);
        }
        if (y >
            170 + 31 * math.sin(0.012 * x - 1.3) + 10 * math.cos(x * 0.04)) {
          frame.setPixelRgb(x, y, 61, 64, 105);
        }
      } else {
        final t = (y - 191) / 129;
        frame.setPixelRgb(
          x,
          y,
          163 - t * 120 + wave,
          160 - t * 70 + wave,
          184 - t * 51 + wave,
        );
        if ((x - 148).abs() < 4 + 15 * t + wave && y % 4 == 0) {
          frame.setPixelRgb(x, y, 253, 196, 149);
        }
      }
      final dx = x - 263 - shift;
      if (y > 121 && y < 221 && dx > 0 && dx < (y - 121) * 0.46) {
        frame.setPixelRgb(x, y, 253, 242, 213);
      }
      if (y > 145 && y < 221 && dx < -4 && dx > -(y - 140) * 0.41) {
        frame.setPixelRgb(x, y, 247, 139, 92);
      }
      if (y >= 224 && y < 235 && dx.abs() < 53 - (y - 224)) {
        frame.setPixelRgb(x, y, 44, 41, 74);
      }
    }
  }
  return frame;
}

const _all = PhotoDestinations(
  toPairWidget: true,
  toPartnerWidget: true,
  toMemories: true,
);
const _success = PhotoDelivery(
  memory: DeliveryState.added,
  widgets: DeliveryState.added,
);
const _failed = PhotoDelivery(
  memory: DeliveryState.failed,
  widgets: DeliveryState.failed,
  error: UploadFailure.network,
);

class _TestClip implements RecordedClip {
  _TestClip(this.image, {this.portrait = false});
  final File image;
  final bool portrait;
  bool playing = false;
  bool disposed = false;
  @override
  Duration get duration => const Duration(seconds: 3);
  @override
  Size get size => portrait ? const Size(180, 320) : const Size(320, 180);
  @override
  Widget view() => Stack(
    fit: StackFit.expand,
    children: [
      Image.file(image, cacheHeight: 504, fit: BoxFit.cover),
      const Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          key: ValueKey('corner-a'),
          width: 10,
          height: 10,
          child: ColoredBox(color: Color(0xFFFFAD00)),
        ),
      ),
      const Align(
        alignment: Alignment.bottomRight,
        child: SizedBox(
          key: ValueKey('corner-b'),
          width: 10,
          height: 10,
          child: ColoredBox(color: Color(0xFF00DEE0)),
        ),
      ),
    ],
  );
  @override
  Future<void> start() async => playing = true;
  @override
  Future<void> reset() async => playing = false;
  @override
  Future<void> close() async => disposed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String original, flipped, clip;
  late LivePhoto preview;
  late ValueNotifier<bool> active;
  final drafts = <PhotoDraft>[];
  final results = <Object?>[];
  final send = find.byKey(const ValueKey('send-photo'));
  final s = LocaleService.instance;

  setUpAll(() async {
    await loadMobileFonts();
    dir = await Directory.systemTemp.createTemp('composer-');
    original = '${dir.path}/test.jpg';
    flipped = '${dir.path}/flipped.jpg';
    clip = '${dir.path}/fixture.gif';
    final scene = _scene(0);
    File(original).writeAsBytesSync(img.encodeJpg(scene));
    File(
      flipped,
    ).writeAsBytesSync(img.encodeJpg(img.flipHorizontal(scene.clone())));
    final frames = img.GifEncoder();
    for (final x in [0, 20, 40]) {
      frames.addFrame(_scene(x), duration: 15);
    }
    File(clip).writeAsBytesSync(frames.finish()!);
    preview = (await LivePhoto.prepare(clip))!;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LocaleService.allLanguagesForTests = true;
    await s.setLanguage(AppLanguage.ru);
    active = ValueNotifier(true);
    drafts.clear();
    results.clear();
  });

  tearDown(() async {
    LocaleService.allLanguagesForTests = false;
    active.dispose();
    await s.setLanguage(AppLanguage.en);
  });
  tearDownAll(() async {
    await dir.delete(recursive: true);
  });

  Future<MobilePreview> open(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
    bool video = false,
    bool widgetOnly = false,
    bool dark = false,
    bool longName = false,
    bool protect = false,
    bool camera = true,
    Future<String?> Function()? replace,
    Future<LivePhoto?> Function(String)? prepare,
    Future<RecordedClip> Function(String)? openClip,
    Future<String?> Function(String)? flip,
    Future<PhotoDelivery?> Function(PhotoDraft)? submit,
    Listenable? changes,
    bool Function()? isActive,
    Widget? source,
  }) async {
    final view = MobilePreview(t, size: size, scale: scale);
    final sheet =
        source ??
        PhotoComposer(
          path: video ? clip : original,
          partner: longName ? 'Александра-Екатерина фон Гогенцоллерн' : 'Саша',
          video: video,
          widgetOnly: widgetOnly,
          changes: changes ?? active,
          active: isActive ?? () => active.value,
          prepare: prepare ?? (_) async => preview,
          openClip: openClip ?? (_) async => _TestClip(File(original)),
          flip: flip ?? (_) async => flipped,
          initial: _all,
          replace: replace ?? (video ? () async => null : null),
          protectCollection: protect,
          canAddLocation: camera && !video,
          send: (draft) async {
            drafts.add(draft);
            return submit == null ? _success : await submit(draft);
          },
        );
    await t.pumpWidget(
      view.app(
        theme: ProfileTheme.themeFor(
          dark ? AppThemes.warmRoseDark : AppThemes.pink,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  results.add(
                    await showAppSheet<Object>(context, builder: (_) => sheet),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    final app = t.element(find.text('open'));
    await t.runAsync(() async {
      await precacheImage(MemoryImage(preview.poster), app);
      await precacheImage(
        ResizeImage(FileImage(File(original)), height: 504),
        app,
      );
      await precacheImage(
        ResizeImage(FileImage(File(flipped)), height: 504),
        app,
      );
    });
    await t.tap(find.text('open'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 420));
    if (video) {
      await t.runAsync(() async {
        await File(clip).length();
      });
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    return view;
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets(
    'camera shows the edited frame and only sends selected destinations',
    (t) async {
      final view = await open(t);
      await view.capture(t, 'camera-photo');
      await tap(t, find.text(LocaleService.current.flipPhoto));
      await view.capture(t, 'camera-flipped');
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, '  Парус  ');
      await t.enterText(find.byType(TextField).last, '  До заката  ');
      await tap(t, find.text(LocaleService.current.captionDestPartnerWidget));
      await tap(t, send);
      expect(drafts.single.path, flipped);
      expect(drafts.single.shareLocation, isFalse);
      expect(drafts.single.destinations.toPartnerWidget, isFalse);
      expect(drafts.single.destinations.toPairWidget, isTrue);
      expect(drafts.single.title, 'Парус');
      expect(drafts.single.caption, 'До заката');
      expect(find.byType(PhotoComposer), findsNothing);
    },
  );

  testWidgets(
    'no destination disables send, caption is kept locally when hidden',
    (t) async {
      final view = await open(t, dark: true);
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, 'Секрет');
      for (final id in ['send-memory', 'send-pair', 'send-partner']) {
        await tap(t, find.byKey(ValueKey(id)));
      }
      expect(t.widget<FilledButton>(send).onPressed, isNull);
      await view.capture(t, 'camera-no-selection');
      await tap(t, find.byKey(const ValueKey('send-memory')));
      expect(find.text('Секрет'), findsOneWidget);
      await tap(t, find.byKey(const ValueKey('send-memory')));
      await tap(t, find.byKey(const ValueKey('send-pair')));
      await tap(t, send);
      expect(drafts.single.title, isNull);
      expect(drafts.single.destinations.toMemories, isFalse);
    },
  );

  testWidgets(
    'a failed attempt keeps edits, then a partial retry skips the feed',
    (t) async {
      final steps = [
        _failed,
        const PhotoDelivery(
          memory: DeliveryState.offline,
          widgets: DeliveryState.failed,
        ),
        const PhotoDelivery(
          memory: DeliveryState.skipped,
          widgets: DeliveryState.added,
        ),
      ];
      final view = await open(t, submit: (_) async => steps.removeAt(0));
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, 'Вечер');
      await tap(t, send);
      expect(find.text('Вечер'), findsOneWidget);
      await view.capture(t, 'camera-retry');
      await tap(t, send);
      await view.capture(t, 'camera-partial');
      expect(find.text(trKey('quickQueued')), findsOneWidget);
      expect(find.text(trKey('quickUnsent')), findsNWidgets(2));
      expect(find.text(trKey('quickRetryRemaining')), findsOneWidget);
      await tap(t, send);
      expect(drafts.last.destinations.toMemories, isFalse);
      expect(drafts.last.destinations.widgets, isTrue);
      expect(drafts.last.title, isNull);
      expect(drafts.last.retry, isTrue);
    },
  );

  testWidgets(
    'cancel and account changes during image editing drop late results',
    (t) async {
      final flip = Completer<String?>();
      final view = await open(t, flip: (_) => flip.future);
      await t.tap(find.text(LocaleService.current.flipPhoto));
      await t.pump();
      expect(t.widget<FilledButton>(send).onPressed, isNull);
      active.value = false;
      await t.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(send, findsNothing);
      await view.capture(t, 'camera-changed');
      await tap(t, find.text(LocaleService.current.close));
      flip.complete(flipped);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(drafts, isEmpty);
    },
  );

  testWidgets(
    'video shows a still by default and can publish without the original',
    (t) async {
      final view = await open(t, video: true, dark: true);
      expect(find.text(trKey('livePlay')), findsOneWidget);
      expect(find.byKey(const ValueKey('send-partner')), findsNothing);
      await view.capture(t, 'camera-live');
      await t.tap(find.text(trKey('livePlay')));
      await t.pump();
      expect(find.text(trKey('liveStop')), findsOneWidget);
      await t.pump(const Duration(milliseconds: 3100));
      await t.pumpAndSettle();
      expect(find.text(trKey('livePlay')), findsOneWidget);
      await tap(t, find.byKey(const ValueKey('send-memory')));
      await tap(t, send);
      expect(drafts.single.preview, preview);
      expect(drafts.single.destinations.toMemories, isFalse);
      expect(drafts.single.destinations.toPartnerWidget, isFalse);
    },
  );

  testWidgets('live gallery selection is scoped to the pair widget', (t) async {
    final view = await open(t, video: true, widgetOnly: true);
    await view.capture(t, 'camera-gallery');
    expect(find.byType(SwitchListTile), findsNothing);
    await tap(t, send);
    expect(drafts.single.destinations.toMemories, isFalse);
    expect(drafts.single.destinations.toPartnerWidget, isFalse);
    expect(drafts.single.preview, preview);
  });

  testWidgets(
    'retrying a video memory keeps edits and never republishes the widget',
    (t) async {
      final originals = <String>[];
      final animations = <LivePhoto?>[];
      final published = <String>[];
      await open(
        t,
        video: true,
        submit: (draft) => deliverPhoto(
          destinations: draft.destinations,
          active: () => active.value,
          upload: () async =>
              const UploadOutcome.ok('pb://media/item/movie.mp4'),
          addMemory: (ref) async {
            originals.add(ref);
            return originals.length == 3;
          },
          widgetUpload: () async {
            animations.add(draft.preview);
            return const UploadOutcome.ok('pb://media/item/crop.gif');
          },
          publish: (ref) async {
            published.add(ref);
            return true;
          },
        ),
      );
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, 'Парус');
      await tap(t, send);
      expect(drafts.single.retry, isFalse);
      expect(find.text(trKey('quickProcessed')), findsOneWidget);
      expect(find.text(trKey('quickUnsent')), findsOneWidget);
      await t.enterText(find.byType(TextField).last, '  После заката  ');
      await tap(t, send);
      expect(find.text(trKey('quickRetryRemaining')), findsOneWidget);
      await tap(t, send);
      expect(originals, List.filled(3, 'pb://media/item/movie.mp4'));
      expect(animations, [preview]);
      expect(published, ['pb://media/item/crop.gif']);
      expect(drafts, hasLength(3));
      for (final draft in drafts.skip(1)) {
        expect(draft.retry, isTrue);
        expect(draft.path, clip);
        expect(draft.title, 'Парус');
        expect(draft.caption, 'После заката');
        expect(draft.destinations.widgets, isFalse);
        expect(draft.destinations.toMemories, isTrue);
        expect(draft.selected.toPairWidget, isTrue);
        expect(draft.selected.toPartnerWidget, isFalse);
        expect(draft.preview, isNull);
      }
      final result = results.single as PhotoDelivery;
      expect(result.memory, DeliveryState.added);
      expect(result.widgets, DeliveryState.added);
    },
  );

  testWidgets(
    'retrying the crop keeps one offline video and the queued status',
    (t) async {
      var uploads = 0;
      final saved = <String>[];
      final published = <String>[];
      await open(
        t,
        video: true,
        submit: (draft) => deliverPhoto(
          destinations: draft.destinations,
          active: () => active.value,
          upload: () async {
            uploads++;
            return const UploadOutcome.ok('localfile:///movie.mp4');
          },
          addMemory: (ref) async {
            saved.add(ref);
            return true;
          },
          widgetUpload: () async => drafts.length == 1
              ? const UploadOutcome.failed(UploadFailure.network)
              : const UploadOutcome.ok('pb://media/item/crop.gif'),
          publish: (ref) async {
            published.add(ref);
            return true;
          },
        ),
      );
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, 'Парус');
      await t.enterText(find.byType(TextField).last, 'До заката');
      await tap(t, send);
      expect(drafts.single.title, 'Парус');
      expect(find.text(trKey('quickQueued')), findsOneWidget);
      expect(find.text(trKey('quickUnsent')), findsOneWidget);
      expect(published, isEmpty);
      await tap(t, send);
      expect(uploads, 1);
      expect(saved, ['localfile:///movie.mp4']);
      expect(published, ['pb://media/item/crop.gif']);
      final retry = drafts.last;
      expect(retry.retry, isTrue);
      expect(retry.title, isNull);
      expect(retry.caption, isNull);
      expect(retry.preview, preview);
      expect(retry.destinations.toMemories, isFalse);
      expect(retry.destinations.toPairWidget, isTrue);
      expect(retry.destinations.toPartnerWidget, isFalse);
      expect(retry.selected.toMemories, isTrue);
      final result = results.single as PhotoDelivery;
      expect(result.memory, DeliveryState.offline);
      expect(result.widgets, DeliveryState.added);
    },
  );

  testWidgets('changing pairs and back cancels an in-flight crop retry', (
    t,
  ) async {
    const initial = (owner: 'me', group: 'pair', partners: 'partner');
    final audience = ValueNotifier<PhotoAudience>(initial);
    addTearDown(audience.dispose);
    final crop = Completer<UploadOutcome>();
    var uploads = 0;
    final published = <String>[];
    await PhotoSession.listen(
      changes: audience,
      mounted: () => true,
      read: () => audience.value,
      action: (session) async {
        await open(
          t,
          video: true,
          changes: audience,
          isActive: session.active,
          submit: (draft) => deliverPhoto(
            destinations: draft.destinations,
            active: session.active,
            upload: () async =>
                const UploadOutcome.ok('localfile:///movie.mp4'),
            addMemory: (_) async => true,
            widgetUpload: () async {
              if (++uploads == 1) {
                return const UploadOutcome.failed(UploadFailure.network);
              }
              return crop.future;
            },
            publish: (ref) async {
              published.add(ref);
              return true;
            },
          ),
        );
        await tap(t, send);
        expect(find.text(trKey('quickRetryRemaining')), findsOneWidget);
        await t.tap(send);
        await t.pump();
        expect(uploads, 2);
        audience.value = (owner: 'me', group: 'new', partners: 'other');
        audience.value = initial;
        crop.complete(const UploadOutcome.ok('pb://media/item/crop.gif'));
        await t.pumpAndSettle();
        expect(session.active(), isFalse);
        expect(published, isEmpty);
        expect(find.byType(ClipPreview), findsNothing);
        expect(find.text(trKey('quickPairChanged')), findsOneWidget);
        expect(send, findsNothing);
        await tap(t, find.text(LocaleService.current.close));
        expect(results.single, isNull);
      },
    );
  });

  for (final portrait in [false, true]) {
    testWidgets(
      'full $portrait recording includes both edges and switches to the widget crop',
      (t) async {
        final player = _TestClip(File(original), portrait: portrait);
        final view = await open(t, video: true, openClip: (_) async => player);
        final first = find.byKey(const ValueKey('corner-a'));
        final last = find.byKey(const ValueKey('corner-b'));
        expect(first, findsOneWidget);
        expect(last, findsOneWidget);
        final a = t.getTopLeft(first);
        final b = t.getBottomRight(last);
        expect(a.dx, greaterThanOrEqualTo(20));
        expect(b.dx, lessThanOrEqualTo(370));
        expect(
          (b.dx - a.dx) / (b.dy - a.dy),
          closeTo(portrait ? 9 / 16 : 16 / 9, .001),
        );
        await view.capture(t, portrait ? 'camera-tall' : 'camera-wide');
        await t.tap(find.text(trKey('livePlay')));
        await t.pump();
        expect(player.playing, isTrue);
        await tap(t, find.text(trKey('liveCropView')));
        expect(player.playing, isFalse);
        expect(first, findsNothing);
        expect(last, findsNothing);
        if (!portrait) await view.capture(t, 'camera-square');
        await tap(t, find.byKey(const ValueKey('send-pair')));
        expect(first, findsOneWidget);
        expect(last, findsOneWidget);
        expect(find.byType(ChoiceChip), findsNothing);
        await tap(t, find.byKey(const ValueKey('send-pair')));
        await tap(t, find.byKey(const ValueKey('send-memory')));
        expect(first, findsNothing);
        await tap(t, send);
        expect(drafts.single.destinations.toMemories, isFalse);
        expect(drafts.single.preview, isNotNull);
        expect(player.disposed, isTrue);
      },
    );
  }

  testWidgets('a failed full-frame player cannot share a blind original', (
    t,
  ) async {
    final view = await open(
      t,
      video: true,
      openClip: (_) async => throw StateError('failed'),
    );
    expect(find.text(trKey('liveFullFailed')), findsOneWidget);
    expect(t.widget<FilledButton>(send).onPressed, isNull);
    await view.capture(t, 'camera-full-failed');
    await tap(t, find.byKey(const ValueKey('send-memory')));
    await tap(t, send);
    expect(drafts.single.destinations.toMemories, isFalse);
    expect(drafts.single.preview, isNotNull);
  });

  testWidgets(
    'retake keeps text and old clip on cancel, prevents stale submission while replacing',
    (t) async {
      final old = _TestClip(File(original));
      final next = _TestClip(File(flipped));
      var picks = 0;
      final fresh = Completer<LivePhoto?>();
      await open(
        t,
        video: true,
        replace: () async => ++picks == 1 ? null : clip,
        openClip: (_) async => picks == 0 ? old : next,
        prepare: (_) async => picks == 0 ? preview : fresh.future,
      );
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).first, 'Оставить подпись');
      final retake = find.text(trKey('quickReshoot'));
      await tap(t, retake);
      expect(old.disposed, isFalse);
      expect(t.widget<FilledButton>(send).onPressed, isNotNull);
      await t.tap(retake);
      await t.pump();
      await t.runAsync(() async {
        await File(clip).length();
      });
      await t.pump();
      expect(old.disposed, isTrue);
      expect(t.widget<FilledButton>(send).onPressed, isNull);
      expect(find.byType(ClipPreview), findsNothing);
      fresh.complete(preview);
      await t.pumpAndSettle();
      await tap(t, send);
      expect(drafts.single.title, 'Оставить подпись');
      expect(next.disposed, isTrue);
    },
  );

  for (final gallery in [false, true]) {
    testWidgets(
      'a failed clip can be replaced without sending the original; gallery $gallery',
      (t) async {
        var picks = 0;
        final view = await open(
          t,
          video: true,
          widgetOnly: gallery,
          prepare: (_) async => picks == 2 ? preview : null,
          replace: () async => ++picks == 1 ? null : clip,
        );
        expect(t.widget<FilledButton>(send).onPressed, isNull);
        await view.capture(
          t,
          gallery ? 'camera-unsupported' : 'camera-reshoot',
        );
        if (!gallery) {
          await tap(t, find.byKey(const ValueKey('send-pair')));
          expect(t.widget<FilledButton>(send).onPressed, isNull);
          await tap(t, find.byKey(const ValueKey('send-pair')));
          await tap(t, find.text(LocaleService.current.addCaption));
          await t.enterText(find.byType(TextField).first, 'Ещё раз');
        }
        final retry = find.text(
          trKey(gallery ? 'quickRepick' : 'quickReshoot'),
        );
        await tap(t, retry);
        expect(t.widget<FilledButton>(send).onPressed, isNull);
        await t.tap(retry);
        await t.pump();
        await t.runAsync(() async {
          await File(clip).length();
        });
        await t.pumpAndSettle();
        expect(drafts, isEmpty);
        expect(find.text(trKey('livePlay')), findsOneWidget);
        await tap(t, send);
        expect(drafts.single.title, gallery ? isNull : 'Ещё раз');
        expect(drafts.single.destinations.toMemories, !gallery);
        expect(drafts.single.preview, preview);
      },
    );
  }

  testWidgets(
    'location and replacing an existing collection both require a choice',
    (t) async {
      final view = await open(t, protect: true);
      expect(find.text(trKey('quickReplaceSet')), findsOneWidget);
      final location = find.byKey(const ValueKey('share-location'));
      expect(t.widget<CheckboxListTile>(location).value, isFalse);
      await view.capture(t, 'camera-protect');
      await tap(t, location);
      await tap(t, send);
      expect(drafts.single.shareLocation, isTrue);
      expect(drafts.single.destinations.toPartnerWidget, isFalse);
    },
  );

  testWidgets(
    'gallery does not request the phone position; a deliberate replacement is possible',
    (t) async {
      await open(t, protect: true, camera: false);
      expect(find.byKey(const ValueKey('share-location')), findsNothing);
      await tap(t, find.byKey(const ValueKey('send-partner')));
      await tap(t, send);
      expect(drafts.single.shareLocation, isFalse);
      expect(drafts.single.destinations.toPartnerWidget, isTrue);
    },
  );

  testWidgets('no selected memory means no location even after enabling it', (
    t,
  ) async {
    await open(t);
    await tap(t, find.byKey(const ValueKey('share-location')));
    await tap(t, find.byKey(const ValueKey('send-memory')));
    await tap(t, send);
    expect(drafts.single.shareLocation, isFalse);
  });

  testWidgets('widget success stays locked after repeated feed failure', (
    t,
  ) async {
    final view = await open(
      t,
      submit: (_) async => PhotoDelivery(
        memory: DeliveryState.failed,
        widgets: drafts.length == 1
            ? DeliveryState.added
            : DeliveryState.skipped,
      ),
    );
    await tap(t, send);
    await tap(t, send);
    expect(drafts.last.destinations.widgets, isFalse);
    expect(drafts.last.destinations.toMemories, isTrue);
    expect(find.text(trKey('quickProcessed')), findsNWidgets(2));
    await view.capture(t, 'camera-partial-memory');
    await tap(t, find.text(LocaleService.current.done));
    expect(drafts.length, 2);
    expect(results.single, isNull);
  });

  testWidgets('crossing the pinned button threshold keeps keyboard and focus', (
    t,
  ) async {
    await open(t, size: const Size(360, 640));
    await tap(t, find.text(LocaleService.current.addCaption));
    final field = find.byType(TextField).last;
    await t.enterText(field, 'Вечер');
    final node = t.widget<TextField>(field).focusNode!;
    t.view.viewInsets = const FakeViewPadding(bottom: 640);
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isTrue);
    expect(node.hasPrimaryFocus, isTrue);
    expect(t.widget<TextField>(field).focusNode, same(node));
    t.testTextInput.enterText('Вечер на море');
    await t.pumpAndSettle();
    expect(find.text('Вечер на море'), findsOneWidget);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
  });

  for (final landscape in [false, true]) {
    testWidgets('long labels and keyboard, landscape $landscape', (t) async {
      await s.setLanguage(AppLanguage.de);
      expect(s.language, AppLanguage.de);
      final view = await open(
        t,
        size: landscape ? const Size(640, 320) : const Size(320, 640),
        scale: landscape ? 1.5 : 2,
        dark: !landscape,
        longName: true,
      );
      await view.capture(t, landscape ? 'camera-landscape' : 'camera-compact');
      await tap(t, find.text(LocaleService.current.addCaption));
      await t.enterText(find.byType(TextField).last, 'Unser Abend am Meer');
      t.view.viewInsets = FakeViewPadding(bottom: landscape ? 320 : 480);
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isTrue);
      expect(
        t
            .widget<TextField>(find.byType(TextField).last)
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
      expect(find.text('Unser Abend am Meer'), findsOneWidget);
      await view.capture(
        t,
        landscape ? 'camera-horizontal-input' : 'camera-keyboard',
      );
      expect(t.takeException(), isNull);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      await tap(t, send);
      expect(drafts.single.caption, 'Unser Abend am Meer');
    });
  }

  for (final live in [true, false]) {
    testWidgets('photo source choices depend on destination, live $live', (
      t,
    ) async {
      final view = await open(
        t,
        size: const Size(320, 600),
        scale: live ? 1.6 : 1,
        source: PhotoSourceSheet(allowLive: live, liveActive: live),
      );
      await view.capture(t, live ? 'camera-source' : 'camera-grid');
      expect(
        find.text(trKey('livePhotoLabel')),
        live ? findsOneWidget : findsNothing,
      );
      await tap(t, find.text(LocaleService.current.gallery));
      expect(find.byType(PhotoSourceSheet), findsNothing);
      expect(results.single, ImageSource.gallery);
    });
  }

  testWidgets(
    'source returns the actual camera, live, removal and cancel results',
    (t) async {
      await open(
        t,
        source: const PhotoSourceSheet(allowLive: true, liveActive: true),
      );
      await tap(t, find.text(LocaleService.current.camera));
      await tap(t, find.text('open'));
      await tap(t, find.text(trKey('livePhotoLabel')));
      await tap(t, find.text('open'));
      await tap(t, find.text(trKey('liveRemove')));
      await tap(t, find.text('open'));
      await tap(t, find.byTooltip(LocaleService.current.close));
      expect(results, [
        ImageSource.camera,
        kPickLiveVideo,
        kDropLiveVideo,
        null,
      ]);
    },
  );
}
