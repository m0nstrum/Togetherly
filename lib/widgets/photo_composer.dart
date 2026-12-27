import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../dict_strings.dart';
import '../services/live_photo.dart';
import '../services/locale_service.dart';
import '../services/photo_sender.dart';
import '../services/widget_anim_service.dart';
import '../services/widget_service.dart';
import '../utils/photo_orientation.dart';
import 'app_sheet.dart';
import 'common/m3_loading.dart';
import 'photo_progress.dart';
import 'recorded_clip.dart';

typedef PhotoDraft = ({
  String path,
  String? title,
  String? caption,
  PhotoDestinations destinations,
  LivePhoto? preview,
  bool retry,
  bool shareLocation,
  PhotoDestinations selected,
});

/// Shared entry point for the camera and pair widget gallery.
Future<void> composePhoto(
  BuildContext context, {
  required PhotoSession session,
  required Listenable changes,
  required String partnerName,
  required WidgetService widgets,
  required String path,
  bool video = false,
  bool widgetOnly = false,
  bool fromGallery = false,
  Future<PhotoLocation?> Function(String path)? location,
  Future<String?> Function()? replace,
  VoidCallback? onMemoryAdded,
  VoidCallback? onPartnerSent,
}) async {
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted || !session.active()) return;
  final current = widgets.myData;
  final carousel = current?.sharedPhotos ?? const <String>[];
  final protected = current == null || carousel.length > 1;
  final result = await showAppSheet<PhotoDelivery>(
    context,
    builder: (_) => PhotoComposer(
      path: path,
      video: video,
      widgetOnly: widgetOnly,
      fromGallery: fromGallery,
      partner: partnerName,
      replace: replace,
      canAddLocation: location != null,
      protectCollection: protected,
      changes: changes,
      active: session.active,
      initial: PhotoDestinations(
        toMemories: !widgetOnly && widgets.autoSendPhotoToMemory,
        toPairWidget:
            widgetOnly ||
            (prefs.getBool('widget_sendPhotoToPairWidget') ?? true),
        toPartnerWidget:
            !widgetOnly &&
            !video &&
            (prefs.getBool('widget_sendPhotoToPartnerWidget') ?? true),
      ),
      send: (draft) async {
        if (!session.active()) return null;
        final reply = await session.send(
          widgets: widgets,
          destinations: draft.destinations,
          path: draft.path,
          title: draft.title,
          caption: draft.caption,
          video: video,
          livePhoto: draft.preview,
          expectedCarousel: carousel,
          location: location == null || !draft.shareLocation
              ? null
              : () => location(draft.path),
        );
        if (reply == null || !session.active()) return null;
        if (!widgetOnly && !reply.failed) {
          await session.remember(
            widgets,
            prefs,
            draft.selected,
            video: video,
            preservePartner: protected,
          );
          if (!session.active()) return null;
        }
        if (reply.memorySaved) onMemoryAdded?.call();
        if (draft.destinations.toPartnerWidget &&
            reply.widgets == DeliveryState.added) {
          onPartnerSent?.call();
        }
        return reply;
      },
    ),
  );
  if (result != null && context.mounted && session.active()) {
    showPhotoResult(context, result, video: video);
  }
}

/// Keep edits in the sheet until acknowledgement. After partial delivery,
/// retry only the failed destinations so the feed does not get duplicate pins.
class PhotoComposer extends StatefulWidget {
  const PhotoComposer({
    super.key,
    required this.path,
    required this.partner,
    required this.initial,
    required this.changes,
    required this.active,
    required this.send,
    this.video = false,
    this.widgetOnly = false,
    this.fromGallery = false,
    this.replace,
    this.protectCollection = false,
    this.canAddLocation = false,
    this.flip = flipPhotoFile,
    this.prepare = LivePhoto.prepare,
    this.openClip = openRecording,
  });

  final String path;
  final String partner;
  final PhotoDestinations initial;
  final Listenable changes;
  final bool Function() active;
  final Future<PhotoDelivery?> Function(PhotoDraft draft) send;
  final bool video;
  final bool widgetOnly;
  final bool fromGallery;
  final bool protectCollection;
  final bool canAddLocation;
  final Future<String?> Function()? replace;
  final Future<String?> Function(String path) flip;
  final Future<LivePhoto?> Function(String path) prepare;
  final Future<RecordedClip> Function(String path) openClip;

  @override
  State<PhotoComposer> createState() => _PhotoComposerState();
}

