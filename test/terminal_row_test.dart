// The terminal row of a flight stopped on a limit (bclibc #67, #68).
//
// A shot that ends at the maximum-drop limit with a sight height of 0 (the line of sight at the muzzle height: the limit is the
// ZERO_DOWN crossing itself) leaves its rows as [start, event rows..., terminal row]. The last accepted step of an adaptive method
// ends AT the crossing, so the event row lies on the very instant of the terminal row; the terminal row (no event flag) used to be
// dropped (bclibc 6d62dbd) and `HitResult.samples` lost the end point of the flight. The shot is the one of bclibc
// `tests/test_terminal_row_after_event.cpp` (the 5.56 mm SS109 of the Python tests, 46.2771485569329 deg, range 5281.06 m).
//
//   dart test test/terminal_row_test.dart
@TestOn('vm')
library;

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

const eventBits = 3 | 4 | 16 | 32; // ZERO, MACH, APEX, MRT
const flagAll = 31;

Shot makeShot() => Shot(
  weapon: Weapon(sightHeight: Distance.inch(0), twist: Distance.inch(0)),
  ammo: Ammo(
    dm: DragModel(
      bc: 0.151,
      dragTable: tableG7,
      weight: Weight.grain(62),
      diameter: Distance.millimeter(5.56),
      length: Distance.millimeter(21),
    ),
    mv: Velocity.mps(900),
  ),
  atmo: Atmo(
    pressure: Pressure.hPa(1013.25),
    temperature: Temperature.celsius(15),
  ),
  relativeAngle: Angular.degree(46.2771485569329),
);

void main() {
  final config = defaultConfig.copyWith(
    minimumVelocity: 0,
    minimumAltitude: 0,
    maximumDrop: 0,
  );
  final range = Distance.meter(5281.061059442218);

  for (final method in BcIntegrationMethod.values) {
    final adaptive = method.index >= BcIntegrationMethod.rkck.index;
    group('${method.name}: a flight that ends on the maximum-drop limit', () {
      late Calculator calc;
      setUpAll(() => calc = Calculator(method: method, config: config));
      tearDownAll(() => calc.dispose());

      for (final (name, flags) in [
        ('ALL', flagAll),
        ('ZERO_DOWN', 2),
        ('RANGE', 8),
        ('NONE', 0),
      ]) {
        test('keeps its terminal row (flags $name)', () {
          final hit = calc.fire(
            shot: makeShot(),
            trajectoryRange: range,
            trajectoryStep: range,
            filterFlags: flags,
            raiseRangeError: false,
          );
          expect(hit.terminationReason, isNotNull);
          final rows = hit.records;
          expect(rows.length, greaterThanOrEqualTo(2));
          // the end point: a row without an event flag, last, at the time of the last record (no event row after it)
          final last = rows.last;
          expect(last.flag & eventBits, 0);
          for (var i = 1; i < rows.length; i++) {
            expect(rows[i].time, greaterThanOrEqualTo(rows[i - 1].time));
          }
          // the flight ends on the limit, within a step of the crossing (3246.7 .. 3247.4 m)
          expect(last.distance.in_(Unit.meter), closeTo(3247.0, 1.0));
          // a ZERO_DOWN request has exactly one such row, before or at the terminal row; the rest is start + terminal
          final zeroDown = rows.where((r) => (r.flag & 2) != 0).length;
          expect(zeroDown, (flags & 2) != 0 ? 1 : 0);
          if (flags != flagAll) {
            expect(rows.length, flags == 2 ? 3 : 2);
          }
          if (flags & 2 != 0) {
            final ev = rows.lastWhere((r) => (r.flag & 2) != 0);
            if (adaptive) {
              // the last accepted step ends at the crossing: the event row is at the instant of the terminal row
              expect(ev.time, closeTo(last.time, 1e-6));
            } else {
              expect(ev.time, lessThanOrEqualTo(last.time));
            }
          }
          // the samples (RANGE rows and rows without an event flag) end at the same point
          final samples = hit.samples;
          expect(samples, isNotEmpty);
          expect(samples.last.time, last.time);
          expect(
            samples.last.distance.in_(Unit.meter),
            closeTo(last.distance.in_(Unit.meter), 1e-9),
          );
        });
      }
    });
  }
}
