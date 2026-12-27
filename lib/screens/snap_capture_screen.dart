import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../dict_strings.dart';
import '../fork/system_settings.dart';
import '../services/locale_service.dart';
import '../theme/app_theme.dart';
import '../theme/profile_theme.dart';
import '../widgets/common/m3_loading.dart';
import '../widgets/unfold/unfold_route.dart';
import 'home/snap_camera.dart';

/// No recording on entry or resume. A successful clip goes to the composer,
/// which shows the exact animation before any network request.
class SnapCaptureScreen extends StatefulWidget {
  const SnapCaptureScreen({
    super.key,
    required this.theme,
    this.open = openSnapCamera,
    this.settings = openSystemAppSettings,
  });

  final AppTheme theme;
  final Future<bool> Function() settings;
  final Future<SnapCamera> Function(bool front) open;

  @override
  State<SnapCaptureScreen> createState() => _SnapCaptureScreenState();
}

enum _Stage { opening, ready, starting, recording, stopping, failed }

class _SnapCaptureScreenState extends State<SnapCaptureScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _maxClip = Duration(seconds: 3);
  static const _minClip = Duration(milliseconds: 480);
  late final _ring = AnimationController(
    vsync: this,
    duration: _maxClip,
    animationBehavior: AnimationBehavior.preserve,
  );
  Future<void> _work = Future.value();
  SnapCamera? _camera;
  _Stage _stage = _Stage.opening;
  bool _front = true;
  bool _denied = false;
  bool _settingsRequested = false;
  bool _visible = true;
  int _generation = 0;
  bool _released = false;
  bool _holding = false;
  String? _message;
  Timer? _short;
  Timer? _limit;

  bool get _busy => _stage == _Stage.starting || _stage == _Stage.recording;
  bool _current(int generation) =>
      mounted && _visible && _generation == generation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visible = false;
    _releaseCamera();
    _ring.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The permission dialog itself can put the app briefly into inactive.
    // Wait for that result instead of opening a second permission request.
    if (state == AppLifecycleState.inactive && _stage == _Stage.opening) return;
    final visible = state == AppLifecycleState.resumed;
    if (_visible == visible || !mounted) return;
    _visible = visible;
    if (_stage == _Stage.failed && !_settingsRequested) return;
    if (visible) {
      _settingsRequested = false;
      _open();
    } else {
      if (_busy || _stage == _Stage.stopping) {
        _message = trKey('snapInterrupted');
      }
      _releaseCamera();
      setState(() => _stage = _Stage.opening);
    }
  }

  void _clearTimers() {
    _limit?.cancel();
    _short?.cancel();
    _ring.reset();
  }

  void _releaseCamera() {
    _generation++;
    _clearTimers();
    _holding = false;
    final old = _camera;
    _camera = null;
    if (old != null) {
      _work = _work.then((_) => _close(old));
    }
  }

  static Future<void> _close(SnapCamera camera) async {
    try {
      await camera.close();
    } catch (_) {
      // The OS may already have taken over the camera.
    }
  }

  void _open({bool switchSide = false}) {
    if (!_visible || (switchSide && _stage != _Stage.ready)) return;
    _denied = false;
    _settingsRequested = false;
    if (switchSide) _front = !_front;
    if (_stage == _Stage.failed || switchSide) _message = null;
    _releaseCamera();
    final generation = _generation;
    setState(() => _stage = _Stage.opening);
    _work = _work.then((_) async {
      if (!_current(generation)) return;
      try {
        final next = await widget.open(_front);
        if (!mounted || !_current(generation)) {
          await _close(next);
          return;
        }
        setState(() {
          _camera = next;
          _front = next.front;
          _stage = _Stage.ready;
        });
      } catch (e) {
        if (!mounted || !_current(generation)) return;
        setState(() {
          _denied = cameraAccessDenied(e);
          _message = _denied
              ? LocaleService.current.cameraPermissionDenied
              : trKey('snapUnavailable');
          _stage = _Stage.failed;
        });
      }
    });
  }

  Future<void> _settings() async {
    if (_settingsRequested) return;
    _settingsRequested = true;
    try {
      if (!await widget.settings()) _settingsRequested = false;
    } catch (_) {
      _settingsRequested = false;
    }
  }

  void _fail() {
    _message = trKey('snapInterrupted');
    _releaseCamera();
    setState(() => _stage = _Stage.failed);
  }

  void _start({bool hold = false}) {
    final camera = _camera;
    if (camera == null || _stage != _Stage.ready || !_visible) return;
    final generation = _generation;
    _holding = hold;
    _released = false;
    setState(() {
      _message = null;
      _stage = _Stage.starting;
    });
    HapticFeedback.mediumImpact().ignore();
    _work = _work.then((_) async {
      if (!_current(generation)) return;
      try {
        await camera.start();
        if (!mounted || !_current(generation)) return;
        setState(() => _stage = _Stage.recording);
        // Keep real time independent from animation speed, frame rate and
        // the accessibility preference for reduced motion.
        _short = Timer(_minClip, () {});
        _limit = Timer(_maxClip, _stop);
        _ring.forward(from: 0);
        if (_released) _stop();
      } catch (_) {
        if (mounted && _current(generation)) _fail();
      }
    });
  }

  void _letGo() {
    if (_holding) _stop();
  }

  void _stop() {
    final camera = _camera;
    if (camera == null || !_visible || !_busy) return;
    _holding = false;
    if (_stage == _Stage.starting) {
      _released = true;
      return;
    }
    final generation = _generation;
    final tooShort = _short?.isActive ?? true;
    _clearTimers();
    setState(() => _stage = _Stage.stopping);
    _work = _work.then((_) async {
      if (!_current(generation)) return;
      try {
        final path = await camera.stop();
        if (!mounted ||
            !_current(generation) ||
            ModalRoute.of(context)?.isCurrent != true) {
          File(path).delete().ignore();
          if (mounted && _current(generation)) _fail();
          return;
        }
        if (tooShort) {
          File(path).delete().ignore();
          setState(() {
            _stage = _Stage.ready;
            _message = trKey('snapShort');
          });
          return;
        }
        Navigator.of(context).pop(path);
      } catch (_) {
        if (mounted && _current(generation)) _fail();
      }
    });
  }

  void _cancel() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _visible = false;
    _releaseCamera();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = LocaleService.current;
    final camera = _camera;
    UnfoldTint.claim(context, Colors.black);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (camera != null) camera.preview(),
          SafeArea(
            minimum: const EdgeInsets.all(8),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _control(Icons.close_rounded, s.close, _cancel),
                    if (camera?.canSwitch == true && _stage == _Stage.ready)
                      _control(
                        Icons.cameraswitch_rounded,
                        trKey('snapChangeLens'),
                        () => _open(switchSide: true),
                      ),
                  ],
                ),
                Expanded(
                  child: switch (_stage) {
                    _Stage.opening => const Center(
                      child: M3Loading(color: Colors.white, size: 44),
                    ),
                    _Stage.failed => Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _label(
                              _denied && MediaQuery.sizeOf(context).height < 400
                                  ? trKey('snapDenied')
                                  : _message!,
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                if (_denied)
                                  TextButton(
                                    onPressed: _settings,
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      minimumSize: const Size(140, 48),
                                    ),
                                    child: Text(
                                      s.openSystemSettings,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                FilledButton(
                                  onPressed: _open,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: Colors.black,
                                    minimumSize: const Size(140, 48),
                                  ),
                                  child: Text(s.retry),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    _ => _controls(context),
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _control(IconData icon, String label, VoidCallback tap) => IconButton(
    onPressed: tap,
    tooltip: label,
    style: IconButton.styleFrom(
      foregroundColor: Colors.white,
      backgroundColor: Colors.black87,
      minimumSize: const Size.square(48),
    ),
    icon: Icon(icon),
  );

  Widget _label(String text) => Semantics(
    liveRegion: true,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 14),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );

  Widget _controls(BuildContext context) {
    final text = switch (_stage) {
      _Stage.starting => trKey('snapStarting'),
      _Stage.recording => LocaleService.current.snapRecording,
      _Stage.stopping => trKey('snapFinishing'),
      _ => _message ?? trKey('snapRecordHelp'),
    };
    final canTap = _busy || _stage == _Stage.ready;
    final tap = _busy ? _stop : () => _start();
    final scheme = ProfileTheme.schemeFor(widget.theme);
    final shutter = Semantics(
      key: const ValueKey('snap-shutter'),
      button: true,
      enabled: canTap,
      label: trKey(_busy ? 'snapStopRecording' : 'snapRecord'),
      onTap: canTap ? tap : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: canTap ? tap : null,
        onLongPressStart: (_) => _start(hold: true),
        onLongPressEnd: (_) => _letGo(),
        onLongPressCancel: _letGo,
        child: AnimatedBuilder(
          animation: _ring,
          builder: (_, _) => CustomPaint(
            size: const Size.square(96),
            painter: _ShutterPainter(
              color: scheme.primary,
              progress: _ring.value,
              recording: _busy,
            ),
          ),
        ),
      ),
    );
    final message = SingleChildScrollView(child: _label(text));
    return LayoutBuilder(
      builder: (_, box) {
        if (box.maxHeight < 315 && box.maxWidth >= 260) {
          final compact = _stage == _Stage.ready && _message == null
              ? trKey('snapBrief')
              : text;
          return Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: SingleChildScrollView(child: _label(compact)),
                ),
              ),
              const SizedBox(width: 20),
              shutter,
            ],
          );
        }
        return Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(child: message),
            const SizedBox(height: 12),
            shutter,
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }
}

class _ShutterPainter extends CustomPainter {
  _ShutterPainter({
    required this.color,
    required this.progress,
    required this.recording,
  });

  final Color color;
  final double progress;
  final bool recording;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.width / 2;
    canvas.drawCircle(center, r, Paint()..color = Colors.black87);
    canvas.drawCircle(
      center,
      r - 4,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = Colors.white,
    );
    if (recording) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: r * .8, height: r * .8),
          const Radius.circular(7),
        ),
        Paint()..color = Colors.white,
      );
    } else {
      canvas.drawCircle(center, r * .72, Paint()..color = Colors.white);
    }
    if (progress > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: r - 4),
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 5
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_ShutterPainter old) =>
      old.progress != progress ||
      old.recording != recording ||
      old.color != color;
}
