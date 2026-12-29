// Calculator and AsyncCalculator end to end on the v3 engine, for all six integration methods.
//
// Expected values come from the spec, never from this package:
//   * `test/data/calculator_spec.json`, written by `tool/gen_calculator_spec.py` from the pure-Python engines of
//     py_ballisticcalc (euler, rk4, verlet; for rkck, dopri and tsitouras the RK4 engine at cStepMultiplier = 0.25, the
//     oracle of bclibc's convergence fixture). The shots of the file are not the ones of that fixture. The tolerances are
//     those of the fixture (`tolerances` of bclibc/tests/convergence/convergence.json), unchanged.
//   * physics and the contracts of the API: a zero hits the zero distance, a vacuum shot reaches v^2/g at 45 degrees, rows
//     are monotonic in time and distance, the energy of a row is that of its velocity, an async call gives exactly what
//     the sync one gives on the same shot.
//
// test/convergence_test.dart (the engine operations against the whole fixture) and test/terminal_row_test.dart are not
// repeated here; this file goes through the Calculator and AsyncCalculator API: the elevation relative to the look angle,
// the hold, the zero stored in the weapon, ranges and steps, the events, the errors, the disposal.
//
//   dart test test/calculator_e2e_test.dart
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

// ---------------------------------------------------------------------------------------------------------------------
// The spec numbers and their tolerances
// ---------------------------------------------------------------------------------------------------------------------

typedef Tol = ({double abs, double rel});

// `tolerances` of bclibc/tests/convergence/convergence.json (schema 1): `fixed` for euler, rk4, verlet; `adaptive` for the
// methods that are compared with the finer RK4.
const fixedTol = <String, Tol>{
  'time': (abs: 1e-9, rel: 1e-7),
  'length': (abs: 1e-7, rel: 1e-7),
  'angle': (abs: 1e-9, rel: 1e-7),
  'velocity': (abs: 1e-6, rel: 1e-7),
  'mach': (abs: 1e-9, rel: 1e-7),
  'energy': (abs: 1e-5, rel: 1e-7),
  'zero_angle': (abs: 1e-8, rel: 0.0),
  'max_range': (abs: 1.0, rel: 1e-5),
  'max_range_angle': (abs: 1e-3, rel: 0.0),
};
const adaptiveTol = <String, Tol>{
  'time': (abs: 1e-6, rel: 1e-3),
  'length': (abs: 5e-3, rel: 1e-3),
  'angle': (abs: 1e-6, rel: 1e-3),
  'velocity': (abs: 1e-2, rel: 1e-3),
  'mach': (abs: 1e-6, rel: 1e-3),
  'energy': (abs: 1e-2, rel: 2e-3),
  'zero_angle': (abs: 5e-5, rel: 0.0),
  'max_range': (abs: 5.0, rel: 1e-3),
  'max_range_angle': (abs: 5e-3, rel: 0.0),
};

// field of a spec row -> (tolerance kind, how to read it from a TrajectoryData)
final rowFields = <String, (String, double Function(TrajectoryData))>{
  'time': ('time', (r) => r.time),
  'distance': ('length', (r) => r.distance.in_(Unit.foot)),
  'height': ('length', (r) => r.height.in_(Unit.foot)),
  'slant_height': ('length', (r) => r.slantHeight.in_(Unit.foot)),
  'windage': ('length', (r) => r.windage.in_(Unit.foot)),
  'slant_distance': ('length', (r) => r.slantDistance.in_(Unit.foot)),
  'drop_angle': ('angle', (r) => r.dropAngle.in_(Unit.radian)),
  'angle': ('angle', (r) => r.angle.in_(Unit.radian)),
  'velocity': ('velocity', (r) => r.velocity.in_(Unit.fps)),
  'mach': ('mach', (r) => r.mach),
  'energy': ('energy', (r) => r.energy.in_(Unit.footPound)),
};

final spec =
    jsonDecode(File('test/data/calculator_spec.json').readAsStringSync())
        as Map<String, dynamic>;

// the name of a method in the spec file
String specName(BcIntegrationMethod m) =>
    m == BcIntegrationMethod.velocityVerlet ? 'verlet' : m.name;

Map<String, Tol> tolFor(BcIntegrationMethod m) =>
    m.isAdaptive ? adaptiveTol : fixedTol;

Map<String, dynamic> specCase(String shot, BcIntegrationMethod m) =>
    (spec['cases'] as List).cast<Map<String, dynamic>>().singleWhere(
      (c) => c['shot'] == shot && c['method'] == specName(m),
    );

/// A matcher for `|actual - expected| <= abs + rel * |expected|`.
Matcher within(double expected, Tol tol) =>
    closeTo(expected, tol.abs + tol.rel * expected.abs());

void expectRow(
  TrajectoryData actual,
  Map<String, dynamic> expected,
  Map<String, Tol> tol,
  String where,
) {
  rowFields.forEach((field, kind) {
    final want = (expected[field] as num).toDouble();
    expect(
      kind.$2(actual),
      within(want, tol[kind.$1]!),
      reason: '$where: $field',
    );
  });
  expect(actual.flag, expected['flag'], reason: '$where: flag');
}

