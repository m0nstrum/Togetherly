import 'package:flutter/material.dart';

import '../../dict_strings.dart' show ruEn;
import 'movie_choices.dart';
import 'movie_filters.dart';

/// Lazily build rows of the existing poster grid. Titles without cover art
/// take only as much room as their own text. Never prefetch missing posters.
class MovieTiles extends StatelessWidget {
  const MovieTiles({
    super.key,
    required this.movies,
    required this.onInfo,
    this.onAdd,
    this.inDeck,
    this.adding = const {},
  });

  final List<ForkMovieCard> movies;
  final ValueChanged<ForkMovieCard> onInfo;
  final ValueChanged<ForkMovieCard>? onAdd;
  final bool Function(String)? inDeck;
  final Set<String> adding;

  @override
  Widget build(BuildContext context) {
    final font = MediaQuery.textScalerOf(context).scale(14);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          const gap = 12.0;
          final columns = ((box.crossAxisExtent + gap) / (font * 10.6 + gap))
              .floor()
              .clamp(1, 5);
          return SliverList.builder(
            itemCount: (movies.length / columns).ceil(),
            itemBuilder: (context, index) => Padding(
              padding: const EdgeInsets.only(bottom: gap),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < columns; i++) ...[
                      if (i > 0) const SizedBox(width: gap),
                      Expanded(
                        child: index * columns + i < movies.length
                            ? _item(context, movies[index * columns + i])
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _item(BuildContext context, ForkMovieCard movie) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final existing = inDeck?.call(movie.key) ?? false;
    final busy = adding.contains(movie.key);
    final add = onAdd;
    final label = [
      movie.title,
      if (movie.year.isNotEmpty) movie.year,
    ].join(', ');
    final open = movie.info == null ? null : () => onInfo(movie);
    final meta = [
      movieKind(movie.data['kind'] as String),
      if (movie.year.isNotEmpty) movie.year,
    ].join(' · ');
    return Card.filled(
      key: ValueKey('movie-tile-${movie.key}'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: colors.surfaceContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              // In search, reading a card must never add it to the shared deck.
              onTap: add == null ? open : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (movie.poster case final String url)
                    Image.network(
                      url,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      frameBuilder: (context, child, frame, _) =>
                          AspectRatio(aspectRatio: 2 / 3, child: child),
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          meta,
                          style: text.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(movie.title, style: text.titleMedium),
                        if (movie.poster == null &&
                            movie.genres.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(movie.genres, style: text.bodyMedium),
                        ],
                      ],
                    ),
                  ),
                  if (add == null && open != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Icon(
                          Icons.open_in_new_rounded,
                          semanticLabel: ruEn(
                            'Открыть на сайте',
                            'Open on website',
                          ),
                          color: colors.primary,
                          size: 20,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (add != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Semantics(
                label: label,
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                  ),
                  onPressed: existing || busy ? null : () => add(movie),
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          existing ? Icons.check_rounded : Icons.add_rounded,
                        ),
                  label: Text(
                    existing
                        ? ruEn('В колоде', 'In deck')
                        : ruEn('В колоду', 'Add film'),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
