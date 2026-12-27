import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../dict_strings.dart' show ruEn;
import '../../services/movie_search_service.dart';
import '../../utils/safe_launch.dart';
import '../ui/feedback.dart';
import '../../services/locale_service.dart';
import 'movie_catalog.dart';
import 'movie_choices.dart';
import 'movie_deck.dart';
import 'movie_filters.dart';
import 'movie_panel.dart';
import 'movie_tiles.dart';

class ForkMovieSwipesScreen extends StatelessWidget {
  const ForkMovieSwipesScreen({
    super.key,
    required this.groupId,
    required this.myUid,
    required this.partnerUid,
    this.repository,
    this.search,
    this.loadCatalog = MovieCatalog.load,
    this.identityChanges,
    this.isCurrent,
    this.authChanges,
  });

  final String groupId, myUid, partnerUid;
  final ForkMovieRepository? repository;
  final Future<List<MovieResult>> Function(String)? search;
  final Future<MovieCatalog> Function() loadCatalog;
  final Listenable? identityChanges;
  final bool Function()? isCurrent;
  final Stream<String?>? authChanges;

  @override
  Widget build(BuildContext context) => _MovieSession(
    key: ValueKey((groupId, myUid, partnerUid, repository)),
    input: this,
  );
}

class _MovieSession extends StatefulWidget {
  const _MovieSession({required super.key, required this.input});
  final ForkMovieSwipesScreen input;

  @override
  State<_MovieSession> createState() => _MovieSessionState();
}

class _MovieSessionState extends State<_MovieSession> {
  ForkMovieSwipesScreen get input => widget.input;
  late final repo = input.repository ?? ForkMovieChoices.instance;
  final _query = TextEditingController();
  final _deckScroll = ScrollController();
  StreamSubscription<ForkMovieChoice?>? _events;
  StreamSubscription<String?>? _auth;
  List<ForkMovieChoice?> _rows = [];
  List<ForkMovieCard> _results = [];
  Future<void>? _refreshing;
  bool _again = false, _loading = false, _failed = false, _busy = false;
  bool _local = false, _tooShort = false;
  int _searchRevision = 0;
  bool _searching = false, _searchFailed = false, _searched = false;
  final _adding = <String>{};
  ForkMovieCard? _undo;
  String? _restore;
  int _writeRevision = 0;
  bool _readOnce = false;
  Set<String> _knownMatches = {};
  MovieDeck? _catalog;
  int? _deckSeed;
  bool _preparing = false, _catalogFailed = false, _noSeed = false;
  bool _expired = false;
  Set<String> _filters = movieCategories;
  MovieSuggestion? _suggestion, _held, _retry;
  ForkMoviePicks? _snapshot;

  ForkMoviePicks get _picks => _snapshot ??= ForkMoviePicks(
    _rows.whereType<ForkMovieChoice>().toList(),
    input.myUid,
    input.partnerUid,
  );

  String get _language => LocaleService.instance.language.code;
  bool get _samePair => !_expired && (input.isCurrent?.call() ?? true);
  MovieSuggestion get _current =>
      _held ??
      _retry ??
      (_suggestion ??=
          _catalog?.next(
            _picks,
            language: _language,
            categories: _filters,
            restore: _restore,
          ) ??
          MovieSuggestion(
            const MovieProgress(0, 0, 0, 0),
            movie: _picks.pending.firstOrNull,
          ));

  void _invalidate() {
    _snapshot = null;
    _suggestion = null;
    final retryKey = _retry?.movie?.key;
    if (retryKey != null && _picks.votes[retryKey]?[input.myUid] != null) {
      _retry = null;
    }
  }

  @override
  void initState() {
    super.initState();
    input.identityChanges?.addListener(_checkIdentity);
    _auth = input.authChanges?.listen((id) {
      if (id != null && id != input.myUid) _expire();
    });
    if (!mounted || !_samePair) {
      _expired = true;
      return;
    }
    _events = repo
        .watch(input.groupId)
        .listen(
          _onChange,
          onError: (Object _) {
            if (mounted && _samePair) setState(() => _failed = true);
          },
        );
    unawaited(_refresh());
  }