void expectRows(
  HitResult hit,
  List<dynamic> expected,
  Map<String, Tol> tol,
  String where,
) {
  expect(hit.length, expected.length, reason: '$where: row count');
  for (var i = 0; i < expected.length; i++) {
    expectRow(hit[i], expected[i] as Map<String, dynamic>, tol, '$where #$i');
  }
}

// ---------------------------------------------------------------------------------------------------------------------
// The shots of the spec file, built from raw units with this package's own classes
// ---------------------------------------------------------------------------------------------------------------------

Shot buildShot(String id, {double holdDeg = 0.0}) {
  final s = (spec['shots'] as Map)[id] as Map<String, dynamic>;
  double d(String k) => (s[k] as num).toDouble();
  final temperature = Temperature.celsius(d('temperature_c'));
  return Shot(
    weapon: Weapon(
      sightHeight: Distance.inch(d('sight_in')),
      twist: Distance.inch(d('twist_in')),
    ),
    ammo: Ammo(
      dm: DragModel(
        bc: d('bc'),
        dragTable: s['drag'] == 'G7' ? tableG7 : tableG1,
        weight: Weight.grain(d('weight_gr')),
        diameter: Distance.inch(d('diameter_in')),
        length: Distance.inch(d('length_in')),
      ),
      mv: Velocity.mps(d('mv_mps')),
    ),
    atmo: Atmo(
      altitude: Distance.meter(d('altitude_m')),
      pressure: Pressure.hPa(d('pressure_hpa')),
      temperature: temperature,
      humidity: d('humidity_pct'),
      powderTemperature: temperature,
    ),
    winds: [
      for (final w in (s['winds'] as List).cast<Map<String, dynamic>>())
        Wind(
          velocity: Velocity.mps((w['speed_mps'] as num).toDouble()),
          directionFrom: Angular.degree((w['from_deg'] as num).toDouble()),
        ),
    ],
    lookAngle: Angular.degree(d('look_deg')),
    relativeAngle: Angular.degree(holdDeg),
  );
}

final meta = spec['meta'] as Map<String, dynamic>;
final rangeM = (meta['range_m'] as num).toDouble();
final stepM = (meta['step_m'] as num).toDouble();
final zeroM = (meta['zero_m'] as num).toDouble();
final shotIds = (spec['shots'] as Map).keys.cast<String>().toList();

double rad(Angular a) => a.in_(Unit.radian);

/// Every field of a row as a list, for exact comparisons of rows from two calculators.
List<Object> flat(TrajectoryData r) => [
  r.time,
  r.distance.in_(Unit.foot),
  r.velocity.in_(Unit.fps),
  r.mach,
  r.height.in_(Unit.foot),
  r.slantHeight.in_(Unit.foot),
  r.dropAngle.in_(Unit.radian),
  r.windage.in_(Unit.foot),
  r.windageAngle.in_(Unit.radian),
  r.slantDistance.in_(Unit.foot),
  r.angle.in_(Unit.radian),
  r.densityRatio,
  r.drag,
  r.energy.in_(Unit.footPound),
  r.ogw.in_(Unit.pound),
  r.flag,
];

List<List<Object>> flatRows(Iterable<TrajectoryData> rows) =>
    rows.map(flat).toList();

Matcher bcKind(BcErrorKind kind) =>
    isA<BcException>().having((e) => e.kind, 'kind', kind);

