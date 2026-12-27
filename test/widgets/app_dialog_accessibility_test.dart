import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/widgets/common/app_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mobile_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocaleService.instance.setLanguage(AppLanguage.ru);
  });

  Future<BuildContext> home(WidgetTester tester, Size size) async {
    final preview = MobilePreview(tester, size: size, scale: 1.75);
    await tester.pumpWidget(
      preview.app(
        theme: ThemeData(fontFamily: 'Onest'),
        home: const Scaffold(body: Text('Home')),
      ),
    );
    return tester.element(find.text('Home'));
  }

  Future<void> tapVisible(WidgetTester tester, Finder item) async {
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    expect(item.hitTestable(), findsOneWidget);
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(320, 568), const Size(640, 320)]) {
    testWidgets('long confirmations can still be cancelled in $size', (
      tester,
    ) async {
      final context = await home(tester, size);
      final result = AppDialog.confirm(
        context,
        title: 'Отключиться от Александры-Екатерины?',
        message: 'Подробное объяснение последствий для обоих участников. ' * 6,
        confirmLabel: 'Отключиться',
        destructive: true,
      );
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Отмена'));
      expect(await result, isFalse);
      expect(find.text('Home'), findsOneWidget);
    });
  }

  testWidgets('information stays dismissible with a large font', (
    tester,
  ) async {
    final context = await home(tester, const Size(320, 480));
    final result = AppDialog.info(
      context,
      icon: Icons.info_outline,
      title: 'Что произошло',
      message: 'Длинное сообщение об ошибке. ' * 11,
      buttonLabel: 'Понятно',
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Понятно'));
    await result;
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets(
    'keyboard resize preserves draft and actions above the system inset',
    (tester) async {
      final context = await home(tester, const Size(320, 568));
      final result = AppDialog.prompt(
        context,
        title: 'Переименовать участника',
        initial: 'Было',
        confirmLabel: 'Сохранить',
        label: 'Эту подпись видите только вы',
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '  Солнце  ');
      tester.view.viewInsets = const FakeViewPadding(bottom: 520);
      await tester.pumpAndSettle();
      expect(find.text('  Солнце  '), findsOneWidget);
      await tapVisible(tester, find.text('Сохранить'));
      expect(await result, 'Солнце');
    },
  );

  testWidgets('confirm is true only after explicit choice', (tester) async {
    final context = await home(tester, const Size(390, 844));
    final result = AppDialog.confirm(
      context,
      message: 'Подтверждаете?',
      confirmLabel: 'Продолжить',
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Продолжить'));
    expect(await result, isTrue);
  });

  testWidgets('blank draft cannot replace a title and dismiss returns null', (
    tester,
  ) async {
    final context = await home(tester, const Size(390, 844));
    final result = AppDialog.prompt(
      context,
      title: 'Заголовок',
      confirmLabel: 'Готово',
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '    ');
    await tapVisible(tester, find.text('Готово'));
    expect(find.byType(TextField), findsOneWidget);
    await tapVisible(tester, find.text('Отмена'));
    expect(await result, isNull);
  });
}
