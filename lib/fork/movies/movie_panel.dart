import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../dict_strings.dart' show ruEn;
import '../../theme/motion.dart';
import 'movie_catalog.dart';
import 'movie_choices.dart';
import 'movie_filters.dart';

/// Gestures are an alternative to the controls. Keep the same title under
/// the user's finger if a live update arrives while a swipe is in progress.
class MovieSwipeArea extends StatefulWidget {
  const MovieSwipeArea({
    super.key,
    required this.child,
    required this.onVote,
    required this.onHold,
  });

  final Widget child;
  final Future<bool> Function(bool)? onVote;
  final ValueChanged<bool> onHold;

  @override
  State<MovieSwipeArea> createState() => _MovieSwipeAreaState();
}

class _MovieSwipeAreaState extends State<MovieSwipeArea>
    with SingleTickerProviderStateMixin {
  late final _x = AnimationController.unbounded(vsync: this);
  bool _settling = false, _dragging = false;

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  Future<void> _release(
    double width,
    double velocity, {
    bool cancel = false,
  }) async {
    if (!_dragging || _settling || !mounted) return;
    _dragging = false;
    _settling = true;
    final dx = _x.value;
    final far = dx.abs() >= math.min(110.0, width * 0.28);
    final fast = velocity.abs() > 700 && velocity.sign == dx.sign;
    final vote = widget.onVote;
    final reduce = MediaQuery.disableAnimationsOf(context);
    try {
      if (!cancel && (far || fast) && vote != null) {
        unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
        if (!reduce) {
          await _x
              .animateTo(
                dx.sign * width * 1.3,
                duration: Motion.nudge,
                curve: Motion.standardIn,
              )
              .orCancel;
        } else {
          _x.value = 0;
        }
        if (!mounted) return;
        final saved = await vote(dx > 0);
        if (saved || !mounted) return;
      }
      if (!reduce) {
        await _x
            .animateTo(0, duration: Motion.nudge, curve: Motion.emphasizedOut)
            .orCancel;
      }
    } on TickerCanceled {
      // The route or the current pair changed while moving the card.
    } finally {
      if (mounted) {
        _settling = false;
        _x.value = 0;
        widget.onHold(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.onVote != null;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        onHorizontalDragStart: active
            ? (_) {
                if (!_settling) {
                  _dragging = true;
                  widget.onHold(true);
                }
              }
            : null,
        onHorizontalDragUpdate: active
            ? (event) {
                if (!_settling) _x.value += event.delta.dx;
              }
            : null,
        onHorizontalDragCancel: active
            ? () {
                unawaited(_release(box.maxWidth, 0, cancel: true));
              }
            : null,
        onHorizontalDragEnd: active
            ? (end) =>
                  unawaited(_release(box.maxWidth, end.primaryVelocity ?? 0))
            : null,
        child: AnimatedBuilder(
          animation: _x,
          child: widget.child,
          builder: (context, child) {
            final dx = _x.value;
            final colors = Theme.of(context).colorScheme;
            final yes = dx > 0;
            return Transform.translate(
              offset: Offset(dx, reduce ? 0 : dx.abs() * 0.06),
              child: Transform.rotate(
                angle: reduce ? 0 : (dx / math.max(1, box.maxWidth)) * 0.25,
                child: Stack(
                  children: [
                    child!,
                    if (dx.abs() > 24)
                      Positioned.fill(
                        child: Align(
                          alignment: yes
                              ? Alignment.topLeft
                              : Alignment.topRight,
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Opacity(
                              opacity: ((dx.abs() - 24) / 64).clamp(0, 1),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: yes
                                      ? colors.primary
                                      : colors.inverseSurface,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                  child: Text(
                                    yes
                                        ? ruEn('Хочу', 'Want it')
                                        : ruEn('Не сейчас', 'Not now'),
                                    style: TextStyle(
                                      color: yes
                                          ? colors.onPrimary
                                          : colors.onInverseSurface,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class MoviePanel extends StatelessWidget {
  const MoviePanel({
    super.key,
    required this.movie,
    required this.catalog,
    required this.language,
    required this.similar,
    required this.onInfo,
    this.poster,
  });
  final ForkMovieCard movie;
  final MovieCatalog? catalog;
  final String language;
  final String? similar;
  final VoidCallback? onInfo;
  final Widget? poster;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final compact =
        MediaQuery.textScalerOf(context).scale(16) > 22 ||
        MediaQuery.sizeOf(context).height < 500;
    final entry = catalog?[movie.key];
    final director = catalog?.label(entry?.director, language);
    final country = catalog?.label(entry?.country, language);
    final meta = [
      movieKind(movie.data['kind'] as String),
      if (movie.year.isNotEmpty) movie.year,
      ?country,
    ].join(' · ');
    final host = Uri.tryParse(movie.info ?? '')?.host;
    return Card.filled(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: colors.surfaceContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (poster != null) SizedBox(height: 210, child: poster),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!compact) ...[
                  Text(
                    meta,
                    style: text.titleSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                Semantics(
                  header: true,
                  liveRegion: true,
                  child: Text(
                    movie.title,
                    key: const ValueKey('movie-card-title'),
                    style: (compact ? text.bodyLarge : text.headlineMedium)
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (movie.original.isNotEmpty && movie.original != movie.title)
                  Text(
                    movie.original,
                    style: text.bodyLarge?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 14),
                if (compact)
                  Text(
                    meta,
                    style: text.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                if (movie.genres.isNotEmpty)
                  Text(movie.genres, style: text.bodyLarge),
                if (director != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    ruEn('Режиссёр — $director', 'Directed by $director'),
                    style: text.bodyMedium,
                  ),
                ],
                if (movie.description.isNotEmpty)
                  Text(
                    movie.description,
                    maxLines: 8,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (similar case final String shared) ...[
                  const Divider(height: 28),
                  Text(
                    ruEn('Похоже на «$shared»', 'Similar to “$shared”'),
                    key: const ValueKey('movie-similar'),
                    style: text.titleMedium?.copyWith(color: colors.primary),
                  ),
                ],
                if (movie.info != null) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: onInfo,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: Text(switch (host) {
                      'kinopoisk.ru' => ruEn('На Кинопоиске', 'Kinopoisk'),
                      'imdb.com' => 'IMDb',
                      'wikidata.org' => ruEn('Викиданные', 'Wikidata'),
                      _ => ruEn('О фильме', 'About the film'),
                    }),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
