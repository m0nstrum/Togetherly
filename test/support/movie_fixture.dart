import 'dart:async';
import 'package:love_app/fork/movies/movie_choices.dart';

class MovieMemory implements ForkMovieRepository {
  MovieMemory({required this.me, this.seed});

  final String me;
  int? seed;
  bool failRead = false;
  @override
  Future<int?> deckSeed(String group) async => seed;

  final changes = StreamController<ForkMovieChoice?>.broadcast();
  List<ForkMovieChoice?> rows = [];
  bool failing = false;
  Completer<void>? acknowledgement;
  Completer<List<ForkMovieChoice?>>? delayedRead;
  int reads = 0, writes = 0;
  @override
  Future<List<ForkMovieChoice?>> list(String group) async {
    reads++;
    if (failRead) throw StateError('offline');
    final delayed = delayedRead;
    delayedRead = null;
    return delayed == null ? List.of(rows) : await delayed.future;
  }

  @override
  Future<ForkMovieChoice> propose(String group, ForkMovieCard movie) async {
    final existing = rows.whereType<ForkMovieChoice>().where(
      (row) => row.author == me && row.movie.key == movie.key,
    );
    return existing.isNotEmpty ? existing.first : vote(group, movie, null);
  }

  @override
  Future<ForkMovieChoice> vote(
    String group,
    ForkMovieCard movie,
    bool? value,
  ) async {
    writes++;
    if (acknowledgement != null) await acknowledgement!.future;
    if (failing) throw StateError('offline');
    rows.removeWhere((row) => row?.author == me && row?.movie.key == movie.key);
    final choice = ForkMovieChoice(
      id: 'mine-${movie.key}',
      author: me,
      tag: 'opaque',
      movie: movie,
      vote: value,
      created: DateTime.utc(2026),
    );
    rows.insert(0, choice);
    return choice;
  }

  @override
  Stream<ForkMovieChoice?> watch(String group) => changes.stream;
}
