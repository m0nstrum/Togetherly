import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'pet_home_model.dart';

enum PetTreat { crunchies, berry }

/// Coordinates are relative to the square room. The same geometry drives
/// painting, targeting and tests after a rotation or a change of text size.
abstract final class CareGeometry {
  static const pet = Rect.fromLTWH(.29, .56, .34, .30);
  static const bowl = Offset(.80, .82);
  static const rug = Offset(.225, .805);
  static const target = Rect.fromLTWH(.239, .515, .442, .390);
  static const throwSpeed = 300.0;

  static Offset cell(int index) => Offset(
    pet.left + (index % 6 + .5) * pet.width / 6,
    pet.top + (index ~/ 6 + .5) * pet.height / 6,
  );
}

/// A single visit. Only the completed action, actor and operation ID ever
/// reach PetHomeRepository. Lifting a finger does not reset this object.
class PetCareProgress extends ChangeNotifier {
  PetCareProgress(this.care, {this.treat = PetTreat.crunchies});

  final PetCare care;
  final PetTreat treat;
  static const _coverage = 26; // ceil(0.7 * 36 cells)
  static const _strokeGoal = .34 * 2.5;
  final _cells = <int>{};
  final _foam = <int>{};
  bool _drying = false;
  int _pieces = 0;
  double _strokes = 0;
  bool _complete = false;

  bool get complete => _complete;
  bool get drying => _drying;
  Iterable<int> get foam => _foam;
  int get total => switch (care) {
    PetCare.feed => treat == PetTreat.berry ? 1 : 3,
    PetCare.play => 3,
    PetCare.wash || PetCare.pet => 4,
  };
  double get fraction => _complete
      ? 1
      : switch (care) {
          PetCare.pet => _strokes / _strokeGoal,
          PetCare.wash => _cells.length / _coverage,
          _ => _pieces / total,
        };
  int get count => (fraction * total).floor();
  Offset get tool => switch (care) {
    PetCare.feed => CareGeometry.bowl,
    _ => CareGeometry.rug,
  };
  bool canStart(Offset p, double side) {
    if (complete || side <= 0) return false;
    final radius = math.max(.113, 28 / side);
    if ((p - tool).distance <= radius) return true;
    return (care == PetCare.pet || care == PetCare.wash) &&
        CareGeometry.target.contains(p);
  }

  /// Sample short segments so a low refresh rate cannot leave gaps in the
  /// foam. The length counted for petting excludes movement outside the pet.
  void stroke(Offset from, Offset to) {
    if (_complete || (care != PetCare.wash && care != PetCare.pet)) return;
    if (!from.isFinite || !to.isFinite) return;
    final delta = to - from;
    if (delta.distance < .0001) return;
    final n = (delta.distance / .016).ceil().clamp(1, 160);
    final before = fraction;
    for (var i = 0; i < n; i++) {
      final point = from + delta * ((i + .5) / n);
      if (!CareGeometry.target.contains(point)) continue;
      if (care == PetCare.pet) {
        _strokes += delta.distance / n;
        if (_strokes >= _strokeGoal) break;
      } else {
        for (var cell = 0; cell < 36; cell++) {
          if ((CareGeometry.cell(cell) - point).distanceSquared <=
              .075 * .075) {
            _mark(cell);
          }
        }
        if (_cells.length >= _coverage) break;
      }
    }
    if (fraction != before) _changed();
  }

  void _mark(int cell) {
    if (!_cells.add(cell)) return;
    if (_drying) {
      _foam.remove(cell);
    } else {
      _foam.add(cell);
    }
  }

  bool drop(Offset p) {
    if (care != PetCare.feed || _complete || !CareGeometry.target.contains(p)) {
      return false;
    }
    step();
    return true;
  }

  /// Also used by the named screen-reader action and the held gesture.
  void step() {
    if (_complete) return;
    switch (care) {
      case PetCare.wash:
        final next = math.min(
          _coverage,
          ((count + 1) * _coverage / total).ceil(),
        );
        for (var i = 0; i < 36 && _cells.length < next; i++) {
          _mark(i);
        }
      case PetCare.pet:
        _strokes = _strokeGoal * (count + 1) / total;
      case PetCare.feed || PetCare.play:
        _pieces++;
    }
    _changed();
  }

  void _changed() {
    if (fraction >= 1 - 1e-8) {
      if (care == PetCare.wash && !_drying) {
        _drying = true;
        // Finish lathering the whole coat so every towel pass clears foam.
        _foam.addAll(Iterable<int>.generate(36));
        _cells.clear();
      } else {
        _complete = true;
        _foam.clear();
      }
    }
    notifyListeners();
  }

  void finishNow() {
    if (_complete) return;
    _complete = true;
    _foam.clear();
    notifyListeners();
  }

  /// Freeze both values on first submission. Retrying an uncertain write
  /// must refer to the same event, even after an unrelated partner update.
  late final int at = DateTime.now().millisecondsSinceEpoch;
  late final String operation = _newOperation();
  static String _newOperation() {
    final random = math.Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
