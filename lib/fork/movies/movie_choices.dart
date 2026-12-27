/// Shared movie deck with one encrypted, independently writable vote per person.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:pocketbase/pocketbase.dart';
import '../../services/centrifugo_service.dart';
import '../../services/movie_search_service.dart';
import '../../services/pocketbase_service.dart';
import '../e2e/crypto.dart' show utf8Bytes;
import '../e2e/e2e_service.dart' show PairE2EStatus;
import '../e2e/fork_e2e.dart';
import '../e2e/record_codec.dart';
import '../realtime/subscribed_stream.dart';

String? _text(Object? value, int max) =>
    value is String && value.trim().isNotEmpty
    ? String.fromCharCodes(value.trim().runes.take(max))
    : null;
String? _https(Object? value, {bool info = false}) {
  if (value is! String || value.length > 2048) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443) {
    return null;
  }
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  if (info && !{'kinopoisk.ru', 'imdb.com', 'wikidata.org'}.contains(host)) {
    return null;
  }
  return info
      ? Uri.https(host, uri.path.replaceFirst(RegExp(r'/+$'), '')).toString()
      : uri.toString().split('#').first;
}

class ForkMovieCard {
  ForkMovieCard._(Map<String, dynamic> data) : data = Map.unmodifiable(data);
  final Map<String, dynamic> data;
  String get title => data['title'] as String;
  String get original => data['original'] as String? ?? '';
  String get year => data['year'] as String? ?? '';
  String get description => data['description'] as String? ?? '';
  String get genres => data['genres'] as String? ?? '';
  String? get poster => data['poster'] as String?;
  String? get info => data['info'] as String?;
  String get key {
    final id = data['id'] as int;
    if (id > 0) return 'kp:$id';
    if (info != null) return 'url:$info';
    return 'title:${jsonEncode([title.toLowerCase(), year, data['kind']])}';
  }

  factory ForkMovieCard.fromResult(MovieResult result) =>
      ForkMovieCard.fromJson({
        'id': result.id,
        'title': result.title,
        'original': result.originalTitle,
        'year': result.year,
        'kind': result.kind,
        'genres': result.genres,
        'poster': result.posterUrl,
        'info': result.infoUrl,
        'description': result.description,
      })!;
  static ForkMovieCard? fromJson(Object? value) {
    if (value is! Map) return null;
    final title = _text(value['title'], 300), id = value['id'];
    if (title == null || id is! int || id < 0) return null;
    return ForkMovieCard._({
      'id': id,
      'title': title,
      'kind': _text(value['kind'], 30) ?? 'movie',
      'original': _text(value['original'], 300),
      'year': _text(value['year'], 30),
      'genres': _text(value['genres'], 300),
      'description': _text(value['description'], 3000),
      'poster': _https(value['poster']),
      'info': _https(value['info'], info: true),
    });
  }
}

class ForkMovieChoice {
  const ForkMovieChoice({
    required this.id,
    required this.author,
    required this.tag,
    required this.movie,
    required this.vote,
    this.created,
    this.manual,
    this.updated,
  });
  final String id, author, tag;
  final ForkMovieCard movie;
  final bool? vote;
  final DateTime? created, updated;
  final bool? manual;
  bool get proposed => manual ?? vote == null;
  static ForkMovieChoice? parse(RecordModel record) {
    final state = record.data['state'];
    final author = record.data['author_uid'], group = record.data['group_id'];
    if (author is! String ||
        author.isEmpty ||
        group is! String ||
        group.isEmpty) {
      return null;
    }
    if (state is! Map ||
        state['by'] != record.data['author_uid'] ||
        state['group'] != record.data['group_id']) {
      return null;
    }
    final movie = ForkMovieCard.fromJson(state['movie']);
    if (movie == null ||
        state['key'] != movie.key ||
        state['vote'] is! int ||
        !{0, 1, 2}.contains(state['vote'])) {
      return null;
    }
    return ForkMovieChoice(
      id: record.id,
      author: record.getStringValue('author_uid'),
      tag: record.getStringValue('movie_tag'),
      movie: movie,
      vote: state['vote'] == 0 ? null : state['vote'] == 1,
      // Pre-catalog rows could only originate from a manually added film.
      manual: state['manual'] == null || state['manual'] == 1,
      created: DateTime.tryParse(record.getStringValue('created')),
      updated: DateTime.tryParse(record.getStringValue('updated')),
    );
  }
}

