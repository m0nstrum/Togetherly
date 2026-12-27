import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../dict_strings.dart' show ruEn;
import '../../widgets/app_sheet.dart';
import 'movie_deck.dart';

const _pref = 'movie_deck_kinds_v1';

Future<Set<String>> readMovieFilters() async {
  try {
    final stored = (await SharedPreferences.getInstance()).getStringList(_pref);
    final valid = movieCategories.intersection(stored?.toSet() ?? {});
    if (valid.isNotEmpty) return valid;
  } catch (_) {
    // An optional preference must never block the shared deck.
  }
  return movieCategories;
}

Future<bool> saveMovieFilters(Set<String> categories) async {
  try {
    return await (await SharedPreferences.getInstance()).setStringList(
      _pref,
      categories.toList(),
    );
  } catch (_) {
    return false;
  }
}

String movieKind(String kind, {bool plural = false}) => switch (kind) {
  'anime' => ruEn('Аниме', 'Anime'),
  'cartoon' =>
    plural ? ruEn('Мультфильмы', 'Animation') : ruEn('Мультфильм', 'Animation'),
  'animated-series' => ruEn('Мультсериал', 'Animated series'),
  'tv-series' => plural ? ruEn('Сериалы', 'Series') : ruEn('Сериал', 'Series'),
  _ => plural ? ruEn('Фильмы', 'Films') : ruEn('Фильм', 'Film'),
};

class MovieProgressButton extends StatelessWidget {
  const MovieProgressButton({
    super.key,
    required this.progress,
    required this.categories,
    required this.onPressed,
    this.compact = false,
  });

  final MovieProgress progress;
  final Set<String> categories;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final remainingMatches = progress.matches < kMovieTasteThreshold;
    final count = remainingMatches
        ? '${progress.matches}/$kMovieTasteThreshold'
        : '${progress.mine.clamp(0, kMovieVotesEach)}/$kMovieVotesEach';
    final String title;
    if (progress.ready) {
      title = ruEn('Подборка для вас двоих', 'Picks for both of you');
    } else if (remainingMatches) {
      title = ruEn(
        'До подборки · совпадения $count',
        'Matches for your picks · $count',
      );
    } else if (progress.mine < kMovieVotesEach) {
      title = ruEn(
        'До подборки · ваш выбор $count',
        'Your votes for picks · $count',
      );
    } else {
      title = ruEn('Ждём выбор партнёра', 'Waiting for your partner’s votes');
    }
    final filterNames = [
      for (final kind in movieCategories)
        if (categories.contains(kind)) movieKind(kind, plural: true),
    ];
    final all = categories.length == movieCategories.length;
    final summary = all
        ? ruEn('Все форматы', 'All types')
        : filterNames.join(', ');

    return Semantics(
      button: true,
      hint: ruEn('Настроить подборку', 'Adjust recommendations'),
      value: compact ? title : null,
      child: InkWell(
        key: const ValueKey('movie-filters'),
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: compact
                    ? Text(
                        all
                            ? summary
                            : '${ruEn('Форматы', 'Types')} ${categories.length}/${movieCategories.length}',
                        style: text.bodyMedium,
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: text.titleSmall),
                          const SizedBox(height: 4),
                          Text(
                            summary,
                            style: text.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
              ),
              const SizedBox(width: 8),
              SizedBox.square(
                dimension: 48,
                child: Icon(Icons.tune_rounded, color: colors.primary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<Set<String>?> chooseMovieFilters(
  BuildContext context,
  Set<String> current,
  MovieProgress progress,
) {
  final selected = Set.of(current);
  return showModalSheet<Set<String>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => StatefulBuilder(
      builder: (context, change) {
        final text = Theme.of(context).textTheme;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  ruEn('Что предлагать?', 'What should we suggest?'),
                  style: MediaQuery.textScalerOf(context).scale(16) > 22
                      ? text.titleMedium
                      : text.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  ruEn(
                    'Фильтр действует на этом устройстве. Фильмы, добавленные вручную, останутся в колоде.',
                    'This filter applies on this device. Manually added films stay in the deck.',
                  ),
                ),
                const SizedBox(height: 8),
                for (final kind in movieCategories)
                  CheckboxListTile(
                    key: ValueKey('movie-kind-$kind'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(movieKind(kind, plural: true)),
                    value: selected.contains(kind),
                    onChanged: (on) => change(() {
                      if (on == true) {
                        selected.add(kind);
                      } else {
                        selected.remove(kind);
                      }
                    }),
                  ),
                if (selected.isEmpty)
                  Text(
                    ruEn(
                      'Выберите хотя бы один формат.',
                      'Choose at least one type.',
                    ),
                    style: text.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  key: const ValueKey('movie-apply'),
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(context, selected),
                  child: Text(ruEn('Применить', 'Apply')),
                ),
                const Divider(height: 24),
                Text(
                  ruEn('Как работает подборка', 'How picks work'),
                  style: text.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  ruEn(
                    'После $kMovieTasteThreshold совпадений и $kMovieVotesEach голосов от каждого начнём чаще показывать фильмы в вашем вкусе. Всегда оставим место для нового.',
                    'After $kMovieTasteThreshold matches and $kMovieVotesEach votes each, you’ll see more films to suit both of you. There’s always room for surprises.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  ruEn(
                    'Совпадений — ${progress.matches}. Ваших голосов — ${progress.mine}.',
                    'You have ${progress.matches} matches. You’ve voted ${progress.mine} times.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  ruEn(
                    'Каталог из Викиданных хранится на телефоне. Подборка рассчитывается здесь же. Для голосования и поиска в сети нужен интернет.',
                    'The Wikidata catalog and recommendations are on your phone. Voting and online search require a connection.',
                  ),
                  style: text.bodyMedium,
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
