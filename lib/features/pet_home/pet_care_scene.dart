import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../../theme/motion.dart';
import 'pet_care_effects.dart';
import 'pet_care_progress.dart';
import 'pet_home_model.dart';
import 'pet_room.dart';

/// No recognizer competes with the scrollable controls outside this square.
/// Only the first finger owns a turn. Cursor updates rebuild the tool and
/// pet transforms, never the room, furniture or home screen.
class PetCareScene extends StatefulWidget {
  const PetCareScene({
    super.key,
    required this.progress,
    required this.home,
    required this.pet,
    required this.enabled,
    required this.stepName,
    required this.submit,
  });
  final PetCareProgress progress;
  final PetHome home;
  final Widget pet;
  final bool enabled;
  final String Function() stepName;
  final VoidCallback submit;

  @override
  State<PetCareScene> createState() => _PetCareSceneState();
}

enum _Release { none, back, bite, flight }

class _PetCareSceneState extends State<PetCareScene>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(vsync: this)
    ..addStatusListener(_onStatus);
  final _pointer = ValueNotifier<Offset?>(null);
  late final _graphic = Listenable.merge([_pointer, _animation, progress]);
  final _clock = Stopwatch()..start();
  int _lastHaptic = -200;
  int? _owner;
  bool _moveAllowed = false, _foreground = true, _reduce = false;
  Offset _origin = Offset.zero,
      _previous = Offset.zero,
      _released = Offset.zero;
  _Release _release = _Release.none;
  BallFlight? _flight;
  Timer? _hold;
  VelocityTracker? _tracker;
  double _side = 1;

  PetCareProgress get progress => widget.progress;
  bool get _enabled =>
      mounted && _foreground && widget.enabled && !progress.complete;
  bool get _overPet =>
      _pointer.value != null && CareGeometry.target.contains(_pointer.value!);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce && !_reduce) _reset();
    _reduce = reduce;
  }

  @override
  void didUpdateWidget(PetCareScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _reset();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _reset();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hold?.cancel();
    _animation.dispose();
    _pointer.dispose();
    super.dispose();
  }

  void _haptic({bool finished = false}) {
    final now = _clock.elapsedMilliseconds;
    if (!_foreground || now - _lastHaptic < 120) return;
    _lastHaptic = now;
    unawaited(
      finished ? HapticFeedback.lightImpact() : HapticFeedback.selectionClick(),
    );
  }

  void _releaseFinger() {
    _owner = null;
    _moveAllowed = false;
    _hold?.cancel();
    _hold = null;
    _tracker = null;
    _pointer.value = null;
  }

  void _reset() {
    _releaseFinger();
    _release = _Release.none;
    _flight = null;
    _animation.stop();
    _animation.value = 0;
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final caught = _release == _Release.flight;
    _release = _Release.none;
    _flight = null;
    if (caught && _enabled) _step();
  }

  void _step() {
    if (!_enabled) return;
    _reset();
    progress.step();
    _afterStep();
  }

  void _afterStep() {
    _haptic(finished: progress.complete);
    if (progress.complete) widget.submit();
  }

  Offset _at(PointerEvent e) => e.localPosition / _side;

  void _down(PointerDownEvent e) {
    if (!_enabled || _owner != null || e.buttons & kPrimaryButton == 0) return;
    final p = _at(e);
    final catchTool =
        _release != _Release.none && (p - _toolPosition()).distance < .115;
    final movable = catchTool || progress.canStart(p, _side);
    if (!movable && !CareGeometry.target.contains(p)) return;
    if (_release == _Release.flight && !catchTool) return;
    _reset();
    _owner = e.pointer;
    _moveAllowed = movable;
    _tracker = VelocityTracker.withKind(e.kind)
      ..addPosition(e.timeStamp, e.localPosition);
    _origin = _previous = p;
    if (movable) _pointer.value = p;
    if (CareGeometry.target.contains(p)) {
      _hold = Timer(Motion.long4, () {
        if (_owner == e.pointer && _enabled) _step();
      });
    }
  }

  void _move(PointerMoveEvent e) {
    if (!_enabled || _owner != e.pointer) return;
    _tracker?.addPosition(e.timeStamp, e.localPosition);
    final p = _at(e);
    if ((p - _origin).distance * _side > kTouchSlop) _hold?.cancel();
    if (!_moveAllowed) return;
    final drying = progress.drying;
    final count = progress.count;
    _pointer.value = p;
    progress.stroke(_previous, p);
    _previous = p;
    if (progress.complete || drying != progress.drying) {
      // A fresh touch starts the towel stage; the old swipe cannot finish both.
      _reset();
      _afterStep();
    } else if (count != progress.count) {
      _haptic();
    }
  }

  void _up(PointerUpEvent e) {
    if (_owner != e.pointer) return;
    if (!_enabled || !_moveAllowed) {
      _reset();
      return;
    }
    final p = _at(e);
    final velocity = _tracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _releaseFinger();
    _released = p;
    if (progress.drop(p)) {
      _afterStep();
      if (!_reduce && !progress.complete) {
        _release = _Release.bite;
        _animation.duration = Motion.nudge;
        _animation.forward(from: 0);
      }
    } else if (progress.care == PetCare.play &&
        velocity.distance >= CareGeometry.throwSpeed &&
        (p - _origin).distance * _side > kTouchSlop) {
      if (_reduce) {
        _step();
      } else {
        _haptic();
        _flight = BallFlight(p, velocity / _side);
        _release = _Release.flight;
        _animation.duration = Motion.long4 + Motion.medium2;
        _animation.forward(from: 0);
      }
    } else if (!_reduce) {
      _release = _Release.back;
      final distance = progress.tool - p;
      final initial =
          (velocity.dx * distance.dx + velocity.dy * distance.dy) /
          (_side * math.max(.02, distance.distanceSquared));
      _animation.animateWith(
        SpringSimulation(
          Motion.spatialFast,
          0,
          1,
          initial.clamp(-2, 6).toDouble(),
          snapToEnd: true,
        ),
      );
    }
  }

  Offset _toolPosition() {
    final t = _animation.value;
    return _pointer.value ??
        switch (_release) {
          _Release.none => progress.tool,
          _Release.flight => _flight!.at(t),
          _Release.back => Offset.lerp(_released, progress.tool, t)!,
          _Release.bite => Offset.lerp(
            _released,
            CareGeometry.pet.center,
            Motion.standard.transform(t),
          )!,
        };
  }

  Widget _pet() {
    Widget art = RepaintBoundary(child: widget.pet);
    if (progress.care == PetCare.wash) {
      art = ClipRect(
        clipBehavior: Clip.antiAliasWithSaveLayer,
        child: CustomPaint(
          foregroundPainter: SoapPainter(progress),
          child: art,
        ),
      );
    }
    if (_reduce) return art;
    return AnimatedBuilder(
      animation: _graphic,
      child: art,
      builder: (context, child) {
        final delta = _overPet
            ? _pointer.value! - CareGeometry.pet.center
            : Offset.zero;
        final care = progress.care;
        final motion =
            _flight?.petAt(_animation.value) ??
            (care == PetCare.feed ? delta * .16 : Offset.zero);
        final chew = _release == _Release.bite
            ? math.sin(math.pi * 4 * _animation.value) * .04
            : 0.0;
        return Transform.translate(
          offset: motion * _side,
          child: Transform.rotate(
            angle: care == PetCare.pet ? delta.dx * .4 : 0,
            child: Transform.scale(
              scale: _overPet && care == PetCare.wash
                  ? .98
                  : _overPet
                  ? 1.02
                  : 1,
              child: Transform.scale(scaleY: 1 + chew, scaleX: 1, child: child),
            ),
          ),
        );
      },
    );
  }

  Widget _tool() {
    final art = switch (progress.care) {
      PetCare.feed => progress.treat == PetTreat.berry ? 'strawberry' : null,
      PetCare.play => 'ball',
      PetCare.pet => 'petting',
      PetCare.wash => progress.drying ? 'towel' : 'sponge',
    };
    return art == null
        ? const CustomPaint(painter: TreatPainter())
        : Image(image: careImage(art), fit: BoxFit.contain);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _side = box.maxWidth;
      final size = _side;
      final target = CareGeometry.target;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: (event) {
          if (event.pointer == _owner) _reset();
        },
        child: Stack(
          children: [
            ExcludeSemantics(
              child: RepaintBoundary(
                child: PetRoom(home: widget.home, pet: _pet()),
              ),
            ),
            if (widget.enabled) ...[
              Positioned.fromRect(
                rect: Rect.fromLTWH(
                  target.left * size,
                  target.top * size,
                  target.width * size,
                  target.height * size,
                ),
                child: ListenableBuilder(
                  listenable: progress,
                  builder: (context, _) {
                    final name = widget.stepName();
                    return Semantics(
                      key: const ValueKey('pet-care-step'),
                      label: name,
                      button: true,
                      onTap: _step,
                      customSemanticsActions: {
                        CustomSemanticsAction(label: name): _step,
                      },
                      child: const SizedBox.expand(),
                    );
                  },
                ),
              ),
              Positioned.fill(
                child: ExcludeSemantics(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _graphic,
                      child: ListenableBuilder(
                        listenable: progress,
                        builder: (context, _) => _tool(),
                      ),
                      builder: (context, tool) {
                        final p = _toolPosition();
                        final feeding = progress.care == PetCare.feed;
                        final diameter = math.max(
                          48.0,
                          size * (feeding ? .16 : .185),
                        );
                        final shift = _pointer.value == null
                            ? 0.0
                            : -diameter * .18;
                        final toolSize =
                            diameter *
                            (_release == _Release.bite
                                ? 1 - _animation.value * .68
                                : 1);
                        final center = Offset(
                          (p.dx * size)
                              .clamp(diameter * .37, size - diameter * .37)
                              .toDouble(),
                          (p.dy * size + shift)
                              .clamp(diameter * .37, size - diameter * .37)
                              .toDouble(),
                        );
                        return Stack(
                          children: [
                            if (_overPet && feeding)
                              Positioned.fromRect(
                                rect: Rect.fromCenter(
                                  center: CareGeometry.pet.center * size,
                                  width: .39 * size,
                                  height: .345 * size,
                                ),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      size * .13,
                                    ),
                                    border: Border.all(
                                      width: 3,
                                      color: const Color(0xFFFFF8EB),
                                    ),
                                  ),
                                ),
                              ),
                            if (_overPet && progress.care == PetCare.pet)
                              Positioned(
                                left: center.dx - diameter * .2,
                                top: center.dy - diameter * .86,
                                child: Icon(
                                  Icons.favorite_rounded,
                                  color: const Color(0xFFAB3B50),
                                  size: diameter * .44,
                                ),
                              ),
                            Positioned.fromRect(
                              rect: Rect.fromCenter(
                                center: center,
                                width: toolSize,
                                height: toolSize,
                              ),
                              child: Transform.rotate(
                                angle: (_flight != null
                                    ? _animation.value * math.pi * 2
                                    : 0),
                                child: tool,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
