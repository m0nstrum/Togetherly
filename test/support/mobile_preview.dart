import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

/// Render the app's variable fonts rather than the test runner's square glyphs.
Future<void> loadMobileFonts() async {
  for (final family in ['Onest', 'Unbounded', 'MaterialIcons']) {
    final path = family == 'MaterialIcons'
        ? 'fonts/MaterialIcons-Regular.otf'
        : 'assets/fonts/$family.ttf';
    await (FontLoader(family)..addFont(rootBundle.load(path))).load();
  }
}

/// A phone viewport with real text scaling. Only synthetic fixtures belong
/// here. PNG export is opt-in and writes exclusively to the build directory.
class MobilePreview {
  MobilePreview(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  final _key = GlobalKey();

  Widget app({required ThemeData theme, required Widget home, Locale? locale}) {
    return MaterialApp(
      theme: theme,
      locale: locale,
      supportedLocales: [locale ?? const Locale('en')],
      localizationsDelegates: locale == null
          ? null
          : GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      builder: (_, child) => RepaintBoundary(key: _key, child: child),
      home: home,
    );
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (!const bool.fromEnvironment('MOBILE_PREVIEWS')) return;
    if (!RegExp(r'^[a-z0-9_-]+$').hasMatch(name)) {
      throw ArgumentError.value(name);
    }
    await tester.runAsync(() async {
      final boundary =
          _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory('build/mobile-previews')
          ..createSync(recursive: true);
        File(
          '${dir.path}/$name.png',
        ).writeAsBytesSync(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }
}
