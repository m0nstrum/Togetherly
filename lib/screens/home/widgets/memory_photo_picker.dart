import 'dart:async';

import 'package:flutter/material.dart';

import '../../../dict_strings.dart' show trKey;
import '../../../models/memory.dart';
import '../../../models/memory_photos.dart';
import '../../../services/locale_service.dart';
import '../../../services/memory_repository.dart';
import '../../../services/photo_batch.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/fonts.dart';
import '../../../widgets/app_sheet.dart';
import '../../../widgets/storage_image.dart';
import 'photo_selection_sheet.dart';

/// Пара (url, caption) — одна фотография из ленты воспоминаний.
typedef _Photo = MemoryPhoto;

/// Bottom-sheet для выбора фото из ленты воспоминаний.
///
/// Открывается через [MemoryPhotoPicker.show] и возвращает список URL
/// выбранных фотографий (они уже лежат на сервере, повторной загрузки нет).
class MemoryPhotoPicker extends StatefulWidget {
  final String groupId;
  final AppTheme theme;
  final int maxCount;
  final List<String> alreadySelected;
  final Widget Function(String url)? thumbnail;
  final Stream<List<Memory>> Function(String groupId)? observe;

  const MemoryPhotoPicker({
    super.key,
    required this.groupId,
    required this.theme,
    required this.maxCount,
    this.alreadySelected = const [],
    this.observe,
    this.thumbnail,
  });

  /// Открывает пикер и возвращает выбранные URL-адреса.
  /// Возвращает пустой список, если пользователь закрыл без выбора.
  static Future<List<String>> show(
    BuildContext context, {
    required String groupId,
    required Listenable changes,
    required bool Function() active,
    required AppTheme theme,
    required int maxCount,
    List<String> alreadySelected = const [],
  }) async {
    final result = await showModalSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // Высоту выбор держит сам перетаскиванием.
      topGap: 0,
      builder: (_) => PhotoEditorScope(
        changes: changes,
        active: active,
        child: MemoryPhotoPicker(
          groupId: groupId,
          theme: theme,
          maxCount: maxCount,
          alreadySelected: alreadySelected,
        ),
      ),
    );
    return active() ? result ?? [] : const [];
  }

  @override
  State<MemoryPhotoPicker> createState() => _MemoryPhotoPickerState();
}

class _MemoryPhotoPickerState extends State<MemoryPhotoPicker> {
  List<_Photo>? _photos;
  bool _loading = true;
  bool _error = false;
  bool _pending = false;
  int _revision = 0;
  final Set<String> _selected = {};

  StreamSubscription<List<Memory>>? _sub;