class _PhotoComposerState extends State<PhotoComposer> {
  final _title = TextEditingController();
  final _caption = TextEditingController();
  final _scroll = ScrollController();
  final _titleNode = FocusNode();
  final _captionNode = FocusNode();
  final _titleKey = GlobalKey();
  final _captionKey = GlobalKey();
  late String _path = widget.path;
  late bool _memory = !widget.widgetOnly && widget.initial.toMemories;
  late bool _pair = widget.widgetOnly || widget.initial.toPairWidget;
  late bool _partner =
      !widget.widgetOnly &&
      !widget.video &&
      !widget.protectCollection &&
      widget.initial.toPartnerWidget;
  bool _shareLocation = false;
  bool _replacing = false;
  bool _editing = false;
  bool _flipping = false;
  bool _sending = false;
  bool _invalid = false;
  bool _preparing = false;
  RecordedClip? _original;
  String? _previewError;
  String? _error;
  LivePhoto? _preview;
  PhotoDelivery? _partial;

  bool get _frozen => _partial != null || _sending;
  bool get _memoryDone => _partial?.memorySaved ?? false;
  bool get _widgetsDone => _partial?.widgets == DeliveryState.added;
  PhotoDestinations get _pending => PhotoDestinations(
    toMemories: _memory && !_memoryDone,
    toPairWidget: _pair && !_widgetsDone,
    toPartnerWidget: _partner && !_widgetsDone,
  );
  bool get _canSend =>
      !_invalid &&
      !_sending &&
      !_flipping &&
      !_replacing &&
      !_preparing &&
      (!widget.video || !_pending.toMemories || _original != null) &&
      _pending.any &&
      (!widget.video || _preview != null);

  @override
  void initState() {
    super.initState();
    _titleNode.addListener(_revealInput);
    _captionNode.addListener(_revealInput);
    if (widget.video) {
      _preparing = true;
      unawaited(_prepare());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.viewInsetsOf(context).bottom > 0) _revealInput();
  }

