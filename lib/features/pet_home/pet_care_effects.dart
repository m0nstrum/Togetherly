import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/motion.dart';
import 'pet_care_progress.dart';

const careAssetWidth = 224;
const careAssets = ['sponge', 'towel', 'strawberry', 'ball', 'petting'];

ImageProvider careImage(String name) => ResizeImage.resizeIfNeeded(
  careAssetWidth,
  null,
  AssetImage('assets/pet_home/$name.webp'),
);

/// Two damped bounces followed by the catch and return. Distances are in
/// room widths, time is in [0,1]. Velocity at release sets direction and range.
class BallFlight {
  BallFlight(Offset origin, Offset velocity)
    : start = _inside(origin),
      velocityX = velocity.dx.clamp(-2.6, 2.6).toDouble(),
      height = (.25 + velocity.dy.abs() * .07).clamp(.24, .48).toDouble();

  final Offset start;
  final double velocityX, height;
  static const _floor = .82;
  static const _first = .35, _second = .56, _caught = .75;
  static Offset _inside(Offset p) => Offset(
    p.dx.clamp(.09, .91).toDouble(),
    p.dy.clamp(.09, _floor).toDouble(),
  );

  double _x(double t) {
    // Slower translation after each bounce, mirrored at the two walls.
    final elapsed =
        math.min(t, _first) +
        .67 * (t - _first).clamp(0, _second - _first) +
        .42 * math.max(0, t - _second);
    final raw = start.dx + velocityX * elapsed;
    return .09 + (.82 - ((raw - .09) % 1.64 - .82).abs());
  }

  Offset petAt(double t) {
    final x = (_x(_caught) - CareGeometry.pet.center.dx)
        .clamp(-.12, .12)
        .toDouble();
    if (t >= _caught) {
      final u = (t - _caught) / (1 - _caught);
      return Offset(
        x * (1 - Motion.standard.transform(u)),
        -math.sin(math.pi * u) * .035,
      );
    }
    final u = t / _caught;
    return Offset(
      x * Motion.standard.transform(u),
      -math.sin(math.pi * u) * .083,
    );
  }

  Offset at(double t) {
    final catchPoint = CareGeometry.pet.center + petAt(_caught);
    if (t >= _caught) {
      final u = Motion.standard.transform((t - _caught) / (1 - _caught));
      return Offset.lerp(catchPoint, CareGeometry.rug, u)!;
    }
    final (from, to, launch, landing, h) = t < _first
        ? (0.0, _first, start.dy, _floor, height)
        : t < _second
        ? (_first, _second, _floor, _floor, height * .45)
        : (_second, _caught, _floor, catchPoint.dy, height * .23);
    final u = (t - from) / (to - from);
    final y = launch + (landing - launch) * u - 4 * h * u * (1 - u);
    final x = t < _second
        ? _x(t)
        : _x(_second) + (catchPoint.dx - _x(_second)) * u;
    return Offset(x, y < .09 ? .09 + (.09 - y) * .4 : y);
  }
}

/// Painted inside a small isolated pet layer. srcATop leaves transparent
/// parts of drawings transparent and never modifies the underlying image.
class SoapPainter extends CustomPainter {
  SoapPainter(this.progress) : super(repaint: progress);
  final PetCareProgress progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress.foam.isEmpty) return;
    final foam = Paint()..blendMode = BlendMode.srcATop;
    final radius = size.shortestSide / 9;
    for (final i in progress.foam) {
      final center = Offset(
        (i % 6 + .5 + math.sin(i * 9.1) * .20) * size.width / 6,
        (i ~/ 6 + .5 + math.cos(i * 13.4) * .20) * size.height / 6,
      );
      final r = radius * (.86 + (i % 4) * .06);
      foam.color = const Color(0x77B9E6EC);
      canvas.drawCircle(center, r, foam);
      foam.color = const Color(0x62F9FFFF);
      canvas.drawCircle(center - Offset(r * .14, r * .16), r * .84, foam);
      foam.color = const Color(0xE2FFFFFF);
      canvas.drawCircle(center - Offset(r * .38, r * .36), r * .22, foam);
    }
  }

  @override
  bool shouldRepaint(SoapPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

/// Small visual cues under the finger. No list of points or extra tickers.
class TreatPainter extends CustomPainter {
  const TreatPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final side = size.shortestSide;
    for (final center in [
      const Offset(.4, .58),
      const Offset(.66, .53),
      const Offset(.53, .36),
    ]) {
      final p = center * side;
      final r = side * .16;
      paint.color = const Color(0xFF763C12);
      canvas.drawCircle(p, r, paint);
      paint.color = const Color(0xFFC87529);
      canvas.drawCircle(p - Offset(0, r * .11), r * .81, paint);
      paint.color = const Color(0xFFECAE56);
      canvas.drawCircle(p - Offset(r * .29, r * .4), r * .23, paint);
    }
  }

  @override
  bool shouldRepaint(TreatPainter old) => false;
}