  @override
  void initState() {
    super.initState();
    _watchPhotos();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  /// Снимки берём из того же места, что лента воспоминаний, — из кэша плюс
  /// живого канала.
  ///
  /// Разовый сетевой запрос тут не годится: `loadMemories` глотает отказ и
  /// отдаёт пустой список, поэтому сорванный запрос (холодный старт на iPhone,
  /// сессия ещё не восстановилась) показывал «фотографий нет» при полной
  /// ленте. Та же мина уже ловилась в чате на кнопке «собачка».

  void _watchPhotos() {
    final current = ++_revision;
    _sub?.cancel();
    if (widget.groupId.isEmpty) {
      setState(() => _loading = false);
      return;
    }
    final watch = widget.observe ?? MemoryRepository.instance.watch;
    void failed() {
      if (!mounted || current != _revision) return;
      setState(() {
        // До новой выдачи не показываем старые кадры и не разрешаем добавлять.
        // Сами отметки сверим с доступными URL после восстановления связи.
        _photos = null;
        _error = true;
        _loading = false;
      });
    }

    try {
      _sub = watch(widget.groupId).listen(
        (list) {
          if (!mounted || current != _revision) return;
          final candidates = photosFromMemories(
            list.where((m) => m.groupId == widget.groupId).toList(),
          );
          final available = candidates
              .where((p) => PhotoBatch.remote(p.url))
              .toList();
          final urls = available.map((p) => p.url).toSet();
          setState(() {
            _selected.retainAll(urls);
            _photos = available;
            _pending = candidates.any((p) => p.url.startsWith('localfile://'));
            _error = false;
            _loading = false;
          });
        },
        onError: (Object _) => failed(),
        onDone: () {
          if (_loading) failed();
        },
      );
    } catch (_) {
      failed();
    }
  }

  void _retry() {
    setState(() {
      _error = false;
      _loading = true;
    });
    _watchPhotos();
  }

  void _toggle(String url) {
    if (_loading || _error || widget.alreadySelected.contains(url)) return;
    if (_selected.contains(url)) {
      setState(() => _selected.remove(url));
    } else {
      if (_selected.length >= widget.maxCount) return;
      setState(() => _selected.add(url));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.theme;
    final l = LocaleService.current;
    final remaining = widget.maxCount - _selected.length;
    final photos = _photos ?? const <_Photo>[];
    return PhotoSelectionSheet(
      theme: t,
      title: l.memoryLane,
      hint: widget.maxCount == 1
          ? l.selectOnePhoto
          : remaining == 0
          ? l.maxSelected
          : l.selectUpToPhotos(remaining),
      action: _error
          ? l.retry
          : _loading || _selected.isEmpty
          ? l.selectPhotosPrompt
          : l.addWithCount(_selected.length),
      onPressed: _error
          ? _retry
          : !_loading && _selected.isNotEmpty
          ? () => Navigator.pop(context, _selected.toList())
          : null,
      slivers: [
        if (_loading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (_error || photos.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _error
                      ? l.failedToLoadMemories
                      : _pending
                      ? trKey('widgetPhotosPending')
                      : l.noPhotosInMemoryLane,
                  textAlign: TextAlign.center,
                  style: AppFonts.onest(size: 16, color: t.textSecondary),
                ),
              ),
            ),
          )
        else ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 158,
                crossAxisSpacing: 4,
                mainAxisSpacing: 4,
              ),
              itemCount: photos.length,
              itemBuilder: (_, i) => _tile(t, photos[i], i),
            ),
          ),
          if (_pending)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 6,
                ),
                child: Text(
                  trKey('widgetPhotosPending'),
                  style: AppFonts.onest(size: 14, color: t.textSecondary),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _tile(AppTheme t, _Photo photo, int index) {
    final l = LocaleService.current;
    final selected = _selected.contains(photo.url);
    final used = widget.alreadySelected.contains(photo.url);
    final disabled = used || (!selected && _selected.length >= widget.maxCount);
    final caption = photo.caption?.trim();
    final label = [
      l.photoNumber(index + 1),
      if (caption != null && caption.isNotEmpty) caption,
      if (used) l.inWidget,
    ].join(', ');
    void tap() => _toggle(photo.url);
    return Semantics(
      key: ValueKey(photo.url),
      selected: selected || used,
      enabled: !disabled,
      button: true,
      label: label,
      onTap: disabled ? null : tap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: disabled ? null : tap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.thumbnail?.call(photo.url) ??
                StorageImage(
                  imageUrl: photo.url,
                  fit: BoxFit.cover,
                  memCacheWidth: 300,
                  placeholder: (_, _) => ColoredBox(color: t.surfaceMuted),
                  errorWidget: (_, _, _) => ColoredBox(
                    color: t.surfaceMuted,
                    child: Icon(
                      Icons.broken_image_rounded,
                      color: t.textSecondary,
                    ),
                  ),
                ),
            if (disabled)
              ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
            if (selected)
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: t.fillColor, width: 3),
                ),
              ),
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: selected ? t.fillColor : Colors.black54,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: AppThemes.onColor(t.fillColor),
                      )
                    : used
                    ? const Icon(
                        Icons.widgets_rounded,
                        size: 15,
                        color: Colors.white,
                      )
                    : null,
              ),
            ),
            if (used)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: ColoredBox(
                  color: Colors.black87,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      l.inWidget,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppFonts.onest(
                        size: 11,
                        weight: 600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