class ForkMoviePicks {
  ForkMoviePicks(List<ForkMovieChoice> choices, this.me, this.partner) {
    for (final choice in choices) {
      if (choice.author != me && choice.author != partner) continue;
      final key = choice.movie.key;
      movies.putIfAbsent(key, () => choice.movie);
      if (choice.proposed) proposals.add(key);
      // The repository returns newest updates first; preserve that decision.
      votes
          .putIfAbsent(key, () => {})
          .putIfAbsent(choice.author, () => choice.vote);
      final at = choice.created?.millisecondsSinceEpoch ?? 0;
      if (!first.containsKey(key) || at < first[key]!) first[key] = at;
    }
  }
  final String me, partner;
  final movies = <String, ForkMovieCard>{};
  final proposals = <String>{};

  /// A private vote by the other person does not announce a proposal.
  bool visible(String key) =>
      proposals.contains(key) || votes[key]?.containsKey(me) == true;
  final votes = <String, Map<String, bool?>>{};
  final first = <String, int>{};
  List<ForkMovieCard> get all => movies.values.toList()
    ..sort(
      (a, b) => (first[a.key] ?? 0).compareTo(first[b.key] ?? 0) != 0
          ? (first[a.key] ?? 0).compareTo(first[b.key] ?? 0)
          : a.key.compareTo(b.key),
    );
  List<ForkMovieCard> get pending => all
      .where((movie) => visible(movie.key) && votes[movie.key]?[me] == null)
      .toList();
  List<ForkMovieCard> get matches => all
      .where(
        (movie) =>
            votes[movie.key]?[me] == true && votes[movie.key]?[partner] == true,
      )
      .toList();
}

abstract interface class ForkMovieRepository {
  /// Only available locally for a readable pair. Never a public group ID.
  Future<int?> deckSeed(String group);
  Future<List<ForkMovieChoice?>> list(String group);
  Future<ForkMovieChoice> propose(String group, ForkMovieCard movie);
  Future<ForkMovieChoice> vote(String group, ForkMovieCard movie, bool? value);

  /// Verified, decrypted upserts. A null event requires a new snapshot.
  Stream<ForkMovieChoice?> watch(String group);
}

class ForkMovieChoices implements ForkMovieRepository {
  ForkMovieChoices({
    required this.pb,
    required this.codec,
    required this.uid,
    required this.canWrite,
  });
  final PocketBase pb;
  final Future<RecordCodec?> Function() codec;
  final String Function() uid;
  final bool Function(String) canWrite;
  static const collection = 'fork_movie_choices';
  static final instance = ForkMovieChoices(
    pb: PocketBaseService().pb,
    codec: ForkE2E.codec,
    uid: () => PocketBaseService().userId ?? '',
    canWrite: (group) => {
      PairE2EStatus.verified,
      PairE2EStatus.unverified,
    }.contains(ForkE2E.service.value?.status.value[group]),
  );

  @override
  Future<int?> deckSeed(String group) async {
    final owner = uid();
    final c = await codec();
    final key = c?.keys.currentKey(group);
    if (owner.isEmpty ||
        owner != uid() ||
        !canWrite(group) ||
        c?.crypto == null ||
        key == null) {
      return null;
    }
    final bytes = c!.crypto!.hash(
      utf8Bytes('movie-deck-v1/$group'),
      key: key.key,
    );
    return ByteData.sublistView(bytes).getUint32(0);
  }

  @override
  Future<List<ForkMovieChoice?>> list(String group) async =>
      (await pb
              .collection(collection)
              .getFullList(
                filter: pb.filter('group_id = {:group}', {'group': group}),
                sort: '-updated',
              ))
          .map(ForkMovieChoice.parse)
          .toList();
  @override
  Future<ForkMovieChoice> propose(String group, ForkMovieCard movie) =>
      _write(group, movie, null, proposing: true);
  @override
  Future<ForkMovieChoice> vote(
    String group,
    ForkMovieCard movie,
    bool? value,
  ) => _write(group, movie, value);

