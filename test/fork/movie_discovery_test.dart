import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/movies/movie_catalog.dart';
import 'package:love_app/fork/movies/movie_choices.dart';
import 'package:love_app/fork/movies/movie_swipes.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/movie_search_service.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mobile_preview.dart';
import '../support/movie_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MovieCatalog catalog;
  late MovieMemory repo;
  late ValueNotifier<bool> active;
  setUpAll(() async {
    await loadMobileFonts();
    final bytes = await rootBundle.load(MovieCatalog.asset);
    catalog = MovieCatalog.decode(Uint8List.sublistView(bytes));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocaleService.instance.setLanguage(AppLanguage.ru);
    repo = MovieMemory(me: 'a', seed: 725);
    active = ValueNotifier(true);
  });

  tearDown(() async {
    await repo.changes.close();
    active.dispose();
    await LocaleService.instance.setLanguage(AppLanguage.en);
  });

  ForkMovieChoice row(int i, String user, bool? vote) => ForkMovieChoice(
    id: '$i-$user',
    tag: 'opaque',
    author: user,
    movie: catalog.card(catalog.films[i], 'en'),
    created: DateTime.utc(2025, 1, 1, 0, i),
    vote: vote,
  );

  void rated([int matches = 15]) {
    repo.rows = [
      for (var i = 0; i < 20; i++) ...[
        row(i, 'a', i < matches),
        row(i, 'b', i < matches),
      ],
    ];
  }

  Future<MobilePreview> open(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    bool dark = false,
    Future<MovieCatalog> Function()? load,
    Stream<String?>? auth,
    Future<List<MovieResult>> Function(String)? search,
  }) async {
    final screen = MobilePreview(tester, size: size, scale: scale);
    await tester.pumpWidget(
      screen.app(
        theme: ProfileTheme.themeFor(
          dark ? AppThemes.warmRoseDark : AppThemes.pink,
        ),
        home: ForkMovieSwipesScreen(
          groupId: 'pair',
          myUid: 'a',
          partnerUid: 'b',
          repository: repo,
          loadCatalog: load ?? () async => catalog,
          identityChanges: active,
          isCurrent: () => active.value,
          authChanges: auth,
          search: search ?? (_) async => throw StateError('offline'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (dark) {
      expect(
        Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
        Brightness.dark,
      );
    }
    return screen;
  }

  Finder key(String name) => find.byKey(ValueKey('movie-$name'));
  String title(WidgetTester t) => t.widget<Text>(key('card-title')).data!;
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'browsing a real catalog never writes, a vote and undo restore the card',
    (t) async {
      final view = await open(t);
      expect(repo.writes, 0);
      final first = title(t);
      await view.capture(t, 'movie-start');
      expect(find.byType(Image), findsNothing);
      await tap(t, key('yes'));
      expect(title(t), isNot(first));
      expect(repo.rows.single!.vote, isTrue);
      await view.capture(t, 'movie-undo');
      await tap(t, key('undo'));
      expect(title(t), first);
      expect(repo.rows.single!.vote, isNull);
      expect(repo.writes, 2);
    },
  );

  testWidgets(
    'personalized picks give a shared reason and readable matches in dark mode',
    (t) async {
      rated();
      final view = await open(t, dark: true);
      expect(key('similar'), findsOneWidget);
      await view.capture(t, 'movie-picks');
      await tap(t, find.text('Совпало · 15'));
      await view.capture(t, 'movie-matches');
      expect(repo.writes, 0);
    },
  );

  testWidgets(
    'editing filters stays local, guards an empty selection and keeps partner suggestions',
    (t) async {
      final view = await open(t);
      await tap(t, key('filters'));
      await view.capture(t, 'movie-options');
      for (final kind in ['movie', 'tv-series', 'anime', 'cartoon']) {
        await tap(t, key('kind-$kind'));
      }
      expect(t.widget<FilledButton>(key('apply')).onPressed, isNull);
      await tap(t, key('kind-anime'));
      await tap(t, key('apply'));
      expect(
        catalog.films.any(
          (f) => f.title('ru') == title(t) && f.kind == 'anime',
        ),
        isTrue,
      );
      await view.capture(t, 'movie-anime');
      await t.pumpWidget(const SizedBox());
      await open(t);
      expect(
        catalog.films.any(
          (f) => f.title('ru') == title(t) && f.kind == 'anime',
        ),
        isTrue,
      );
      repo.rows.add(row(0, 'b', null));
      repo.changes.add(null);
      await t.pumpAndSettle();
      expect(title(t), catalog.films.first.title('ru'));
      expect(repo.writes, 0);
    },
  );

  testWidgets(
    'a live update during the drag cannot turn the gesture into a vote for another film',
    (t) async {
      final view = await open(t);
      final first = title(t);
      final gesture = await t.startGesture(t.getCenter(key('card-title')));
      await gesture.moveBy(const Offset(26, 0));
      await gesture.moveBy(const Offset(128, 0));
      await t.pump();
      repo.rows.add(row(2, 'b', null));
      repo.changes.add(null);
      await t.pumpAndSettle();
      expect(title(t), first);
      await view.capture(t, 'movie-drag');
      await gesture.up();
      await t.pumpAndSettle();
      expect(repo.rows.first!.movie.title, first);
      expect(repo.writes, 1);
      expect(title(t), catalog.films[2].title('ru'));
    },
  );

  testWidgets(
    'a canceled swipe returns to center and buttons work with reduced motion',
    (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await open(t);
      final first = title(t);
      final gesture = await t.startGesture(t.getCenter(key('card-title')));
      await gesture.moveBy(const Offset(46, 0));
      await gesture.cancel();
      await t.pumpAndSettle();
      expect(title(t), first);
      expect(repo.writes, 0);
      await tap(t, key('no'));
      expect(repo.rows.first!.vote, isFalse);
    },
  );

  testWidgets('a failed swipe returns to the same card and allows one retry', (
    t,
  ) async {
    final view = await open(t);
    final first = title(t);
    repo.failing = true;
    await t.drag(key('card-title'), const Offset(-190, 0));
    await t.pumpAndSettle();
    expect(title(t), first);
    expect(repo.rows, isEmpty);
    await view.capture(t, 'movie-retry');
    repo.failing = false;
    await t.tap(find.byType(SnackBarAction));
    await t.pumpAndSettle();
    expect(repo.writes, 2);
    expect(repo.rows.single!.vote, isFalse);
  });

  testWidgets('unavailable catalog keeps manual suggestions and can recover', (
    t,
  ) async {
    repo.rows.add(row(3, 'b', null));
    var broken = true;
    final view = await open(
      t,
      load: () async {
        if (broken) throw const FormatException();
        return catalog;
      },
    );
    expect(title(t), catalog.films[3].title('en'));
    await view.capture(t, 'movie-catalog-error');
    broken = false;
    await tap(t, key('retry-catalog'));
    expect(title(t), catalog.films[3].title('ru'));
    expect(repo.writes, 0);
  });

  testWidgets(
    'first sync offline shows local data without silently overwriting an earlier vote',
    (t) async {
      repo.failRead = true;
      final view = await open(t);
      expect(key('card-title'), findsOneWidget);
      expect(t.widget<FilledButton>(key('yes')).onPressed, isNull);
      await view.capture(t, 'movie-offline');
      repo.failRead = false;
      await tap(t, find.text('Повторить').first);
      expect(t.widget<FilledButton>(key('yes')).onPressed, isNotNull);
      expect(repo.writes, 0);
    },
  );

  testWidgets(
    'offline search offers local matches and clears them after editing',
    (t) async {
      final view = await open(t);
      await tap(t, find.byKey(const ValueKey('movies-search-tab')));
      await t.enterText(find.byType(TextField), 'матрИцА');
      await t.tap(find.byIcon(Icons.search_rounded));
      await t.pumpAndSettle();
      expect(find.text('Матрица'), findsOneWidget);
      await view.capture(t, 'movie-search');
      await t.enterText(find.byType(TextField), 'лес');
      await t.pumpAndSettle();
      expect(find.text('Матрица'), findsNothing);
      expect(repo.writes, 0);
    },
  );

  for (final account in [false, true]) {
    testWidgets(
      '${account ? "account" : "pair"} change retires the deck and late reads',
      (t) async {
        final identity = StreamController<String?>();
        addTearDown(identity.close);
        await open(t, auth: identity.stream);
        final read = Completer<List<ForkMovieChoice?>>();
        repo.delayedRead = read;
        repo.changes.add(null);
        await t.pump();
        if (account) {
          identity.add('other');
        } else {
          active.value = false;
        }
        await t.pump();
        read.complete([row(1, 'b', true)]);
        await t.pumpAndSettle();
        expect(key('card-title'), findsNothing);
        expect(key('yes'), findsNothing);
        expect(repo.writes, 0);
      },
    );
  }

  for (final landscape in [false, true]) {
    testWidgets(
      'filters and voting remain reachable at 200% in ${landscape ? "landscape" : "portrait"}',
      (t) async {
        rated(3);
        final view = await open(
          t,
          size: landscape ? const Size(720, 340) : const Size(320, 640),
          scale: 2,
          dark: landscape,
        );
        await view.capture(t, landscape ? 'movie-landscape' : 'movie-compact');
        if (!landscape) {
          for (final name in ['no', 'yes', 'filters']) {
            final action = key(name);
            expect(action.hitTestable(), findsOneWidget, reason: name);
            expect(t.getSize(action).height, greaterThanOrEqualTo(48));
            expect(t.getSize(action).width, greaterThanOrEqualTo(48));
          }
        }
        await t.tap(key('filters'));
        await t.pumpAndSettle();
        await view.capture(
          t,
          landscape ? 'movie-options-landscape' : 'movie-options-small',
        );
        await tap(t, key('apply'));
        await tap(t, key('no'));
        expect(repo.writes, 1);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('large type keeps both votes available while reading the card', (
    t,
  ) async {
    await open(t, size: const Size(320, 640), scale: 2);
    final first = title(t);
    final top = t.getTopLeft(key('card-title')).dy;
    await t.drag(key('card-title'), const Offset(0, -180));
    await t.pumpAndSettle();
    expect(t.getTopLeft(key('card-title')).dy, lessThan(top));
    expect(repo.writes, 0);
    expect(key('yes').hitTestable(), findsOneWidget);
    expect(key('no').hitTestable(), findsOneWidget);
    await t.tap(key('yes'));
    await t.pumpAndSettle();
    expect(repo.writes, 1);
    expect(title(t), isNot(first));
    expect(key('card-title').hitTestable(), findsOneWidget);
    await t.drag(key('card-title'), const Offset(-170, 0));
    await t.pumpAndSettle();
    expect(repo.writes, 2);
  });

  testWidgets(
    'a positive or negative catalog vote alone cannot bypass filters or mark search added',
    (t) async {
      SharedPreferences.setMockInitialValues({
        'movie_deck_kinds_v1': ['anime'],
      });
      await open(t);
      final first = title(t);
      for (final vote in [true, false]) {
        repo.rows = [row(2, 'b', vote)];
        repo.changes.add(null);
        await t.pumpAndSettle();
        expect(title(t), first);
      }
      await tap(t, find.byKey(const ValueKey('movies-search-tab')));
      await t.enterText(find.byType(TextField), catalog.films[2].title('ru'));
      await t.tap(find.byIcon(Icons.search_rounded));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.byIcon(Icons.add_rounded), findsWidgets);
    },
  );

  testWidgets(
    'adding a proposal after failed first sync does not unlock voting',
    (t) async {
      repo.failRead = true;
      await open(t);
      await tap(t, find.byKey(const ValueKey('movies-search-tab')));
      await t.enterText(find.byType(TextField), 'Матрица');
      await t.tap(find.byIcon(Icons.search_rounded));
      await t.pumpAndSettle();
      await tap(t, find.byIcon(Icons.add_rounded).first);
      await tap(t, find.byKey(const ValueKey('movies-deck-tab')));
      expect(repo.writes, 1);
      expect(t.widget<FilledButton>(key('yes')).onPressed, isNull);
    },
  );

  testWidgets('incoming proposal cannot retarget a held vote button', (
    t,
  ) async {
    await open(t);
    final first = title(t);
    final finger = await t.startGesture(t.getCenter(key('yes')));
    repo.rows.add(row(2, 'b', null));
    repo.changes.add(null);
    await t.pumpAndSettle();
    await finger.up();
    await t.pumpAndSettle();
    if (repo.writes > 0) expect(repo.rows.first!.movie.title, first);
  });

  testWidgets(
    'a failed vote stays on the original title through partner changes',
    (t) async {
      await open(t);
      final first = title(t);
      final ack = repo.acknowledgement = Completer<void>();
      repo.failing = true;
      await t.drag(key('card-title'), const Offset(145, 0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 330));
      repo.rows.add(row(3, 'b', null));
      repo.changes.add(null);
      await t.pump();
      repo.failing = false;
      ack.completeError(StateError('offline'));
      await t.pumpAndSettle();
      expect(title(t), first);
      repo.acknowledgement = null;
      await t.tap(find.byType(SnackBarAction));
      await t.pumpAndSettle();
      expect(repo.writes, 2);
      expect(repo.rows.first!.movie.title, first);
    },
  );

  testWidgets(
    'a fresh partner delta joins the deck without re-reading history and older deltas are ignored',
    (t) async {
      await open(t);
      final first = title(t);
      final base = row(1, 'b', null);
      ForkMovieChoice change(bool? vote, int n) => ForkMovieChoice(
        id: base.id,
        author: base.author,
        tag: base.tag,
        movie: base.movie,
        vote: vote,
        created: base.created,
        updated: DateTime.utc(2025, 2, 2, 1, n),
        manual: vote == null,
      );
      repo.changes.add(change(null, 2));
      await t.pumpAndSettle();
      expect(title(t), catalog.films[1].title('ru'));
      expect(title(t), isNot(first));
      repo.changes.add(change(false, 1));
      await t.pumpAndSettle();
      expect(title(t), catalog.films[1].title('ru'));
      expect(repo.reads, 1);
      repo.changes.add(null);
      await t.pumpAndSettle();
      expect(repo.reads, 2);
      expect(title(t), first);
    },
  );
  testWidgets(
    'a known film stays local unless the user explicitly expands the search',
    (t) async {
      var calls = 0;
      final view = await open(
        t,
        search: (q) async {
          calls++;
          throw StateError('offline');
        },
      );
      await tap(t, find.byKey(const ValueKey('movies-search-tab')));
      await t.enterText(find.byType(TextField), 'матрИцА');
      await t.tap(find.byIcon(Icons.search_rounded));
      await t.pumpAndSettle();
      expect(calls, 0);
      expect(find.text('Матрица'), findsOneWidget);
      await t.tap(find.text('Матрица'));
      await t.pumpAndSettle();
      expect(repo.writes, 0);
      await tap(t, key('search-online'));
      expect(calls, 1);
      expect(find.text('Матрица'), findsOneWidget);
      await view.capture(t, 'movie-search-offline');
    },
  );

  testWidgets('a slow online response cannot overwrite a later search', (
    t,
  ) async {
    final delayed = Completer<List<MovieResult>>();
    await open(t, search: (q) async => delayed.future);
    await tap(t, find.byKey(const ValueKey('movies-search-tab')));
    await t.enterText(find.byType(TextField), 'Not in the film catalog');
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pump();
    await t.enterText(find.byType(TextField), 'титаник');
    await t.pump();
    expect(
      t
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.search_rounded),
          )
          .onPressed,
      isNotNull,
    );
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pump();
    delayed.complete([]);
    await t.pumpAndSettle();
    expect(find.text('Титаник'), findsOneWidget);
    expect(find.text('Ничего не найдено'), findsNothing);
  });

  testWidgets(
    'large type shows the start of the next title after two votes and undo',
    (t) async {
      final view = await open(t, size: const Size(320, 640), scale: 2);
      final first = title(t);
      await tap(t, key('yes'));
      expect(title(t), isNot(first));
      final second = title(t);
      expect(t.getTopLeft(key('card-title')).dy, inInclusiveRange(0, 320));
      await tap(t, key('no'));
      expect(title(t), isNot(second));
      expect(t.getTopLeft(key('card-title')).dy, inInclusiveRange(0, 320));
      await tap(t, key('undo'));
      expect(title(t), second);
      await view.capture(t, 'movie-return');
      expect(t.getTopLeft(key('card-title')).dy, inInclusiveRange(0, 320));
    },
  );
}
