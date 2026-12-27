import 'dart:math' as math;

import 'movie_catalog.dart';
import 'movie_choices.dart';

const kMovieTasteThreshold = 5;
const kMovieVotesEach = 20;
const movieCategories = {'movie', 'tv-series', 'cartoon', 'anime'};

/// A fresh view of the pair's decrypted choices. Nothing here writes a record.
class MovieProgress {
  const MovieProgress(this.matches, this.mine, this.theirs, this.rated);
  final int matches, mine, theirs, rated;
  bool get ready =>
      matches >= kMovieTasteThreshold &&
      mine >= kMovieVotesEach &&
      theirs >= kMovieVotesEach;

  /// Use the shared number of distinct rated titles, not a local swipe counter.
  /// A recompute after each vote must not keep picking slot zero forever.
  bool get personalize {
    if (!ready) return false;
    const steps = 2 * kMovieTasteThreshold;
    final share = 3 * (matches - kMovieTasteThreshold).clamp(0, steps);
    final slot = rated % (steps * 4);
    int allocated(int n) => (n * share + steps * 4 - 1) ~/ (steps * 4);
    return allocated(slot + 1) > allocated(slot);
  }
}

class MovieSuggestion {
  const MovieSuggestion(
    this.progress, {
    this.movie,
    this.similar,
    this.fromCatalog = false,
  });
  final MovieProgress progress;
  final ForkMovieCard? movie;
  final String? similar;
  final bool fromCatalog;
}

class MovieDeck {
  MovieDeck(this.catalog, int seed)
    : _order = List.of(catalog.films)..shuffle(math.Random(seed)) {
    for (final (rank, film) in catalog.films.indexed) {
      _titles[film.key] = _Profile(
        _features(film.kind, film.genres, film),
        popularity: 0.02 * (1 - rank / catalog.films.length),
      );
    }
  }

  final MovieCatalog catalog;
  final List<CatalogFilm> _order;
  final _titles = <String, _Profile>{};

  static Map<String, int> _features(
    String kind,
    Iterable<String> genres, [
    CatalogFilm? film,
  ]) => {
    'kind:$kind': 6,
    for (final genre in genres.take(3)) 'genre:$genre': 10,
    if (film != null) 'decade:${film.year ~/ 10}': 4,
    if (film?.director != null) 'director:${film!.director}': 8,
    if (film?.country != null) 'country:${film!.country}': 3,
    if (film?.language != null) 'language:${film!.language}': 3,
  };

  MovieSuggestion next(
    ForkMoviePicks picks, {
    required String language,
    Set<String> categories = movieCategories,
    String? restore,
  }) {
    final mine = _Taste(), theirs = _Taste();
    final matches = <ForkMovieCard, _Profile>{};
    final common = <String>{};
    ForkMovieCard? undo, proposed;
    var rated = 0;
    for (final card in picks.all) {
      final votes = picks.votes[card.key]!;
      final a = votes[picks.me], b = votes[picks.partner];
      if (a == null) {
        if (card.key == restore) undo = card;
        if (picks.visible(card.key)) proposed ??= card;
      }
      if (a == null && b == null) continue;
      rated++;
      final profile =
          _titles[card.key] ??
          _Profile(
            _features(
              card.data['kind'] as String,
              catalog.genreCodes(card.genres),
            ),
          );
      mine.add(profile, a);
      theirs.add(profile, b);
      if (a == true && b == true) {
        matches[card] = profile;
        common.addAll(profile.weights.keys);
      }
    }
    final progress = MovieProgress(
      matches.length,
      mine.count,
      theirs.count,
      rated,
    );

    // A catalog vote is not a request to add a movie. Bypassing the
    // other phone's filter for a positive vote would reveal the answer.
    final pending = undo ?? proposed;
    if (pending != null) {
      return MovieSuggestion(
        progress,
        movie: catalog.localize(pending, language),
      );
    }

    final personalize = progress.personalize;
    var best = double.negativeInfinity;
    CatalogFilm? selected;
    for (final film in _order) {
      if (picks.votes[film.key]?[picks.me] != null ||
          !categories.contains(film.category)) {
        continue;
      }
      if (!personalize) {
        selected = film;
        break;
      }
      final score = _titles[film.key]!.score(mine, theirs, common);
      if (score > best) {
        selected = film;
        best = score;
      }
    }
    if (selected == null) return MovieSuggestion(progress);
    final similar = personalize
        ? _titles[selected.key]!.closestMatch(matches)
        : null;
    return MovieSuggestion(
      progress,
      movie: catalog.card(selected, language),
      similar: similar == null
          ? null
          : catalog.localize(similar, language).title,
      fromCatalog: true,
    );
  }
}

class _Taste {
  int count = 0;
  final _counts = <String, ({int yes, int no})>{};

  void add(_Profile film, bool? vote) {
    if (vote == null) return;
    count++;
    for (final feature in film.weights.keys) {
      final previous = _counts[feature] ?? (yes: 0, no: 0);
      _counts[feature] = vote
          ? (yes: previous.yes + 1, no: previous.no)
          : (yes: previous.yes, no: previous.no + 1);
    }
  }

  double affinity(String feature) {
    final count = _counts[feature];
    return count == null
        ? 0
        : (count.yes - count.no) / (count.yes + count.no + 2);
  }
}

class _Profile {
  _Profile(this.weights, {this.popularity = 0});
  final Map<String, int> weights;
  final double popularity;

  double score(_Taste mine, _Taste theirs, Set<String> common) {
    var a = 0.0, b = 0.0, total = 0, overlap = 0;
    for (final key in weights.keys) {
      final weight = weights[key]!;
      a += weight * mine.affinity(key);
      b += weight * theirs.affinity(key);
      if (common.contains(key)) overlap += weight;
      total += weight;
    }
    return (math.min(a, b) + 0.08 * overlap) / total + popularity;
  }

  /// A shared language or release decade alone is a poor explanation.
  ForkMovieCard? closestMatch(Map<ForkMovieCard, _Profile> matches) {
    var best = 0;
    ForkMovieCard? match;
    for (final entry in matches.entries) {
      var overlap = 0, meaningful = false;
      for (final key in weights.keys) {
        if (entry.value.weights.containsKey(key)) {
          overlap += weights[key]!;
          if (key.startsWith('genre:') || key.startsWith('director:')) {
            meaningful = true;
          }
        }
      }
      if (meaningful && overlap > best) {
        best = overlap;
        match = entry.key;
      }
    }
    return match;
  }
}
