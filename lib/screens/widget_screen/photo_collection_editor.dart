import 'package:flutter/material.dart';

import '../../models/memory.dart';
import '../../models/pair_data.dart';
import '../../services/home_widget_service.dart';
import '../../services/locale_service.dart';
import '../../services/media_service.dart';
import '../../services/memory_repository.dart';
import '../../services/pb_auth_service.dart';
import '../../services/photo_batch.dart';
import '../../services/photo_day_settings.dart';
import '../../services/photo_sender.dart';
import '../../services/widget_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_sheet.dart';
import '../../widgets/common/app_dialog.dart';
import '../home/widgets/memory_photo_picker.dart';
import '../home/widgets/photo_day_carousel_editor.dart';
import '../home/widgets/photo_selection_sheet.dart';
import 'photo_day_widgets.dart';

/// Набор для своего экземпляра и подборка, которую видит партнёр,
/// открываются одинаково. Адресат и состояние при открытии фиксируются
/// до первого await, а кэш повторной отправки принадлежит только листу.
final class WidgetPhotoEditor {
  const WidgetPhotoEditor({
    required this.context,
    required this.pair,
    required this.theme,
    required this.widgets,
    required this.saveAsMemory,
    required this.select,
    required this.reload,
  });

  final BuildContext context;
  final PairData pair;
  final AppTheme theme;
  final WidgetService widgets;
  final bool saveAsMemory;
  final Future<void> Function(int id) select;
  final Future<void> Function() reload;

  Future<void> _run(Future<void> Function(PhotoSession) action) async {
    var started = false;
    try {
      await PhotoSession.run(
        pair: pair,
        mounted: () => context.mounted,
        action: (session) async {
          started = true;
          await action(session);
        },
      );
      if (!started) throw const PhotoBatchFailure();
    } catch (_) {
      if (!context.mounted) return;
      AppSnack.error(context, LocaleService.current.carouselSaveFailed);
    }
  }

