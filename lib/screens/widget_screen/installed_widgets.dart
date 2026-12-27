import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';

import '../../services/locale_service.dart';

/// Одна строка на тип. Размеры используют общие настройки, экземпляры фото
/// по-прежнему выбираются внутри редактора. Не читаем intent и подписи ОС.
enum InstalledKind {
  pair,
  days,
  timer,
  petal,
  ownPhoto,
  partnerPhoto,
  grid,
  dayPhoto,
  note,
  together,
  miss,
  map,
  stats,
  mascot,
  streak,
  countdown,
  ring,
  yearGrid,
  canvas,
  mood,
  tiles,
  lockDays,
  lockMiss,
  lockMood,
  unknown;

  bool get onLockScreen =>
      this == lockDays || this == lockMiss || this == lockMood;

  static final _suffix = RegExp(r'(?:\d+x\d+)?Provider$');

  static InstalledKind of(HomeWidgetInfo info) {
    final name = info.androidClassName?.split('.').last ?? info.iOSKind ?? '';
    return switch (name.replaceFirst(_suffix, '')) {
      'LoveWidget' => pair,
      'DaysCounterWidget' => days,
      'TimerWidget' => timer,
      'PetalTimerWidget' => petal,
      'SelfPhotoWidget' => ownPhoto,
      'PartnerPhotoWidget' => partnerPhoto,
      'PhotoGridWidget' => grid,
      'PhotoDayWidget' => dayPhoto,
      'NoteWidget' => note,
      'TogetherWidget' => together,
      'MissWidget' => miss,
      'PairMapWidget' => map,
      'RelationshipStatsWidget' => stats,
      'MascotWidget' => mascot,
      'StreakWidget' => streak,
      'CountdownWidget' => countdown,
      'YearRingWidget' => ring,
      'YearGridWidget' => yearGrid,
      'CanvasWidget' => canvas,
      'MoodWidget' => mood,
      'MoodTilesWidget' => tiles,
      'LockDaysWidget' => lockDays,
      'LockMissWidget' => lockMiss,
      'LockMoodWidget' => lockMood,
      _ => unknown,
    };
  }

  (String, IconData) label(AppStrings s) => switch (this) {
    pair => (s.pairWidgetTitle, Icons.favorite_outline_rounded),
    days => (s.daysTogetherStat, Icons.calendar_today_rounded),
    timer => (s.timerWidgetTitle, Icons.timer_outlined),
    petal => (s.widgetPetalTimerTitle, Icons.local_florist_outlined),
    ownPhoto => (s.widgetModeMine, Icons.photo_outlined),
    partnerPhoto => (s.widgetModePartner, Icons.photo_library_outlined),
    grid => (s.photoGridWidget, Icons.grid_view_rounded),
    dayPhoto => (s.photoOfDay, Icons.image_outlined),
    note => (s.tgNoteTitle, Icons.sticky_note_2_outlined),
    together => (s.tgTogetherTitle, Icons.people_outline_rounded),
    miss => (s.tgMissTitle, Icons.favorite_rounded),
    map => (s.liveMapTitle, Icons.map_outlined),
    stats => (s.relationshipStats, Icons.bar_chart_rounded),
    mascot => (s.mascotWidgetTitle, Icons.pets_outlined),
    streak => (s.widgetStreakTitle, Icons.local_fire_department_outlined),
    countdown => (s.tgCountdownTitle, Icons.hourglass_bottom_rounded),
    ring => (s.tgRingTitle, Icons.donut_large_rounded),
    yearGrid => (s.tgGridTitle, Icons.calendar_month_outlined),
    canvas => (s.canvasWidgetTitle, Icons.brush_outlined),
    mood => (s.mood, Icons.mood_rounded),
    tiles => (s.tgMoodTitle, Icons.view_module_outlined),
    lockDays => (s.daysTogetherStat, Icons.lock_outline_rounded),
    lockMiss => (s.tgMissTitle, Icons.lock_outline_rounded),
    lockMood => (s.mood, Icons.lock_outline_rounded),
    unknown => (s.widgetsTitle, Icons.widgets_outlined),
  };
}

Map<InstalledKind, int> countInstalled(Iterable<HomeWidgetInfo> widgets) {
  final counts = <InstalledKind, int>{};
  for (final item in widgets) {
    counts.update(InstalledKind.of(item), (n) => n + 1, ifAbsent: () => 1);
  }
  return counts;
}
