import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'movie_choices.dart';

/// Public Wikidata facts shipped with the app. Contains no votes or pair IDs.
class MovieCatalog {
  MovieCatalog._(this.films, this._labels, this._genres) {
    for (final film in films) {
      if (_index.containsKey(film.key)) {
        throw const FormatException('Duplicate film');
      }
      _index[film.key] = film;
    }
    for (final entry in _genres.entries) {
      for (final name in (entry.value as Map).values.cast<String>()) {
        _genreOf[name.toLowerCase()] = entry.key;
      }
    }
  }

  static const asset = 'assets/fork/movies/catalog.json.gz';
  final List<CatalogFilm> films;
  final Map<String, dynamic> _labels, _genres;
  final _index = <String, CatalogFilm>{};
  final _genreOf = <String, String>{};

  static Future<MovieCatalog> load() async {
    final bytes = await rootBundle.load(asset);
    return compute(decode, Uint8List.sublistView(bytes));
  }

  static MovieCatalog decode(Uint8List bytes) => MovieCatalog.fromJson(
    jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>,
  );

  factory MovieCatalog.fromJson(Map<String, dynamic> data) {
    if (data['version'] != 1 || data['films'] is! List) {
      throw const FormatException('Unsupported movie catalog');
    }
    final films = [
      for (final row in data['films'] as List)
        CatalogFilm._(row as Map<String, dynamic>),
    ];
    if (films.isEmpty) throw const FormatException('Empty movie catalog');
    return MovieCatalog._(
      List.unmodifiable(films),
      data['labels'],
      data['genres'],
    );
  }

  /// Keep manual search useful when the remote search service is unavailable.
  Iterable<ForkMovieCard> search(String query, String language) sync* {
    String normalize(String value) => value.toLowerCase().replaceAll('ё', 'е');
    final term = normalize(query.trim());
    if (term.length < 2) return;
    for (final film in films) {
      if (film._names.values.any((name) => normalize(name).contains(term))) {
        yield card(film, language);
      }
    }
  }

  CatalogFilm? operator [](String key) => _index[key];

  String? _label(Map<String, dynamic> table, String? id, String language) {
    final names = table[id] as Map?;
    return (names?[language] ?? names?['en']) as String?;
  }

  String? label(String? id, String language) => _label(_labels, id, language);

  Set<String> genreCodes(String names) => {
    for (final name in names.split(RegExp('[,·/]')))
      if (_genreOf[name.trim().toLowerCase()] case final String code) code,
  };

  /// The search and catalog paths share the same key even across translations.
  /// Never fetch a poster as a side effect of ranking or browsing suggestions.
  ForkMovieCard card(CatalogFilm film, String language) {
    final title = film.title(language);
    final english = film.title('en');
    return ForkMovieCard.fromJson({
      'id': film.kp,
      'title': title,
      'original': english == title ? null : english,
      'kind': film.kind,
      'year': film.year.toString(),
      'genres': film.genres
          .map((code) => _label(_genres, code, language))
          .whereType<String>()
          .join(', '),
      'info': film.info,
    })!;
  }

  ForkMovieCard localize(ForkMovieCard card, String language) {
    final entry = this[card.key];
    if (entry == null) return card;
    final localized = this.card(entry, language);
    if (card.poster == null && card.description.isEmpty) return localized;
    return ForkMovieCard.fromJson({
      ...localized.data,
      'poster': card.poster,
      'description': card.description,
    })!;
  }
}

class CatalogFilm {
  CatalogFilm._(Map<String, dynamic> data)
    : qid = data['qid'],
      kp = data['kp'] ?? 0,
      imdb = data['imdb'],
      _names = Map<String, String>.from(data['names']),
      kind = data['kind'],
      year = data['year'],
      genres = List<String>.unmodifiable(data['genres']),
      country = data['country'],
      language = data['language'],
      director = data['director'] {
    if (!_qid.hasMatch(qid) ||
        (imdb != null && !_imdb.hasMatch(imdb!)) ||
        kp < 0 ||
        !kinds.contains(kind) ||
        _names['en']?.trim().isNotEmpty != true ||
        year < 1888 ||
        genres.length > 3) {
      throw const FormatException('Invalid catalog film');
    }
  }

  static const kinds = {
    'movie',
    'tv-series',
    'cartoon',
    'animated-series',
    'anime',
  };
  static final _qid = RegExp(r'^Q[1-9][0-9]{0,12}$');
  static final _imdb = RegExp(r'^tt[0-9]{5,12}$');
  final Map<String, String> _names;
  final String qid, kind;
  final int kp, year;
  final String? imdb, country, language, director;
  final List<String> genres;

  String get category => kind == 'animated-series' ? 'cartoon' : kind;
  String title(String language) => _names[language] ?? _names['en']!;

  String get info => kp > 0
      ? 'https://kinopoisk.ru/film/$kp'
      : imdb != null
      ? 'https://imdb.com/title/$imdb'
      : 'https://wikidata.org/wiki/$qid';

  late final String key = kp > 0 ? 'kp:$kp' : 'url:$info';
}
