import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/ui/feedback.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';

import '../support/mobile_preview.dart';

void main() {
  setUpAll(loadMobileFonts);
  for (final palette in [AppThemes.pink, AppThemes.warmRoseDark]) {
    for (final failure in [ForkFailure.network, ForkFailure.mediaPermission]) {
      testWidgets(
        'failure and action are readable on ${palette.name} for $failure',
        (t) async {
          final preview = MobilePreview(
            t,
            size: const Size(320, 640),
            scale: 2,
          );
          final theme = ProfileTheme.themeFor(palette);
          expect(theme.brightness, palette.brightness);
          var retries = 0;
          await t.pumpWidget(
            preview.app(
              theme: theme,
              home: const Scaffold(body: SizedBox()),
            ),
          );
          ForkNotice.failure(
            t.element(find.byType(SizedBox).first),
            failure,
            retry: () => retries++,
          );
          await t.pumpAndSettle();
          final bg = t.widget<SnackBar>(find.byType(SnackBar)).backgroundColor!;
          final content = find.descendant(
            of: find.byType(SnackBar),
            matching: find.byType(RichText),
          );
          expect(content, findsNWidgets(2));
          final ratios = <double>[];
          for (final item in t.renderObjectList<RenderParagraph>(content)) {
            final fg = item.text.style!.color!;
            final a = Color.alphaBlend(fg, bg).computeLuminance();
            final b = bg.computeLuminance();
            ratios.add((math.max(a, b) + 0.05) / (math.min(a, b) + 0.05));
          }
          expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
          if (failure == ForkFailure.network) {
            await preview.capture(t, 'notice-${theme.brightness.name}');
            await t.tap(find.byType(SnackBarAction));
            await t.pumpAndSettle();
            expect(retries, 1);
          }
          expect(t.takeException(), isNull);
        },
      );
    }
  }
}
