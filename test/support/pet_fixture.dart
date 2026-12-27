import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/features/pet_home/pet_home_model.dart';
import 'package:love_app/features/pet_home/pet_care_effects.dart';
import 'package:love_app/features/pet_home/pet_home_repository.dart';
import 'package:love_app/features/pet_home/pet_home_screen.dart';
import 'package:love_app/features/pet_home/pet_room.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mobile_preview.dart';

/// Synthetic shared home. Remember operation IDs just like the real repository.
class FixtureHome extends PetHomeRepository {
  FixtureHome()
    : super(
        pb: PocketBase('https://example.test'),
        codec: () async => null,
        uid: () => 'alice',
      ) {
    for (final id in ['monstera', 'daisies', 'frame']) {
      home.owned.add(id);
      home.equipped[petItem(id).slot] = id;
    }
  }

  PetHome home = PetHome();
  int revision = 0;
  bool failLoad = false, failWrite = false, lostResponse = false;
  Completer<void>? writing, reading, afterWrite;
  int reads = 0;
  final operations = <String?>[];
  final groups = <String>[];

  @override
  Future<PetHomeSnapshot> load(String group) async {
    reads++;
    await reading?.future;
    if (failLoad) throw StateError('offline');
    return PetHomeSnapshot(revision, home.copy());
  }

  @override
  Future<PetHomeSnapshot> change(
    String group,
    void Function(PetHome) mutate, {
    int xp = 0,
    String? operation,
  }) async {
    groups.add(group);
    operations.add(operation);
    await writing?.future;
    if (failWrite) throw StateError('offline');
    if (operation == null || !home.operations.contains(operation)) {
      final copy = home.copy()..creditActivity(xp);
      mutate(copy);
      if (operation != null) copy.remember(operation);
      home = copy;
      revision++;
    }
    final response = PetHomeSnapshot(revision, home.copy());
    await afterWrite?.future;
    if (lostResponse) throw StateError('lost response');
    return response;
  }
}

class PetFixture {
  PetFixture(
    this.tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    this.reduce = false,
    this.readOnly = false,
    this.dark = false,
    this.english = false,
  }) : preview = MobilePreview(tester, size: size, scale: scale);
  final WidgetTester tester;
  final MobilePreview preview;
  final FixtureHome repo = FixtureHome();
  final bool reduce, readOnly, dark, english;
  bool current = true;
  final connection = ValueNotifier<int>(0);
  void leavePair() {
    current = false;
    connection.value++;
  }

  final room = find.byType(PetRoom);

  Future<void> show({
    String group = 'home',
    bool underRoute = false,
    bool quick = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (quick) 'pet_home_quick_care': true,
    });
    await LocaleService.instance.setLanguage(
      english ? AppLanguage.en : AppLanguage.ru,
    );
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 40);
    tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 40);
    final app = PetHomeScreen(
      groupId: group,
      uid: 'alice',
      names: const {'alice': 'Саша', 'bob': 'Женя'},
      family: true,
      readOnly: readOnly,
      isCurrent: () => current,
      identityChanges: connection,
      pet: Image.asset('assets/images/mascots/lulu.webp', fit: BoxFit.contain),
      repository: repo,
      openGallery: () {},
      sharedXp: () => 0,
    );
    Widget child(BuildContext context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
      child: app,
    );
    await tester.pumpWidget(
      preview.app(
        theme: ThemeData(
          fontFamily: 'Onest',
          brightness: dark ? Brightness.dark : Brightness.light,
        ),
        home: Builder(
          builder: (context) => underRoute
              ? Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(
                      context,
                    ).push(MaterialPageRoute<void>(builder: child)),
                    child: const Text('Домой'),
                  ),
                )
              : child(context),
        ),
      ),
    );
    if (underRoute) {
      await tester.pumpAndSettle();
      await tester.tap(find.text('Домой'));
    }
    if (repo.reading == null) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      return;
    }
    if (const bool.fromEnvironment('MOBILE_PREVIEWS')) {
      final context = tester.element(find.byType(PetHomeScreen));
      await tester.runAsync(() async {
        await Future.wait(
          [
            'assets/images/mascots/lulu.webp',
            for (final id in [
              'room',
              'sofa',
              'rug_cream',
              'monstera',
              'daisies',
              'frame',
              'bowl',
              'strawberry',
              'sponge',
              'towel',
              'ball',
              'petting',
              'armchair',
            ])
              'assets/pet_home/$id.webp',
          ].map((asset) => precacheImage(AssetImage(asset), context)),
        );
        await Future.wait(
          [
            ...careAssets,
            'armchair',
            'bowl',
          ].map((name) => precacheImage(careImage(name), context)),
        );
      });
      await tester.pumpAndSettle();
    }
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
    });
  }

  Offset at(double x, double y) {
    final r = tester.getRect(room);
    return r.topLeft + Offset(r.width * x, r.height * y);
  }

  Future<void> tap(String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> capture(String name) => preview.capture(tester, 'pet-$name');
}
