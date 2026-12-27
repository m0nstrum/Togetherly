import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/fork/movies/movie_catalog.dart';
import 'package:love_app/fork/movies/movie_choices.dart';
import 'package:love_app/fork/movies/movie_deck.dart';
import 'package:love_app/services/movie_search_service.dart';

MovieCatalog smallCatalog() => MovieCatalog.fromJson({
  'version': 1,
  'genres': {
    'comedy': {'en': 'comedy', 'ru': 'комедия'},
    'drama': {'en': 'drama', 'ru': 'драма'},
  },
  'labels': <String, dynamic>{},
  'films': [
    for (var i = 1; i <= 20; i++)
      {
        'qid': 'Q$i',
        'names': {'en': 'Film $i', 'ru': 'Фильм $i'},
        'kp': i,
        'year': 2001,
        'kind': i == 20 ? 'animated-series' : 'movie',
        'genres': [i.isEven ? 'comedy' : 'drama'],
      },
  ],
});

ForkMovieCard manual(int id, {String genre = 'comedy'}) =>
    ForkMovieCard.fromResult(
      MovieResult(id: id, title: 'Manual $id', kind: 'movie', genres: genre),
    );

ForkMovieChoice choice(
  String who,
  ForkMovieCard card,
  bool? vote, {
  int time = 0,
}) => ForkMovieChoice(
  id: '$who-${card.key}',
  author: who,
  tag: '',
  movie: card,
  vote: vote,
  created: DateTime.utc(2025, 1, 1, 0, time),
);

