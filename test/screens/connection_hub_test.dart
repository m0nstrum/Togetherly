import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/screens/connect_partner_screen/connected_view.dart';
import 'package:love_app/screens/connect_partner_screen/connection_bar.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/connection_fixture.dart';
import '../support/mobile_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocaleService.instance.setLanguage(AppLanguage.ru);
  });
  final picker = find.byKey(const ValueKey('connection-picker'));
  final manage = find.byKey(const ValueKey('connection-settings'));
  final disconnect = find.byKey(const ValueKey(ConnectionAction.disconnect));

  for (final small in [false, true]) {
    testWidgets(
      'chat is reachable between home header and navigation, compact=$small',
      (tester) async {
        final hub = ConnectionFixture(
          tester,
          name: small ? 'Александра-Екатерина' : 'Маша',
          size: small ? const Size(320, 680) : const Size(390, 844),
          scale: small ? 1.5 : 1,
          dark: small,
        );
        await hub.show(shell: true);
        await hub.capture(small ? 'home-small' : 'home');
        expect(find.text('Новые сообщения').hitTestable(), findsOneWidget);
        await tester.drag(find.text('Новые сообщения'), const Offset(0, -800));
        await tester.pumpAndSettle();
        expect(find.text('Управление связью').hitTestable(), findsOneWidget);
      },
    );
  }

  for (final small in [false, true]) {
    testWidgets('paired screen, compact=$small', (tester) async {
      final hub = ConnectionFixture(
        tester,
        name: small ? 'Александра-Екатерина' : 'Маша',
        size: small ? const Size(320, 680) : const Size(390, 844),
        scale: small ? 1.5 : 1,
        dark: small,
      );
      await hub.show();
      await hub.capture(small ? 'after-small' : 'after');
      expect(find.text(hub.pair.partnerName), findsOneWidget);
      expect(find.text('342 дня вместе'), findsOneWidget);
      expect(find.text('Новые сообщения'), findsOneWidget);
      expect(find.text(LocaleService.current.online), findsOneWidget);
      expect(disconnect, findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await hub.tap(manage);
      await hub.capture(small ? 'settings-small' : 'settings');
      expect(disconnect, findsOneWidget);
      await hub.tap(disconnect);
      await hub.capture(small ? 'disconnect-small' : 'disconnect');
      expect(find.textContaining(hub.pair.partnerName), findsWidgets);
      expect(find.textContaining('Переписка, воспоминания'), findsOneWidget);
      await hub.tap(find.text(LocaleService.current.cancel));
      expect(hub.pair.disconnects, 0);
      expect(hub.pair.manager.removals, 0);
    });
  }

  testWidgets('only opens the chosen action and respects the wishes flag', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    expect(hub.opened, isEmpty);
    await hub.tap(find.text('Скучаю'));
    await hub.tap(find.text('Прикосновение'));
    await hub.tap(find.text('Хочу с тобой'));
    expect(hub.opened, ['miss', 'touch', 'wishes']);
    await hub.show(wishes: false);
    expect(find.text('Хочу с тобой'), findsNothing);
  });

  testWidgets(
    'hold never deletes and a stale confirmation cannot split the next pair',
    (tester) async {
      final hub = ConnectionFixture(tester);
      await hub.show();
      await tester.longPress(picker);
      await tester.pumpAndSettle();
      expect(disconnect, findsOneWidget);
      expect(find.textContaining('Переписка, воспоминания'), findsNothing);
      expect(hub.pair.manager.removals, 0);
      expect(hub.pair.disconnects, 0);
      await hub.tap(disconnect);
      await hub.pair.manager.switchToConnection(2);
      await tester.pumpAndSettle();
      await hub.tap(find.text(LocaleService.current.disconnect));
      expect(hub.pair.disconnects, 0);
      expect(find.text('Кирилл'), findsOneWidget);
    },
  );

  testWidgets('disconnect failure keeps the connection and explains retry', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(manage);
    await hub.tap(disconnect);
    await hub.tap(find.text(LocaleService.current.disconnect));
    expect(hub.pair.disconnects, 1);
    expect(find.textContaining('Не получилось отключиться'), findsOneWidget);
    expect(find.text('Маша'), findsOneWidget);
  });

  testWidgets('switching by name or swiping never reuses unread or presence', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    hub.pair.manager.notifyListeners();
    await tester.pumpAndSettle();
    expect(
      hub.signals.watched,
      unorderedEquals(['member-first', 'badge-member-first', 'first']),
    );
    await hub.tap(picker);
    await hub.capture('picker');
    await hub.tap(find.byKey(const ValueKey('connection-second')));
    expect(find.text('Кирилл'), findsOneWidget);
    expect(find.text('Новые сообщения'), findsNothing);
    expect(find.text(LocaleService.current.online), findsNothing);
    expect(find.text(LocaleService.current.offline), findsNothing);
    hub.signals.secondPresence.add(false);
    hub.signals.secondUnread.add(true);
    await tester.pumpAndSettle();
    expect(find.text(LocaleService.current.offline), findsOneWidget);
    expect(find.text('Новые сообщения'), findsOneWidget);
    await tester.fling(picker, const Offset(-90, 0), 750);
    await tester.pumpAndSettle();
    expect(find.text('Маша'), findsOneWidget);
    expect(hub.signals.secondPresence.hasListener, isFalse);
    expect(hub.signals.secondUnread.hasListener, isFalse);
  });

  testWidgets(
    'without a group ID the chat is locked and there are no actions',
    (tester) async {
      final hub = ConnectionFixture(tester);
      hub.pair.manager.activeConnection.pairId = '';
      await hub.show();
      expect(
        find.text(LocaleService.current.chatWaitsForPartner),
        findsOneWidget,
      );
      expect(find.text('Прикосновение'), findsNothing);
      expect(find.text('Скучаю'), findsNothing);
      expect(hub.signals.watched, isNot(contains('')));
    },
  );

  testWidgets('slow disconnect locks repeated taps until the result', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    final answer = Completer<bool>();
    hub.pair.response = answer;
    await hub.show();
    await hub.tap(manage);
    await hub.tap(disconnect);
    await tester.tap(find.text(LocaleService.current.disconnect));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(hub.pair.disconnects, 1);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(manage.hitTestable(), findsNothing);
    answer.complete(false);
    await tester.pumpAndSettle();
    expect(manage.hitTestable(), findsOneWidget);
    expect(hub.pair.disconnects, 1);
    expect(find.textContaining('Не получилось отключиться'), findsOneWidget);
  });

  testWidgets('switching pairs cannot change relationship from a stale sheet', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(find.byKey(const ValueKey('connection-relationship')));
    await hub.pair.manager.switchToConnection(2);
    await tester.pumpAndSettle();
    await hub.tap(find.text(LocaleService.current.friends));
    expect(hub.pair.edits, isEmpty);
  });

  testWidgets('relationship choice for the current partner still works', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(find.byKey(const ValueKey('connection-relationship')));
    await hub.tap(find.text(LocaleService.current.friends));
    expect(hub.pair.edits, ['first']);
  });

  testWidgets('picker has an accessible name and current selection', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    expect(
      find.bySemanticsLabel(RegExp('Выбрать связь.*Маша')),
      findsOneWidget,
    );
    await hub.tap(picker);
    await hub.tap(find.byKey(const ValueKey('connection-second')));
    expect(
      find.bySemanticsLabel(RegExp('Выбрать связь.*Кирилл')),
      findsOneWidget,
    );
  });

  for (final language in [AppLanguage.en, AppLanguage.de]) {
    testWidgets('long translation $language at 175 percent and landscape', (
      tester,
    ) async {
      LocaleService.allLanguagesForTests = true;
      addTearDown(() => LocaleService.allLanguagesForTests = false);
      await LocaleService.instance.setLanguage(language);
      final hub = ConnectionFixture(
        tester,
        name: 'Maximilian-Alexander',
        size: const Size(640, 320),
        scale: 1.75,
      );
      await hub.show();
      await hub.capture('${language.name}-landscape');
      await hub.tap(manage);
      await hub.tap(disconnect);
      expect(find.byType(CloseButton).hitTestable(), findsOneWidget);
      await hub.tap(find.byType(CloseButton));
      expect(hub.pair.disconnects, 0);
    });
  }

  testWidgets(
    'a cached avatar shape outside the current list falls back to the default',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'avatar_shape_member-first': 100000,
        'avatar_shape_member-second': 'old format',
      });
      final hub = ConnectionFixture(tester);
      await hub.show();
      await hub.tap(find.bySemanticsLabel('Изменить форму аватара'));
      final p = await SharedPreferences.getInstance();
      expect(p.getInt('avatar_shape_member-first'), lessThan(100000));
    },
  );

  test('anniversary ignores clock time and crosses the calendar year', () {
    expect(
      daysUntilAnniversary(
        DateTime(2013, 3, 28, 21),
        DateTime(2026, 3, 28, 23),
      ),
      0,
    );
    expect(
      daysUntilAnniversary(DateTime(2013, 1, 1), DateTime(2026, 12, 31, 23)),
      1,
    );
    expect(
      daysUntilAnniversary(DateTime(2013, 3, 30), DateTime(2026, 3, 28)),
      2,
    );
  });
}
