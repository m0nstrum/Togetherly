/// One editor, one audience. Only publish a complete snapshot of the selection.
/// Retain successful uploads across retries for the lifetime of that editor.
final class PhotoBatch {
  final Map<String, String> _uploaded = {};
  final Set<String> _addedToFeed = {};
  bool _saving = false;

  static bool remote(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.scheme == 'pb') {
      return uri.host == 'media' &&
          uri.pathSegments.length == 2 &&
          uri.pathSegments.every((part) => part.isNotEmpty);
    }
    return const {'https', 'http', 'gs', 'sb'}.contains(uri.scheme);
  }

  /// [slots] preserves the position of empty grid cells. A carousel never
  /// accepts holes. An empty selection requires an explicit clearing action.
  Future<void> save(
    List<String> selection, {
    required bool Function() active,
    required Future<String?> Function(String path) upload,
    required Future<bool> Function(List<String> urls) publish,
    Future<bool> Function(String url)? addToFeed,
    bool slots = false,
    bool allowClear = false,
  }) async {
    if (_saving) throw const PhotoBatchFailure();
    _saving = true;
    try {
      void check() {
        if (!active()) throw const PhotoBatchFailure();
      }

      check();
      final paths = List<String>.of(selection);
      final empty = paths.every((path) => path.isEmpty);
      if ((empty && !allowClear) ||
          paths.length > (slots ? 4 : 10) ||
          paths.any((path) {
            if (path.isEmpty) return !slots;
            if (path.trim().isEmpty) return true;
            if (remote(path)) return false;
            // Do not publish localfile:// pending references, signed-in
            // app routes, or malformed remote URLs as if they were files.
            return !path.startsWith('/') || path.startsWith('//');
          })) {
        throw const PhotoBatchFailure();
      }

      final urls = <String>[];
      final newUploads = <String>{};
      for (final path in paths) {
        check();
        if (path.isEmpty || remote(path)) {
          urls.add(path);
          continue;
        }
        final url = _uploaded[path] ?? await upload(path);
        check();
        if (url == null || !url.startsWith('pb://media/') || !remote(url)) {
          throw const PhotoBatchFailure();
        }
        _uploaded[path] = url;
        urls.add(url);
        newUploads.add(url);
      }

      if (addToFeed != null) {
        for (final url in newUploads) {
          if (_addedToFeed.contains(url)) continue;
          check();
          if (!await addToFeed(url)) throw const PhotoBatchFailure();
          _addedToFeed.add(url);
        }
      }
      check();
      if (!await publish(List.unmodifiable(urls))) {
        throw const PhotoBatchFailure();
      }
      check();
    } catch (_) {
      // Не уносим в UI данные сервера, путь файла или содержимое исключения.
      throw PhotoBatchFailure(addedToFeed: _addedToFeed.isNotEmpty);
    } finally {
      _saving = false;
    }
  }
}

class PhotoBatchFailure implements Exception {
  const PhotoBatchFailure({this.addedToFeed = false});

  final bool addedToFeed;
}
