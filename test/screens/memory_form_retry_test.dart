import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/memories/photo_batch.dart' show MemorySaveAborted;
import 'package:love_app/screens/memory_photo_form_screen.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import '../support/mobile_preview.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await LocaleService.instance.setLanguage(AppLanguage.ru);
    await loadMobileFonts();
  });
  for (final narrow in [false, true]) {
    testWidgets(
      'ошибка не закрывает форму, повтор сохраняет тот же ввод, узкий экран $narrow',
      (tester) async {
        final preview = MobilePreview(
          tester,
          size: narrow ? const Size(320, 680) : const Size(390, 844),
          scale: narrow ? 1.6 : 1,
        );
        final appTheme = narrow ? AppThemes.warmRoseDark : AppThemes.pink;
        final results = <String>[];
        final gate = Completer<void>();
        await tester.pumpWidget(
          preview.app(
            theme: ProfileTheme.themeFor(appTheme),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MemoryPhotoFormScreen(
                        theme: appTheme,
                        existing: const MemoryFormPrefill(
                          frames: [],
                          title: 'Утро у реки',
                          caption: 'Первая прогулка в июне',
                        ),
                        onSave:
                            ({
                              required type,
                              required title,
                              required caption,
                              required frames,
                              locationName,
                              latitude,
                              longitude,
                              required isAdult,
                              customDate,
                            }) async {
                              results.add('$title • $caption');
                              if (results.length == 1) {
                                await gate.future;
                                throw const MemorySaveAborted();
                              }
                            },
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final save = find.text(LocaleService.current.save);
        expect(save, findsOneWidget);
        await preview.capture(
          tester,
          narrow ? 'memory-narrow' : 'memory-editor',
        );
        await tester.tap(save);
        await tester.pump();
        expect(results, hasLength(1));
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(MemoryPhotoFormScreen), findsOneWidget);
        gate.complete();
        await tester.pumpAndSettle();
        expect(find.byType(MemoryPhotoFormScreen), findsOneWidget);
        expect(find.text('Утро у реки'), findsOneWidget);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(results, List.filled(2, 'Утро у реки • Первая прогулка в июне'));
        expect(find.text('open'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
