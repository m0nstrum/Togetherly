import 'dart:async';

import 'package:flutter/material.dart';

import '../dict_strings.dart';
import '../models/photo_delivery.dart';
import '../models/upload_failure.dart';
import '../services/locale_service.dart';
import 'common/app_dialog.dart';
import 'common/m3_loading.dart';

/// Снимаем только свой маршрут. Если во время отправки поверх него открылась
/// другая страница, её нельзя закрывать без ведома человека.
Future<T> withPhotoProgress<T>(
  BuildContext context,
  Future<T> Function() task, {
  String? label,
}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M3Loading(color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              label ?? LocaleService.current.posting,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    ),
  );
  unawaited(nav.push(route));
  try {
    return await task();
  } finally {
    if (nav.mounted && route.isActive) nav.removeRoute(route);
  }
}

String photoDeliveryText(PhotoDelivery result, {bool video = false}) {
  final s = LocaleService.current;
  if (result.error != null &&
      !result.memorySaved &&
      result.widgets != DeliveryState.added) {
    return uploadFailureText(result.error!, s, video: video);
  }
  return [
    if (result.memory == DeliveryState.added)
      video ? s.snapSavedToFeed : s.postedToMemoryLane,
    if (result.memory == DeliveryState.offline) trKey('quickMemoryOffline'),
    if (result.widgets == DeliveryState.added) trKey('quickWidgetSent'),
    if (result.memory == DeliveryState.failed) trKey('quickMemoryFailed'),
    if (result.widgets == DeliveryState.failed) trKey('quickWidgetFailed'),
  ].join(' ');
}

void showPhotoResult(
  BuildContext context,
  PhotoDelivery result, {
  bool video = false,
}) {
  final text = photoDeliveryText(result, video: video);
  if (result.failed) {
    AppSnack.error(context, text);
  } else {
    AppSnack.success(context, text);
  }
}
