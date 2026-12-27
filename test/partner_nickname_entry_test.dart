import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/nickname_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connection_fixture.dart';
import 'support/mobile_preview.dart';

/// Регрессия: раньше диалог подписи оставался в коде, но исчезала кнопка.
/// Проверяем полный путь от карандаша рядом с именем до сохранённой подписи.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocaleService.instance.setLanguage(AppLanguage.ru);
    await NicknameService.instance.clear('member-first');
  });
  testWidgets(
    'tap the edit icon, save a nickname for this member and keep the original',
    (tester) async {
      final hub = ConnectionFixture(tester);
      await hub.show();
      await hub.tap(find.byTooltip(LocaleService.current.renamePartner));
      await tester.enterText(find.byType(TextField), 'Солнце');
      await hub.tap(find.text(LocaleService.current.save));
      expect(hub.pair.names, {'member-first': 'Солнце'});
      expect(hub.pair.partnerName, 'Маша');
      expect(find.text('Солнце'), findsOneWidget);
    },
  );

  testWidgets('a draft stays local when the active partner changes', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(find.byTooltip(LocaleService.current.renamePartner));
    await tester.enterText(find.byType(TextField), 'Солнце');
    await hub.pair.manager.switchToConnection(2);
    await tester.pumpAndSettle();
    await hub.tap(find.text(LocaleService.current.save));
    expect(hub.pair.names, isEmpty);
    expect(find.text('Кирилл'), findsOneWidget);
  });
  testWidgets(
    'a large keyboard leaves the nickname and cancel action reachable',
    (tester) async {
      final hub = ConnectionFixture(
        tester,
        size: const Size(320, 640),
        scale: 1.5,
        dark: true,
      );
      await hub.show();
      await hub.tap(find.byTooltip(LocaleService.current.renamePartner));
      await tester.enterText(find.byType(TextField), 'Солнце');
      tester.view.viewInsets = const FakeViewPadding(bottom: 520);
      await tester.pumpAndSettle();
      await hub.tap(find.text(LocaleService.current.cancel));
      expect(hub.pair.names, isEmpty);
    },
  );

  testWidgets('restore the original name after giving the partner a nickname', (
    tester,
  ) async {
    final hub = ConnectionFixture(tester);
    await hub.show();
    await hub.tap(find.byTooltip(LocaleService.current.renamePartner));
    await tester.enterText(find.byType(TextField), 'Солнце');
    await hub.tap(find.text(LocaleService.current.save));
    expect(find.text('Солнце'), findsOneWidget);
    await hub.tap(find.byTooltip(LocaleService.current.renamePartner));
    await hub.tap(find.text('Вернуть имя партнёра'));
    expect(hub.pair.names, isEmpty);
    expect(find.text('Маша'), findsOneWidget);
    expect(NicknameService.instance.get('member-first'), isEmpty);
    await hub.tap(find.byKey(const ValueKey('connection-picker')));
    expect(find.text('Солнце'), findsNothing);
  });
}