  void _revealInput() {
    if (!_captionNode.hasFocus && !_titleNode.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final key = _captionNode.hasFocus
          ? _captionKey
          : _titleNode.hasFocus
          ? _titleKey
          : null;
      final field = key?.currentContext;
      if (field != null) {
        unawaited(Scrollable.ensureVisible(field, alignment: .5));
      }
    });
  }

  @override
  void dispose() {
    _titleNode.dispose();
    _captionNode.dispose();
    _original?.close().ignore();
    _title.dispose();
    _caption.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    LivePhoto? result;
    String? error;
    try {
      if (!WidgetAnimService.isSupportedSource(_path) ||
          await File(_path).length() > WidgetAnimService.maxSourceBytes) {
        error = trKey('livePickFormat');
      } else {
        result = await widget.prepare(_path);
      }
    } catch (_) {
      error = trKey('liveUnreadable');
    }
    if (!mounted || !widget.active()) return;
    RecordedClip? original;
    if (result != null && !widget.widgetOnly) {
      try {
        original = await widget.openClip(_path);
      } catch (_) {
        // A widget-only GIF can still be sent without the original video.
      }
    }
    if (!mounted || !widget.active()) {
      original?.close().ignore();
      return;
    }
    setState(() {
      _original = original;
      _preparing = false;
      _preview = result;
      _previewError = result == null
          ? widget.widgetOnly
                ? error ?? trKey('liveUnreadable')
                : trKey('quickNoVideo')
          : null;
    });
  }

  Future<void> _replace() async {
    if (_replacing || _preparing || _frozen || !widget.active()) return;
    setState(() => _replacing = true);
    String? next;
    try {
      next = await widget.replace?.call();
    } catch (_) {
      // The old draft stays available on cancellation or denial.
    }
    if (!mounted || !widget.active()) return;
    setState(() {
      _replacing = false;
      if (next != null) {
        _original?.close().ignore();
        _original = null;
        _preview = null;
        _path = next;
        _invalid = false;
        _preparing = widget.video;
        _previewError = _error = null;
      }
    });
    if (next != null && widget.video) await _prepare();
  }

  Widget _replaceAction() => TextButton.icon(
    onPressed: _replacing || _preparing || _frozen ? null : _replace,
    icon: const Icon(Icons.refresh_rounded),
    label: Text(
      trKey(
        widget.fromGallery || widget.widgetOnly
            ? 'quickRepick'
            : 'quickReshoot',
      ),
    ),
  );

  Future<void> _flip() async {
    if (_flipping || _frozen || !widget.active()) return;
    setState(() {
      _flipping = true;
      _previewError = null;
    });
    String? next;
    try {
      next = await widget.flip(_path);
    } catch (_) {
      next = null;
    }
    if (!mounted || !widget.active()) return;
    setState(() {
      _flipping = false;
      if (next != null) {
        _path = next;
      } else {
        _previewError = trKey('quickFlipFailed');
      }
    });
  }

  void _close() {
    if (!_sending && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Future<void> _submit() async {
    if (!_canSend || !widget.active()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    String? optional(String value) =>
        value.trim().isEmpty ? null : value.trim();
    final pending = _pending;
    final draft = (
      path: _path,
      title: pending.toMemories ? optional(_title.text) : null,
      caption: pending.toMemories ? optional(_caption.text) : null,
      destinations: pending,
      preview: pending.toPairWidget && widget.video ? _preview : null,
      retry: _partial != null,
      shareLocation:
          widget.canAddLocation && pending.toMemories && _shareLocation,
      selected: PhotoDestinations(
        toMemories: _memory,
        toPairWidget: _pair,
        toPartnerWidget: _partner,
      ),
    );
    PhotoDelivery? reply;
    try {
      reply = await withPhotoProgress(
        context,
        () => widget.send(draft),
        label: widget.video ? LocaleService.current.snapSending : null,
      );
    } catch (_) {
      // Keep input on failure. Never surface paths or raw server responses.
    }
    if (!mounted) return;
    if (!widget.active()) {
      setState(() => _sending = false);
      return;
    }
    if (reply != null && !reply.failed) {
      final result = PhotoDelivery(
        memory: _memoryDone ? _partial!.memory : reply.memory,
        widgets: _widgetsDone ? _partial!.widgets : reply.widgets,
      );
      final route = ModalRoute.of(context);
      if (route?.isCurrent == true) {
        Navigator.pop(context, result);
      } else if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route, result);
      }
      return;
    }
    final failed = reply;
    setState(() {
      _sending = false;
      if (failed != null &&
          (failed.memorySaved || failed.widgets == DeliveryState.added)) {
        _partial = failed;
      }
      _error = _partial != null
          ? trKey('quickRetryHint')
          : failed == null
          ? widget.video
                ? LocaleService.current.snapFailed
                : LocaleService.current.failedUploadPhoto
          : photoDeliveryText(failed, video: widget.video);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.changes,
      builder: (context, _) => SheetScaffold(
        child: LayoutBuilder(
          builder: (context, box) {
            if (!widget.active()) {
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    Text(trKey('quickPairChanged')),
                    TextButton(
                      onPressed: _close,
                      child: Text(LocaleService.current.close),
                    ),
                  ],
                ),
              );
            }
            final pinned =
                box.maxHeight >= 300 &&
                MediaQuery.textScalerOf(context).scale(16) <= 24;
            final list = SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _heading(context),
                  const SizedBox(height: 12),
                  _previewArea(context),
                  if (_previewError != null) _notice(context, _previewError!),
                  if ((_invalid || (widget.video && _previewError != null)) &&
                      widget.replace != null &&
                      _partial == null)
                    _replaceAction(),
                  if (widget.video &&
                      _preview != null &&
                      _pending.toMemories &&
                      _original == null)
                    _notice(context, trKey('liveFullFailed')),
                  const SizedBox(height: 12),
                  ..._choices(context),
                  if (_error != null)
                    _notice(context, _error!, info: _partial != null),
                  if (!_pending.any)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        trKey('quickSelectDestination'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (!pinned) _actions(context),
                ],
              ),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: list),
                if (pinned)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: _actions(context),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _heading(BuildContext context) {
    final s = LocaleService.current;
    final t = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  widget.widgetOnly
                      ? trKey('livePhotoLabel')
                      : widget.video
                      ? s.snapNew
                      : s.newPhoto,
                  style: t.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.partner.trim().isNotEmpty)
                Text(
                  '${trKey('quickAudience')} · ${widget.partner}',
                  style: t.textTheme.bodyMedium?.copyWith(
                    color: t.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          onPressed: _sending ? null : _close,
          tooltip: s.close,
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  Widget _previewArea(BuildContext context) {
    final s = LocaleService.current;
    if (widget.video && _preparing) {
      return Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: Column(
            children: [
              M3Loading(color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text(trKey('livePreparing')),
            ],
          ),
        ),
      );
    }
    final photo = _preview;
    if (widget.video) {
      if (photo == null) return const SizedBox.shrink();
      if (_original == null && _memory && !_pair) {
        return widget.replace == null || _frozen
            ? const SizedBox.shrink()
            : _replaceAction();
      }
      return ClipPreview(
        key: ObjectKey(photo),
        animation: photo,
        original: _original,
        showFeed: _memory,
        showWidget: _pair,
        enabled: !_sending && !_replacing,
        onPlayerError: () => setState(() {
          _original?.close().ignore();
          _original = null;
        }),
        retake: widget.replace == null || _partial != null
            ? null
            : _replaceAction(),
      );
    }
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Image.file(
            File(_path),
            height: 168,
            cacheHeight: 504,
            semanticLabel: s.previewLabel,
            fit: BoxFit.contain,
            errorBuilder: (context, _, _) {
              if (!_invalid) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) setState(() => _invalid = true);
                });
              }
              return _notice(context, trKey('quickBadPhoto'));
            },
          ),
        ),
        if (!_frozen)
          TextButton.icon(
            onPressed: _flipping || _invalid ? null : _flip,
            icon: _flipping
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.flip_rounded),
            label: Text(s.flipPhoto),
          ),
      ],
    );
  }

  List<Widget> _choices(BuildContext context) {
    final s = LocaleService.current;
    final t = Theme.of(context);
    final cs = t.colorScheme;
    Widget toggle(
      String title,
      String subtitle,
      bool value,
      ValueChanged<bool> change, {
      required String id,
      required bool done,
    }) {
      if (_partial != null) {
        if (!value) return const SizedBox.shrink();
        final local =
            id == 'send-memory' && _partial?.memory == DeliveryState.offline;
        final status = !done
            ? 'quickUnsent'
            : local
            ? 'quickQueued'
            : 'quickProcessed';
        return ListTile(
          key: ValueKey(id),
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: t.textTheme.titleMedium),
          subtitle: Text(
            trKey(status),
            style: t.textTheme.bodyMedium?.copyWith(
              color: done ? cs.onSurfaceVariant : cs.error,
              fontWeight: FontWeight.w600,
            ),
          ),
          trailing: Icon(
            !done
                ? Icons.error_outline
                : local
                ? Icons.schedule
                : Icons.check_circle_outline,
            color: done ? cs.primary : cs.error,
          ),
        );
      }
      return SwitchListTile.adaptive(
        key: ValueKey(id),
        contentPadding: EdgeInsets.zero,
        title: Text(
          title,
          style: t.textTheme.titleMedium?.copyWith(
            color: cs.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: t.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
        value: value,
        onChanged: _frozen
            ? null
            : (v) => setState(() {
                _error = null;
                change(v);
              }),
      );
    }

    if (widget.widgetOnly) {
      return [
        Text(s.captionDestPairWidget, style: t.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(trKey('quickPairHelp')),
        const SizedBox(height: 6),
        Text(
          trKey('liveWidgetHint'),
          style: t.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      ];
    }
    return [
      toggle(
        s.captionDestPairWidget,
        trKey(widget.video ? 'liveWidgetHint' : 'quickPairHelp'),
        _pair,
        (v) => _pair = v,
        id: 'send-pair',
        done: _widgetsDone && _pair,
      ),
      if (!widget.video)
        toggle(
          s.captionDestPartnerWidget,
          trKey(
            widget.protectCollection ? 'quickReplaceSet' : 'quickPartnerHelp',
          ),
          _partner,
          (v) => _partner = v,
          id: 'send-partner',
          done: _widgetsDone && _partner,
        ),
      toggle(
        s.captionDestMemories,
        trKey(widget.video ? 'liveFullHint' : 'quickMemoryHelp'),
        _memory,
        (v) => _memory = v,
        id: 'send-memory',
        done: _memoryDone,
      ),
      if (_memory && !_memoryDone) ...[
        if (widget.canAddLocation && !widget.video)
          CheckboxListTile(
            key: const ValueKey('share-location'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(trKey('quickPlace')),
            subtitle: Text(trKey('quickPlaceHint')),
            value: _shareLocation,
            onChanged: _sending
                ? null
                : (v) => setState(() => _shareLocation = v ?? false),
          ),
        if (!_editing)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _sending
                  ? null
                  : () => setState(() => _editing = true),
              icon: const Icon(Icons.edit_outlined),
              label: Text(s.addCaption),
            ),
          )
        else ...[
          const SizedBox(height: 10),
          TextField(
            key: _titleKey,
            focusNode: _titleNode,
            controller: _title,
            enabled: !_sending,
            maxLength: 60,
            textInputAction: TextInputAction.next,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              isDense: true,
              labelText: s.titleHint,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: _captionKey,
            focusNode: _captionNode,
            controller: _caption,
            enabled: !_sending,
            minLines: 1,
            maxLines: 4,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              isDense: true,
              label: Text(s.descriptionOptionalHint, maxLines: 2),
              alignLabelWithHint: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ],
    ];
  }

  Widget _notice(BuildContext context, String message, {bool info = false}) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          message,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: info ? cs.onSurfaceVariant : cs.error,
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final s = LocaleService.current;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton(
            key: const ValueKey('send-photo'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
            ),
            onPressed: _canSend ? _submit : null,
            child: Text(
              _partial != null
                  ? trKey('quickRetryRemaining')
                  : _error != null
                  ? s.retry
                  : s.post,
              textAlign: TextAlign.center,
            ),
          ),
          if (_partial != null)
            TextButton(
              onPressed: _sending ? null : _close,
              child: Text(s.done),
            ),
        ],
      ),
    );
  }
}
