import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/memory.dart';
import '../models/pair_data.dart';
import '../models/photo_delivery.dart';
import '../models/upload_failure.dart';
import 'home_widget_service.dart';
import 'media_service.dart';
import 'live_photo.dart';
import 'memory_repository.dart';
import 'pb_auth_service.dart';
import 'pocketbase_service.dart';
import 'widget_service.dart';

export '../models/photo_delivery.dart';

typedef PhotoAudience = ({String owner, String group, String partners});

/// Фиксируем состав получателей ДО выбора медиа. При смене связи и возврате
/// к ней прежняя операция остаётся отменённой.
class PhotoSession {
  PhotoSession._(this._read, this._mounted) : audience = _read();

  final PhotoAudience Function() _read;
  final bool Function() _mounted;
  final PhotoAudience audience;
  bool _closed = false;
  bool active() {
    if (_closed) return false;
    if (!_mounted() || audience != _read()) _closed = true;
    return !_closed;
  }

  static Future<void> run({
    required PairData pair,
    required bool Function() mounted,
    required Future<void> Function(PhotoSession session) action,
  }) => listen(
    changes: pair.manager,
    mounted: mounted,
    read: () => (
      owner: PocketBaseService().userId ?? '',
      group: pair.pairId,
      partners:
          '${pair.isPaired}/${(pair.partners.map((p) => p.uid).toList()..sort()).join(',')}',
    ),
    action: action,
  );

  @visibleForTesting
  static Future<void> listen({
    required Listenable changes,
    required bool Function() mounted,
    required PhotoAudience Function() read,
    required Future<void> Function(PhotoSession session) action,
  }) async {
    final session = PhotoSession._(read, mounted);
    if (session.audience.owner.isEmpty || !session.active()) return;
    void check() => session.active();
    changes.addListener(check);
    try {
      await action(session);
    } finally {
      session._closed = true;
      changes.removeListener(check);
    }
  }

  Future<void> remember(
    WidgetService widgets,
    SharedPreferences prefs,
    PhotoDestinations destinations, {
    bool video = false,
    bool preservePartner = false,
  }) async {
    if (!active()) return;
    try {
      await Future.wait([
        widgets.setAutoSendPhotoToMemory(destinations.toMemories),
        prefs.setBool(
          'widget_sendPhotoToPairWidget',
          destinations.toPairWidget,
        ),
        if (!video && !preservePartner)
          prefs.setBool(
            'widget_sendPhotoToPartnerWidget',
            destinations.toPartnerWidget,
          ),
      ]);
    } catch (_) {
      // Сбой записи настроек не должен прервать саму отправку.
    }
  }

  Future<PhotoDelivery?> send({
    required WidgetService widgets,
    required PhotoDestinations destinations,
    required String path,
    String? title,
    String? caption,
    Future<PhotoLocation?> Function()? location,
    LivePhoto? livePhoto,
    List<String>? expectedCarousel,
    bool video = false,
  }) async {
    final uid = audience.owner;
    final group = audience.group;
    if (!active() || group.isEmpty || !destinations.any) return null;
    final place = destinations.toMemories && !video ? location?.call() : null;
    final bucket = destinations.toMemories ? 'memories' : 'widget';
    final ext = path.split('/').last.split('.').last;
    final name = '${DateTime.now().microsecondsSinceEpoch}.$ext';

    final result = await deliverPhoto(
      destinations: destinations,
      active: active,
      upload: () => MediaService().uploadFileWithReason(
        path,
        '$bucket/$group/$name',
        privateStill: !video,
        active: active,
      ),
      addMemory: (ref) async {
        final point = await place;
        if (!active()) return false;
        final me = PbAuthService().currentProfile();
        final created = await MemoryRepository().add(
          groupId: group,
          active: active,
          authorName: (me?['displayName'] as String?) ?? '',
          authorAvatar: (me?['avatarUrl'] as String?) ?? '',
          type: video ? MemoryType.video : MemoryType.photo,
          imageUrl: video ? null : ref,
          videoUrl: video ? ref : null,
          title: title,
          caption: caption,
          locationName: point?.name,
          latitude: point?.lat,
          longitude: point?.lng,
        );
        return created != null;
      },
      publish: (ref) => widgets.publishPhoto(
        groupId: group,
        uid: uid,
        url: ref,
        toPair: destinations.toPairWidget,
        toPartner: destinations.toPartnerWidget,
        stillCurrent: active,
        expectedCarousel: expectedCarousel,
      ),
      widgetUpload: video
          ? () async {
              if (livePhoto == null || destinations.toPartnerWidget) {
                return const UploadOutcome.failed(UploadFailure.other);
              }
              return livePhoto.upload(uid: uid, groupId: group, active: active);
            }
          : null,
    );
    if (result?.widgets == DeliveryState.added &&
        destinations.toPartnerWidget &&
        active()) {
      // Обновление местного превью не меняет ответ сервера.
      HomeWidgetService.instance.invalidateWidgetDataCache();
      HomeWidgetService.instance.refreshPhotoOfDay(group).ignore();
    }
    return result;
  }
}
