import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:image_picker/image_picker.dart';

import '../../../dict_strings.dart' show trKey;
import '../../../services/locale_service.dart';
import '../../../services/offline/media_cache.dart';
import '../../../services/photo_batch.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/fonts.dart';
import '../../../utils/photo_crop.dart';
import '../../../utils/safe_pick.dart';
import '../../../widgets/storage_image.dart';
import 'photo_selection_sheet.dart';

/// Bottom-sheet редактор карусели для одного виджета "Фото-виджет".
///
/// Количество фото — динамическое: от 1 до 10. Если фото 1 — карусели нет,
/// если 2-10 — появляются настройки смены (по разблокировке / по таймеру).
/// Порядок задаётся drag-and-drop.
///
/// [onPickFromMemories] — если передан, появляется кнопка "Из ленты воспоминаний".
/// Callback принимает максимальное количество фото, которые можно выбрать,
/// и возвращает список ссылок на выбранные фото (они уже лежат на сервере).
class PhotoDayCarouselEditor extends StatefulWidget {
  final AppTheme theme;
  final List<String> initialPaths;
  final String initialRotationType;
  final int initialRotationInterval;
  final Future<void> Function({
    required List<String> paths,
    required String rotationType,
    required int rotationInterval,
  })
  onSave;

  /// Callback для выбора фото из ленты воспоминаний.
  /// Принимает [maxCount] — сколько ещё фото можно добавить.
  /// Возвращает список URL выбранных фотографий.
  final Future<List<String>> Function(int maxCount, List<String> selected)?
  onPickFromMemories;
  final bool forPartner;
  final bool alsoFeed;
  final Future<List<String>> Function(int remaining)? onPickFromDevice;

  const PhotoDayCarouselEditor({
    super.key,
    required this.theme,
    required this.initialPaths,
    required this.onSave,
    this.initialRotationType = 'unlock',
    this.initialRotationInterval = 60,
    this.onPickFromMemories,
    this.forPartner = false,
    this.alsoFeed = false,
    this.onPickFromDevice,
  });

  static const int kMaxPhotos = 10;

  @override
  State<PhotoDayCarouselEditor> createState() => _PhotoDayCarouselEditorState();
}

class _PhotoDayCarouselEditorState extends State<PhotoDayCarouselEditor> {
  late List<String> _paths;
  late String _rotationType;
  late int _rotationInterval;
  bool _isSaving = false;
  bool _picking = false;
  bool _pickError = false;
  bool _tooMany = false;
  bool _addedToFeed = false;
  final _errorKey = GlobalKey();

  bool get _blocked => _picking || _isSaving;

  /// Последняя попытка сохранить не удалась — лист говорит об этом словами.
  bool _saveError = false;
  // Были ли фото при открытии редактора — нужно, чтобы разрешить «Удалить фото»
  // (сохранение пустого списка), когда пользователь убрал все ранее выбранные.
  bool _hadInitialPhotos = false;
  final ImagePicker _picker = ImagePicker();

  /// Ключ строки списка. Прежде он считался из индекса и пути
  /// (`photo_$index_${path.hashCode}`) — то есть менялся при каждой
  /// перестановке, и [ReorderableListView] терял соответствие «ключ →
  /// элемент»: строки наезжали друг на друга, а два одинаковых пути давали
  /// вовсе один ключ на двоих. Ключ обязан жить вместе с фото, поэтому он
  /// выдаётся один раз и переставляется рядом с ним.
  final List<String> _keys = [];
  int _keySeq = 0;

  String _newKey() => 'photo_${_keySeq++}';

  @override
  void initState() {
    super.initState();
    _paths = widget.initialPaths
        .where((p) => p.trim().isNotEmpty)
        .take(PhotoDayCarouselEditor.kMaxPhotos)
        .toList();
    _keys.addAll(List.generate(_paths.length, (_) => _newKey()));
    _hadInitialPhotos = _paths.isNotEmpty;
    _rotationType = widget.initialRotationType == 'time' ? 'time' : 'unlock';
    _rotationInterval =
        const [15, 30, 60, 180].contains(widget.initialRotationInterval)
        ? widget.initialRotationInterval
        : 60;
  }