  void _checkIdentity() {
    if (input.isCurrent?.call() == false) _expire();
  }

  void _expire() {
    if (!mounted || _expired) return;
    unawaited(_events?.cancel());
    setState(() {
      _expired = true;
      _rows = [];
      _results = [];
      _held = null;
      _retry = null;
      _undo = null;
      _catalog = null;
      _invalidate();
    });
  }

  @override
  void dispose() {
    input.identityChanges?.removeListener(_checkIdentity);
    unawaited(_auth?.cancel());
    unawaited(_events?.cancel());
    _query.dispose();
    _deckScroll.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    if (_preparing || !mounted || !_samePair) return;
    setState(() {
      _preparing = true;
      _catalogFailed = false;
      _noSeed = false;
    });
    try {
      final seed = await repo.deckSeed(input.groupId);
      if (!mounted || !_samePair) return;
      if (seed == null) {
        setState(() {
          _noSeed = true;
          _deckSeed = null;
          _catalog = null;
          _retry = null;
          _suggestion = null;
        });
        return;
      }
      if (_catalog != null && seed == _deckSeed) return;
      final filters = _catalog == null ? await readMovieFilters() : _filters;
      final catalog = _catalog?.catalog ?? await input.loadCatalog();
      if (!mounted || !_samePair) return;
      setState(() {
        _filters = filters;
        _deckSeed = seed;
        _catalog = MovieDeck(catalog, seed);
        _suggestion = null;
      });
    } catch (_) {
      if (mounted && _samePair) setState(() => _catalogFailed = true);
    } finally {
      if (mounted && _samePair) setState(() => _preparing = false);
    }
  }

  Future<void> _chooseFilters() async {
    if (!mounted || !_samePair || _busy || _held != null) return;
    final options = await chooseMovieFilters(
      context,
      _filters,
      _current.progress,
    );
    if (!mounted || !_samePair || options == null) return;
    setState(() {
      _filters = options;
      _retry = null;
      _suggestion = null;
    });
    if (!await saveMovieFilters(options) && mounted && _samePair) {
      ForkNotice.info(
        context,
        ruEn(
          'Фильтр действует до закрытия экрана.',
          'This filter applies until you close the screen.',
        ),
      );
    }
  }

  Future<void> _refresh() {
    if (!mounted || !_samePair) return Future.value();
    unawaited(_prepare());
    if (_refreshing != null) {
      _again = true;
      return _refreshing!;
    }
    final future = _read();
    _refreshing = future;
    unawaited(
      future.then((_) {
        if (identical(_refreshing, future)) _refreshing = null;
      }),
    );
    return future;
  }

  Future<void> _read() async {
    if (!mounted || !_samePair) return;
    setState(() => _loading = true);
    do {
      _again = false;
      try {
        final revision = _writeRevision;
        final rows = await repo.list(input.groupId);
        if (revision != _writeRevision) {
          _again = true;
          continue;
        }
        if (mounted && _samePair) {
          setState(() {
            _rows = List.of(rows);
            _invalidate();
            _failed = false;
          });
          _announceMatches();
          _readOnce = true;
        }
      } catch (_) {
        if (mounted && _samePair) setState(() => _failed = true);
      }
    } while (_again && mounted && _samePair);
    if (mounted && _samePair) setState(() => _loading = false);
  }

  void _onChange(ForkMovieChoice? event) {
    if (!mounted || !_samePair) return;
    if (event == null ||
        !_readOnce ||
        _failed ||
        event.updated == null ||
        _rows.contains(null)) {
      unawaited(_refresh());
      return;
    }
    if (event.author != input.myUid && event.author != input.partnerUid) return;
    _accept(event, live: true);
  }

