import 'package:flutter/material.dart';
import 'dart:ui' show SemanticsAction;
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import '../support/mobile_preview.dart';
import 'package:love_app/dict_strings.dart';
import 'package:love_app/models/home_layout.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:love_app/screens/home/home_action_buttons.dart';
import 'package:love_app/theme/app_palettes.dart';

/// Кнопка фото делает две разные вещи: тап снимает кадр, удержание пишет
/// ролик. Жесты легко разъезжаются при правках анимации нажатия, поэтому
/// проверяются оба.
void main() {
  setUpAll(loadMobileFonts);
  Widget host({
    required VoidCallback onPost,
    VoidCallback? onPostHold,
    bool paired = true,
    bool compact = false,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: HomeActionButtons(
          theme: buildAppTheme(kPalettes[0], Brightness.light),
          isPaired: paired,
          hidden: compact ? {HomeAction.calendar} : const {},
          myMoodImagePath: '',
          onDraw: () {},
          onMood: () {},
          onCalendar: () {},
          onPost: onPost,
          onPostHold: onPostHold,
        ),
      ),
    );
  }

  testWidgets('тап зовёт снимок, удержание — ролик', (tester) async {
    var taps = 0;
    var holds = 0;
    await tester.pumpWidget(
      host(onPost: () => taps++, onPostHold: () => holds++),
    );

    // Кнопка фото — четвёртая в ряду.
    final photo = find.bySemanticsLabel(LocaleService.current.camera);

    await tester.tap(photo);
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 1);
    expect(holds, 0);

    await tester.longPress(photo);
    await tester.pump(const Duration(milliseconds: 300));
    expect(holds, 1);
    expect(taps, 1, reason: 'удержание не должно считаться тапом');
  });

  testWidgets('без пары кнопки молчат', (tester) async {
    var taps = 0;
    var holds = 0;
    await tester.pumpWidget(
      host(onPost: () => taps++, onPostHold: () => holds++, paired: false),
    );

    // Ряд без пары рисуется приглушённым, но не отвечает: все четыре кнопки
    // пишут в коллекции с `group_id`, и без партнёра любое нажатие потерялось
    // бы молча. Приглашение вместо ряда ставит уже главный экран.
    final photo = find.bySemanticsLabel(LocaleService.current.camera);
    await tester.tap(photo);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.longPress(photo);
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 0);
    expect(holds, 0);
  });

  for (final compact in [true, false]) {
    testWidgets('camera action and video shortcut, compact $compact', (
      t,
    ) async {
      var taps = 0;
      var holds = 0;
      final label = LocaleService.current.camera;
      final video = find.bySemanticsLabel(trKey('snapRecord'));
      for (final enabled in [true, false]) {
        await t.pumpWidget(
          host(
            paired: enabled,
            compact: compact,
            onPost: () => taps++,
            onPostHold: () => holds++,
          ),
        );
        await t.pumpAndSettle();
        final finder = find.bySemanticsLabel(label);
        final node = t.getSemantics(finder);
        final data = node.getSemanticsData();
        expect(data.hasAction(SemanticsAction.tap), enabled);
        expect(
          t
              .getSemantics(video)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          enabled,
        );
        await t.tap(video);
        if (enabled) {
          expect(holds, 1);
          expect(taps, 0);
        } else {
          await t.tap(finder);
          await t.longPress(finder);
          expect(taps, 0);
          expect(holds, 1);
        }
      }
    });
  }

  for (final dark in [true, false]) {
    testWidgets(
      'photo and video have separate 48 dp targets on a 320 dp phone ($dark)',
      (t) async {
        final view = MobilePreview(t, size: const Size(320, 420), scale: 2);
        final theme = dark ? AppThemes.warmRoseDark : AppThemes.pink;
        await t.pumpWidget(
          view.app(
            theme: ProfileTheme.themeFor(theme),
            home: Scaffold(
              backgroundColor: theme.bgGradient.first,
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: HomeActionButtons(
                    theme: theme,
                    isPaired: true,
                    myMoodImagePath: '',
                    onDraw: () {},
                    onMood: () {},
                    onCalendar: () {},
                    onPost: () {},
                    onPostHold: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        for (final label in [
          LocaleService.current.camera,
          trKey('snapRecord'),
        ]) {
          final size = t.getSize(find.bySemanticsLabel(label));
          expect(size.height, greaterThanOrEqualTo(48));
          expect(size.width, greaterThanOrEqualTo(48));
        }
        await view.capture(t, dark ? 'camera-actions-dark' : 'camera-actions');
      },
    );
  }
}