  Future<void> _pick(Future<void> Function() select) async {
    if (_blocked) return;
    setState(() {
      _picking = true;
      _pickError = false;
      _tooMany = false;
    });
    try {
      await select();
    } catch (_) {
      if (mounted) setState(() => _pickError = true);
    } finally {
      if (mounted) {
        setState(() => _picking = false);
        if (_pickError || _tooMany) _showError();
      }
    }
  }

  Future<void> _addFromMemories() async {
    final remaining = PhotoDayCarouselEditor.kMaxPhotos - _paths.length;
    final pick = widget.onPickFromMemories;
    if (remaining <= 0 || pick == null) return;
    final picked = await pick(remaining, List.unmodifiable(_paths));
    if (!mounted || picked.isEmpty) return;
    setState(() {
      for (final url in picked) {
        if (!_paths.contains(url) &&
            _paths.length < PhotoDayCarouselEditor.kMaxPhotos) {
          _paths.add(url);
          _keys.add(_newKey());
        }
      }
    });
  }

  void _pickerFailed(Object _) {
    if (mounted) setState(() => _pickError = true);
  }

  Future<XFile?> _single() => safePick(
    () => _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
      maxWidth: 1920,
      maxHeight: 1920,
    ),
    onError: _pickerFailed,
  );

  Future<List<String>> _device(int remaining) async {
    final List<XFile> picked;
    // Лимит 1 не поддержан множественным системным выбором на Android.
    if (remaining == 1) {
      final one = await _single();
      picked = [?one];
    } else {
      picked =
          await safePick(
            () => _picker.pickMultiImage(
              limit: remaining,
              imageQuality: 85,
              maxWidth: 1920,
              maxHeight: 1920,
            ),
            onError: _pickerFailed,
          ) ??
          const <XFile>[];
    }
    if (!mounted || picked.isEmpty) return const [];
    if (picked.length == 1) {
      final crop = await cropPhoto(
        picked.single.path,
        accentColor: widget.theme.primary,
      );
      // «Отмена» в редакторе означает отказ от этого кадра.
      return [?crop];
    }
    return picked.map((photo) => photo.path).toList();
  }

  Future<void> _addPhotos() async {
    final remaining = PhotoDayCarouselEditor.kMaxPhotos - _paths.length;
    if (remaining <= 0) return;
    final paths = await (widget.onPickFromDevice ?? _device)(remaining);
    if (!mounted || paths.isEmpty) return;
    if (paths.length > remaining) {
      setState(() => _tooMany = true);
      return;
    }
    setState(() {
      _paths.addAll(paths);
      _keys.addAll(List.generate(paths.length, (_) => _newKey()));
    });
  }

  Future<void> _replacePhoto(int index) async {
    final key = _keys[index];
    final picked = await _single();
    if (!mounted || picked == null) return;
    final crop = await cropPhoto(
      picked.path,
      accentColor: widget.theme.primary,
    );
    if (!mounted || crop == null) return;
    final current = _keys.indexOf(key);
    if (current < 0) return;
    setState(() {
      _paths[current] = crop;
      _keys[current] = _newKey();
    });
  }

  void _removePhoto(int index) {
    if (_blocked) return;
    setState(() {
      _paths.removeAt(index);
      _keys.removeAt(index);
    });
  }

  void _reorder(int from, int to) {
    if (_blocked || from == to) return;
    setState(() {
      _paths.insert(to, _paths.removeAt(from));
      _keys.insert(to, _keys.removeAt(from));
    });
  }

  Future<void> _save() async {
    if (_blocked || (_paths.isEmpty && !_hadInitialPhotos)) return;
    final route = ModalRoute.of(context);
    setState(() {
      _isSaving = true;
      _pickError = false;
      _tooMany = false;
      _saveError = false;
    });
    try {
      await widget.onSave(
        paths: List.unmodifiable(_paths),
        rotationType: !widget.forPartner && _paths.length >= 2
            ? _rotationType
            : 'none',
        rotationInterval: _rotationInterval,
      );
      if (!mounted || route == null || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.pop(context);
      } else {
        Navigator.of(context).removeRoute(route);
      }
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveError = true;
        _addedToFeed = failure is PhotoBatchFailure && failure.addedToFeed;
      });
      _showError();
    }
  }

  void _showError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchor = _errorKey.currentContext;
      if (anchor != null) Scrollable.ensureVisible(anchor, alignment: 0.1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.theme;
    final l = LocaleService.current;
    final many = _paths.length > 1;
    final canAdd = _paths.length < PhotoDayCarouselEditor.kMaxPhotos;
    final deleting = _paths.isEmpty && _hadInitialPhotos;
    return PhotoSelectionSheet(
      theme: t,
      title: widget.forPartner ? l.selectPhotosForPartner : l.widgetPhotoTitle,
      hint: _paths.isEmpty
          ? l.addOneToTenPhotos
          : many
          ? l.photoCountCarousel(_paths.length)
          : l.onePhotoNoCarousel,
      details: deleting
          ? null
          : widget.forPartner
          ? trKey('widgetPhotosSharedHint')
          : widget.alsoFeed && _paths.any((path) => path.startsWith('/'))
          ? trKey('widgetPhotosCopyHint')
          : null,
      error: _tooMany
          ? trKey('widgetPhotosLimit')
          : _pickError
          ? trKey('widgetPhotosPickerError')
          : _saveError
          ? (_addedToFeed
                ? trKey('widgetPhotosPartSaved')
                : l.carouselSaveFailed)
          : null,
      errorKey: _errorKey,
      destructive: deleting,
      busy: _isSaving,
      action: deleting
          ? (widget.forPartner ? l.stopSharingPhotos : l.deletePhoto)
          : _saveError
          ? l.retry
          : l.save,
      onPressed: _blocked || (_paths.isEmpty && !_hadInitialPhotos)
          ? null
          : _save,
      slivers: [
        if (many)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: _buildHint(t),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverReorderableList(
            itemCount: _paths.length,
            onReorderItem: _reorder,
            proxyDecorator: (child, index, animation) =>
                _dragProxy(child, animation),
            itemBuilder: (_, i) => _buildPhotoTile(t, i, _paths[i]),
          ),
        ),
        SliverToBoxAdapter(
          child: IgnorePointer(
            ignoring: _blocked,
            child: ExcludeSemantics(
              excluding: _blocked,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                child: Column(
                  children: [
                    if (canAdd) _buildAddButton(t),
                    if (many && !widget.forPartner) ...[
                      if (canAdd) const SizedBox(height: 20),
                      _buildRotationSection(t),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHint(AppTheme t) {
    return Row(
      children: [
        Icon(Icons.drag_indicator_rounded, size: 14, color: t.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            trKey('widgetPhotosReorder'),
            style: AppFonts.onest(size: 13, color: t.textSecondary),
          ),
        ),
      ],
    );
  }

  /// Поднятая пальцем строка.
  ///
  /// Умолчание [ReorderableListView] заворачивает её в `Material` цвета
  /// `canvasColor` — белый лист под розовой карточкой, да ещё и шире её на
  /// нижний отступ строки. Своя обёртка держит подложку прозрачной, а объём
  /// даёт масштабом: карточка чуть подрастает, и видно, что её несут.
  Widget _dragProxy(Widget child, Animation<double> animation) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final v = MediaQuery.disableAnimationsOf(context)
            ? 0.0
            : Curves.easeInOut.transform(animation.value);
        return Transform.scale(
          scale: 1 + 0.03 * v,
          child: Material(color: Colors.transparent, child: child),
        );
      },
    );
  }

  Widget _buildPhotoTile(AppTheme t, int index, String path) {
    final l = LocaleService.current;
    final canMove = !_blocked && _paths.length > 1;
    final position = index == 0 ? l.mainPhoto : l.positionNumber(index + 1);
    final material = WidgetsLocalizations.of(context);
    final label = Text(
      position,
      style: AppFonts.onest(size: 14, weight: 600, color: t.textPrimary),
    );
    final compact =
        MediaQuery.textScalerOf(context).scale(14) > 20 ||
        MediaQuery.sizeOf(context).width < 340;
    final order = _paths.length == 1
        ? label
        : PopupMenuButton<int>(
            key: ValueKey('move-$index'),
            enabled: canMove,
            tooltip: '${l.photoNumber(index + 1)} · ${l.dragToReorder}',
            onSelected: (to) => _reorder(index, to),
            itemBuilder: (_) => [
              if (index > 1)
                PopupMenuItem(
                  value: 0,
                  child: Text(material.reorderItemToStart),
                ),
              if (index > 0)
                PopupMenuItem(
                  value: index - 1,
                  child: Text(material.reorderItemUp),
                ),
              if (index + 1 < _paths.length)
                PopupMenuItem(
                  value: index + 1,
                  child: Text(material.reorderItemDown),
                ),
              if (index + 2 < _paths.length)
                PopupMenuItem(
                  value: _paths.length - 1,
                  child: Text(material.reorderItemToEnd),
                ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
              child: Row(
                mainAxisAlignment: compact
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Flexible(child: label),
                  Icon(Icons.expand_more_rounded, color: t.textSecondary),
                ],
              ),
            ),
          );
    return Padding(
      key: ValueKey(_keys[index]),
      padding: const EdgeInsets.only(bottom: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.surfaceMuted,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
          child: Column(
            children: [
              Row(
                children: [
                  if (_paths.length > 1)
                    Semantics(
                      label: l.photoNumber(index + 1),
                      hint: l.dragToReorder,
                      customSemanticsActions: !canMove
                          ? null
                          : {
                              if (index > 0)
                                CustomSemanticsAction(
                                  label: material.reorderItemUp,
                                ): () =>
                                    _reorder(index, index - 1),
                              if (index + 1 < _paths.length)
                                CustomSemanticsAction(
                                  label: material.reorderItemDown,
                                ): () =>
                                    _reorder(index, index + 1),
                            },
                      child: ReorderableDragStartListener(
                        enabled: canMove,
                        index: index,
                        child: SizedBox.square(
                          dimension: 48,
                          child: Icon(
                            Icons.drag_handle_rounded,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 10),
                  _PhotoThumb(
                    theme: t,
                    path: path,
                    number: index + 1,
                    onReplace: _blocked
                        ? null
                        : () => _pick(() => _replacePhoto(index)),
                  ),
                  const SizedBox(width: 12),
                  if (compact) const Spacer() else Expanded(child: order),
                  IconButton(
                    tooltip: '${l.delete} · ${l.photoNumber(index + 1)}',
                    onPressed: _blocked ? null : () => _removePhoto(index),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ),
              if (compact)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
                  child: order,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAddButton(AppTheme t) {
    final hasMemoryPicker = widget.onPickFromMemories != null;
    final label = _paths.isEmpty
        ? LocaleService.current.photoGridAddPhoto
        : LocaleService.current.addMore;

    if (!hasMemoryPicker) {
      return _addTile(
        t,
        icon: Icons.add_photo_alternate_rounded,
        label: label,
        onTap: () => _pick(_addPhotos),
      );
    }

    // Два источника: с устройства и из ленты воспоминаний
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _addTile(
                t,
                icon: Icons.add_photo_alternate_rounded,
                label: LocaleService.current.fromDevice,
                onTap: () => _pick(_addPhotos),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _addTile(
                t,
                icon: Icons.auto_stories_rounded,
                label: LocaleService.current.fromFeed,
                onTap: () => _pick(_addFromMemories),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _addTile(
    AppTheme t, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      enabled: !_blocked,
      child: InkWell(
        onTap: _blocked ? null : onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            color: t.primary.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: t.primary.withValues(alpha: 0.3),
              width: 1.2,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: t.primary, size: 22),
              const SizedBox(height: 6),
              Text(
                label,
                style: AppFonts.onest(
                  size: 14,
                  weight: 600,
                  color: t.textPrimary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRotationSection(AppTheme t) {
    final l = LocaleService.current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            l.changePhotosLabel,
            style: AppFonts.onest(size: 16, weight: 700, color: t.textPrimary),
          ),
        ),
        const SizedBox(height: 4),
        RadioGroup<String>(
          groupValue: _rotationType,
          onChanged: (v) {
            if (v != null) setState(() => _rotationType = v);
          },
          child: Column(
            children: [
              for (final (option, label) in [
                ('unlock', l.onUnlockOption),
                ('time', l.byTimeOption),
              ])
                RadioListTile<String>(
                  value: option,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    label,
                    style: AppFonts.onest(size: 15, color: t.textPrimary),
                  ),
                ),
            ],
          ),
        ),
        if (_rotationType == 'time')
          DropdownButton<int>(
            value: _rotationInterval,
            isExpanded: true,
            itemHeight: null,
            items: [
              for (final (interval, title) in [
                (15, l.every15Minutes),
                (30, l.every30Minutes),
                (60, l.everyHourOption),
                (180, l.every3HoursOption),
              ])
                DropdownMenuItem(
                  value: interval,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      title,
                      style: AppFonts.onest(size: 15, color: t.textPrimary),
                    ),
                  ),
                ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _rotationInterval = v);
            },
          ),
      ],
    );
  }
}

/// Миниатюра фото в строке списка.
///
/// Раньше источник выбирался прямо в строке двумя ветками: «начинается на
/// http/gs/sb/pb» → сеть, иначе → файл. Мимо обеих проходило офлайн-медиа
/// (`localfile://`) — путь уезжал в `File('localfile://…')` и плитка навсегда
/// оставалась битой иконкой. Здесь разбираются все четыре источника, а пока
/// картинка едет, стоит тональный квадрат, а не значок поломки: «грузится» и
/// «не открылось» человек должен различать.
///
/// Тап по загруженной плитке меняет фото, тап по неоткрывшейся — пробует ещё
/// раз. Повтор нужен: ссылка `pb://` открывается коротким файловым токеном, и
/// первая попытка при полумёртвой сессии отдаёт 403 на все плитки разом.
class _PhotoThumb extends StatefulWidget {
  const _PhotoThumb({
    required this.theme,
    required this.path,
    required this.onReplace,
    required this.number,
  });

  final AppTheme theme;
  final String path;
  final VoidCallback? onReplace;
  final int number;

  @override
  State<_PhotoThumb> createState() => _PhotoThumbState();
}

class _PhotoThumbState extends State<_PhotoThumb> {
  /// Растёт при каждом повторе — новый ключ пересоздаёт [StorageImage], тот
  /// заново берёт файловый токен.
  int _nonce = 0;
  bool _failed = false;

  static bool _isRemote(String p) =>
      p.startsWith('http') ||
      p.startsWith('gs://') ||
      p.startsWith('sb://') ||
      p.startsWith('pb://');

  void _markFailed() {
    if (_failed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_failed) setState(() => _failed = true);
    });
  }

  void _onTap() {
    if (!_failed) {
      widget.onReplace?.call();
      return;
    }
    setState(() {
      _failed = false;
      _nonce++;
    });
  }

  @override
  void didUpdateWidget(_PhotoThumb old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _failed = false;
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.theme;
    return Semantics(
      button: true,
      enabled: widget.onReplace != null,
      label:
          '${LocaleService.current.photoNumber(widget.number)} · '
          '${_failed ? LocaleService.current.retry : LocaleService.current.changePhoto}',
      child: GestureDetector(
        onTap: widget.onReplace == null ? null : _onTap,
        child: Container(
          width: 56,
          height: 56,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: t.surfaceMuted,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: t.primary.withValues(alpha: 0.25)),
          ),
          child: _image(t),
        ),
      ),
    );
  }

  Widget _image(AppTheme t) {
    final p = widget.path;

    // Офлайн-медиа: файл лежит на устройстве, ссылка своя.
    if (MediaCache.instance.isLocalRef(p)) {
      final local = MediaCache.instance.localPath(p);
      return local != null
          ? _file(t, local)
          : _mark(t, Icons.broken_image_rounded);
    }

    if (_isRemote(p)) {
      return StorageImage(
        key: ValueKey('$p|$_nonce'),
        imageUrl: p,
        fit: BoxFit.cover,
        // Только по ширине: с обоими размерами кадр декодируется в квадрат и
        // миниатюра сплющивается.
        memCacheWidth: 200,
        placeholder: (_, _) => ColoredBox(color: t.surfaceMuted),
        errorWidget: (_, _, _) {
          _markFailed();
          return _mark(t, Icons.refresh_rounded);
        },
      );
    }

    return _file(t, p);
  }

  Widget _file(AppTheme t, String path) => Image.file(
    File(path),
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => _mark(t, Icons.broken_image_rounded),
  );

  Widget _mark(AppTheme t, IconData icon) =>
      Center(child: Icon(icon, size: 18, color: t.textMuted));
}
