import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/models/connection.dart';
import 'package:love_app/models/invite_code_state.dart';
import 'package:love_app/screens/connect_partner_screen/connection_bar.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:qr_flutter/qr_flutter.dart';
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
  ConnectionFixture invite(WidgetTester tester, {bool small = false}) {
    final hub = ConnectionFixture(
      tester,
      size: small ? const Size(320, 680) : const Size(390, 844),
      scale: small ? 1.5 : 1,
      dark: small,
    );
    hub.pair.manager.connections[1] = Connection(id: 'first');
    return hub;
  }

  final settings = find.byKey(const ValueKey('connection-settings'));
  for (final small in [true, false]) {
    testWidgets('invite works from a confirmed code, compact=$small', (
      tester,
    ) async {
      final hub = invite(tester, small: small);
      await hub.show();
      await hub.capture(small ? 'invite-small' : 'invite');
      expect(hub.pair.regenerations, 0);
      expect(hub.pair.checks, 0);
      expect(find.text('AB23XY'), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await hub.tap(find.text(LocaleService.current.showQr));
      expect(find.byType(QrImageView), findsOneWidget);
      await hub.capture(small ? 'qr-small' : 'qr');
      await hub.tap(find.text(LocaleService.current.done));
      expect(find.byType(QrImageView), findsNothing);
    });
  }

  for (final input in {
    'tethered://invite/ZZ22BB#s=example&f=sample': 'ZZ22BB',
    'wait 2345': 'WAIT2345',
    'АК-22МН': 'AK22MH',
  }.entries) {
    testWidgets(
      'valid manual input ${input.value} leaves the field as only the normalized code',
      (tester) async {
        final hub = invite(tester);
        await hub.show();
        await hub.tap(find.text(LocaleService.current.haveACode));
        await tester.enterText(find.byType(TextField), input.key);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          input.value,
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(hub.pair.accepts, [input.value]);
      },
    );
  }

  testWidgets(
    'invalid or partial manual input does not start an acceptance request',
    (tester) async {
      final hub = invite(tester, small: true);
      await hub.show();
      await hub.tap(find.text(LocaleService.current.haveACode));
      await tester.enterText(find.byType(TextField), 'ABC');
      await hub.tap(find.text(LocaleService.current.connectPartnerBtn));
      expect(hub.pair.accepts, isEmpty);
      expect(
        find.text(LocaleService.current.invalidCodeTryAgain),
        findsOneWidget,
      );
      await hub.capture('invalid-small');
    },
  );

  testWidgets(
    'a ready code is not reported as regenerated if the network failed',
    (tester) async {
      final hub = invite(tester);
      hub.pair.offline = true;
      await hub.show();
      await hub.tap(find.byTooltip(LocaleService.current.regenerate));
      expect(hub.pair.regenerations, 1);
      expect(find.text(LocaleService.current.newCodeGenerated), findsNothing);
      expect(find.text('AB23XY'), findsOneWidget);
      expect(find.textContaining('Прежний код'), findsOneWidget);
    },
  );

  testWidgets(
    'unconfirmed device code stays private until a successful retry',
    (tester) async {
      final hub = invite(tester);
      hub.pair.offline = true;
      hub.pair.codeState = InviteCodeState.pending;
      await hub.show(settle: false);
      expect(hub.pair.checks, 1);
      expect(find.text('AB23XY'), findsNothing);
      expect(
        find.text(LocaleService.current.inviteCodeLoading),
        findsOneWidget,
      );
      await hub.capture('invite-offline');
      hub.pair.offline = false;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(hub.pair.checks, 2);
      expect(find.text('AB23XY'), findsOneWidget);
    },
  );

  testWidgets('a backgrounded app pauses checks, then retries once on resume', (
    tester,
  ) async {
    final hub = invite(tester);
    hub.pair.offline = true;
    hub.pair.codeState = InviteCodeState.pending;
    await hub.show(settle: false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 2));
    expect(hub.pair.checks, 1);
    hub.pair.offline = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(hub.pair.checks, 2);
    expect(find.text('AB23XY'), findsOneWidget);
  });

  testWidgets(
    'server refusal replaces generic code error, input survives retries',
    (tester) async {
      final hub = invite(tester);
      hub.pair.failure = 'В этой группе нет места';
      await hub.show();
      await hub.tap(find.text(LocaleService.current.haveACode));
      await tester.enterText(find.byType(TextField), 'OTHER2');
      final button = find.text(LocaleService.current.connectPartnerBtn);
      await hub.tap(button);
      expect(find.text(hub.pair.failure!), findsOneWidget);
      expect(
        find.text(LocaleService.current.invalidCodeTryAgain),
        findsNothing,
      );
      expect(find.text('OTHER2'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'GOOD22');
      await tester.pumpAndSettle();
      expect(find.text(hub.pair.failure!), findsNothing);
      hub.pair.response = Completer<bool>();
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump();
      expect(hub.pair.accepts, ['OTHER2', 'GOOD22']);
      hub.pair.response!.complete(false);
      await tester.pumpAndSettle();
      expect(find.text(hub.pair.failure!), findsOneWidget);
    },
  );

  testWidgets('transport failure is recoverable without losing a valid code', (
    tester,
  ) async {
    final hub = invite(tester);
    hub.pair.throwOnAccept = true;
    await hub.show();
    await hub.tap(find.text(LocaleService.current.haveACode));
    await tester.enterText(find.byType(TextField), 'OTHER2');
    final button = find.text(LocaleService.current.connectPartnerBtn);
    await hub.tap(button);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Проверьте соединение'), findsOneWidget);
    expect(find.text('OTHER2'), findsOneWidget);
    hub.pair.throwOnAccept = false;
    await hub.tap(button);
    expect(hub.pair.accepts, ['OTHER2', 'OTHER2']);
  });

  testWidgets(
    'requesting a waiting place shows pending rather than code not found',
    (tester) async {
      final hub = invite(tester);
      await hub.show();
      await hub.tap(find.text(LocaleService.current.haveACode));
      await tester.enterText(find.byType(TextField), 'TEST2345');
      await hub.tap(find.text(LocaleService.current.connectPartnerBtn));
      expect(hub.pair.awaitingApproval, isTrue);
      expect(
        find.text(LocaleService.current.waitingPendingTitle).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.text(LocaleService.current.invalidCodeTryAgain),
        findsNothing,
      );
      expect(find.text(LocaleService.current.codeNotFound), findsNothing);
      await hub.capture('approval');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('pending approval never polls concurrently or while suspended', (
    tester,
  ) async {
    final hub = invite(tester);
    hub.pair.waiting = true;
    hub.pair.claim = Completer<String>();
    await hub.show();
    await tester.pump(const Duration(seconds: 6));
    expect(hub.pair.polls, 1);
    await tester.pump(const Duration(seconds: 16));
    expect(hub.pair.polls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    hub.pair.claim!.complete('pending');
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(hub.pair.polls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(hub.pair.polls, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed clipboard writes never announce a copied code', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final hub = invite(tester);
    await hub.show();
    await hub.tap(find.byTooltip(LocaleService.current.copy));
    expect(find.text(LocaleService.current.codeCopied), findsNothing);
    expect(find.textContaining('Не удалось скопировать'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  testWidgets('a pending request stays visible on return to a paired tab', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    hub.pair.waiting = true;
    await hub.show();
    expect(
      find.text(LocaleService.current.waitingPendingTitle),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
    expect(hub.pair.polls, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('leaving an offline invitation stops its retries', (
    tester,
  ) async {
    final hub = invite(tester);
    hub.pair.offline = true;
    hub.pair.codeState = InviteCodeState.pending;
    await hub.show(settle: false);
    await hub.pair.manager.switchToConnection(2);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(hub.pair.checks, 1);
    expect(find.text('Кирилл'), findsOneWidget);
  });

  testWidgets('an open QR becomes unavailable after a pair change', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(settings);
    await hub.tap(find.byKey(const ValueKey(ConnectionAction.qr)));
    expect(find.byType(QrImageView), findsOneWidget);
    await hub.pair.manager.switchToConnection(2);
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text(LocaleService.current.share), findsNothing);
  });

  testWidgets('an empty slot cannot be removed once it has become a pair', (
    tester,
  ) async {
    final hub = invite(tester);
    await hub.show();
    await hub.tap(settings);
    await hub.tap(find.byKey(const ValueKey(ConnectionAction.remove)));
    hub.pair.manager.activeConnection
      ..isPaired = true
      ..pairId = 'new';
    await hub.tap(find.text(LocaleService.current.delete));
    expect(hub.pair.manager.removals, 0);
  });
}