  void _accept(ForkMovieChoice saved, {bool live = false}) {
    final previous = _rows
        .whereType<ForkMovieChoice>()
        .where((row) => row.id == saved.id)
        .firstOrNull;
    final seen = previous?.updated;
    final time = saved.updated;
    if (seen != null && time != null) {
      if (seen.isAfter(time)) return;
      if (seen.isAtSameMomentAs(time)) {
        if (previous?.vote == saved.vote &&
            previous?.proposed == saved.proposed) {
          return;
        }
        // The server timestamps have millisecond resolution. Resolve a tie
        // between two different decisions with an authoritative read.
        if (live) {
          unawaited(_refresh());
          return;
        }
      }
    }
    _writeRevision++;
    setState(() {
      _rows.removeWhere(
        (choice) =>
            choice?.id == saved.id ||
            (choice?.author == saved.author &&
                choice?.movie.key == saved.movie.key),
      );
      _rows.insert(0, saved);
      _invalidate();
    });
    _announceMatches();
  }

  void _announceMatches() {
    final matches = _picks.matches;
    final fresh = matches
        .where((movie) => !_knownMatches.contains(movie.key))
        .toList();
    _knownMatches = matches.map((movie) => movie.key).toSet();
    if (_readOnce && fresh.isNotEmpty) {
      unawaited(HapticFeedback.mediumImpact().catchError((Object _) {}));
      ForkNotice.info(
        context,
        ruEn(
          'Совпало: ${fresh.first.title}',
          'It’s a match: ${fresh.first.title}',
        ),
      );
    }
  }

