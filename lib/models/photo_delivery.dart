import 'upload_failure.dart';

typedef PhotoLocation = ({double lat, double lng, String? name});

/// Выбранные места публикации. Оба виджета обновляются одной записью.
class PhotoDestinations {
  const PhotoDestinations({
    required this.toPairWidget,
    required this.toPartnerWidget,
    required this.toMemories,
  });

  final bool toPairWidget;
  final bool toPartnerWidget;
  final bool toMemories;

  bool get widgets => toPairWidget || toPartnerWidget;
  bool get any => widgets || toMemories;
}

enum DeliveryState { skipped, failed, added, offline }

/// Для ленты [DeliveryState.added] означает, что запись добавлена в локальную
/// ленту и поставлена в очередь. Для виджета — подтверждение записи сервером.
class PhotoDelivery {
  const PhotoDelivery({
    required this.memory,
    required this.widgets,
    this.error,
  });

  final DeliveryState memory;
  final DeliveryState widgets;
  final UploadFailure? error;

  bool get memorySaved =>
      memory == DeliveryState.added || memory == DeliveryState.offline;
  bool get failed =>
      memory == DeliveryState.failed || widgets == DeliveryState.failed;
}

/// Один и тот же кадр переиспользуем во всех выбранных местах. Ролик для
/// виджета требует отдельного представления и не переиспользует оригинал.
/// null означает, что отправитель/получатель сменился во время операции.
Future<PhotoDelivery?> deliverPhoto({
  required PhotoDestinations destinations,
  required bool Function() active,
  required Future<UploadOutcome> Function() upload,
  required Future<bool> Function(String ref) addMemory,
  required Future<bool> Function(String ref) publish,
  Future<UploadOutcome> Function()? widgetUpload,
}) async {
  if (!destinations.any || !active()) return null;

  Future<UploadOutcome> safelyUpload(
    Future<UploadOutcome> Function() send,
  ) async {
    try {
      return await send();
    } catch (e) {
      return UploadOutcome.failed(classifyUploadError(e));
    }
  }

  final shared = destinations.toMemories || widgetUpload == null
      ? await safelyUpload(upload)
      : null;
  if (!active()) return null;
  final ref = shared?.ref;
  var memory = DeliveryState.skipped;
  if (destinations.toMemories) {
    memory = DeliveryState.failed;
    if (ref != null &&
        (ref.startsWith('pb://media/') || ref.startsWith('localfile://'))) {
      try {
        if (await addMemory(ref)) {
          memory = ref.startsWith('localfile://')
              ? DeliveryState.offline
              : DeliveryState.added;
        }
      } catch (_) {
        // Отказ ленты не отменяет отдельно выбранный виджет.
      }
    }
  }
  if (!active()) return null;
  var widgets = DeliveryState.skipped;
  var error = shared?.failure;
  if (destinations.widgets) {
    widgets = DeliveryState.failed;
    final result = widgetUpload == null
        ? shared!
        : await safelyUpload(widgetUpload);
    if (!active()) return null;
    error ??= result.failure;
    final url = result.ref;
    if (url != null && url.startsWith('pb://media/')) {
      try {
        if (await publish(url)) widgets = DeliveryState.added;
      } catch (_) {
        // Лента уже могла принять запись. Не предлагаем послать её повторно.
      }
    }
  }
  if (!active()) return null;
  return PhotoDelivery(memory: memory, widgets: widgets, error: error);
}
