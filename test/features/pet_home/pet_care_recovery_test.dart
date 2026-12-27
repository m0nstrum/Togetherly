import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/features/pet_home/pet_home_model.dart';
import 'package:love_app/features/pet_home/pet_room.dart';

import '../../support/mobile_preview.dart';
import '../../support/pet_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);

  testWidgets('a long speech bubble stays below the app bar at 200 percent', (
    tester,
  ) async {
    final preview = MobilePreview(tester, size: const Size(320, 640), scale: 2);
    const line =
        'Александра-Екатерина, моя добрая подруга, спасибо за самый уютный вечер на свете!';
    await tester.pumpWidget(
      preview.app(
        theme: ThemeData(fontFamily: 'Onest'),
        home: Scaffold(
          appBar: AppBar(title: const Text('Наш дом')),
          body: SingleChildScrollView(
            child: PetRoom(
              home: PetHome(),
              pet: Image.asset('assets/images/mascots/lulu.webp'),
              speech: line,
              action: PetCare.pet,
              speechLabel: 'Питомец говорит',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(line)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy),
    );
    expect(
      find.bySemanticsLabel(RegExp('Питомец говорит.*Александра')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final reduce in [false, true]) {
    testWidgets('a fresh room plays the response once, reduce=$reduce', (
      tester,
    ) async {
      final f = PetFixture(tester, reduce: reduce);
      await f.show();
      await f.tap('Играть');
      await tester.tap(find.text('Сделать сразу'));
      await tester.pump();
      await tester.pump();
      final mascot = find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName.endsWith('/lulu.webp'),
      );
      final start = tester.getCenter(mascot);
      await tester.pump(const Duration(milliseconds: 100));
      final second = tester.getCenter(mascot);
      expect((second - start).distance, reduce ? 0 : greaterThan(2));
      if (!reduce) await f.capture('success');
      await tester.pump(const Duration(milliseconds: 1900));
      expect((tester.getCenter(mascot) - start).distance, lessThan(.01));
      expect(f.repo.operations, hasLength(1));
      await tester.pump(const Duration(seconds: 8));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'a stale route while loading is recoverable and hides all controls',
    (tester) async {
      final f = PetFixture(tester);
      f.repo.reading = Completer<void>();
      await f.show(underRoute: true);
      f.leavePair();
      f.repo.reading!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(PetRoom), findsNothing);
      expect(find.textContaining('Связь изменилась'), findsOneWidget);
      expect(find.byTooltip('Обращения питомца'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Домой'), findsOneWidget);
    },
  );

  for (final section in [
    'Помыть',
    'Кормить',
    'Обустроить',
    'Обращения питомца',
  ]) {
    testWidgets(
      'connection changes while open, hide the old room and $section',
      (tester) async {
        final f = PetFixture(tester);
        await f.show(underRoute: true);
        if (section == 'Обращения питомца') {
          await tester.tap(find.byTooltip(section));
          await tester.pumpAndSettle();
        } else {
          await f.tap(section);
        }
        f.leavePair();
        await tester.pumpAndSettle();
        expect(find.textContaining('Связь изменилась'), findsOneWidget);
        expect(find.byType(PetRoom), findsNothing);
        expect(find.text('Сделать сразу'), findsNothing);
        expect(find.text('Ягодка'), findsNothing);
        expect(find.text('Купить'), findsNothing);
        expect(find.textContaining('Саша'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Домой'), findsOneWidget);
      },
    );
  }

  testWidgets('resume during save queues exactly one fresh snapshot after it', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show();
    final count = f.repo.reads;
    f.repo.afterWrite = Completer<void>();
    await f.tap('Погладить');
    await tester.tap(find.text('Сделать сразу'));
    await tester.pump();
    expect(f.repo.home.care['pet'], 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    f.repo.home.careFor(
      PetCare.wash,
      'bob',
      DateTime.now().millisecondsSinceEpoch + 100,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    f.repo.afterWrite!.complete();
    await tester.pumpAndSettle();
    expect(f.repo.reads, count + 1);
    expect(find.text('50 очков уюта'), findsOneWidget);
    expect(f.repo.operations, hasLength(1));
  });

  testWidgets('initial offline error and recovery at landscape 200 percent', (
    tester,
  ) async {
    final f = PetFixture(
      tester,
      size: const Size(680, 320),
      scale: 2,
      dark: true,
    );
    f.repo.failLoad = true;
    await f.show();
    expect(tester.takeException(), isNull);
    f.repo.failLoad = false;
    await f.tap('Попробовать снова');
    expect(find.byType(PetRoom), findsOneWidget);
  });

  testWidgets(
    'a successful refresh settles a lost response without a second write',
    (tester) async {
      final f = PetFixture(tester);
      await f.show();
      f.repo.lostResponse = true;
      await f.tap('Погладить');
      await f.tap('Сделать сразу');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Повторить'), findsNothing);
      expect(f.repo.operations, hasLength(1));
      expect(find.text('45 очков уюта'), findsOneWidget);
    },
  );
}