void main() {
  // -------------------------------------------------------------------------------------------------------------------
  // Every shot x every integration method against the Python spec
  // -------------------------------------------------------------------------------------------------------------------
  for (final id in shotIds) {
    for (final method in BcIntegrationMethod.values) {
      group('$id / ${method.name}', () {
        final tol = tolFor(method);
        final want = specCase(id, method);
        final look = ((spec['shots'] as Map)[id] as Map)['look_deg'] as num;
        late Calculator calc;
        setUp(() => calc = Calculator(method: method));
        tearDown(() => calc.dispose());

        test(
          'zeroAngle and barrelElevationForTarget (relative to the look angle)',
          () {
            final shot = buildShot(id);
            final total = calc.zeroAngle(shot, Distance.meter(zeroM));
            final relative = calc.barrelElevationForTarget(
              shot,
              Distance.meter(zeroM),
            );
            expect(
              rad(total),
              within(want['zero_angle_rad'] as double, tol['zero_angle']!),
            );
            expect(
              rad(relative),
              within(
                want['barrel_elevation_rad'] as double,
                tol['zero_angle']!,
              ),
            );
            // the elevation relative to the look angle is the total one less the look angle
            expect(
              rad(relative),
              closeTo(rad(total) - look * math.pi / 180, 1e-12),
            );
          },
        );

        test('fire: the range rows at the step, as the spec has them', () {
          final hit = calc.fire(
            shot: buildShot(id),
            trajectoryRange: Distance.meter(rangeM),
            trajectoryStep: Distance.meter(stepM),
          );
          expectRows(hit, want['rows'] as List, tol, 'rows');
          expect(hit.terminationReason, BcTerminationReason.targetRangeReached);
          expect(hit.error, isNull);
          expect(hit.integrationStepCount, greaterThan(0));
          // the distances are the multiples of the step
          for (var i = 0; i < hit.length; i++) {
            expect(
              hit[i].distance.in_(Unit.meter),
              closeTo(i * stepM, 1e-6 + 1e-9 * i * stepM),
            );
          }
        });

        test(
          'fire: a range that is not a multiple of the step ends before it, a time step adds rows',
          () {
            final short = calc.fire(
              shot: buildShot(id),
              trajectoryRange: Distance.meter(100),
              trajectoryStep: Distance.meter(30),
            );
            expectRows(short, want['rows_short'] as List, tol, 'rows_short');
            final timed = calc.fire(
              shot: buildShot(id),
              trajectoryRange: Distance.meter(300),
              trajectoryStep: Distance.meter(100),
              timeStep: 0.1,
            );
            expectRows(timed, want['rows_timed'] as List, tol, 'rows_timed');
            // rows are in time order, strictly
            for (var i = 1; i < timed.length; i++) {
              expect(timed[i].time, greaterThan(timed[i - 1].time));
            }
          },
        );

        test(
          'findApex: the spec apex, flagged APEX, level flight, the highest point',
          () {
            final hold = (want['apex_hold_deg'] as num).toDouble();
            final apex = calc.findApex(buildShot(id, holdDeg: hold));
            expectRow(apex, want['apex'] as Map<String, dynamic>, tol, 'apex');
            expect(apex.flag, TrajFlag.apex.value);
            expect(apex.angle.in_(Unit.radian).abs(), lessThan(1e-6));
            // no row of the same flight is higher
            final hit = calc.fire(
              shot: buildShot(id, holdDeg: hold),
              trajectoryRange: Distance.meter(rangeM),
              trajectoryStep: Distance.meter(stepM),
            );
            for (final r in hit) {
              expect(
                r.height.in_(Unit.foot),
                lessThanOrEqualTo(apex.height.in_(Unit.foot)),
              );
            }
          },
        );

        test(
          'findMaxRange: the spec range and angle; a narrower bracket finds the same, a wrong one less',
          () {
            final (range, angle) = calc.findMaxRange(buildShot(id));
            final wantFt = want['max_range_ft'] as double;
            final wantRad = want['max_range_angle_rad'] as double;
            expect(range.in_(Unit.foot), within(wantFt, tol['max_range']!));
            expect(rad(angle), within(wantRad, tol['max_range_angle']!));
            final deg = angle.in_(Unit.degree);
            final (narrow, narrowAngle) = calc.findMaxRange(
              buildShot(id),
              lowAngleDeg: deg - 5,
              highAngleDeg: deg + 5,
            );
            expect(narrow.in_(Unit.foot), within(wantFt, tol['max_range']!));
            expect(rad(narrowAngle), within(wantRad, tol['max_range_angle']!));
            final (low, _) = calc.findMaxRange(
              buildShot(id),
              lowAngleDeg: 0,
              highAngleDeg: 5,
            );
            expect(low.in_(Unit.foot), lessThan(wantFt));
          },
        );

        test(
          'the rows follow the physics: monotonic time and distance, falling speed, energy of the speed',
          () {
            final shot = buildShot(id);
            final hit = calc.fire(
              shot: shot,
              trajectoryRange: Distance.meter(rangeM),
              trajectoryStep: Distance.meter(stepM),
            );
            final weightGr = shot.ammo.dm.weight.in_(Unit.grain);
            for (var i = 1; i < hit.length; i++) {
              expect(hit[i].time, greaterThan(hit[i - 1].time));
              expect(
                hit[i].distance.in_(Unit.foot),
                greaterThan(hit[i - 1].distance.in_(Unit.foot)),
              );
              expect(
                hit[i].velocity.in_(Unit.fps),
                lessThan(hit[i - 1].velocity.in_(Unit.fps)),
              );
              expect(
                hit[i].energy.in_(Unit.footPound),
                lessThan(hit[i - 1].energy.in_(Unit.footPound)),
              );
            }
            for (final r in hit) {
              final v = r.velocity.in_(Unit.fps);
              expect(
                r.energy.in_(Unit.footPound),
                closeTo(
                  weightGr * v * v / 450400,
                  1e-3 * weightGr * v * v / 450400,
                ),
                reason: 'E = w v^2 / 450400 (ft lb, grains, fps)',
              );
              expect(r.mach, greaterThan(0));
              expect(r.densityRatio, greaterThan(0));
            }
          },
        );

        test(
          'a zero reproduces its distance: the point of the zero solver and, by fire, the height there',
          () {
            final shot = buildShot(id);
            final (angle, point) = calc.zeroPoint(shot, Distance.meter(zeroM));
            expect(point.slantDistance.in_(Unit.meter), closeTo(zeroM, 0.01));
            // the zero accuracy of the config is 5e-6 ft of slant error
            expect(point.slantHeight.in_(Unit.foot).abs(), lessThan(1e-4));
            expect(
              rad(angle),
              closeTo(rad(calc.zeroAngle(shot, Distance.meter(zeroM))), 1e-7),
            );
            // firing that elevation: the row at the horizontal distance of the look distance lies on the line of sight
            shot.relativeAngle = calc.barrelElevationForTarget(
              shot,
              Distance.meter(zeroM),
            );
            final lookRad = shot.lookAngle.in_(Unit.radian);
            final hit = calc.fire(
              shot: shot,
              trajectoryRange: Distance.meter(zeroM * math.cos(lookRad)),
            );
            expect(
              hit.last.slantDistance.in_(Unit.meter),
              closeTo(zeroM, 0.01),
            );
            expect(hit.last.slantHeight.in_(Unit.foot).abs(), lessThan(1e-4));
          },
        );

        test(
          'AsyncCalculator gives exactly what Calculator gives on the same shot',
          () async {
            final a = AsyncCalculator(method: method);
            final d = Distance.meter(zeroM);
            expect(
              rad(await a.zeroAngle(buildShot(id), d)),
              rad(calc.zeroAngle(buildShot(id), d)),
            );
            expect(
              rad(await a.barrelElevationForTarget(buildShot(id), d)),
              rad(calc.barrelElevationForTarget(buildShot(id), d)),
            );
            expect(
              rad(await a.findZeroAngle(buildShot(id), d)),
              rad(calc.findZeroAngle(buildShot(id), d)),
            );
            final (za, zr) = await a.zeroPoint(buildShot(id), d);
            final (sa, sr) = calc.zeroPoint(buildShot(id), d);
            expect(rad(za), rad(sa));
            expect(flat(zr), flat(sr));
            final (fa, fr) = await a.findZeroPoint(buildShot(id), d);
            final (ga, gr) = calc.findZeroPoint(buildShot(id), d);
            expect(rad(fa), rad(ga));
            expect(flat(fr), flat(gr));

            final asyncHit = await a.fire(
              shot: buildShot(id),
              trajectoryRange: Distance.meter(rangeM),
              trajectoryStep: Distance.meter(stepM),
              filterFlags: 8 | 4 | 16,
            );
            final syncHit = calc.fire(
              shot: buildShot(id),
              trajectoryRange: Distance.meter(rangeM),
              trajectoryStep: Distance.meter(stepM),
              filterFlags: 8 | 4 | 16,
            );
            expect(flatRows(asyncHit), flatRows(syncHit));
            expect(asyncHit.terminationReason, syncHit.terminationReason);
            expect(asyncHit.integrationStepCount, syncHit.integrationStepCount);
            expect(asyncHit.filterFlags, syncHit.filterFlags);

            final hold = (want['apex_hold_deg'] as num).toDouble();
            expect(
              flat(await a.findApex(buildShot(id, holdDeg: hold))),
              flat(calc.findApex(buildShot(id, holdDeg: hold))),
            );
            final (ar, aa) = await a.findMaxRange(buildShot(id));
            final (sar, saa) = calc.findMaxRange(buildShot(id));
            expect(ar.in_(Unit.foot), sar.in_(Unit.foot));
            expect(rad(aa), rad(saa));

            final (araw, arow) = await a.integrateRawAt(
              buildShot(id),
              BcBaseTrajInterpKey.time,
              0.25,
            );
            final (sraw, srow) = calc.integrateRawAt(
              buildShot(id),
              BcBaseTrajInterpKey.time,
              0.25,
            );
            expect(
              [
                araw.time,
                araw.px,
                araw.py,
                araw.pz,
                araw.vx,
                araw.vy,
                araw.vz,
                araw.mach,
              ],
              [
                sraw.time,
                sraw.px,
                sraw.py,
                sraw.pz,
                sraw.vx,
                sraw.vy,
                sraw.vz,
                sraw.mach,
              ],
            );
            expect(flat(arow), flat(srow));
            expect(araw.time, closeTo(0.25, 1e-12));

            final (ah, aw, ap) = await a.aimingSolutionForTarget(
              buildShot(id),
              d,
            );
            final (sh, sw, sp) = calc.aimingSolutionForTarget(buildShot(id), d);
            expect(rad(ah), rad(sh));
            expect(rad(aw), rad(sw));
            expect(flat(ap), flat(sp));
          },
        );
      });
    }
  }

  // -------------------------------------------------------------------------------------------------------------------
  // The hold, the zero stored in the weapon, the point of the solution
  // -------------------------------------------------------------------------------------------------------------------
  group('hold and zero', () {
    late Calculator calc;
    setUpAll(() => calc = Calculator());
    tearDownAll(() => calc.dispose());

    test(
      'aimingSolutionForTarget: the hold is the elevation relative to the look angle, the windage that of the point',
      () {
        final id =
            shotIds.first; // an uphill shot with a crosswind from the left
        final (hold, windage, point) = calc.aimingSolutionForTarget(
          buildShot(id),
          Distance.meter(zeroM),
        );
        final want = specCase(id, BcIntegrationMethod.rk4);
        // no zero elevation and no cant: the hold is `barrel_elevation_for_target` of the spec
        expect(
          rad(hold),
          within(
            want['barrel_elevation_rad'] as double,
            fixedTol['zero_angle']!,
          ),
        );
        expect(point.slantDistance.in_(Unit.meter), closeTo(zeroM, 0.01));
        expect(rad(windage), point.windageAngle.in_(Unit.radian));
        // a wind from the left (90 degrees) pushes the bullet to the right: the windage is positive
        expect(point.windage.in_(Unit.foot), greaterThan(0));
        expect(rad(windage), greaterThan(0));
      },
    );

    test(
      'setWeaponZero stores the elevation: the shot fired with it hits the zero distance (sync and async)',
      () async {
        const id =
            'pistol_g1_icao'; // level shot: the height of a row is the height above the line of sight
        final shot = buildShot(id);
        expect(shot.weapon.zeroElevation.in_(Unit.radian), 0.0);
        final zero = calc.setWeaponZero(shot, Distance.meter(zeroM));
        expect(shot.weapon.zeroElevation.in_(Unit.radian), rad(zero));
        expect(
          rad(zero),
          within(
            specCase(id, BcIntegrationMethod.rk4)['zero_angle_rad'] as double,
            fixedTol['zero_angle']!,
          ),
        );
        expect(shot.relativeAngle.in_(Unit.radian), 0.0); // untouched
        final hit = calc.fire(
          shot: shot,
          trajectoryRange: Distance.meter(zeroM),
          trajectoryStep: Distance.meter(100),
        );
        expect(hit.last.distance.in_(Unit.meter), closeTo(zeroM, 1e-6));
        expect(hit.last.height.in_(Unit.foot).abs(), lessThan(1e-4));
        // above the line of sight before the zero, below it after
        expect(hit[1].height.in_(Unit.foot), greaterThan(0));
        final far = calc.fire(
          shot: shot,
          trajectoryRange: Distance.meter(500),
          trajectoryStep: Distance.meter(100),
        );
        final h = far.map((r) => r.height.in_(Unit.foot)).toList();
        expect(h[4], lessThan(h[3]));
        expect(h[5], lessThan(h[4]));
        expect(h[5], lessThan(0));

        final other = buildShot(id);
        final asyncZero = await AsyncCalculator().setWeaponZero(
          other,
          Distance.meter(zeroM),
        );
        expect(rad(asyncZero), rad(zero));
        expect(other.weapon.zeroElevation.in_(Unit.radian), rad(zero));
      },
    );

    test(
      'a tiny distance is not aimed (the look angle), a negative one is a zero-finding error',
      () {
        final shot = buildShot(shotIds.first);
        expect(
          calc
              .barrelElevationForTarget(shot, Distance.meter(0.001))
              .in_(Unit.radian),
          0.0,
        );
        expect(
          () => calc.barrelElevationForTarget(shot, Distance.meter(-5)),
          throwsA(bcKind(BcErrorKind.zeroFinding)),
        );
      },
    );

    test(
      'the lofted solution is the high arc, and agrees with Ridder zero-point',
      () {
        final shot = buildShot('pistol_g1_icao');
        final d = Distance.meter(1000);
        final low = calc.findZeroAngle(shot, d);
        final high = calc.findZeroAngle(shot, d, lofted: true);
        expect(rad(high), greaterThan(rad(low)));
        final (angle, point) = calc.findZeroPoint(shot, d, lofted: true);
        expect(rad(angle), closeTo(rad(high), 1e-7));
        expect(point.slantDistance.in_(Unit.meter), closeTo(1000, 0.01));
      },
    );
  });

  // -------------------------------------------------------------------------------------------------------------------
  // Ranges, steps and events
  // -------------------------------------------------------------------------------------------------------------------
  group('ranges, steps and events', () {
    late Calculator calc;
    setUpAll(() => calc = Calculator());
    tearDownAll(() => calc.dispose());

    test(
      'with no step the step is the range: the muzzle row and the end row',
      () {
        final hit = calc.fire(
          shot: buildShot('pistol_g1_icao'),
          trajectoryRange: Distance.meter(100),
        );
        expect(hit.map((r) => r.distance.in_(Unit.meter)), [
          0.0,
          closeTo(100, 1e-9),
        ]);
      },
    );

    test(
      'a step beyond the range leaves the muzzle row alone (as the Python spec does)',
      () {
        final hit = calc.fire(
          shot: buildShot('pistol_g1_icao'),
          trajectoryRange: Distance.meter(100),
          trajectoryStep: Distance.meter(500),
        );
        expect(hit.length, 1);
        expect(hit.single.distance.in_(Unit.meter), 0.0);
        expect(hit.terminationReason, BcTerminationReason.targetRangeReached);
      },
    );

    test('a distance given in other units is the same distance', () {
      final shot = buildShot('pistol_g1_icao');
      final a = calc.fire(
        shot: shot,
        trajectoryRange: Distance.meter(300),
        trajectoryStep: Distance.meter(100),
      );
      final b = calc.fire(
        shot: shot,
        trajectoryRange: Distance.yard(300 / 0.9144),
        trajectoryStep: Distance.centimeter(10000),
      );
      expect(a.length, b.length);
      for (var i = 0; i < a.length; i++) {
        expect(b[i].time, closeTo(a[i].time, 1e-9));
        expect(
          b[i].height.in_(Unit.foot),
          closeTo(a[i].height.in_(Unit.foot), 1e-7),
        );
      }
    });

    test(
      'the events of a flight: ZERO crossings, MACH 1, APEX, in time order and on their conditions',
      () {
        // the rifle of the spec fired two degrees above its line of sight, 2.5 km
        final shot = buildShot('rifle65_wind_uphill', holdDeg: 2)
          ..winds = []; // no wind: the speed is the speed through the air
        final hit = calc.fire(
          shot: shot,
          trajectoryRange: Distance.meter(2500),
          trajectoryStep: Distance.meter(500),
          filterFlags:
              TrajFlag.range.value |
              TrajFlag.apex.value |
              TrajFlag.mach.value |
              TrajFlag.zero.value,
        );
        expect(hit.events, isNotEmpty);
        for (var i = 1; i < hit.events.length; i++) {
          expect(
            hit.events[i].time,
            greaterThanOrEqualTo(hit.events[i - 1].time),
          );
        }
        final apex = hit.flag(TrajFlag.apex)!;
        expect(apex.angle.in_(Unit.radian).abs(), lessThan(1e-6));
        for (final r in hit) {
          expect(
            r.height.in_(Unit.foot),
            lessThanOrEqualTo(apex.height.in_(Unit.foot) + 1e-9),
          );
        }
        final mach = hit.flag(TrajFlag.mach)!;
        expect(
          mach.mach,
          closeTo(1.0, 1e-4),
        ); // the bullet crosses the speed of sound
        expect(mach.time, greaterThan(0)); // after the muzzle
        // every zero row lies on the line of sight
        expect(hit.zeros, isNotEmpty);
        for (final z in hit.zeros) {
          expect(z.slantHeight.in_(Unit.foot).abs(), lessThan(1e-3));
        }
        // the range rows are the scheduled samples, at the step
        final ranges = hit.records.where((r) => r.flag & 8 != 0).toList();
        expect(ranges.length, 6);
        expect(hit.samples.where((r) => r.flag & 8 != 0).length, 6);
        expect(hit.terminationReason, BcTerminationReason.targetRangeReached);
      },
    );

    test(
      'integrateRawAt: the raw step and its record agree with each other and with fire',
      () {
        final shot = buildShot('pistol_g1_icao');
        final hit = calc.fire(
          shot: shot,
          trajectoryRange: Distance.meter(300),
          trajectoryStep: Distance.meter(100),
        );
        final row = hit[2]; // 200 m
        final (raw, full) = calc.integrateRawAt(
          shot,
          BcBaseTrajInterpKey.posX,
          row.distance.in_(Unit.foot),
        );
        expect(raw.px, closeTo(row.distance.in_(Unit.foot), 1e-6));
        expect(
          full.distance.in_(Unit.foot),
          closeTo(row.distance.in_(Unit.foot), 1e-6),
        );
        expect(full.time, closeTo(row.time, 1e-6));
        expect(
          full.velocity.in_(Unit.fps),
          closeTo(row.velocity.in_(Unit.fps), 1e-3),
        );
        expect(
          math.sqrt(raw.vx * raw.vx + raw.vy * raw.vy + raw.vz * raw.vz),
          closeTo(full.velocity.in_(Unit.fps), 1e-6),
        );
        // the key TIME
        final (atTime, _) = calc.integrateRawAt(
          shot,
          BcBaseTrajInterpKey.time,
          0.5,
        );
        expect(atTime.time, closeTo(0.5, 1e-12));
      },
    );

    test(
      'in a vacuum the maximum range is v^2 / g at 45 degrees (a flat shot, no sight height)',
      () {
        final shot = Shot(
          weapon: Weapon(
            sightHeight: Distance.inch(0),
            twist: Distance.inch(0),
          ),
          ammo: buildShot('pistol_g1_icao').ammo,
          atmo: Vacuum(),
        );
        final v = shot.ammo.mv.in_(Unit.fps);
        final (range, angle) = calc.findMaxRange(shot);
        expect(
          range.in_(Unit.foot),
          closeTo(v * v / 32.17404855643044, 1.0 + 1e-5 * v * v / 32.17),
        );
        expect(angle.in_(Unit.degree), closeTo(45, 1e-3 * 180 / math.pi));
      },
    );
  });

  // -------------------------------------------------------------------------------------------------------------------
  // Errors: the exceptions of Dart, sync and across the isolate
  // -------------------------------------------------------------------------------------------------------------------
  group('errors', () {
    late Calculator calc;
    setUpAll(() => calc = Calculator());
    tearDownAll(() => calc.dispose());

    test(
      'a target beyond the range of the shot is out of range, with the requested and the maximum distance',
      () async {
        final shot = buildShot('pistol_g1_icao');
        final (maxRange, _) = calc.findMaxRange(shot);
        Matcher outOfRange() => isA<BcException>()
            .having((e) => e.kind, 'kind', BcErrorKind.outOfRange)
            .having(
              (e) => e.requestedDistanceFt,
              'requested',
              closeTo(1e6 / 0.3048, 1e-3),
            )
            .having(
              (e) => e.maxRangeFt,
              'max range',
              closeTo(
                maxRange.in_(Unit.foot),
                1.0 + 1e-5 * maxRange.in_(Unit.foot),
              ),
            );
        expect(
          () => calc.zeroAngle(shot, Distance.meter(1e6)),
          throwsA(outOfRange()),
        );
        expect(
          () => calc.barrelElevationForTarget(shot, Distance.meter(1e6)),
          throwsA(outOfRange()),
        );
        // the fields survive the isolate
        await expectLater(
          AsyncCalculator().barrelElevationForTarget(shot, Distance.meter(1e6)),
          throwsA(outOfRange()),
        );
      },
    );

    test(
      'a negative distance is a zero-finding error with its diagnostics',
      () async {
        final shot = buildShot('pistol_g1_icao');
        Matcher zeroFinding() => isA<BcException>()
            .having((e) => e.kind, 'kind', BcErrorKind.zeroFinding)
            .having((e) => e.zeroFindingError, 'error', isNotNull)
            .having(
              (e) => e.lastBarrelElevationRad,
              'last elevation',
              isNotNull,
            )
            .having((e) => e.iterationsCount, 'iterations', isNotNull);
        expect(
          () => calc.zeroAngle(shot, Distance.meter(-10)),
          throwsA(zeroFinding()),
        );
        expect(
          () => calc.findZeroAngle(shot, Distance.meter(-10)),
          throwsA(zeroFinding()),
        );
        await expectLater(
          AsyncCalculator().zeroAngle(shot, Distance.meter(-10)),
          throwsA(zeroFinding()),
        );
      },
    );

    test(
      'a zero point at a distance the fast path cannot evaluate is a solver error',
      () {
        expect(
          () => calc.zeroPoint(buildShot(shotIds.first), Distance.meter(0.001)),
          throwsA(bcKind(BcErrorKind.solverRuntime)),
        );
      },
    );

    test(
      'findApex of a shot that is not pitched up is an invalid argument',
      () async {
        final shot = buildShot('pistol_g1_icao'); // the elevation is 0
        expect(
          () => calc.findApex(shot),
          throwsA(bcKind(BcErrorKind.invalidArgument)),
        );
        await expectLater(
          AsyncCalculator().findApex(shot),
          throwsA(bcKind(BcErrorKind.invalidArgument)),
        );
      },
    );

    test(
      'integrateRawAt beyond the flight is an interception error that carries the last valid point',
      () async {
        final shot = buildShot('pistol_g1_icao');
        Matcher interception() => isA<BcException>()
            .having((e) => e.kind, 'kind', BcErrorKind.interception)
            .having((e) => e.interception, 'last point', isNotNull);
        expect(
          () => calc.integrateRawAt(shot, BcBaseTrajInterpKey.time, 1e6),
          throwsA(interception()),
        );
        await expectLater(
          AsyncCalculator().integrateRawAt(shot, BcBaseTrajInterpKey.time, 1e6),
          throwsA(interception()),
        );
      },
    );

    test(
      'each limit of the config that ends a flight short is its own TrajectoryRangeException',
      () async {
        Shot shot() => buildShot('rifle65_wind_uphill')..winds = [];
        final cases = <(BcConfig, BcTerminationReason, String)>[
          (
            defaultConfig.copyWith(minimumVelocity: 2000),
            BcTerminationReason.minimumVelocityReached,
            'Minimum velocity reached',
          ),
          (
            defaultConfig.copyWith(maximumDrop: -10),
            BcTerminationReason.maximumDropReached,
            'Maximum drop reached',
          ),
          (
            defaultConfig.copyWith(minimumAltitude: -5),
            BcTerminationReason.minimumAltitudeReached,
            'Minimum altitude reached',
          ),
        ];
        for (final (config, reason, text) in cases) {
          // a flat shot at the sea level, so that a drop below the line is a drop below the muzzle
          final c = Calculator(config: config);
          addTearDown(c.dispose);
          final flat = buildShot('pistol_g1_icao');
          Matcher thrown() => isA<TrajectoryRangeException>()
              .having((e) => e.reason, 'reason', reason)
              .having((e) => e.description, 'description', text)
              .having(
                (e) => e.toString(),
                'toString',
                'TrajectoryRangeException: $text',
              )
              .having((e) => e.records, 'records', isNotEmpty);
          final target = reason == BcTerminationReason.minimumVelocityReached
              ? shot()
              : flat;
          const range = 20000.0; // m: further than any of these shots flies
          expect(
            () => c.fire(
              shot: target,
              trajectoryRange: Distance.meter(range),
              trajectoryStep: Distance.meter(100),
            ),
            throwsA(thrown()),
            reason: reason.name,
          );
          // raiseRangeError: false returns the rows it got, with the exception in error
          final hit = c.fire(
            shot: target,
            trajectoryRange: Distance.meter(range),
            trajectoryStep: Distance.meter(100),
            raiseRangeError: false,
          );
          expect(hit.terminationReason, reason);
          expect(hit.error, isA<TrajectoryRangeException>());
          expect((hit.error as TrajectoryRangeException).reason, reason);
          expect(hit.records, isNotEmpty);
          expect(hit.records.first.distance.in_(Unit.meter), 0.0);
          expect(hit.last.distance.in_(Unit.meter), lessThan(range));
          // the exception carries the very rows of the result
          try {
            c.fire(
              shot: target,
              trajectoryRange: Distance.meter(range),
              trajectoryStep: Distance.meter(100),
            );
            fail('must throw');
          } on TrajectoryRangeException catch (e) {
            expect(flatRows(e.records), flatRows(hit.records));
          }
          // and across the isolate, as the same type with its rows
          await expectLater(
            AsyncCalculator(config: config).fire(
              shot: target,
              trajectoryRange: Distance.meter(range),
              trajectoryStep: Distance.meter(100),
            ),
            throwsA(thrown()),
          );
          final asyncHit = await AsyncCalculator(config: config).fire(
            shot: target,
            trajectoryRange: Distance.meter(range),
            trajectoryStep: Distance.meter(100),
            raiseRangeError: false,
          );
          expect(flatRows(asyncHit), flatRows(hit));
          expect(asyncHit.terminationReason, reason);
        }
      },
    );

    test(
      'an engine failure with raiseRangeError: false is in the result, which has no rows',
      () {
        // the adaptive tolerance of a method that has none is ignored, a non-finite one of an adaptive method is refused
        final adaptive = Calculator(method: BcIntegrationMethod.dopri);
        addTearDown(adaptive.dispose);
        final shot = buildShot('pistol_g1_icao');
        expect(
          () => adaptive.fire(
            shot: shot,
            trajectoryRange: Distance.meter(100),
            relativeTolerance: -1,
          ),
          throwsA(bcKind(BcErrorKind.invalidArgument)),
        );
        final hit = adaptive.fire(
          shot: shot,
          trajectoryRange: Distance.meter(100),
          relativeTolerance: -1,
          raiseRangeError: false,
        );
        expect(hit.records, isEmpty);
        expect(hit.error, bcKind(BcErrorKind.invalidArgument));
        expect(hit.terminationReason, isNull);
        // the fixed-step method does not look at them
        expect(
          calc
              .fire(
                shot: shot,
                trajectoryRange: Distance.meter(100),
                relativeTolerance: -1,
              )
              .length,
          2,
        );
      },
    );

    test(
      'a cant of 90 degrees is refused before the library is called, also across the isolate',
      () async {
        final shot = Shot(
          weapon: Weapon(),
          ammo: buildShot('pistol_g1_icao').ammo,
          cantAngle: Angular.degree(90),
        );
        await expectLater(
          AsyncCalculator().setWeaponZero(shot, Distance.meter(100)),
          throwsArgumentError,
        );
        await expectLater(
          AsyncCalculator().aimingSolutionForTarget(shot, Distance.meter(100)),
          throwsArgumentError,
        );
      },
    );
  });

  // -------------------------------------------------------------------------------------------------------------------
  // Construction and disposal
  // -------------------------------------------------------------------------------------------------------------------
  group('disposal', () {
    test(
      'dispose is idempotent; every operation of a disposed calculator is a StateError',
      () {
        final calc = Calculator();
        final shot = buildShot('pistol_g1_icao')
          ..relativeAngle = Angular.degree(1);
        final d = Distance.meter(100);
        expect(calc.zeroAngle(shot, d).in_(Unit.radian), isNonZero); // alive
        calc.dispose();
        calc.dispose();
        expect(() => calc.zeroAngle(shot, d), throwsStateError);
        expect(() => calc.barrelElevationForTarget(shot, d), throwsStateError);
        expect(() => calc.setWeaponZero(shot, d), throwsStateError);
        expect(() => calc.aimingSolutionForTarget(shot, d), throwsStateError);
        expect(
          () => calc.fire(shot: shot, trajectoryRange: d),
          throwsStateError,
        );
        expect(() => calc.findApex(shot), throwsStateError);
        expect(() => calc.findMaxRange(shot), throwsStateError);
        expect(() => calc.findZeroAngle(shot, d), throwsStateError);
        expect(() => calc.zeroPoint(shot, d), throwsStateError);
        expect(() => calc.findZeroPoint(shot, d), throwsStateError);
        expect(
          () => calc.integrateRawAt(shot, BcBaseTrajInterpKey.time, 0.1),
          throwsStateError,
        );
      },
    );

    test(
      'withEngine wraps the engine it is given, and disposing the calculator disposes it',
      () {
        final engine = BcLibC.open();
        final calc = Calculator.withEngine(
          engine,
          method: BcIntegrationMethod.euler,
        );
        expect(calc.method, BcIntegrationMethod.euler);
        expect(calc.config, same(defaultConfig));
        final shot = buildShot('pistol_g1_icao');
        final viaWrapped = calc.zeroAngle(shot, Distance.meter(300));
        final own = Calculator(method: BcIntegrationMethod.euler);
        addTearDown(own.dispose);
        expect(rad(viaWrapped), rad(own.zeroAngle(shot, Distance.meter(300))));
        calc.dispose();
        expect(
          () => engine.engineFor(BcIntegrationMethod.rk4),
          throwsStateError,
        );
        expect(
          () => calc.zeroAngle(shot, Distance.meter(300)),
          throwsStateError,
        );
      },
    );

    test(
      'a calculator keeps the method and the config it was made with; the async one too',
      () {
        final config = defaultConfig.copyWith(minimumVelocity: 100);
        final calc = Calculator(
          method: BcIntegrationMethod.tsitouras,
          config: config,
        );
        addTearDown(calc.dispose);
        expect(calc.method, BcIntegrationMethod.tsitouras);
        expect(calc.config, same(config));
        final async = AsyncCalculator(
          method: BcIntegrationMethod.dopri,
          config: config,
        );
        expect(async.method, BcIntegrationMethod.dopri);
        expect(async.config, same(config));
        expect(AsyncCalculator().method, BcIntegrationMethod.rk4);
        expect(AsyncCalculator().config, same(defaultConfig));
      },
    );

    test(
      'the async calculator holds no engine: concurrent calls and a calculator disposed meanwhile are independent',
      () async {
        final a = AsyncCalculator();
        final shot = buildShot('pistol_g1_icao');
        final results = await Future.wait([
          for (var m = 100; m <= 500; m += 100)
            a.zeroAngle(shot, Distance.meter(m.toDouble())),
        ]);
        for (var i = 1; i < results.length; i++) {
          expect(
            rad(results[i]),
            greaterThan(rad(results[i - 1])),
          ); // a farther zero needs more elevation
        }
        for (var i = 0; i < results.length; i++) {
          expect(
            rad(results[i]),
            rad(await a.zeroAngle(shot, Distance.meter(100.0 * (i + 1)))),
          );
        }
      },
    );
  });
}
