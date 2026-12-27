import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:love_app/features/pet_home/pet_home_model.dart';
import 'package:love_app/features/pet_home/pet_room.dart';

import '../../support/mobile_preview.dart';
import '../../support/pet_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);
  for (final small in [false, true]) {
    testWidgets('room keeps care accessible at compact=$small', (tester) async {
      final f = PetFixture(
        tester,
        size: small ? const Size(320, 640) : const Size(390, 844),
        scale: small ? 2 : 1,
        reduce: small,
        dark: small,
      );
      await f.show();
      await f.capture(small ? 'home-small' : 'home');
      expect(find.byType(PetRoom), findsOneWidget);
      await f.tap('Помыть');
      expect(f.repo.operations, isEmpty);
      expect(find.text('Сделать сразу').hitTestable(), findsOneWidget);
      await f.capture(small ? 'wash-small' : 'wash');
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await f.tap('Сделать сразу');
      expect(f.repo.home.care['wash'], 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cancel and system back do not spend a care or leave the room', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show(underRoute: true);
    await f.tap('Погладить');
    await tester.dragFrom(f.at(.33, .64), f.at(.57, .64) - f.at(.33, .64));
    await tester.pumpAndSettle();
    expect(f.repo.operations, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Кормить'), findsOneWidget);
    expect(f.repo.operations, isEmpty);
    await f.tap('Играть');
    await f.tap('Отмена');
    expect(f.repo.operations, isEmpty);
    await tester.tapAt(f.at(.46, .69));
    await tester.pumpAndSettle();
    expect(f.repo.operations, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Домой'), findsOneWidget);
  });

  testWidgets(
    'lost response retry keeps the original operation and gives just one reward',
    (tester) async {
      final f = PetFixture(tester);
      await f.show();
      f.repo.lostResponse = true;
      await f.tap('Погладить');
      await f.tap('Сделать сразу');
      expect(f.repo.operations.single, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(f.repo.home.balance, 45);
      expect(find.text('Повторить'), findsOneWidget);
      await f.capture('retry');
      f.repo.lostResponse = false;
      await f.tap('Повторить');
      expect(f.repo.operations.length, 2);
      expect(f.repo.operations.toSet().length, 1);
      expect(f.repo.revision, 1);
      expect(f.repo.home.care['pet'], 1);
      expect(find.text('45 очков уюта'), findsOneWidget);
    },
  );

  testWidgets('no repeated submit while waiting for the server', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show();
    await f.tap('Играть');
    f.repo.writing = Completer<void>();
    final immediate = find.text('Сделать сразу');
    await tester.tap(immediate);
    await tester.tap(immediate);
    await tester.pump();
    expect(f.repo.operations.length, 1);
    expect(find.text('Сохраняем…'), findsOneWidget);
    f.repo.writing!.complete();
    await tester.pumpAndSettle();
    expect(f.repo.home.care['play'], 1);
    expect(find.text('Сохраняем…'), findsNothing);
  });

  testWidgets(
    'changing connection during care will not write for either pair',
    (tester) async {
      final f = PetFixture(tester);
      await f.show();
      await f.tap('Помыть');
      f.current = false;
      await f.tap('Сделать сразу');
      expect(f.repo.operations, isEmpty);
      expect(find.textContaining('Связь изменилась'), findsOneWidget);
    },
  );

  testWidgets('one-tap care is optional, local, and works for all actions', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show();
    const toggle = 'Уход одним нажатием';
    await f.tap(toggle);
    expect(f.repo.operations, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('pet_home_quick_care'), isTrue);
    for (final label in ['Кормить', 'Помыть', 'Играть', 'Погладить']) {
      await f.tap(label);
      expect(find.text('Сделать сразу'), findsNothing);
      expect(find.text('Чем угостим?'), findsNothing);
    }
    expect(f.repo.home.care, {'feed': 1, 'wash': 1, 'play': 1, 'pet': 1});
    expect(f.repo.operations.toSet(), hasLength(4));
    await f.tap(toggle);
    expect(prefs.getBool('pet_home_quick_care'), isFalse);
    await f.tap('Играть');
    expect(find.text('Сделать сразу'), findsOneWidget);
    expect(f.repo.operations, hasLength(4));
  });

  testWidgets('a saved one-tap choice still lets you retry after an outage', (
    tester,
  ) async {
    final f = PetFixture(tester);
    await f.show(quick: true);
    f.repo.failWrite = true;
    await f.tap('Кормить');
    expect(find.text('Повторить'), findsOneWidget);
    f.repo.failWrite = false;
    await f.tap('Повторить');
    expect(f.repo.operations, hasLength(2));
    expect(f.repo.operations[0], f.repo.operations[1]);
    expect(f.repo.home.care['feed'], 1);
  });

  testWidgets('archived homes stay read-only and keep the original decor', (
    tester,
  ) async {
    final f = PetFixture(tester, readOnly: true);
    await f.show();
    await f.tap('Помыть');
    expect(find.text('Сделать сразу'), findsNothing);
    expect(f.repo.operations, isEmpty);
    expect(f.repo.home.equipped[PetSlot.plant], 'monstera');
    expect(find.text('Уход одним нажатием'), findsNothing);
  });
}
