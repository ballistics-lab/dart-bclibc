// Calculator / AsyncCalculator over the v3 engines: the operations, the range error, the zero with a cant.
//
//   dart test test/calculator_test.dart
@TestOn('vm')
library;

import 'dart:math';

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

Shot makeShot({
  double cantDeg = 0,
  double lookDeg = 0,
  double? zeroDeg,
  Atmo? atmo,
}) => Shot(
  weapon: Weapon(
    sightHeight: Distance.inch(2),
    twist: Distance.inch(11),
    zeroElevation: Angular.degree(zeroDeg ?? 0.0),
  ),
  ammo: Ammo(
    dm: DragModel(
      bc: 0.25,
      dragTable: tableG7,
      weight: Weight.grain(175),
      diameter: Distance.inch(0.308),
      length: Distance.inch(1.24),
    ),
    mv: Velocity.mps(800),
  ),
  atmo: atmo ?? Atmo.icao(),
  lookAngle: Angular.degree(lookDeg),
  cantAngle: Angular.degree(cantDeg),
);

double deg(Angular a) => a.in_(Unit.degree);

void main() {
  late Calculator calc;
  setUpAll(() => calc = Calculator());
  tearDownAll(() => calc.dispose());

  group('operations', () {
    test('zero angle, zero point and the Ridder variants agree', () {
      final shot = makeShot();
      final d = Distance.meter(300);
      final za = calc.zeroAngle(shot, d);
      final (zpa, zp) = calc.zeroPoint(shot, d);
      final fz = calc.findZeroAngle(shot, d);
      final (fpa, fp) = calc.findZeroPoint(shot, d);
      expect(zpa.in_(Unit.radian), closeTo(za.in_(Unit.radian), 1e-9));
      expect(fz.in_(Unit.radian), closeTo(za.in_(Unit.radian), 1e-7));
      expect(fpa.in_(Unit.radian), closeTo(za.in_(Unit.radian), 1e-7));
      expect(zp.distance.in_(Unit.meter), closeTo(300, 0.01));
      expect(fp.distance.in_(Unit.meter), closeTo(300, 0.01));
    });

    test('the lofted arc is steeper than the low one', () {
      final shot = makeShot(
        atmo: Vacuum(),
      ); // a vacuum shot has a high arc to a near target
      final d = Distance.meter(500);
      final low = calc.findZeroAngle(shot, d);
      final high = calc.findZeroAngle(shot, d, lofted: true);
      expect(deg(high), greaterThan(deg(low)));
      expect(deg(high), greaterThan(45));
    });

    test('apex, maximum range (0..90 by default) and integrateRawAt', () {
      final shot = makeShot();
      final apex = calc.findApex(shot..relativeAngle = Angular.degree(2));
      expect(apex.flag & 16, 16);
      final (range, angle) = calc.findMaxRange(shot);
      expect(range.in_(Unit.meter), greaterThan(4000));
      expect(deg(angle), inInclusiveRange(25, 50));
      final (raw, row) = calc.integrateRawAt(
        shot,
        BcBaseTrajInterpKey.posX,
        1000,
      );
      expect(raw.px, closeTo(1000, 1e-6));
      expect(row.distance.in_(Unit.foot), closeTo(1000, 1e-6));
      expect(
        () => calc.integrateRawAt(shot, BcBaseTrajInterpKey.posX, 1e9),
        throwsA(
          isA<BcException>().having(
            (e) => e.kind,
            'kind',
            BcErrorKind.interception,
          ),
        ),
      );
    });
  });

  group('a flight that stops short', () {
    test(
      'is a TrajectoryRangeException with the rows, unless asked not to',
      () {
        final slow = Calculator(
          config: defaultConfig.copyWith(minimumVelocity: 2000),
        );
        addTearDown(slow.dispose);
        final shot = makeShot(zeroDeg: 0.1);
        expect(
          () => slow.fire(
            shot: shot,
            trajectoryRange: Distance.meter(2000),
            trajectoryStep: Distance.meter(100),
          ),
          throwsA(
            isA<TrajectoryRangeException>()
                .having(
                  (e) => e.reason,
                  'reason',
                  BcTerminationReason.minimumVelocityReached,
                )
                .having((e) => e.records, 'records', isNotEmpty),
          ),
        );
        final hit = slow.fire(
          shot: shot,
          trajectoryRange: Distance.meter(2000),
          trajectoryStep: Distance.meter(100),
          raiseRangeError: false,
        );
        expect(
          hit.terminationReason,
          BcTerminationReason.minimumVelocityReached,
        );
        expect(hit.error, isA<TrajectoryRangeException>());
        expect(hit.trajectory, isNotEmpty);
      },
    );

    test('the async calculator throws it across the isolate', () async {
      final shot = makeShot(zeroDeg: 0.1);
      await expectLater(
        AsyncCalculator(
          config: defaultConfig.copyWith(minimumVelocity: 2000),
        ).fire(shot: shot, trajectoryRange: Distance.meter(2000)),
        throwsA(isA<TrajectoryRangeException>()),
      );
    });

    test('the async calculator has every operation', () async {
      final shot = makeShot();
      final a = AsyncCalculator();
      final d = Distance.meter(300);
      expect(
        (await a.zeroAngle(shot, d)).in_(Unit.radian),
        closeTo(calc.zeroAngle(shot, d).in_(Unit.radian), 1e-12),
      );
      expect(
        (await a.findMaxRange(shot)).$1.in_(Unit.meter),
        greaterThan(4000),
      );
      expect(
        (await a.findApex(shot..relativeAngle = Angular.degree(2))).flag & 16,
        16,
      );
      final (_, row) = await a.zeroPoint(shot, d);
      expect(row.distance.in_(Unit.meter), closeTo(300, 0.01));
    });
  });

  group('zero with a cant (the exact sight-plane model)', () {
    test(
      'setWeaponZero stores the pitch: the shot then fires the solved elevation',
      () {
        final shot = makeShot(cantDeg: 30, lookDeg: 20);
        final d = Distance.meter(300);
        final total = calc.zeroAngle(shot, d).in_(Unit.radian);
        final pitch = calc.setWeaponZero(shot, d);
        expect(
          shot.weapon.zeroElevation.in_(Unit.radian),
          pitch.in_(Unit.radian),
        );
        expect(shot.relativeAngle.in_(Unit.radian), 0.0); // left as it was
        // the barrel elevation of the zeroed shot is what the solver found (the zero is stable)
        expect(shot.barrelElevation.in_(Unit.radian), closeTo(total, 1e-9));
        // the pitch differs from the solved elevation minus the look angle: the old model's answer
        final old = total - shot.lookAngle.in_(Unit.radian);
        expect((pitch.in_(Unit.radian) - old).abs(), greaterThan(1e-5));
      },
    );

    test('aimingSolutionForTarget returns the hold as Python aim does', () {
      final shot = makeShot(cantDeg: 10, lookDeg: 5, zeroDeg: 0.05);
      final (hold, windage, point) = calc.aimingSolutionForTarget(
        shot,
        Distance.meter(400),
      );
      shot.relativeAngle = hold;
      final fired = calc.zeroAngle(shot, Distance.meter(400));
      // firing the hold gives the solved elevation: zeroing again needs no more hold
      expect(
        shot.barrelElevation.in_(Unit.radian),
        closeTo(fired.in_(Unit.radian), 1e-7),
      );
      expect(point.slantDistance.in_(Unit.meter), closeTo(400, 0.01));
      expect(windage.in_(Unit.radian).isFinite, isTrue);
    });

    test('a cant of 90 degrees is refused before solving', () {
      final shot = makeShot(cantDeg: 90);
      expect(
        () => calc.setWeaponZero(shot, Distance.meter(100)),
        throwsArgumentError,
      );
      expect(
        () => calc.aimingSolutionForTarget(shot, Distance.meter(100)),
        throwsArgumentError,
      );
      expect(cos(pi / 2).abs(), lessThan(1e-9));
    });
  });
}
