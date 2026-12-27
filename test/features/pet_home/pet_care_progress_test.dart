import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/features/pet_home/pet_care_progress.dart';
import 'package:love_app/features/pet_home/pet_home_model.dart';

void main() {
  test(
    'two stages and partial strokes survive release; no foam is written to a home',
    () {
      final p = PetCareProgress(PetCare.wash);
      expect(p.canStart(CareGeometry.pet.center, 320), isTrue);
      expect(p.canStart(const Offset(.1, .1), 320), isFalse);
      p.stroke(const Offset(.29, .59), const Offset(.63, .59));
      expect(p.foam, isNotEmpty);
      expect(p.fraction, inExclusiveRange(0, 1));
      expect(p.complete, isFalse);
      for (final y in [.70, .80]) {
        p.stroke(Offset(.29, y), Offset(.63, y));
      }
      expect(p.drying, isTrue);
      expect(p.complete, isFalse);
      for (final y in [.60, .70, .80]) {
        p.stroke(Offset(.63, y), Offset(.29, y));
      }
      expect(p.complete, isTrue);
      expect(p.foam, isEmpty);
      expect(p.count, p.total);
    },
  );

  test('a never-moving sponge and movement far away do not add care', () {
    for (final care in [PetCare.wash, PetCare.pet]) {
      final p = PetCareProgress(care);
      for (var i = 0; i < 50; i++) {
        p.stroke(CareGeometry.pet.center, CareGeometry.pet.center);
        p.stroke(const Offset(.4, .1), const Offset(.9, .2));
      }
      expect(p.fraction, 0);
    }
  });

  test('petting counts the part inside the generous target only', () {
    final p = PetCareProgress(PetCare.pet);
    p.stroke(const Offset(-1, .7), const Offset(2, .7));
    expect(p.complete, isFalse);
    expect(p.fraction, closeTo(.5, .05));
    p.stroke(const Offset(.23, .7), const Offset(.71, .7));
    expect(p.complete, isTrue);
    expect(p.fraction, 1);
  });

  test('one berry or three pieces, no penalty on a missed drop', () {
    for (final treat in PetTreat.values) {
      final p = PetCareProgress(PetCare.feed, treat: treat);
      expect(p.canStart(CareGeometry.pet.center, 390), isFalse);
      expect(p.canStart(CareGeometry.bowl, 390), isTrue);
      expect(p.drop(const Offset(.1, .1)), isFalse);
      expect(p.count, 0);
      final total = treat == PetTreat.berry ? 1 : 3;
      for (var i = 0; i < total; i++) {
        expect(p.complete, isFalse);
        expect(p.drop(const Offset(.25, .55)), isTrue);
      }
      expect(p.count, total);
      expect(p.complete, isTrue);
      expect(p.drop(CareGeometry.pet.center), isFalse);
    }
  });

  test('all activities can be completed in discrete steps or immediately', () {
    for (final care in PetCare.values) {
      final p = PetCareProgress(care);
      final max = care == PetCare.wash ? 8 : p.total;
      for (var i = 0; i < max; i++) {
        expect(p.complete, isFalse);
        p.step();
      }
      expect(p.complete, isTrue, reason: care.name);
      final op = p.operation;
      expect(op, matches(RegExp(r'^[0-9a-f]{32}$')));
      p.step();
      p.finishNow();
      expect(p.operation, op);
      expect(p.count, p.total);
      final other = PetCareProgress(care)..finishNow();
      expect(other.complete, isTrue);
      expect(other.operation, isNot(op));
    }
  });
}