  Future<void> open({int? widgetId}) => _run((session) async {
    final forPartner = widgetId == null;
    final group = session.audience.group;
    final scope = pair.manager;
    late final List<String> initial;
    PhotoDaySettings? settings;
    if (widgetId != null) {
      await select(widgetId);
      if (!session.active()) return;
      if (!await _bound(widgetId, group)) throw const PhotoBatchFailure();
      settings = await PhotoDaySettings.read(widgetId);
      initial = settings.urls;
    } else {
      _requirePartner(session);
      initial = widgets.myData?.sharedPhotos ?? const <String>[];
      // Ссылка из чужого документа никогда не открывается через File.
      if (initial.length > 10 || !initial.every(PhotoBatch.remote)) {
        throw const PhotoBatchFailure();
      }
    }
    if (!context.mounted || !session.active()) return;
    final batch = PhotoBatch();
    final own = settings;
    final alsoFeed =
        !forPartner && saveAsMemory && pair.isPaired && group.isNotEmpty;
    var sheetOpen = true;
    bool active() => sheetOpen && session.active();
    try {
      await showModalSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        topGap: 0,
        builder: (ctx) => PhotoEditorScope(
          changes: scope,
          active: active,
          child: PhotoDayCarouselEditor(
            theme: theme,
            initialPaths: initial,
            initialRotationType: own?.rotation ?? 'none',
            initialRotationInterval: own?.minutes ?? 60,
            forPartner: forPartner,
            alsoFeed: alsoFeed,
            onPickFromMemories: group.isEmpty
                ? null
                : (max, selected) {
                    if (!active()) return Future.value(const <String>[]);
                    return MemoryPhotoPicker.show(
                      ctx,
                      groupId: group,
                      theme: theme,
                      maxCount: max,
                      alreadySelected: selected,
                      active: active,
                      changes: scope,
                    );
                  },
            onSave:
                ({
                  required paths,
                  required rotationType,
                  required rotationInterval,
                }) async {
                  if (!active()) throw const PhotoBatchFailure();
                  if (own != null) {
                    await _saveCarouselForWidget(
                      session: session,
                      batch: batch,
                      settings: own,
                      alsoFeed: alsoFeed,
                      paths: paths,
                      rotation: rotationType,
                      minutes: rotationInterval,
                    );
                  } else {
                    await _savePhotosForPartner(session, batch, paths, initial);
                  }
                },
          ),
        ),
      );
    } finally {
      sheetOpen = false;
    }
  });

  Future<bool> _bound(int id, String group) async {
    final home = HomeWidgetService.instance;
    if (await home.getPhotoDayWidgetKind(id) != 'self') return false;
    return PhotoDayWidgets.listed(
      group,
      await home.getPhotoDayWidgetGroupId(id),
    );
  }

  Future<String?> _upload(PhotoSession session, String path) async {
    if (!session.active()) return null;
    final who = session.audience;
    final folder = who.group.isEmpty ? who.owner : who.group;
    final ts = DateTime.now().microsecondsSinceEpoch;
    final result = await MediaService().uploadFileWithReason(
      path,
      'widget/$folder/${who.owner}_$ts.jpg',
      active: session.active,
      privateStill: true,
    );
    return session.active() ? result.ref : null;
  }

  Future<bool> _addMemory(PhotoSession session, String url) async {
    if (!session.active() || !pair.isPaired) return false;
    final me = PbAuthService().currentProfile();
    final entry = await MemoryRepository().add(
      groupId: session.audience.group,
      active: session.active,
      authorName: me?['displayName'] as String? ?? '',
      authorAvatar: me?['avatarUrl'] as String? ?? '',
      type: MemoryType.photo,
      imageUrl: url,
      caption: LocaleService.current.setAsPhotoOfDay,
      countsForDailyTask: false,
    );
    return entry != null;
  }

  Future<void> _saveCarouselForWidget({
    required PhotoSession session,
    required PhotoBatch batch,
    required PhotoDaySettings settings,
    required bool alsoFeed,
    required List<String> paths,
    required String rotation,
    required int minutes,
  }) async {
    final group = session.audience.group;
    final id = settings.id;
    if (!await _bound(id, group) || !session.active()) {
      throw const PhotoBatchFailure();
    }
    await batch.save(
      paths,
      allowClear: settings.urls.isNotEmpty,
      active: session.active,
      upload: (path) => _upload(session, path),
      addToFeed: alsoFeed
          ? (url) async =>
                await _bound(id, group) && await _addMemory(session, url)
          : null,
      publish: (urls) => settings.save(
        urls: urls,
        rotation: rotation,
        minutes: minutes,
        active: session.active,
        stillBound: () => _bound(id, group),
      ),
    );
    // Состав уже записан. Не держим лист открытым, пока нативный виджет
    // заполняется по сети. Поздний ответ не должен закрыть соседний маршрут.
    if (!session.active()) return;
    HomeWidgetService.instance
        .refreshPhotoOfDay(group, widgetId: id)
        .timeout(const Duration(seconds: 12))
        .ignore();
    reload().ignore();
  }

  Future<void> _savePhotosForPartner(
    PhotoSession session,
    PhotoBatch batch,
    List<String> paths,
    List<String> initial,
  ) async {
    _requirePartner(session);
    await batch.save(
      paths,
      allowClear: initial.isNotEmpty,
      active: session.active,
      upload: (path) => _upload(session, path),
      publish: (urls) => widgets.updatePhotoForPartnerCarousel(
        urls,
        expected: initial,
        stillCurrent: session.active,
      ),
    );
    if (session.active()) reload().ignore();
  }

  void _requirePartner(PhotoSession session) {
    final audience = session.audience;
    if (!session.active() ||
        !pair.isPaired ||
        audience.group.isEmpty ||
        widgets.groupId != audience.group ||
        (widgets.myData != null && widgets.myData!.uid != audience.owner)) {
      throw const PhotoBatchFailure();
    }
  }

  Future<void> clearForPartner() => _run((session) async {
    _requirePartner(session);
    final accepted = await widgets.clearPhotoForPartner(
      expected: widgets.myData?.sharedPhotos ?? const <String>[],
      stillCurrent: session.active,
    );
    if (!context.mounted || !session.active()) return;
    if (!accepted) throw const PhotoBatchFailure();
    reload().ignore();
    AppSnack.success(context, LocaleService.current.photosForPartnerRemoved);
  });
}
