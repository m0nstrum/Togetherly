/// Один элемент формы. Адрес сохранённой фотографии никогда не интерпретируется
/// как путь для чтения с телефона, даже если на сервере хранится путь без схемы.
final class MemoryFrame {
  const MemoryFrame.kept(this.value) : stored = true, video = false;
  const MemoryFrame._(this.value, this.video) : stored = false;

  factory MemoryFrame.picked(String path, {String? mimeType}) {
    final mime = mimeType?.toLowerCase() ?? '';
    final ext = path.split('.').last.toLowerCase();
    const videos = {
      'mp4',
      'm4v',
      'mov',
      'avi',
      'mkv',
      'webm',
      '3gp',
      '3gpp',
      'mpeg',
      'mpg',
    };
    return MemoryFrame._(
      path,
      mime.startsWith('video/') ||
          (!mime.startsWith('image/') && videos.contains(ext)),
    );
  }

  final String value;
  final bool stored;
  final bool video;
}

/// Видимый порядок в редакторе и порядок сохранения совпадают. В памяти
/// остался один videoUrl. Несколько видео нельзя обрезать до первого.
final class MemoryFrames {
  MemoryFrames(Iterable<MemoryFrame> frames)
    : items = _ordered(frames.toList());

  // Схема записи хранит фото по порядку и отдельный ролик после них.
  static List<MemoryFrame> _ordered(List<MemoryFrame> frames) =>
      List.unmodifiable([
        ...frames.where((f) => !f.video),
        ...frames.where((f) => f.video),
      ]);
  MemoryFrames.existing(Iterable<String> urls)
    : this(urls.where((url) => url.isNotEmpty).map(MemoryFrame.kept));

  final List<MemoryFrame> items;

  bool get isEmpty => items.isEmpty;
  bool get hasVideo => items.any((f) => f.video);
  bool get tooManyVideos => items.where((f) => f.video).length > 1;

  MemoryFrames append(Iterable<MemoryFrame> added) =>
      MemoryFrames([...items, ...added]);

  MemoryFrames remove(int i) {
    if (i < 0 || i >= items.length) return this;
    return MemoryFrames([...items]..removeAt(i));
  }

  MemoryFrames cover(int i) {
    if (i <= 0 || i >= items.length || items[i].video) return this;
    final next = [...items];
    next.insert(0, next.removeAt(i));
    return MemoryFrames(next);
  }

  List<String> get newPhotos => [
    for (final frame in items)
      if (!frame.stored && !frame.video) frame.value,
  ];

  String? get video {
    if (tooManyVideos) throw StateError('Expected at most one video');
    return items.where((item) => item.video).firstOrNull?.value;
  }

  /// Не дописываем новые кадры в конец автоматически. Один из них пользователь
  /// мог уже сделать обложкой, оставив в записи и прежние фотографии.
  List<String> resolve(List<String> uploaded) {
    if (uploaded.length != newPhotos.length || uploaded.any((s) => s.isEmpty)) {
      throw StateError('Photo upload is incomplete');
    }
    var i = 0;
    return [
      for (final f in items)
        if (!f.video) f.stored ? f.value : uploaded[i++],
    ];
  }
}