ForkMoviePicks picks(List<ForkMovieChoice> rows, {bool swap = false}) =>
    ForkMoviePicks(rows, swap ? 'b' : 'a', swap ? 'a' : 'b');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final catalog = smallCatalog();
  final deck = MovieDeck(catalog, 123);

  test(
    'bundled CC0 catalog is valid, unique, localized and has no poster loads',
    () async {
      final bytes = await rootBundle.load(MovieCatalog.asset);
      expect(bytes.lengthInBytes, lessThan(400000));
      final data = MovieCatalog.decode(Uint8List.sublistView(bytes));
      final counts = <String, int>{};
      final keys = <String>{};
      for (final film in data.films) {
        counts.update(film.category, (n) => n + 1, ifAbsent: () => 1);
        expect(keys.add(film.key), isTrue);
        for (final lang in ['ru', 'en', 'de', 'fr', 'it', 'pt', 'es', 'zh']) {
          final movie = data.card(film, lang);
          expect(movie.key, film.key);
          expect(movie.title, isNotEmpty);
          expect(movie.poster, isNull);
          expect(movie.info, isNotNull);
        }
      }
      expect(counts, {
        'movie': 900,
        'tv-series': 300,
        'anime': 150,
        'cartoon': 150,
      });
      final matrix = data.films.firstWhere((f) => f.imdb == 'tt0133093');
      expect(data.card(matrix, 'ru').title, 'Матрица');
      expect(data.card(matrix, 'en').title, 'The Matrix');
      expect(data.card(matrix, 'ru').key, manual(matrix.kp).key);
    },
  );

  test('ranker and catalog perform no network calls', () {
    for (final name in ['movie_catalog', 'movie_deck']) {
      final code = File('lib/fork/movies/$name.dart').readAsStringSync();
      expect(
        code,
        isNot(
          matches(
            RegExp(
              r'HttpClient|WebSocket|Image\.network|package:(http|dio|pocketbase)|MovieSearchService|\.send\(',
            ),
          ),
        ),
      );
    }
  });

  test(
    'same pair, two languages, reversed history and independent screens agree',
    () {
      final other = MovieDeck(smallCatalog(), 123);
      final rows = <ForkMovieChoice>[];
      final seen = <String>{};
      for (var i = 0; i < 20; i++) {
        final first = deck.next(picks(rows), language: 'ru').movie!;
        final second = other
            .next(picks(rows.reversed.toList(), swap: true), language: 'en')
            .movie!;
        expect(first.key, second.key);
        expect(first.title, isNot(second.title));
        expect(seen.add(first.key), isTrue);
        rows.addAll([choice('a', first, true), choice('b', second, i.isEven)]);
      }
      expect(deck.next(picks(rows), language: 'en').movie, isNull);
    },
  );

  test('different pair seeds permute the same catalog', () {
    final starts = {
      for (var seed = 0; seed < 10; seed++)
        MovieDeck(catalog, seed).next(picks([]), language: 'en').movie!.key,
    };
    expect(starts.length, greaterThan(1));
  });

  test('explicit proposals bypass filters, individual votes do not', () {
    final older = manual(201), likely = manual(202), ignored = manual(203);
    final rows = [
      choice('b', older, null),
      choice('b', likely, true, time: 2),
      choice('b', ignored, false),
      choice('b', manual(1), false),
      choice('stranger', manual(1234), true),
    ];
    MovieSuggestion next({String? restore}) => deck.next(
      picks(rows),
      language: 'en',
      categories: {'cartoon'},
      restore: restore,
    );
    expect(next().movie!.key, older.key);
    expect(next(restore: older.key).movie!.key, older.key);
    rows.add(choice('a', likely, false));
    expect(next().movie!.key, older.key);
    rows.add(choice('a', older, true));
    expect(next().movie!.key, 'kp:20');
    rows.add(choice('a', manual(20), false));
    expect(next().movie, isNull);
    expect(next().progress.mine, 3);
    expect(next().progress.theirs, 3);
  });

  test(
    'last vote wins without double counting and null is never a dislike',
    () {
      final a = manual(1);
      final next = deck.next(
        picks([
          choice('a', a, null),
          choice('a', a, true),
          choice('b', a, true),
        ]),
        language: 'ru',
      );
      expect(next.movie!.title, 'Фильм 1');
      expect(next.progress.mine, 0);
      expect(next.progress.matches, 0);
      expect(next.progress.theirs, 1);
    },
  );

  test(
    'thresholds are joint, then a gradual 0 to 75% mix including exploration',
    () {
      expect(const MovieProgress(15, 20, 19, 20).ready, isFalse);
      expect(const MovieProgress(4, 50, 50, 60).ready, isFalse);
      int slots(int n) => [
        for (var slot = 40; slot < 80; slot++)
          if (MovieProgress(n, 40, 40, slot).personalize) slot,
      ].length;
      expect(slots(5), 0);
      expect(slots(10), 15);
      expect(slots(15), 30);
      expect(slots(30), 30);
      expect(const MovieProgress(15, 20, 20, 23).personalize, isFalse);
    },
  );

  test(
    'personalized ranking uses both people, including manual localized genres',
    () {
      final rows = [
        for (var i = 0; i < 20; i++) ...[
          choice(
            'a',
            manual(100 + i, genre: i < 15 ? 'комедия' : 'драма'),
            true,
          ),
          choice(
            'b',
            manual(100 + i, genre: i < 15 ? 'comedy' : 'drama'),
            i < 15,
          ),
        ],
      ];
      final first = deck.next(picks(rows), language: 'ru');
      expect(first.progress.matches, 15);
      expect(first.similar, 'Manual 100');
      expect(first.movie!.genres, 'комедия');
      final second = MovieDeck(
        catalog,
        123,
      ).next(picks(rows.reversed.toList(), swap: true), language: 'en');
      expect(second.movie!.key, first.movie!.key);
      expect(second.similar, first.similar);
      for (var i = 0; i < 3; i++) {
        rows.add(choice('a', manual(500 + i), false));
      }
      expect(deck.next(picks(rows), language: 'en').similar, isNull);
    },
  );

  test('a malformed catalog cannot provide arbitrary detail links', () {
    expect(() => MovieCatalog.fromJson({'version': 2}), throwsFormatException);
    expect(
      () => MovieCatalog.fromJson({
        'version': 1,
        'films': [
          {
            'qid': 'Q1/../../bad',
            'names': {'en': 'Title'},
            'kind': 'movie',
            'year': 2000,
            'genres': [],
          },
        ],
      }),
      throwsFormatException,
    );
  });
}
