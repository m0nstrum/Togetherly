/// Отложенные вложения воспоминания. Не интерпретируем текст подписи как
/// путь к файлу и не меняем его даже при буквальном совпадении со ссылкой.
abstract final class MemoryMediaRefs {
  static const scheme = 'localfile://';

  static const _single = {
    'imageUrl',
    'videoUrl',
    'musicUrl',
    'musicCoverUrl',
    'bookCoverUrl',
    'moviePosterUrl',
  };

  static Set<String> local(Object? data) {
    final refs = <String>{};
    if (data is! Map) return refs;
    void collect(Object? value) {
      if (value is String && value.startsWith(scheme)) refs.add(value);
    }

    for (final key in _single) {
      collect(data[key]);
    }
    final photos = data['imageUrls'];
    if (photos is List) {
      for (final photo in photos) {
        collect(photo);
      }
    }
    final sound = data['sound'];
    if (sound is Map) collect(sound['url']);
    return refs;
  }

  /// Карты и списки из снимков sembast неизменяемы. Копируем только
  /// изменяемые уровни, всегда из свежей записи внутри транзакции.
  static Map<String, dynamic> replace(
    Map data,
    String localRef,
    String remote,
  ) {
    final next = Map<String, dynamic>.from(data);
    for (final key in _single) {
      if (next[key] == localRef) next[key] = remote;
    }
    final photos = next['imageUrls'];
    if (photos is List && photos.contains(localRef)) {
      next['imageUrls'] = [
        for (final p in photos)
          if (p == localRef) remote else p,
      ];
    }
    final sound = next['sound'];
    if (sound is Map && sound['url'] == localRef) {
      next['sound'] = {...Map<String, dynamic>.from(sound), 'url': remote};
    }
    return next;
  }
}
