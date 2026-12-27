import 'memory.dart';

/// Одна фотография из ленты: адрес и подпись записи, которой она принадлежит.
typedef MemoryPhoto = ({String url, String? caption});

/// Миниатюры видны без PIN, выбранный кадр попадёт на рабочий стол.
/// Капсулу с утраченной датой здесь тоже не раскрываем.
bool canShowWidgetPhoto(Memory m, {DateTime? now}) =>
    m.type == MemoryType.photo &&
    !m.isSecret &&
    !m.isAdult &&
    (!m.sealed || m.openedCapsuleAt(now));

/// Снимки из записей ленты — для выбора фото в виджет.
///
/// Правило вынесено из листа выбора, потому что мелочей тут три: у записи
/// бывает несколько кадров, обложка обычно повторяется среди них, а пустая
/// ссылка даёт битую плитку вместо фотографии.
List<MemoryPhoto> photosFromMemories(List<Memory> memories, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final seen = <String>{};
  final out = <MemoryPhoto>[];
  for (final m in memories) {
    if (!canShowWidgetPhoto(m, now: at)) continue;
    final caption = m.caption;
    final cover = m.imageUrl;
    if (cover != null && cover.isNotEmpty && seen.add(cover)) {
      out.add((url: cover, caption: caption));
    }
    for (final u in m.imageUrls ?? const <String>[]) {
      if (u.isEmpty || !seen.add(u)) continue;
      out.add((url: u, caption: caption));
    }
  }
  return out;
}