  Future<ForkMovieChoice?> _owned(
    String group,
    String author,
    String key,
    String tag,
    int epoch,
  ) async {
    final collectionRef = pb.collection(collection);
    if (epoch == 1) {
      // The collection's unique index has exactly these three columns.
      final page = await collectionRef.getList(
        filter: pb.filter(
          'group_id = {:group} && author_uid = {:author} && movie_tag = {:tag}',
          {'group': group, 'author': author, 'tag': tag},
        ),
        perPage: 1,
        skipTotal: true,
      );
      if (page.items.isEmpty) return null;
      final record = page.items.single;
      final previous = ForkMovieChoice.parse(record);
      if (record.getStringValue('group_id') != group ||
          previous == null ||
          previous.author != author ||
          previous.movie.key != key ||
          previous.tag != tag) {
        throw StateError('Unreadable choice response');
      }
      return previous;
    }
    // A choice from an earlier key epoch retains its original tag. Look
    // through this person's older choices before attempting to create one.
    final mine = await collectionRef.getFullList(
      filter: pb.filter('group_id = {:group} && author_uid = {:author}', {
        'group': group,
        'author': author,
      }),
      sort: '-updated',
    );
    for (final record in mine) {
      final previous = ForkMovieChoice.parse(record);
      if (record.getStringValue('group_id') == group &&
          previous?.author == author &&
          previous?.movie.key == key) {
        return previous;
      }
    }
    return null;
  }

  Future<ForkMovieChoice> _write(
    String group,
    ForkMovieCard movie,
    bool? value, {
    bool proposing = false,
  }) async {
    final me = uid();
    final c = await codec();
    final key = c?.keys.currentKey(group);
    if (me.isEmpty || !canWrite(group) || c?.crypto == null || key == null) {
      throw E2ENoKeyError(collection);
    }
    void checkSession() {
      if (uid() != me ||
          !canWrite(group) ||
          c!.keys.currentKey(group)?.keyId != key.keyId) {
        throw StateError('Session changed');
      }
    }

    checkSession();
    final tag = c!.crypto!
        .hash(utf8Bytes('movie-choice-v1/$group/${movie.key}'), key: key.key)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final mine = await _owned(group, me, movie.key, tag, key.epoch);
    checkSession();
    if (proposing && mine != null) return mine;
    Map<String, dynamic> body(String tag, {bool? manual}) => {
      'group_id': group,
      'author_uid': me,
      'movie_tag': tag,
      'state': {
        'by': me,
        'group': group,
        'key': movie.key,
        'movie': movie.data,
        'manual': (manual ?? mine?.proposed ?? proposing) ? 1 : 0,
        // One digit in every state: ciphertext length must not reveal no vs yes.
        'vote': value == null
            ? 0
            : value
            ? 1
            : 2,
      },
    };
    RecordModel saved;
    if (mine != null) {
      saved = await pb
          .collection(collection)
          .update(mine.id, body: body(mine.tag));
    } else {
      try {
        saved = await pb.collection(collection).create(body: body(tag));
      } on ClientException catch (error) {
        if (error.statusCode != 400) rethrow;
        checkSession();
        final existing = await _owned(group, me, movie.key, tag, key.epoch);
        checkSession();
        if (existing == null) rethrow;
        if (proposing) return existing;
        saved = await pb
            .collection(collection)
            .update(
              existing.id,
              body: body(existing.tag, manual: existing.proposed),
            );
      }
    }
    checkSession();
    final decoded = ForkMovieChoice.parse(saved);
    if (saved.getStringValue('group_id') != group ||
        decoded == null ||
        decoded.author != me ||
        decoded.movie.key != movie.key) {
      throw StateError('Unreadable choice response');
    }
    return decoded;
  }

  @override
  Stream<ForkMovieChoice?> watch(String group) {
    final service = CentrifugoService.instance;
    StreamSubscription<void>? reconnect;
    return subscribedStream<ForkMovieChoice?>(
      start: (add) {
        reconnect = service.reconnected.listen((_) => add(null));
      },
      subscribe: (add) =>
          service.subscribeDelta('pair:$group', collection, (event) {
            final record = event.record;
            if (record == null || event.action == 'delete') {
              add(null);
              return;
            }
            if (record.getStringValue('group_id') != group) return;
            add(ForkMovieChoice.parse(record));
          }),
      stop: () => reconnect?.cancel(),
    );
  }
}
