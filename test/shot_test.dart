// Shot: the barrel direction in the canted sight plane, the Coriolis inputs, the winds, the Miller stability.
//
// The numbers of the cant geometry and of the stability coefficient are those of `Shot` / `ShotProps` of py_ballisticcalc
// (the spec, run from its `py-ballisticcalc` submodule: `Shot.barrel_elevation`, `barrel_azimuth`, `_pitch_for_elevation`,
// `ShotProps.stability_coefficient`), for the shots built below; they are not outputs of this package.
//
//   dart test test/shot_test.dart
@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

Shot makeShot({
  double lookDeg = 0,
  double cantDeg = 0,
  double zeroDeg = 0,
  double holdDeg = 0,
  double twistInch = 8,
  Atmo? atmo,
  List<Wind>? winds,
}) => Shot(
  weapon: Weapon(
    sightHeight: Distance.inch(1.5),
    twist: Distance.inch(twistInch),
    zeroElevation: Angular.degree(zeroDeg),
  ),
  ammo: Ammo(
    dm: DragModel(
      bc: 0.264,
      dragTable: tableG7,
      weight: Weight.grain(140),
      diameter: Distance.inch(0.264),
      length: Distance.inch(1.35),
    ),
    mv: Velocity.mps(820),
  ),
  atmo: atmo,
  lookAngle: Angular.degree(lookDeg),
  cantAngle: Angular.degree(cantDeg),
  relativeAngle: Angular.degree(holdDeg),
  winds: winds,
);

double rad(Angular a) => a.in_(Unit.radian);

