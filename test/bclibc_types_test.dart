// The value types and enums of lib/ffi/bclibc_types.dart, and the paths of the native wrapper (lib/ffi/bclibc_ffi.dart)
// that test/abi_test.dart and test/ffi_test.dart do not reach: the lookups of a trajectory sequence, a shot without a drag
// table, the engine handle.
//
// The expectations are the documented contracts of bclibc_ffi.h (the quoted rules) and exact analytic motion, never a
// recorded output: a stream of steps of a projectile under constant gravity (position quadratic in the time, velocity
// linear) is interpolated exactly by the Hermite rule of the library, so a lookup at a known instant must find that
// instant.
//
//   dart test test/bclibc_types_test.dart
@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

TypeMatcher<BcException> bcError(BcErrorKind kind) =>
    isA<BcException>().having((e) => e.kind, 'kind', kind);

void main() {
  group('enums', () {
    test('BcIntegrationMethod: values, fromValue, the adaptive ones', () {
      expect(BcIntegrationMethod.values.map((m) => m.value), [
        0,
        1,
        2,
        3,
        4,
        5,
      ]);
      expect(BcIntegrationMethod.values.map((m) => m.name), [
        'rk4',
        'euler',
        'velocityVerlet',
        'rkck',
        'dopri',
        'tsitouras',
      ]);
      for (final m in BcIntegrationMethod.values) {
        expect(BcIntegrationMethod.fromValue(m.value), m);
      }
      // the Runge-Kutta methods with step-size control are Cash-Karp, Dormand-Prince and Tsitouras
      expect(BcIntegrationMethod.values.where((m) => m.isAdaptive), [
        BcIntegrationMethod.rkck,
        BcIntegrationMethod.dopri,
        BcIntegrationMethod.tsitouras,
      ]);
      expect(() => BcIntegrationMethod.fromValue(6), throwsArgumentError);
      expect(() => BcIntegrationMethod.fromValue(-1), throwsArgumentError);
    });

    test('BcTerminationReason: the six reasons of the ABI', () {
      expect(BcTerminationReason.values.map((r) => r.value), [
        0,
        1,
        2,
        3,
        4,
        5,
      ]);
      for (final r in BcTerminationReason.values) {
        expect(BcTerminationReason.fromValue(r.value), r);
      }
      expect(
        BcTerminationReason.fromValue(1),
        BcTerminationReason.targetRangeReached,
      );
      expect(
        BcTerminationReason.fromValue(2),
        BcTerminationReason.minimumVelocityReached,
      );
      expect(
        BcTerminationReason.fromValue(3),
        BcTerminationReason.maximumDropReached,
      );
      expect(
        BcTerminationReason.fromValue(4),
        BcTerminationReason.minimumAltitudeReached,
      );
      expect(() => BcTerminationReason.fromValue(6), throwsArgumentError);
      expect(() => BcTerminationReason.fromValue(-2), throwsArgumentError);
    });

    test('the interpolation keys of the ABI', () {
      expect(BcBaseTrajInterpKey.values.map((k) => k.value), [
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
      ]);
      expect(BcBaseTrajInterpKey.posX.value, 2);
      expect(
        BcTrajectoryInterpKey.values.map((k) => k.value),
        List.generate(16, (i) => i),
      );
      expect(BcTrajectoryInterpKey.distance.value, 1);
      expect(BcInterpMethod.pchip.value, 0);
      expect(BcInterpMethod.linear.value, 1);
    });
  });

  group('BcConfig', () {
    test(
      'the defaults are those of the Python spec, and the package default is the same config',
      () {
        const c = BcConfig();
        expect(c.stepMultiplier, 1.0);
        expect(c.zeroFindingAccuracy, 0.000005);
        expect(c.minimumVelocity, 50.0);
        expect(c.maximumDrop, -10000.0);
        expect(c.maxIterations, 40);
        expect(c.minimumAltitude, -1500.0);
        expect(c.relativeTolerance, 1e-6);
        expect(c.absoluteTolerance, 1e-6);
        // g = 9.80665 m/s^2 in ft/s^2, downwards
        expect(c.gravityConstant, closeTo(-32.17404855643044, 1e-12));
        expect(defaultConfig.stepMultiplier, c.stepMultiplier);
        expect(defaultConfig.zeroFindingAccuracy, c.zeroFindingAccuracy);
        expect(defaultConfig.maxIterations, c.maxIterations);
        expect(defaultConfig.minimumAltitude, c.minimumAltitude);
        expect(defaultConfig.maximumDrop, c.maximumDrop);
        expect(defaultConfig.minimumVelocity, c.minimumVelocity);
        expect(
          defaultConfig.gravityConstant,
          closeTo(c.gravityConstant, 1e-12),
        );
      },
    );

    test('copyWith replaces the members it is given and keeps the others', () {
      final c = const BcConfig().copyWith(
        stepMultiplier: 0.5,
        zeroFindingAccuracy: 1e-3,
        minimumVelocity: 100,
        maximumDrop: -5,
        maxIterations: 7,
        gravityConstant: -1.5,
        minimumAltitude: -9,
        relativeTolerance: 1e-8,
        absoluteTolerance: 1e-9,
      );
      expect(
        [
          c.stepMultiplier,
          c.zeroFindingAccuracy,
          c.minimumVelocity,
          c.maximumDrop,
          c.maxIterations,
          c.gravityConstant,
          c.minimumAltitude,
          c.relativeTolerance,
          c.absoluteTolerance,
        ],
        [0.5, 1e-3, 100, -5, 7, -1.5, -9, 1e-8, 1e-9],
      );
      final same = c.copyWith();
      expect(same.maxIterations, 7);
      expect(same.gravityConstant, -1.5);
      expect(same.absoluteTolerance, 1e-9);
      expect(const BcConfig().copyWith(maxIterations: 3).minimumVelocity, 50.0);
    });

    test('a smaller gravity flies farther: the config reaches the engine', () {
      // a vacuum flight at 45 degrees: the range is v^2 / g
      final shot = Shot(
        weapon: Weapon(sightHeight: Distance.inch(0), twist: Distance.inch(0)),
        ammo: Ammo(
          dm: DragModel(
            bc: 0.3,
            dragTable: tableG7,
            weight: Weight.grain(150),
            diameter: Distance.inch(0.3),
            length: Distance.inch(1),
          ),
          mv: Velocity.fps(1000),
        ),
        atmo: Vacuum(),
        relativeAngle: Angular.degree(45),
      );
      for (final g in [32.17404855643044, 16.08702427821522]) {
        final calc = Calculator(
          config: defaultConfig.copyWith(gravityConstant: -g),
        );
        addTearDown(calc.dispose);
        final (range, _) = calc.findMaxRange(shot);
        expect(
          range.in_(Unit.foot),
          closeTo(1000 * 1000 / g, 1.0 + 1e-5 * 1000 * 1000 / g),
        );
      }
    });
  });

  group('BcErrorKind and BcException', () {
    test(
      'every status of the ABI has a kind, the reserved 5 and unknown ones are runtime',
      () {
        expect(BcErrorKind.values.map((k) => k.code), [
          1,
          2,
          3,
          4,
          6,
          7,
          8,
          9,
          10,
        ]);
        for (final k in BcErrorKind.values) {
          expect(BcErrorKind.fromCode(k.code), k);
        }
        expect(BcErrorKind.fromCode(5), BcErrorKind.runtime);
        expect(
          BcErrorKind.fromCode(0),
          BcErrorKind.runtime,
        ); // 0 is a success, never an error: still not a known kind
        expect(BcErrorKind.fromCode(99), BcErrorKind.runtime);
        expect(BcErrorKind.fromCode(-1), BcErrorKind.runtime);
      },
    );

    test('BcException.of carries the kind\'s code and a readable string', () {
      for (final k in BcErrorKind.values) {
        final e = BcException.of(k, 'what went wrong');
        expect(e.code, k.code);
        expect(e.kind, k);
        expect(e.message, 'what went wrong');
        expect(e.toString(), 'BcException(${k.code}): what went wrong');
        expect(e.interception, isNull);
        expect(e, isA<Exception>());
      }
    });
  });

  group('BcTrajSeq lookups on a constant-gravity stream', () {
    // x = 2000 t, y = 100 t - g t^2 / 2, z = t^2 / 2: the steps every 0.1 s up to 0.5 s
    const g = 32.17404855643044;
    BcBaseTrajData at(double t) => BcBaseTrajData(
      time: t,
      px: 2000 * t,
      py: 100 * t - 0.5 * g * t * t,
      pz: 0.5 * t * t,
      vx: 2000,
      vy: 100 - g * t,
      vz: t,
      mach: 1100,
    );
    late BcTrajSeq seq;
    setUp(() {
      seq = BcTrajSeq.create();
      for (var i = 0; i < 6; i++) {
        seq.append(at(i * 0.1));
      }
    });
    tearDown(() => seq.dispose());

    void expectStepAt(BcBaseTrajData got, double t) {
      final want = at(t);
      expect(got.time, closeTo(want.time, 1e-9));
      expect(got.px, closeTo(want.px, 1e-8));
      expect(got.py, closeTo(want.py, 1e-9));
      expect(got.pz, closeTo(want.pz, 1e-9));
      expect(got.vx, closeTo(want.vx, 1e-9));
      expect(got.vy, closeTo(want.vy, 1e-9));
      expect(got.vz, closeTo(want.vz, 1e-9));
      expect(got.mach, 1100);
    }

    test(
      'getAt finds the instant where a field has a value, for several fields',
      () {
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.posX, 2000 * 0.25), 0.25);
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.time, 0.25), 0.25);
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.velY, 100 - g * 0.25), 0.25);
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.velZ, 0.33), 0.33);
        expectStepAt(
          seq.getAt(BcBaseTrajInterpKey.posX, 2000 * 0.2),
          0.2,
        ); // a step as it is
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.posX, 0), 0);
        expectStepAt(seq.getAt(BcBaseTrajInterpKey.posX, 2000 * 0.5), 0.5);
      },
    );

    test(
      'getAt: start_from_time does not restrict the search (the answer may be an earlier step)',
      () {
        // bclibc_ffi.h: the whole sequence is searched; an exact match is only looked for at the first step at or after it
        expectStepAt(
          seq.getAt(BcBaseTrajInterpKey.posX, 500, startFromTime: 0.3),
          0.25,
        );
        expectStepAt(
          seq.getAt(BcBaseTrajInterpKey.posX, 500, startFromTime: 0.0),
          0.25,
        );
      },
    );

    test(
      'getAt beyond the data is out of bounds, with the value and the range of the key',
      () {
        expect(
          () => seq.getAt(BcBaseTrajInterpKey.posX, 5000),
          throwsA(
            bcError(BcErrorKind.outOfBounds)
                .having((e) => e.requestedValue, 'value', 5000)
                .having((e) => e.minimumValue, 'minimum', 0)
                .having((e) => e.maximumValue, 'maximum', 1000),
          ),
        );
        expect(
          () => seq.getAt(BcBaseTrajInterpKey.posX, -1),
          throwsA(bcError(BcErrorKind.outOfBounds)),
        );
      },
    );

    test(
      'getAtSlantHeight finds the instant of a slant height, for the look angle',
      () {
        for (final look in [0.0, 0.3]) {
          for (final t in [0.05, 0.15, 0.25, 0.33, 0.45]) {
            final a = at(t);
            final slant = a.py * math.cos(look) - a.px * math.sin(look);
            // the slant height decreases for the look angle 0.3 (the bullet falls below the line of sight) and
            // increases for 0: both are monotonic along the stream
            expectStepAt(seq.getAtSlantHeight(look, slant), t);
          }
        }
        // it does not reject a value outside the data (it extrapolates through the end bracket)
        final far = seq.getAtSlantHeight(0, 1000);
        expect(far.time.isFinite, isTrue);
      },
    );

    test(
      'interpolateAt interpolates around a step, a negative index counts from the end',
      () {
        expectStepAt(seq.interpolateAt(2, BcBaseTrajInterpKey.posX, 500), 0.25);
        expectStepAt(
          seq.interpolateAt(3, BcBaseTrajInterpKey.time, 0.33),
          0.33,
        );
        // the library normalises the index once: -3 of 6 steps is the step 3
        expectStepAt(
          seq.interpolateAt(-3, BcBaseTrajInterpKey.time, 0.33),
          0.33,
        );
        expectStepAt(
          seq.interpolateAt(1, BcBaseTrajInterpKey.posX, 2000 * 0.07),
          0.07,
        );
        expectStepAt(
          seq.interpolateAt(4, BcBaseTrajInterpKey.posX, 2000 * 0.47),
          0.47,
        );
      },
    );

    test(
      'interpolateAt needs a neighbour on each side: 1 .. count-2, else out of bounds with the normalised index',
      () {
        for (final bad in [0, 5, 6, -1, -6]) {
          expect(
            () => seq.interpolateAt(bad, BcBaseTrajInterpKey.posX, 100),
            throwsA(
              bcError(BcErrorKind.outOfBounds)
                  .having((e) => e.minimumValue, 'minimum', 1)
                  .having((e) => e.maximumValue, 'maximum', 4),
            ),
            reason: 'index $bad',
          );
        }
        expect(
          () => seq.interpolateAt(0, BcBaseTrajInterpKey.posX, 100),
          throwsA(
            bcError(
              BcErrorKind.outOfBounds,
            ).having((e) => e.requestedValue, 'index', 0),
          ),
        );
        expect(
          () => seq.interpolateAt(-1, BcBaseTrajInterpKey.posX, 100),
          throwsA(
            bcError(
              BcErrorKind.outOfBounds,
            ).having((e) => e.requestedValue, 'index', 5),
          ),
        );
      },
    );

    test(
      'fewer than 3 steps is a domain error: no payload for getAt, the count and 3 for the slant height',
      () {
        final two = BcTrajSeq.create()
          ..append(at(0))
          ..append(at(0.1));
        addTearDown(two.dispose);
        expect(
          () => two.getAt(BcBaseTrajInterpKey.posX, 100),
          throwsA(
            bcError(
              BcErrorKind.domain,
            ).having((e) => e.lhs, 'lhs', 0).having((e) => e.rhs, 'rhs', 0),
          ),
        );
        expect(
          () => two.getAtSlantHeight(0, 1),
          throwsA(
            bcError(BcErrorKind.domain)
                .having((e) => e.lhs, 'count', 2)
                .having((e) => e.rhs, 'minimum', 3),
          ),
        );
        final none = BcTrajSeq.create();
        addTearDown(none.dispose);
        expect(none.length, 0);
        expect(none.toList(), isEmpty);
        expect(
          () => none.getAt(BcBaseTrajInterpKey.time, 0),
          throwsA(bcError(BcErrorKind.domain)),
        );
      },
    );

    test(
      'equal key values around the point are a domain error with the first two values',
      () {
        final flat = BcTrajSeq.create();
        addTearDown(flat.dispose);
        for (var i = 0; i < 3; i++) {
          flat.append(
            BcBaseTrajData(
              time: i * 0.1,
              px: 5,
              py: 0,
              pz: 0,
              vx: 1,
              vy: 0,
              vz: 0,
              mach: 1000,
            ),
          );
        }
        expect(
          () => flat.interpolateAt(1, BcBaseTrajInterpKey.posX, 5),
          throwsA(
            bcError(
              BcErrorKind.domain,
            ).having((e) => e.lhs, 'lhs', 5).having((e) => e.rhs, 'rhs', 5),
          ),
        );
        expect(
          () => flat.getAtSlantHeight(0, 0),
          throwsA(
            bcError(
              BcErrorKind.domain,
            ).having((e) => e.lhs, 'lhs', 0).having((e) => e.rhs, 'rhs', 0),
          ),
        );
      },
    );

    test('a disposed sequence refuses every lookup with a StateError', () {
      final s = BcTrajSeq.create()..append(at(0));
      s.dispose();
      expect(() => s.getAt(BcBaseTrajInterpKey.time, 0), throwsStateError);
      expect(() => s.getAtSlantHeight(0, 0), throwsStateError);
      expect(
        () => s.interpolateAt(1, BcBaseTrajInterpKey.time, 0),
        throwsStateError,
      );
      expect(() => s.append(at(1)), throwsStateError);
      expect(() => s.toList(), throwsStateError);
      expect(() => s[0], throwsStateError);
    });
  });

  group('the native engine handle', () {
    test(
      'an engine runs the method it was created with, and is unusable once disposed',
      () {
        for (final m in BcIntegrationMethod.values) {
          final e = BcNativeEngine.create(m);
          expect(e.method, m);
          expect(e.isDisposed, isFalse);
          expect(e.methodValue, m.value);
          e.dispose();
          expect(e.isDisposed, isTrue);
          expect(() => e.methodValue, throwsStateError);
          e.dispose(); // twice is fine
        }
      },
    );

    test(
      'BcLibC.engineFor makes one engine per method and keeps it; dispose refuses later use',
      () {
        final lib = BcLibC.open();
        final a = lib.engineFor(BcIntegrationMethod.dopri);
        expect(lib.engineFor(BcIntegrationMethod.dopri), same(a));
        expect(lib.engineFor(BcIntegrationMethod.euler), isNot(same(a)));
        lib.dispose();
        lib.dispose();
        expect(a.isDisposed, isTrue);
        expect(() => lib.engineFor(BcIntegrationMethod.rk4), throwsStateError);
      },
    );

    test(
      'a shot without a drag table is an invalid argument (fewer than 2 points), also when it is a vacuum shot',
      () {
        final lib = BcLibC.open();
        addTearDown(lib.dispose);
        for (final pressure in [1013.25, 0.0]) {
          final shot = BcShot(
            bc: 0.3,
            weightGrain: 150,
            diameterInch: 0.3,
            lengthInch: 1.0,
            muzzleVelocityFps: 2500,
            sightHeightFt: 0.1,
            twistInch: 10,
            tempC: 15,
            pressureHpa: pressure,
            altitudeFt: 0,
            humidity: 0,
            dragTable: const [],
            lookAngleRad: 0,
            barrelElevationRad: 0.004,
          );
          expect(
            () => lib.findApexShot(shot),
            throwsA(bcError(BcErrorKind.invalidArgument)),
          );
        }
      },
    );
  });
}
