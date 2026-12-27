import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:love_app/models/connection.dart';
import 'package:love_app/screens/home/home_bottom_nav.dart';
import 'package:love_app/screens/home/home_header.dart';
import 'package:love_app/services/avatar_frames.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/offline/connectivity_service.dart';
import 'package:love_app/services/offline/local_store.dart';
import 'package:love_app/services/pocketbase_service.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:love_app/widgets/common/animations.dart' show NavBarItem;
import 'package:pocketbase/pocketbase.dart';
import 'package:sembast/sembast_memory.dart' show databaseFactoryMemory;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/connection_fixture.dart';
import '../support/mobile_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadMobileFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LocaleService.allLanguagesForTests = true;
    await LocaleService.instance.setLanguage(AppLanguage.ru);
  });
  tearDown(() => LocaleService.allLanguagesForTests = false);

  Finder fullLabel(WidgetTester t, Type parent, String label) {
    final finder = find.descendant(
      of: find.byType(parent),
      matching: find.text(label),
    );
    final text = t.renderObject<RenderBox>(finder);
    expect(
      text.size.width,
      greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity) - .5),
      reason: label,
    );
    return finder;
  }

  for (final scale in [1.5, 2.0]) {
    testWidgets(
      'relationship and navigation labels fit at 320 dp, scale $scale',
      (t) async {
        final hub = ConnectionFixture(
          t,
          name: 'Александра-Екатерина',
          size: Size(320, scale == 2 ? 568 : 680),
          scale: scale,
          dark: scale == 1.5,
        );
        await hub.show(shell: true);
        await hub.capture('labels-${(scale * 100).round()}');
        fullLabel(t, HomeHeader, 'Вместе');
        fullLabel(t, HomeBottomNav, 'Связь');
        for (final label in ['Новые сообщения', 'Управление связью']) {
          final item = find.text(label);
          await t.ensureVisible(item);
          await t.pumpAndSettle();
          expect(item.hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('large live counts leave room for the group and the status', (
    t,
  ) async {
    const network = MethodChannel('dev.fluttercommunity.plus/connectivity');
    const changes = MethodChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(network, (_) async => ['none']);
    messenger.setMockMethodCallHandler(changes, (_) async => null);
    await ConnectivityService.instance.init();
    expect(ConnectivityService.instance.isOnline, isFalse);
    addTearDown(ConnectivityService.instance.dispose);
    PocketBaseService().debugUse(
      PocketBase(
        'https://fixture.invalid',
        authStore: AuthStore()..save('fixture', RecordModel({'id': 'me'})),
        httpClientFactory: () =>
            MockClient((_) async => http.Response('{}', 404)),
      ),
    );
    final store = LocalStore.instance;
    await t.runAsync(() async {
      await store.initWith(databaseFactoryMemory, 'header-counts');
      for (final uid in ['me', 'p1']) {
        await store.upsertRaw('miss_you', uid, {
          'id': uid,
          'group_id': 'group',
          'user_uid': uid,
          'count': uid == 'me' ? 1234 : 9876,
        });
      }
    });
    final partners = [
      for (var i = 1; i <= 4; i++) GroupMember(uid: 'p$i', name: 'P$i'),
    ];
    for (final uid in ['me', ...partners.map((p) => p.uid)]) {
      AvatarFrames.instance.debugPut(uid, null);
    }
    final preview = MobilePreview(t, size: const Size(320, 568), scale: 2);
    var statusTaps = 0;
    await t.pumpWidget(
      preview.app(
        theme: ProfileTheme.themeFor(AppThemes.pink),
        home: Scaffold(
          body: HomeHeader(
            theme: AppThemes.pink,
            isPaired: true,
            myAvatarUrl: '',
            myDisplayName: 'M',
            partners: partners,
            myMood: const MemberMood(),
            moodOf: (_) => const MemberMood(),
            statusBadgeText: 'Вместе',
            statusBadgeEmoji: '❤️',
            onRelationshipTap: () => statusTaps++,
            pairId: 'group',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await preview.capture(t, 'nav-group-counts');
    expect(t.getSize(find.byType(HomeHeader)).height, lessThanOrEqualTo(88));
    expect(find.text('1234').hitTestable(), findsOneWidget);
    expect(find.text('9876').hitTestable(), findsOneWidget);
    expect(
      t.getSemantics(find.bySemanticsLabel('Счёт «скучаю»: открыть')).value,
      '1234 / 9876',
    );
    for (final label in ['Счёт «скучаю»: открыть', 'Отправить «скучаю»']) {
      final action = find.bySemanticsLabel(label);
      expect(
        t
            .getSemantics(action)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
    }
    await t.tap(fullLabel(t, HomeHeader, 'Вместе'));
    expect(statusTaps, 1);
    expect(t.takeException(), isNull);
  });

  for (final language in [AppLanguage.ru, AppLanguage.de]) {
    testWidgets(
      'large $language labels preserve five stable tab targets and a single announcement',
      (t) async {
        await LocaleService.instance.setLanguage(language);
        final s = LocaleService.current;
        final labels = [
          s.home,
          s.widgets,
          s.connect,
          s.profile,
          s.watchTogether,
        ];
        final preview = MobilePreview(t, size: const Size(320, 568), scale: 2);
        final taps = <int>[];
        var selected = 2;
        await t.pumpWidget(
          preview.app(
            theme: ProfileTheme.themeFor(AppThemes.pink),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: StatefulBuilder(
                  builder: (_, setState) => HomeBottomNav(
                    theme: AppThemes.pink,
                    isPaired: true,
                    selectedIndex: selected,
                    order: const [3, 0, 1, 4, 2],
                    onTap: (i) {
                      taps.add(i);
                      setState(() => selected = i);
                    },
                    onCreatePin: () {},
                    onChat: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final items = find.byType(NavBarItem);
        List<Rect> targets() => [
          for (var i = 0; i < 5; i++) t.getRect(items.at(i)),
        ];
        final before = targets();
        for (final rect in before) {
          expect(rect.width, greaterThanOrEqualTo(48));
          expect(rect.height, greaterThanOrEqualTo(48));
        }
        for (var i = 0; i < labels.length; i++) {
          final label = labels[i];
          await t.tap(find.byTooltip(label));
          await t.pumpAndSettle();
          expect(targets(), before);
          final node = t.getSemantics(find.bySemanticsLabel(label));
          expect(node.flagsCollection.isSelected.toBoolOrNull(), isTrue);
          expect(
            node.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );
          await t.tap(fullLabel(t, HomeBottomNav, label));
          await t.pumpAndSettle();
          expect(taps, [i, i]);
          taps.clear();
        }
        await preview.capture(t, 'nav-large-${language.name}');
        expect(t.takeException(), isNull);
      },
    );
  }
}