void main() {
  group('the barrel direction (exact cant model of the spec)', () {
    // (look, cant, zero elevation, hold in degrees) -> (elevation, azimuth in radians) of `Shot.barrel_elevation`/`barrel_azimuth`
    final cases = [
      (0.0, 0.0, 0.0, 2.0, 0.03490658503988664, 0.0),
      (20.0, 30.0, 0.5, 1.5, 0.3792382196566706, 0.018785545472280063),
      (5.0, 10.0, 0.0, 0.25, 0.09156347151321809, 0.0007608680604458407),
      (-30.0, 45.0, 0.0, 3.0, -0.4861955174604726, 0.04186994073322392),
      (0.0, 30.0, 0.0, 2.0, 0.030228454102535718, 0.017458610716761136),
    ];
    for (final (look, cant, zero, hold, elevation, azimuth) in cases) {
      test('look $look, cant $cant, zero $zero, hold $hold', () {
        final shot = makeShot(
          lookDeg: look,
          cantDeg: cant,
          zeroDeg: zero,
          holdDeg: hold,
        );
        expect(rad(shot.barrelElevation), closeTo(elevation, 1e-12));
        expect(rad(shot.barrelAzimuth), closeTo(azimuth, 1e-12));
      });
    }

    test(
      'without a cant the elevation is the sum of the angles and the azimuth is zero',
      () {
        final shot = makeShot(lookDeg: 7, zeroDeg: 0.3, holdDeg: -1.1);
        expect(
          shot.barrelElevation.in_(Unit.degree),
          closeTo(7 + 0.3 - 1.1, 1e-12),
        );
        expect(rad(shot.barrelAzimuth), 0.0);
        expect(shot.slantAngle.in_(Unit.degree), closeTo(7, 1e-12));
      },
    );

    // (look, cant, zero, hold, the elevation set in degrees, the hold the spec stores for it, the pitch for 3 degrees)
    final inverse = [
      (0.0, 0.0, 0.0, 2.0, 0.12217304763960302, 0.05235987755982974),
      (20.0, 30.0, 0.5, 1.5, -0.26809066319708164, -0.3385408032644657),
      (5.0, 10.0, 0.0, 0.25, 0.03544698879072694, -0.03544362040229165),
      (-30.0, 45.0, 0.0, 3.0, 0.8394902437282301, 0.7509679823557631),
      (0.0, 30.0, 0.0, 2.0, 0.1411912361444081, 0.06046920129759137),
    ];
    for (final (look, cant, zero, hold, setHold, pitch3) in inverse) {
      test(
        'the inverse for look $look, cant $cant: the hold of 7 degrees, the pitch of 3',
        () {
          final shot = makeShot(
            lookDeg: look,
            cantDeg: cant,
            zeroDeg: zero,
            holdDeg: hold,
          );
          expect(
            rad(shot.pitchForElevation(Angular.degree(3))),
            closeTo(pitch3, 1e-12),
          );
          shot.barrelElevation = Angular.degree(7);
          expect(rad(shot.relativeAngle), closeTo(setHold, 1e-12));
          // the zero elevation is not touched, and the getter gives the elevation back
          expect(
            shot.weapon.zeroElevation.in_(Unit.degree),
            closeTo(zero, 1e-12),
          );
          expect(shot.barrelElevation.in_(Unit.degree), closeTo(7, 1e-9));
        },
      );
    }

    test(
      'an elevation the canted sight plane cannot reach is an ArgumentError (|elevation| <= asin(R))',
      () {
        // look 0, cant 80: R = cos(80 deg), so 10 degrees at most (the spec's ValueError names the same limit)
        final shot = makeShot(cantDeg: 80);
        expect(
          () => shot.pitchForElevation(Angular.degree(20)),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('20.0'),
                contains('not reachable'),
                matches(RegExp(r'\|elevation\| <= (9\.9999\d*|10\.0\d*) deg')),
              ),
            ),
          ),
        );
        expect(
          () => shot.barrelElevation = Angular.degree(20),
          throwsArgumentError,
        );
        expect(
          shot.relativeAngle.in_(Unit.radian),
          0.0,
        ); // not changed by the failed setter
        // 10 degrees is the limit (to the tolerance of the rule) and is reachable
        expect(
          rad(shot.pitchForElevation(Angular.degree(9.999))).isFinite,
          isTrue,
        );
        // the free function, with and without clamp: the nearest reachable pitch is the one of the limit
        final c = math.cos(80 * math.pi / 180),
            s = math.sin(80 * math.pi / 180);
        expect(
          () => pitchFromElevation(0, c, s, 20 * math.pi / 180),
          throwsArgumentError,
        );
        final clamped = pitchFromElevation(
          0,
          c,
          s,
          20 * math.pi / 180,
          clamp: true,
        );
        final negative = pitchFromElevation(
          0,
          c,
          s,
          -20 * math.pi / 180,
          clamp: true,
        );
        expect(
          clamped,
          closeTo(math.pi / 2, 1e-9),
        ); // sin E = R sin r: E at its maximum is r = 90 degrees
        expect(negative, closeTo(-math.pi / 2, 1e-9));
      },
    );

    test(
      'a vertical sight plane is the identity: exactDirection with no cant',
      () {
        final (e, a) = exactDirection(0.2, 1.0, 0.0, 0.05);
        expect(e, closeTo(0.25, 1e-15));
        expect(a, 0.0);
        expect(pitchFromElevation(0.2, 1.0, 0.0, 0.25), closeTo(0.05, 1e-15));
      },
    );

    test('checkCant refuses +-90 degrees only', () {
      for (final cant in [90.0, -90.0, 270.0]) {
        expect(
          () => makeShot(cantDeg: cant).checkCant(),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('cant of 90 degrees'),
            ),
          ),
          reason: '$cant',
        );
      }
      for (final cant in [0.0, 30.0, 89.0, 179.0]) {
        expect(
          () => makeShot(cantDeg: cant).checkCant(),
          returnsNormally,
          reason: '$cant',
        );
      }
    });
  });

  group('Coriolis inputs', () {
    test(
      'azimuth is in [0, 360), latitude in [-90, 90], null switches them off',
      () {
        final shot = makeShot();
        expect(shot.azimuthDeg, isNull);
        expect(shot.latitudeDeg, isNull);
        shot.azimuthDeg = 0;
        shot.azimuthDeg = 359.999;
        expect(shot.azimuthDeg, 359.999);
        expect(
          () => shot.azimuthDeg = 360,
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('[0, 360)'),
            ),
          ),
        );
        expect(() => shot.azimuthDeg = -0.001, throwsArgumentError);
        expect(shot.azimuthDeg, 359.999); // a refused value changes nothing
        shot.azimuthDeg = null;
        expect(shot.azimuthDeg, isNull);

        shot.latitudeDeg = -90;
        shot.latitudeDeg = 90;
        expect(shot.latitudeDeg, 90);
        expect(
          () => shot.latitudeDeg = 90.0001,
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('[-90, 90]'),
            ),
          ),
        );
        expect(() => shot.latitudeDeg = -90.0001, throwsArgumentError);
        expect(shot.latitudeDeg, 90);
        shot.latitudeDeg = null;
        expect(shot.latitudeDeg, isNull);
      },
    );

    test('the constructor applies the same ranges', () {
      Shot with_({double? az, double? lat}) => Shot(
        weapon: Weapon(),
        ammo: makeShot().ammo,
        azimuthDeg: az,
        latitudeDeg: lat,
      );
      expect(with_(az: 90, lat: 45).azimuthDeg, 90);
      expect(with_(az: 90, lat: 45).latitudeDeg, 45);
      expect(() => with_(az: 400), throwsArgumentError);
      expect(() => with_(lat: -100), throwsArgumentError);
    });
  });

  group('winds', () {
    Wind wind(double mps, double untilM) => Wind(
      velocity: Velocity.mps(mps),
      directionFrom: Angular.degree(90),
      untilDistance: Distance.meter(untilM),
    );

    test(
      'the winds of a shot are in the order of the distance they end at; the getter is a copy',
      () {
        final shot = makeShot(
          winds: [wind(3, 900), wind(1, 100), wind(2, 400)],
        );
        expect(shot.winds.map((w) => w.velocity.in_(Unit.mps)), [1, 2, 3]);
        shot.winds.clear(); // a copy: the shot keeps its winds
        expect(shot.winds.length, 3);
        shot.winds = [wind(5, 50)];
        expect(shot.winds.single.velocity.in_(Unit.mps), 5);
        shot.winds = null;
        expect(shot.winds, isEmpty);
      },
    );
  });

  group('Miller stability coefficient', () {
    test(
      'matches the spec: the rifle in its atmosphere, the pistol at ICAO',
      () {
        final rifle = makeShot(
          atmo: Atmo(
            altitude: Distance.meter(300),
            pressure: Pressure.hPa(980),
            temperature: Temperature.celsius(10),
            humidity: 40,
            powderTemperature: Temperature.celsius(10),
          ),
        );
        // ShotProps.stability_coefficient of py_ballisticcalc
        expect(
          rifle.calculateStabilityCoefficient(),
          closeTo(1.7950062684619483, 1e-9),
        );
        final pistol = Shot(
          weapon: Weapon(
            sightHeight: Distance.inch(1),
            twist: Distance.inch(16),
          ),
          ammo: Ammo(
            dm: DragModel(
              bc: 0.165,
              dragTable: tableG1,
              weight: Weight.grain(230),
              diameter: Distance.inch(0.451),
              length: Distance.inch(0.68),
            ),
            mv: Velocity.mps(250),
          ),
        );
        expect(
          pistol.calculateStabilityCoefficient(),
          closeTo(8.041669835874513, 1e-8),
        );
      },
    );

    test(
      'a missing twist, length, diameter, weight or pressure gives 0 (no stability is claimed); the hand of the twist does not matter',
      () {
        expect(makeShot(twistInch: 0).calculateStabilityCoefficient(), 0);
        expect(makeShot(atmo: Vacuum()).calculateStabilityCoefficient(), 0);
        final left = makeShot(twistInch: -8).calculateStabilityCoefficient();
        expect(
          left,
          closeTo(
            makeShot(twistInch: 8).calculateStabilityCoefficient(),
            1e-15,
          ),
        );
        expect(left, greaterThan(0));
        expect(
          calculateMillerStability(
            twistInch: 8,
            bulletLenInch: 0.0,
            bulletDiamInch: 0.3,
            bulletWghtGrains: 150.0,
            muzzleVelocityFps: 2800.0,
            tempF: 59.0,
            pressureInHg: 29.92,
          ),
          0,
        );
        expect(
          calculateMillerStability(
            twistInch: 8,
            bulletLenInch: 1.0,
            bulletDiamInch: 0.0,
            bulletWghtGrains: 150.0,
            muzzleVelocityFps: 2800.0,
            tempF: 59.0,
            pressureInHg: 29.92,
          ),
          0,
        );
        expect(
          calculateMillerStability(
            twistInch: 8,
            bulletLenInch: 1.0,
            bulletDiamInch: 0.3,
            bulletWghtGrains: 0.0,
            muzzleVelocityFps: 2800.0,
            tempF: 59.0,
            pressureInHg: 29.92,
          ),
          0,
        );
      },
    );

    test(
      'Miller\'s formula at its reference conditions: 2800 fps, 59 F, 29.92 inHg leave only the shape factor',
      () {
        // sd = 30 w / (t^2 d^3 l (1 + l^2)), t = twist / d, l = length / d; fv = 1 and ftp = 1 at the reference
        const w = 168.0, d = 0.308, len = 1.215, twist = 12.0;
        final t = twist / d, l = len / d;
        final sd = 30 * w / (t * t * d * d * d * l * (1 + l * l));
        expect(
          calculateMillerStability(
            twistInch: twist,
            bulletLenInch: len,
            bulletDiamInch: d,
            bulletWghtGrains: w,
            muzzleVelocityFps: 2800,
            tempF: 59,
            pressureInHg: 29.92,
          ),
          closeTo(sd, 1e-12),
        );
        // the velocity factor is the cube root of the speed ratio; a faster bullet is more stable, a colder day too
        final fast = calculateMillerStability(
          twistInch: twist,
          bulletLenInch: len,
          bulletDiamInch: d,
          bulletWghtGrains: w,
          muzzleVelocityFps: 2800 * 8,
          tempF: 59,
          pressureInHg: 29.92,
        );
        expect(fast, closeTo(2 * sd, 1e-12));
        final cold = calculateMillerStability(
          twistInch: twist,
          bulletLenInch: len,
          bulletDiamInch: d,
          bulletWghtGrains: w,
          muzzleVelocityFps: 2800,
          tempF: -460 + 259.5,
          pressureInHg: 29.92,
        );
        expect(cold, closeTo(sd * 0.5, 1e-12)); // (T + 460) / 519 = 0.5
      },
    );
  });
}