  Future<bool> _vote(ForkMovieCard movie, bool? value) async {
    if (!mounted || !_samePair || !_readOnce || _busy) return false;
    if (value != null && _picks.votes[movie.key]?[input.myUid] != null) {
      return false;
    }
    if (value == null && _undo?.key != movie.key) return false;
    setState(() {
      if (value != null && _current.movie?.key == movie.key) _retry = _current;
      _busy = true;
    });
    try {
      final saved = await repo.vote(input.groupId, movie, value);
      if (!mounted || !_samePair) return false;
      _accept(saved);
      setState(() {
        _retry = null;
        _undo = value == null ? null : movie;
        _restore = value == null ? movie.key : null;
        _suggestion = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _samePair &&
            _deckScroll.hasClients &&
            _deckScroll.offset > 0) {
          _deckScroll.jumpTo(0);
        }
      });
      return true;
    } catch (error) {
      if (mounted && _samePair) {
        ForkNotice.error(
          context,
          error,
          retry: () {
            if (mounted &&
                _samePair &&
                (value == null || _current.movie?.key == movie.key)) {
              unawaited(_vote(movie, value));
            }
          },
        );
      }
      return false;
    } finally {
      if (mounted && _samePair) setState(() => _busy = false);
    }
  }

  Future<void> _propose(ForkMovieCard movie) async {
    if (!mounted || !_samePair || _adding.contains(movie.key)) return;
    setState(() => _adding.add(movie.key));
    try {
      final saved = await repo.propose(input.groupId, movie);
      if (mounted && _samePair) {
        _accept(saved);
        ForkNotice.info(context, ruEn('В общей колоде', 'In your shared deck'));
      }
    } catch (error) {
      if (mounted && _samePair) {
        ForkNotice.error(context, error, retry: () => _propose(movie));
      }
    } finally {
      if (mounted && _samePair) setState(() => _adding.remove(movie.key));
    }
  }

  Future<void> _search({bool online = false}) async {
    final query = _query.text.trim();
    if (!mounted || !_samePair || _searching) return;
    if (query.runes.length < 2) {
      setState(() => _tooShort = true);
      return;
    }
    FocusScope.of(context).unfocus();
    final revision = ++_searchRevision;
    final local =
        _catalog?.catalog.search(query, _language).take(30).toList() ??
        <ForkMovieCard>[];
    setState(() {
      _local = !online && local.isNotEmpty;
      _searching = !_local;
      _searchFailed = false;
      _searched = _local;
      _results = local;
    });
    if (_local) return;
    try {
      final results = await (input.search ?? MovieSearchService.search)(query);
      if (mounted && _samePair && revision == _searchRevision) {
        final combined = {for (final movie in local) movie.key: movie};
        for (final result in results) {
          final movie = ForkMovieCard.fromResult(result);
          combined.putIfAbsent(movie.key, () => movie);
        }
        setState(() {
          _results = combined.values.toList();
          _searched = true;
        });
      }
    } catch (_) {
      if (mounted && _samePair && revision == _searchRevision) {
        setState(() => _searchFailed = true);
      }
    } finally {
      if (mounted && _samePair && revision == _searchRevision) {
        setState(() => _searching = false);
      }
    }
  }

  Future<void> _info(ForkMovieCard movie) async {
    if (mounted &&
        _samePair &&
        !await safeLaunchString(movie.info) &&
        mounted &&
        _samePair) {
      ForkNotice.failure(context, ForkFailure.unknown);
    }
  }

  bool get _compact {
    final size = MediaQuery.sizeOf(context);
    return size.height < 500 || MediaQuery.textScalerOf(context).scale(16) > 22;
  }

  @override
  Widget build(BuildContext context) => !_samePair
      ? Scaffold(
          appBar: AppBar(),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Text(
                ruEn(
                  'Связь изменилась. Откройте колоду заново.',
                  'The active connection changed. Open the deck again.',
                ),
              ),
            ),
          ),
        )
      : DefaultTabController(
          length: 3,
          child: Scaffold(
            appBar: AppBar(
              toolbarHeight: _compact
                  ? MediaQuery.textScalerOf(context).scale(20).clamp(48, 72)
                  : 60,
              title: Text(
                _compact
                    ? ruEn('Кино', 'Films')
                    : ruEn('Что посмотрим?', 'What shall we watch?'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _compact
                    ? Theme.of(context).textTheme.titleMedium
                    : null,
              ),
              bottom: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelPadding: _compact
                    ? const EdgeInsets.symmetric(horizontal: 6)
                    : null,
                tabs: [
                  Tab(
                    key: const ValueKey('movies-deck-tab'),
                    text: ruEn('Выбор', 'Swipe'),
                  ),
                  Tab(
                    key: const ValueKey('movies-search-tab'),
                    text: ruEn('Добавить', 'Add films'),
                  ),
                  Tab(
                    text: ruEn(
                      'Совпало · ${_picks.matches.length}',
                      'Matches · ${_picks.matches.length}',
                    ),
                  ),
                ],
              ),
            ),
            body: Column(
              children: [
                if (_loading || _preparing) const LinearProgressIndicator(),
                Expanded(
                  child: SafeArea(
                    top: false,
                    child: TabBarView(children: [_deck(), _find(), _matches()]),
                  ),
                ),
              ],
            ),
          ),
        );
  Widget _status() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_failed)
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              ruEn(
                'Не удалось обновить колоду.',
                'Could not refresh the deck.',
              ),
            ),
            TextButton(
              onPressed: _refresh,
              child: Text(ruEn('Повторить', 'Retry')),
            ),
          ],
        ),
      if (_rows.any((row) => row == null))
        Text(
          ruEn(
            'Часть карточек закрыта. Нужны ключи пары с другого устройства или из бэкапа.',
            'Some cards are locked. Pair keys from another device or a backup are required.',
          ),
        ),
    ],
  );
  // На коротком экране и над клавиатурой оставляем всё в одной прокрутке.
  Widget _deck() => LayoutBuilder(
    builder: (_, box) =>
        _deckContent(pinVotes: _compact && box.maxHeight >= 320),
  );

  Widget _deckContent({required bool pinVotes}) {
    final current = _current;
    final movie = current.movie;
    final loading = (_loading && !_readOnce) || (_preparing && movie == null);
    final canAct = !_busy && _held == null && _readOnce;
    final filters = _catalog != null;
    final colors = Theme.of(context).colorScheme;
    final votes = movie == null || loading
        ? null
        : KeyedSubtree(
            key: ValueKey(('vote', movie.key)),
            child: _controls(movie, canAct),
          );
    final deck = RefreshIndicator(
      onRefresh: _refresh,
      child: SingleChildScrollView(
        key: const PageStorageKey('movies-deck'),
        controller: _deckScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _status(),
            if (_catalogFailed || _noSeed)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    _noSeed
                        ? ruEn(
                            'Для подборки нужны ключи пары.',
                            'Pair keys are needed for recommendations.',
                          )
                        : ruEn(
                            'Не удалось открыть каталог.',
                            'Could not open the catalog.',
                          ),
                  ),
                  TextButton(
                    key: const ValueKey('movie-retry-catalog'),
                    onPressed: _prepare,
                    child: Text(ruEn('Повторить', 'Retry')),
                  ),
                ],
              ),
            if (filters && _readOnce) ...[
              MovieProgressButton(
                progress: current.progress,
                categories: _filters,
                onPressed: canAct ? _chooseFilters : null,
                compact: _compact,
              ),
              if (!_compact) const SizedBox(height: 10),
            ],
            if (loading) ...[
              const SizedBox(height: 32),
              Center(
                child: Text(ruEn('Открываем колоду…', 'Opening your deck…')),
              ),
            ] else if (movie == null && !_failed) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  filters
                      ? _filters.length < movieCategories.length
                            ? ruEn(
                                'В этих форматах всё просмотрено. Измените фильтр или добавьте фильм.',
                                'No more titles for these types. Change filters or add a film.',
                              )
                            : ruEn(
                                'Каталог пройден. Можно добавить свои фильмы.',
                                'You’ve finished the catalog. Add your own films.',
                              )
                      : ruEn(
                          'Добавьте фильмы в общую колоду на вкладке «Добавить».',
                          'Add films to your shared deck in the Add films tab.',
                        ),
                ),
              ),
              Builder(
                builder: (context) => FilledButton.tonalIcon(
                  onPressed: () =>
                      DefaultTabController.of(context).animateTo(1),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(ruEn('Добавить фильм', 'Add a film')),
                ),
              ),
            ] else if (movie != null) ...[
              MovieSwipeArea(
                key: ValueKey(movie.key),
                onVote: _busy || !_readOnce
                    ? null
                    : (value) => _vote(movie, value),
                onHold: (hold) {
                  if (mounted && _samePair) {
                    setState(() => _held = hold ? current : null);
                  }
                },
                child: MoviePanel(
                  movie: movie,
                  catalog: _catalog?.catalog,
                  language: _language,
                  similar: current.similar,
                  onInfo: _busy ? null : () => _info(movie),
                  poster: movie.poster == null
                      ? null
                      : _poster(movie.poster, fit: BoxFit.cover),
                ),
              ),
              if (!pinVotes && votes != null) ...[
                const SizedBox(height: 16),
                votes,
              ],
              if (_undo == null && !_busy && _readOnce) ...[
                const SizedBox(height: 14),
                Text(
                  ruEn(
                    'Можно смахнуть влево или вправо. Два «хочу» появятся в совпадениях.',
                    'Or swipe left or right. Two yes votes appear in Matches.',
                  ),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (_undo != null)
              TextButton.icon(
                key: const ValueKey('movie-undo'),
                onPressed: canAct ? () => _vote(_undo!, null) : null,
                icon: const Icon(Icons.undo_rounded),
                label: Text(
                  ruEn('Отменить последний выбор', 'Undo last choice'),
                ),
              ),
          ],
        ),
      ),
    );
    if (!pinVotes || votes == null) return deck;
    return Column(
      children: [
        Expanded(child: deck),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: votes,
        ),
      ],
    );
  }

  Widget _controls(ForkMovieCard movie, bool enabled) {
    final no = OutlinedButton.icon(
      key: const ValueKey('movie-no'),
      onPressed: enabled ? () => _vote(movie, false) : null,
      icon: const Icon(Icons.close_rounded),
      label: Text(ruEn('Не сейчас', 'Not now')),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      ),
    );
    final yes = FilledButton.icon(
      key: const ValueKey('movie-yes'),
      onPressed: enabled ? () => _vote(movie, true) : null,
      icon: const Icon(Icons.favorite_rounded),
      label: Text(ruEn('Хочу', 'Want it')),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final font = MediaQuery.textScalerOf(context).scale(14);
        if (box.maxWidth < font * 19) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [no, const SizedBox(height: 8), yes],
          );
        }
        return Row(
          children: [
            Expanded(child: no),
            const SizedBox(width: 12),
            Expanded(child: yes),
          ],
        );
      },
    );
  }

  Widget _poster(String? url, {BoxFit fit = BoxFit.cover}) {
    final cs = Theme.of(context).colorScheme;
    final empty = ColoredBox(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.movie_outlined, size: 40, color: cs.onSurfaceVariant),
      ),
    );
    if (url == null || url.isEmpty) return empty;
    return Image.network(url, fit: fit, errorBuilder: (_, _, _) => empty);
  }

  Widget _find() => CustomScrollView(
    key: const ValueKey('movies-search-list'),
    slivers: [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _status(),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                onChanged: (_) {
                  if (_searched || _searchFailed || _searching || _tooShort) {
                    setState(() {
                      _searchRevision++;
                      _tooShort = false;
                      _searching = false;
                      _local = false;
                      _results = [];
                      _searched = false;
                      _searchFailed = false;
                    });
                  }
                },
                decoration: InputDecoration(
                  errorText: _tooShort
                      ? ruEn(
                          'Введите хотя бы два знака.',
                          'Enter at least two characters.',
                        )
                      : null,
                  errorMaxLines: 3,
                  labelText: ruEn(
                    'Название фильма или сериала',
                    'Film or series title',
                  ),
                  suffixIcon: IconButton(
                    tooltip: ruEn('Найти', 'Search'),
                    onPressed: _searching ? null : _search,
                    icon: const Icon(Icons.search_rounded),
                  ),
                ),
              ),
            ),
            if (_local)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(ruEn('На устройстве', 'On this device')),
                    TextButton(
                      key: const ValueKey('movie-search-online'),
                      onPressed: () => _search(online: true),
                      child: Text(
                        ruEn('Искать ещё в сети', 'More results online'),
                      ),
                    ),
                  ],
                ),
              ),
            if (_searching) const LinearProgressIndicator(),
            if (_searchFailed)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text(
                      _results.isNotEmpty
                          ? ruEn(
                              'Сетевой поиск недоступен. Вот что есть на устройстве.',
                              'Online search is unavailable. Showing titles on this device.',
                            )
                          : ruEn(
                              'Поиск недоступен. Проверьте связь и попробуйте позже.',
                              'Search is unavailable. Check your connection and try later.',
                            ),
                    ),
                    TextButton(
                      onPressed: () => _search(online: true),
                      child: Text(ruEn('Повторить', 'Retry')),
                    ),
                  ],
                ),
              ),
            if (_searched && _results.isEmpty)
              Text(ruEn('Ничего не найдено', 'No films found')),
          ],
        ),
      ),
      MovieTiles(
        movies: _results,
        onInfo: _info,
        onAdd: _propose,
        inDeck: _picks.visible,
        adding: _adding,
      ),
    ],
  );

  Widget _matches() {
    final matches = _picks.matches;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _status(),
                  if (matches.isEmpty && !_loading && !_failed)
                    Text(
                      ruEn(
                        'Пока нет общих «Хочу». Выбирайте фильмы независимо друг от друга.',
                        'No mutual yes votes yet. Choose films independently.',
                      ),
                    ),
                ],
              ),
            ),
          ),
          MovieTiles(
            movies: [
              for (final movie in matches)
                _catalog?.catalog.localize(movie, _language) ?? movie,
            ],
            onInfo: _info,
          ),
        ],
      ),
    );
  }
}
