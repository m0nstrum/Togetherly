import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/features/pet_home/pet_care_effects.dart';
import 'package:love_app/features/pet_home/pet_care_progress.dart';
import 'package:love_app/features/pet_home/pet_care_scene.dart';
import 'package:love_app/features/pet_home/pet_home_model.dart';

import '../../support/mobile_preview.dart';
import '../../support/pet_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);

  PetCareProgress entry(WidgetTester tester) =>
      tester.widget<PetCareScene>(find.byType(PetCareScene)).progress;

  Future<void> swipe(PetFixture f, double y) async {
    final start = f.at(.29, y);
    await f.tester.dragFrom(start, f.at(.63, y) - start);
    await f.tester.pumpAndSettle();
  }

  testWidgets('sponge, then towel, release between stages and a single write', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show();
    await f.tap('Помыть');
    final progress = entry(tester);
    await swipe(f, .59);
    await f.capture('foam');
    expect(progress.foam, isNotEmpty);
    await swipe(f, .70);
    if (!progress.drying) await swipe(f, .80);
    expect(progress.drying, isTrue);
    expect(find.textContaining('полотенцем'), findsOneWidget);
    expect(f.repo.operations, isEmpty);
    await f.capture('towel');
    await swipe(f, .59);
    expect(progress.foam.length, lessThan(36));
    await swipe(f, .70);
    if (!progress.complete) await swipe(f, .80);
    expect(f.repo.home.care['wash'], 1);
    expect(f.repo.operations, hasLength(1));
    expect(f.repo.groups, ['home']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('three strokes stay local until the path is long enough', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show();
    await f.tap('Погладить');
    final progress = entry(tester);
    final finger = await tester.startGesture(f.at(.29, .64));
    await finger.moveTo(f.at(.52, .64));
    await tester.pump();
    await f.capture('stroke');
    await finger.up();
    await tester.pumpAndSettle();
    expect(progress.fraction, inExclusiveRange(.22, .31));
    await swipe(f, .68);
    expect(f.repo.operations, isEmpty);
    await swipe(f, .70);
    expect(f.repo.home.care['pet'], 1);
  });

  for (final berry in [false, true]) {
    testWidgets(
      'feeding from the bowl, missed drop, successful drop, berry=$berry',
      (tester) async {
        final f = PetFixture(tester);
        await f.show();
        await f.tap('Кормить');
        if (!berry) await f.capture('treats');
        await f.tap(berry ? 'Ягодка' : 'Хрустяшки');
        final progress = entry(tester);
        final start = f.at(.8, .82);
        await tester.dragFrom(start, const Offset(0, -100));
        await tester.pumpAndSettle();
        expect(progress.count, 0);
        expect(f.repo.operations, isEmpty);
        final pieces = berry ? 1 : 3;
        for (var i = 1; i <= pieces; i++) {
          final finger = await tester.startGesture(start);
          await finger.moveTo(f.at(.54, .65));
          await tester.pump();
          if (i == 1) await f.capture(berry ? 'berry' : 'crunchies');
          expect(f.repo.operations, isEmpty);
          await finger.up();
          await tester.pumpAndSettle();
          expect(progress.count, i);
        }
        expect(f.repo.home.care['feed'], 1);
        expect(f.repo.operations, hasLength(1));
      },
    );
  }

  for (final reduce in [false, true]) {
    testWidgets(
      'slow movement returns the ball, 3 throws complete play, reduce=$reduce',
      (tester) async {
        final f = PetFixture(tester, reduce: reduce);
        await f.show();
        await f.tap('Играть');
        final progress = entry(tester);
        final ball = f.at(.225, .805);
        await tester.timedDragFrom(
          ball,
          const Offset(50, -20),
          const Duration(milliseconds: 800),
        );
        await tester.pumpAndSettle();
        expect(progress.count, 0);
        for (var i = 0; i < 3; i++) {
          expect(f.repo.operations, isEmpty);
          await tester.flingFrom(ball, const Offset(100, -90), 850);
          await tester.pump();
          if (!reduce) {
            await tester.pump(const Duration(milliseconds: 140));
            expect(progress.count, i);
            if (i == 0) await f.capture('flight');
          } else if (i == 0) {
            expect(progress.count, 1);
            await f.capture('play-reduced');
          }
          await tester.pumpAndSettle();
          expect(progress.count, i + 1);
        }
        expect(f.repo.home.care['play'], 1);
        expect(f.repo.operations, hasLength(1));
      },
    );
  }

  testWidgets('semantic actions and one long press count once per action', (
    tester,
  ) async {
    final f = PetFixture(tester, reduce: true);
    await f.show();
    await f.tap('Погладить');
    final progress = entry(tester);
    final finger = await tester.startGesture(f.at(.46, .69));
    await tester.pump(const Duration(milliseconds: 610));
    await tester.pump(const Duration(seconds: 3));
    await finger.up();
    await tester.pumpAndSettle();
    expect(progress.count, 1);
    expect(find.text('Ласка · 1 из 4'), findsOneWidget);
    for (final custom in [true, false, true]) {
      final node = tester.getSemantics(
        find.byKey(const ValueKey('pet-care-step')),
      );
      final data = node.getSemanticsData();
      expect(data.label, contains('Погладить'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      final action = data.customSemanticsActionIds!.single;
      final owner = node.owner!;
      final before = progress.count;
      if (custom) {
        owner.performAction(node.id, SemanticsAction.customAction, action);
      } else {
        owner.performAction(node.id, SemanticsAction.tap);
      }
      await tester.pumpAndSettle();
      expect(progress.count, before + 1, reason: 'custom=$custom');
    }
    expect(f.repo.home.care['pet'], 1);
    expect(f.repo.operations, hasLength(1));
  });

  testWidgets(
    'background, pointer cancel and a second finger cannot send care',
    (tester) async {
      final f = PetFixture(tester);
      await f.show();
      await f.tap('Кормить');
      await f.tap('Ягодка');
      final a = await tester.startGesture(f.at(.8, .82), pointer: 10);
      final b = await tester.startGesture(f.at(.8, .82), pointer: 11);
      await b.moveTo(f.at(.46, .7));
      await b.up();
      await a.cancel();
      await tester.pumpAndSettle();
      expect(f.repo.operations, isEmpty);
      final c = await tester.startGesture(f.at(.46, .69));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 8));
      await c.up();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(f.repo.operations, isEmpty);
      expect(entry(tester).count, 0);
      await f.tap('Отмена');
    },
  );

  testWidgets(
    'a partner update while stroking keeps progress and both rewards',
    (tester) async {
      final f = PetFixture(tester);
      await f.show();
      await f.tap('Погладить');
      await swipe(f, .64);
      final before = entry(tester).fraction;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      f.repo.home.careFor(PetCare.feed, 'bob', 120);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(entry(tester).fraction, before);
      await f.tap('Сделать сразу');
      expect(f.repo.home.balance, 50);
      expect(f.repo.home.care, {'feed': 1, 'pet': 1});
      expect(f.repo.home.lastActor, 'alice');
    },
  );

  testWidgets(
    'landscape at large text keeps both the stage and the quick action in reach',
    (tester) async {
      final f = PetFixture(
        tester,
        english: true,
        size: const Size(680, 320),
        scale: 1.75,
        reduce: true,
      );
      await f.show();
      await f.tap('Feed');
      await f.tap('Crunchies');
      expect(find.text('Finish now').hitTestable(), findsOneWidget);
      await f.capture('feed-landscape');
      final start = f.at(.8, .82);
      await tester.dragFrom(start, f.at(.45, .7) - start);
      await tester.pumpAndSettle();
      expect(entry(tester).count, 1);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'ball stays inside the room and returns to the rug from each corner',
    () {
      for (final p in [
        const Offset(.05, .05),
        const Offset(.9, .86),
        const Offset(.4, .7),
      ]) {
        for (final v in [
          const Offset(-3.9, .7),
          const Offset(.5, -3.3),
          const Offset(5, -.4),
        ]) {
          final flight = BallFlight(p, v);
          for (var i = 0; i <= 100; i++) {
            final t = i / 100;
            final pos = flight.at(t);
            expect(pos.dx, inInclusiveRange(.085, .915));
            expect(pos.dy, inInclusiveRange(.085, .825));
            expect(flight.petAt(t).dx.abs(), lessThanOrEqualTo(.12));
          }
          expect(flight.at(1), CareGeometry.rug);
        }
      }
    },
  );
}
