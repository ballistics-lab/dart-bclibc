import 'package:test/test.dart';
import 'dart:math';

import 'package:bclibc/bclibc.dart';

void main() {
  group('Angular normalization', () {
    test('normalization (-pi, pi]', () {
      expect(Angular.degree(181).in_(Unit.degree), closeTo(-179, 1e-9));
      expect(Angular.degree(360).in_(Unit.degree), closeTo(0, 1e-9));
      expect(Angular.degree(-180).in_(Unit.degree), closeTo(180, 1e-9));
    });
  });

  group('Temperature (Non-linear & Delta logic)', () {
    test('Basic conversion', () {
      final c = Temperature.celsius(0);
      expect(c.in_(Unit.fahrenheit), 32.0);
      expect(c.in_(Unit.kelvin), 273.15);
    });
  });

  group('Error Handling', () {
    test('Unsupported unit throws', () {
      final d = Distance.meter(1);
      expect(() => d.in_(Unit.joule), throwsException);
    });
  });

  group('Utility methods', () {
    test('toDouble() returns value in current units', () {
      final p = Pressure.inHg(30);
      expect(p.toDouble(), 30.0);
    });
  });

  // The raw value of one unit, as py_ballisticcalc (master, unit.py) computes it: the factors are exact definitions, not
  // rounded decimals (the old ones were off by 3.7e-10 nautical mile, 3.9e-10 bar/hPa, 1.6e-7 psi, 1.5e-9 fps,
  // 9.2e-10 mph, 1.3e-9 knot, 3.0e-9 gram/kilogram/newton).
  group('factors equal the Python spec', () {
    test('raw value of 1 unit', () {
      expect(Distance.nauticalMile(1).raw, 72913.38582677166);
      expect(Pressure.bar(1).raw, 750.0616827041698);
      expect(Pressure.hPa(1).raw, 0.7500616827041697);
      expect(Pressure.psi(1).raw, 51.71493257150707);
      expect(Velocity.fps(1).raw, 0.3048);
      expect(Velocity.mph(1).raw, 0.44704);
      expect(Velocity.kt(1).raw, 0.5144444444444445);
      expect(Weight.gram(1).raw, 15.43235835294143);
      expect(Weight.kilogram(1).raw, 15432.35835294143);
      expect(Weight.newton(1).raw, 1573.6626016979735);
      expect(Energy.joule(1).raw, 0.7375621492772653);
    });
    test('round trip of the exact definitions', () {
      expect(Velocity.fps(100).in_(Unit.mps), 30.48);
      expect(Pressure.hPa(1013.25).in_(Unit.mmHg), closeTo(760.0, 1e-12));
    });
    test('gravity and density constants', () {
      expect(BallisticConstants.cGravityImperial, 9.80665 / 0.3048);
      expect(BallisticConstants.cGravityImperial, 32.17404855643044);
      expect(
        BallisticConstants.cDensityImperialToMetric,
        closeTo(16.018463373960138, 1e-12),
      );
    });
  });

  group('Angular normalisation of special values (as Python)', () {
    test('NaN and infinities are pi, minus zero is zero, -pi is pi', () {
      expect(Angular.radian(double.nan).raw, pi);
      expect(Angular.radian(double.infinity).raw, pi);
      expect(Angular.radian(double.negativeInfinity).raw, pi);
      expect(Angular.radian(-0.0).raw, 0.0);
      expect(Angular.radian(-0.0).raw.isNegative, isFalse);
      expect(Angular.radian(-pi).raw, pi);
      expect(Angular.radian(3 * pi).raw, pi);
      expect(Angular.radian(1e-300).raw, 0.0);
    });
  });

  group('exact cant model (Shot.barrelElevation)', () {
    Shot shot({double cantDeg = 0, double lookDeg = 0, double zeroDeg = 0.1}) =>
        Shot(
          weapon: Weapon(zeroElevation: Angular.degree(zeroDeg)),
          ammo: Ammo(
            dm: DragModel(bc: 0.25, dragTable: tableG7),
            mv: Velocity.mps(800),
          ),
          lookAngle: Angular.degree(lookDeg),
          cantAngle: Angular.degree(cantDeg),
        );
    test('no cant: look + zero + relative, azimuth 0', () {
      final s = shot(lookDeg: 10)..relativeAngle = Angular.degree(0.2);
      expect(s.barrelElevation.in_(Unit.degree), closeTo(10.3, 1e-12));
      expect(s.barrelAzimuth.in_(Unit.degree), 0.0);
    });
    test('30 deg cant, 20 deg look: the exact composition', () {
      final s = shot(cantDeg: 30, lookDeg: 20, zeroDeg: 2);
      final c = 30 * pi / 180, l = 20 * pi / 180, r = 2 * pi / 180;
      final x = cos(l) * cos(r) - sin(l) * sin(r) * cos(c);
      final y = sin(l) * cos(r) + cos(l) * sin(r) * cos(c);
      final z = sin(r) * sin(c);
      expect(
        s.barrelElevation.raw,
        closeTo(atan2(y, sqrt(x * x + z * z)), 1e-15),
      );
      expect(s.barrelAzimuth.raw, closeTo(atan2(z, x), 1e-15));
    });
    test('the setter is the inverse of the getter', () {
      final s = shot(cantDeg: 30, lookDeg: 20, zeroDeg: 2);
      final e = s.barrelElevation.raw;
      s.relativeAngle = Angular.degree(0.7);
      s.barrelElevation = Angular.radian(e);
      expect(s.relativeAngle.in_(Unit.degree), closeTo(0.0, 1e-9));
      expect(s.barrelElevation.raw, closeTo(e, 1e-12));
    });
    test('an unreachable elevation and a cant of 90 degrees are refused', () {
      final s = shot(cantDeg: 80);
      expect(() => s.barrelElevation = Angular.degree(45), throwsArgumentError);
      expect(() => shot(cantDeg: 90).checkCant(), throwsArgumentError);
    });
  });
}
