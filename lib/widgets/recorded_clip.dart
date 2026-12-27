import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../dict_strings.dart';
import '../services/live_photo.dart';

/// The feed receives the whole recording, including the edges outside of the
/// square widget crop. This player reads the same local file, without audio.
abstract interface class RecordedClip {
  Size get size;
  Duration get duration;
  Widget view();
  Future<void> start();
  Future<void> reset();
  Future<void> close();
}

Future<RecordedClip> openRecording(String path) async {
  final controller = VideoPlayerController.file(File(path));
  try {
    await controller.initialize().timeout(const Duration(seconds: 12));
    await controller.setVolume(0).timeout(const Duration(seconds: 2));
    if (controller.value.size.isEmpty || controller.value.hasError) {
      throw StateError('No video frame');
    }
    return _Recording(controller);
  } catch (_) {
    controller.dispose().ignore();
    rethrow;
  }
}

class _Recording implements RecordedClip {
  _Recording(this.controller);
  final VideoPlayerController controller;
  @override
  Size get size => controller.value.size;
  @override
  Duration get duration => controller.value.duration;
  @override
  Widget view() => VideoPlayer(controller);
  @override
  Future<void> start() => controller.play();
  @override
  Future<void> reset() async {
    await controller.pause();
    await controller.seekTo(Duration.zero);
  }

  @override
  Future<void> close() => controller.dispose();
}

class ClipPreview extends StatefulWidget {
  const ClipPreview({
    super.key,
    required this.animation,
    required this.original,
    required this.showFeed,
    required this.showWidget,
    required this.enabled,
    required this.onPlayerError,
    this.retake,
  });

  final LivePhoto animation;
  final RecordedClip? original;
  final bool showFeed;
  final bool showWidget;
  final bool enabled;
  final VoidCallback onPlayerError;
  final Widget? retake;

  @override
  State<ClipPreview> createState() => _ClipPreviewState();
}

class _ClipPreviewState extends State<ClipPreview> with WidgetsBindingObserver {
  bool _playing = false;
  bool _square = false;
  Timer? _end;
  int _run = 0;
  bool get _full =>
      widget.original != null &&
      widget.showFeed &&
      (!widget.showWidget || !_square);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(ClipPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        oldWidget.showWidget != widget.showWidget ||
        oldWidget.showFeed != widget.showFeed) {
      _stop();
      if (oldWidget.showFeed != widget.showFeed) _square = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _playing) setState(_stop);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _end?.cancel();
    super.dispose();
  }

  void _stop() {
    _run++;
    _end?.cancel();
    if (_playing) widget.original?.reset().ignore();
    _playing = false;
  }

  Future<void> _toggle() async {
    if (_playing) {
      setState(_stop);
      return;
    }
    final run = ++_run;
    setState(() => _playing = true);
    var ms = LivePhoto.maxMs;
    if (_full) {
      try {
        final clip = widget.original!;
        ms = clip.duration.inMilliseconds.clamp(1, LivePhoto.maxMs);
        await clip.start().timeout(const Duration(seconds: 3));
      } catch (_) {
        if (!mounted || run != _run) return;
        setState(_stop);
        widget.onPlayerError();
        return;
      }
    }
    if (!mounted || run != _run) return;
    _end = Timer(Duration(milliseconds: ms), () {
      if (mounted && run == _run) setState(_stop);
    });
  }

  @override
  Widget build(BuildContext context) {
    final clip = widget.original;
    final crop = widget.animation;
    Widget tab(bool square) => ChoiceChip(
      label: Text(trKey(square ? 'liveCropView' : 'liveFullView')),
      selected: square == _square,
      onSelected: widget.enabled
          ? (_) => setState(() {
              _stop();
              _square = square;
            })
          : null,
    );
    return Column(
      children: [
        if (clip != null && widget.showFeed && widget.showWidget)
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.center,
            children: [tab(false), tab(true)],
          ),
        const SizedBox(height: 8),
        Semantics(
          image: true,
          label: trKey(_full ? 'liveFullView' : 'liveCropView'),
          child: SizedBox(
            height: 184,
            child: _full
                ? FittedBox(
                    fit: BoxFit.contain,
                    child: SizedBox.fromSize(
                      size: clip!.size,
                      child: clip.view(),
                    ),
                  )
                : ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.memory(
                      _playing ? crop.bytes : crop.poster,
                      width: 184,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                  ),
          ),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton.icon(
              onPressed: widget.enabled ? _toggle : null,
              icon: Icon(
                _playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
              ),
              label: Text(trKey(_playing ? 'liveStop' : 'livePlay')),
            ),
            ?widget.retake,
          ],
        ),
      ],
    );
  }
}
