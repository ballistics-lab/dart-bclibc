// The C ABI v3 rules of the native wrapper: version and layout checks, status mapping, handle lifetime, the rows an
// engine borrows, tolerances and step statistics, int32 ranges.
//
//   dart test test/abi_test.dart
@TestOn('vm')
library;

import 'dart:isolate';

import 'package:bclibc/bclibc.dart';
import 'package:bclibc/ffi/bclibc_abi.dart';
import 'package:test/test.dart';

BcShot shot({
  BcIntegrationMethod method = BcIntegrationMethod.rk4,
  double elevationRad = 0.004,
  double mv = 2750,
  double sightHeightFt = 0.21 / 0.3048 * 0.1,
  BcConfig config = defaultConfig,
}) => BcShot(
  bc: 0.279,
  weightGrain: 300.0,
  diameterInch: 0.338,
  lengthInch: 1.3,
  muzzleVelocityFps: mv,
  sightHeightFt: sightHeightFt,
  twistInch: 10.0,
  tempC: 15.0,
  pressureHpa: 1013.25,
  altitudeFt: 0.0,
  humidity: 0.0,
  dragTable: [for (final p in tableG7) BcDragPoint(p.mach, p.cd)],
  lookAngleRad: 0.0,
  barrelElevationRad: elevationRad,
  method: method,
  config: config,
);

BcTrajectoryRequest request({
  double range = 3000,
  double step = 300,
  double? rtol,
  double? atol,
  int flags = 8,
}) => BcTrajectoryRequest(
  rangeLimitFt: range,
  rangeStepFt: step,
  timeStep: 0.0,
  filterFlags: flags,
  relativeTolerance: rtol,
  absoluteTolerance: atol,
);

Matcher bcError(BcErrorKind kind, [Object? message]) => isA<BcException>()
    .having((e) => e.kind, 'kind', kind)
    .having((e) => e.message, 'message', message ?? anything);

void main() {
  group('layout (get_layout, 97 values)', () {
    test('the library and the Dart structs agree', () {
      final library = libraryLayoutValues();
      expect(library.length, greaterThanOrEqualTo(bcLayoutFieldCount));
      expect(nativeLayoutValues(), library.sublist(0, bcLayoutFieldCount));
      verifyLibrary(); // the version too
    });

    test('a different value is refused and named', () {
      final ours = nativeLayoutValues();
      final bad = [...ours];
      bad[0] += 8; // sizeof BaseTrajData
      expect(
        () => checkLayout(bad, ours),
        throwsA(
          isA<BcAbiMismatchError>().having(
            (e) => e.message,
            'message',
            allOf(contains('BaseTrajData'), contains('sizeof')),
          ),
        ),
      );
      final off = [...ours];
      off[10] += 4; // a member of TrajectoryData
      expect(
        () => verifyLibrary(layout: off),
        throwsA(isA<BcAbiMismatchError>()),
      );
      expect(layoutValueName(0).$1, 'BaseTrajData');
    });

    test(
      'a shorter table is an older library, extra values are not compared',
      () {
        final ours = nativeLayoutValues();
        expect(
          () => checkLayout(ours.sublist(0, 90), ours),
          throwsA(isA<BcAbiMismatchError>()),
        );
        checkLayout([
          ...ours,
          1,
          2,
          3,
        ], ours); // structs appended by a later minor
      },
    );

    test('the wasm32 table has as many values as the native one', () {
      expect(
        bcLayoutStructs.values.fold<int>(0, (n, m) => n + m.length + 1),
        97,
      );
    });
  });

  group('version rule', () {
    void ok(String v) => checkAbiVersion(v);
    void refused(String v) => expect(
      () => checkAbiVersion(v),
      throwsA(isA<BcAbiMismatchError>()),
      reason: v,
    );

    test('same major, library minor >= wrapper minor, patch ignored', () {
      ok('3.0.0');
      ok('3.0.7');
      ok('3.4.0');
      ok('3.0.0-rc1');
      refused('4.0.0');
      refused('2.9.9');
      expect(
        () => checkAbiVersion('3.0.0', minor: 1),
        throwsA(isA<BcAbiMismatchError>()),
      );
      checkAbiVersion('3.1.0', minor: 1);
      checkAbiVersion('3.1.9', minor: 1);
    });

    test('development builds before the v3 tag skip the major check', () {
      ok('2.2.1-132-g637e0f3'); // git describe of the pinned core
      ok('0.1.0-git-637e0f3');
      ok('0.1.0-dev');
      refused('2.2.1'); // a tagged v2 release is a v2 library
      refused('2.2.1-rc1');
      refused('0.1.0'); // not a development form
    });

    test('a string without a numeric prefix is not judged', () {
      ok('unknown');
      ok('');
    });

    test('the loaded library passes it', () {
      expect(libraryVersion(), isNotEmpty);
      checkAbiVersion(libraryVersion());
    });
  });

  group('status mapping', () {
    BcException status(int code, [String message = 'm', bool engine = false]) =>
        BcException.fromStatus(
          code: code,
          message: message,
          f64_0: 1.5,
          f64_1: 2.5,
          f64_2: 3.5,
          i32_0: 7,
          engineOperation: engine,
        );

    test('every status of the ABI has its kind and fields', () {
      expect(status(1).kind, BcErrorKind.solverRuntime);
      expect(status(2).kind, BcErrorKind.outOfRange);
      expect(status(2).requestedDistanceFt, 1.5);
      expect(status(2).maxRangeFt, 2.5);
      expect(status(2).lookAngleRad, 3.5);
      expect(status(3).kind, BcErrorKind.zeroFinding);
      expect(status(3).zeroFindingError, 1.5);
      expect(status(3).lastBarrelElevationRad, 2.5);
      expect(status(3).iterationsCount, 7);
      expect(status(4).kind, BcErrorKind.interception);
      expect(status(6).kind, BcErrorKind.domain);
      expect(status(6).lhs, 1.5);
      expect(status(6).rhs, 2.5);
      expect(status(7).kind, BcErrorKind.invalidArgument);
      expect(status(8).kind, BcErrorKind.outOfBounds);
      expect(status(8).requestedValue, 1.5);
      expect(status(8).minimumValue, 2.5);
      expect(status(8).maximumValue, 3.5);
      expect(status(9).kind, BcErrorKind.logic);
      expect(status(10).kind, BcErrorKind.runtime);
    });

    test(
      'the reserved 5 and unknown statuses are the most general runtime error',
      () {
        for (final code in [5, 11, 99, -1, 1 << 30]) {
          final e = status(code);
          expect(e.kind, BcErrorKind.runtime, reason: '$code');
          expect(e.code, code);
          expect(e.requestedDistanceFt, isNull);
        }
      },
    );

    test('the core decoration is stripped from engine operations only', () {
      final vectors = {
        'Value error (X).': 'X.',
        'Runtime error (X)': 'X',
        'Value error (a) b (c)': 'a) b (c',
        'Value error ()': 'Value error ()',
        'Value error ().': 'Value error ().',
        'Runtime error ()x': 'Runtime error ()x',
        'Value error (no close': 'Value error (no close',
        'Value error(X)': 'Value error(X)',
        'plain': 'plain',
      };
      vectors.forEach((raw, stripped) {
        expect(stripCoreDecoration(raw), stripped, reason: raw);
        expect(status(7, raw, true).message, stripped, reason: raw);
        expect(status(7, raw).message, raw, reason: 'verbatim: $raw');
      });
    });

    test('the interception payload belongs to the status 4', () {
      final point = BcInterception(
        const BcBaseTrajData(
          time: 1,
          px: 2,
          py: 3,
          pz: 4,
          vx: 5,
          vy: 6,
          vz: 7,
          mach: 8,
        ),
        BcTrajectoryData(
          time: 1,
          distanceFt: 2,
          velocityFps: 3,
          mach: 4,
          heightFt: 5,
          slantHeightFt: 6,
          dropAngleRad: 7,
          windageFt: 8,
          windageAngleRad: 9,
          slantDistanceFt: 10,
          angleRad: 11,
          densityRatio: 12,
          drag: 13,
          energyFtLb: 14,
          ogwLb: 15,
          flag: 16,
        ),
      );
      final e = BcException.fromStatus(
        code: 4,
        message: 'm',
        f64_0: 0,
        f64_1: 0,
        f64_2: 0,
        i32_0: 0,
        interception: point,
      );
      expect(e.interception, same(point));
    });

    test(
      'termination reasons: 1..4 are results, anything else is an error',
      () {
        expect(
          checkTerminationReason(1),
          BcTerminationReason.targetRangeReached,
        );
        expect(
          checkTerminationReason(4),
          BcTerminationReason.minimumAltitudeReached,
        );
        for (final r in [0, 5, 9, -1]) {
          expect(
            () => checkTerminationReason(r),
            throwsA(bcError(BcErrorKind.runtime)),
          );
        }
      },
    );
  });

  group('int32', () {
    test('indices are clamped, the other arguments are range-checked', () {
      expect(clampIndex(1 << 40), int32Max);
      expect(
        clampIndex(-(1 << 40)),
        -int32Max,
      ); // symmetric: the library normalises a negative index once
      expect(clampIndex(5), 5);
      expect(toInt32('x', int32Max), int32Max);
      expect(() => toInt32('x', int32Max + 1), throwsRangeError);
      expect(() => toInt32('x', int32Min - 1), throwsRangeError);
    });

    test('filter flags beyond int32 are a RangeError, not a wrapped value', () {
      final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
      addTearDown(engine.dispose);
      expect(
        () => engine.integrate(shot(), request(flags: 1 << 40)),
        throwsRangeError,
      );
    });
  });

  group('handles', () {
    test('dispose is idempotent, a use after dispose throws', () {
      final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
      expect(engine.isDisposed, isFalse);
      engine.integrate(shot(), request());
      engine.dispose();
      engine.dispose(); // twice: nothing happens
      expect(engine.isDisposed, isTrue);
      expect(() => engine.integrate(shot(), request()), throwsStateError);
      expect(() => engine.findApex(shot()), throwsStateError);
      expect(() => engine.stepStats, throwsStateError);
    });

    test('a trajectory sequence: append, copy out, clamped index, dispose', () {
      final seq = BcTrajSeq.create();
      expect(seq.length, 0);
      for (var i = 0; i < 4; i++) {
        seq.append(
          BcBaseTrajData(
            time: i * 0.1,
            px: i * 100.0,
            py: 0,
            pz: 0,
            vx: 2000.0 - i,
            vy: 0,
            vz: 0,
            mach: 1.1,
          ),
        );
      }
      expect(seq.length, 4);
      final list = seq.toList();
      expect(list.length, 4);
      expect(list[2].px, 200.0);
      expect(seq[-1].px, 300.0); // a negative index counts from the end
      expect(seq[2].time, closeTo(0.2, 1e-15));
      expect(() => seq[1 << 40], throwsA(bcError(BcErrorKind.outOfBounds)));
      seq.dispose();
      seq.dispose();
      expect(seq.isDisposed, isTrue);
      expect(() => seq.length, throwsStateError);
      expect(list.length, 4); // what was copied out stays
    });

    test(
      'an engine cannot be sent to another isolate: one engine per isolate',
      () async {
        final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
        addTearDown(engine.dispose);
        await expectLater(
          Isolate.run(() => engine.isDisposed),
          throwsA(anything),
        );
        // each isolate opens its own
        final rows = await Isolate.run(() {
          final own = BcNativeEngine.create(BcIntegrationMethod.rk4);
          try {
            return own.integrate(shot(), request()).trajectory.length;
          } finally {
            own.dispose();
          }
        });
        expect(rows, greaterThan(1));
      },
    );
  });

  group('borrowed rows', () {
    test('the rows of an integrate are copied out before the next one', () {
      final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
      addTearDown(engine.dispose);
      final first = engine.integrate(shot(), request());
      final snapshot = [for (final r in first.trajectory) r.distanceFt];
      final snapshotHeight = [for (final r in first.trajectory) r.heightFt];
      // another integrate on the same engine reuses the library's buffer: with other numbers, and a different count
      final second = engine.integrate(
        shot(elevationRad: 0.02, mv: 1800),
        request(range: 1500, step: 100),
      );
      expect(second.trajectory.length, isNot(first.trajectory.length));
      expect([for (final r in first.trajectory) r.distanceFt], snapshot);
      expect([for (final r in first.trajectory) r.heightFt], snapshotHeight);
    });

    test('dense steps are copied out too', () {
      final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
      addTearDown(engine.dispose);
      final seq = BcTrajSeq.create();
      addTearDown(seq.dispose);
      engine.integrate(shot(), request(), dense: seq);
      final steps = seq.toList();
      expect(steps.length, greaterThan(10));
      final times = [for (final s in steps) s.time];
      final other = BcTrajSeq.create();
      addTearDown(other.dispose);
      engine.integrate(
        shot(mv: 900),
        request(range: 600, step: 100),
        dense: other,
      );
      expect([for (final s in steps) s.time], times);
      expect(
        seq.length,
        steps.length,
      ); // the first sequence is not the engine's buffer
    });
  });

  group('tolerances and step statistics', () {
    test(
      'adaptive methods report accepted and rejected steps, tighter means more',
      () {
        final bc = BcLibC.open();
        addTearDown(bc.dispose);
        final s = shot(method: BcIntegrationMethod.dopri);
        final loose = bc.integrateDenseShot(s, request(rtol: 1e-3, atol: 1e-3));
        final tight = bc.integrateDenseShot(
          s,
          request(rtol: 1e-10, atol: 1e-10),
        );
        expect(loose.stats, isNotNull);
        expect(tight.stats!.accepted, greaterThan(loose.stats!.accepted));
        expect(loose.integrationStepCount, greaterThan(0));
        // the default (1e-6) lies between
        final dflt = bc.integrateDenseShot(s, request());
        expect(
          dflt.stats!.accepted,
          inInclusiveRange(loose.stats!.accepted, tight.stats!.accepted),
        );
        // the config's tolerances are used when the request has none
        final viaConfig = bc.integrateDenseShot(
          shot(
            method: BcIntegrationMethod.dopri,
            config: defaultConfig.copyWith(
              relativeTolerance: 1e-10,
              absoluteTolerance: 1e-10,
            ),
          ),
          request(),
        );
        expect(viaConfig.stats!.accepted, tight.stats!.accepted);
      },
    );

    test('fixed-step methods have none', () {
      final bc = BcLibC.open();
      addTearDown(bc.dispose);
      final r = bc.integrateDenseShot(shot(), request());
      expect(r.stats, isNull);
      expect(r.integrationStepCount, greaterThan(0));
    });

    test('invalid tolerances are an invalid-argument error', () {
      final bc = BcLibC.open();
      addTearDown(bc.dispose);
      final s = shot(method: BcIntegrationMethod.rkck);
      for (final bad in [0.0, -1.0, double.nan, double.infinity]) {
        expect(
          () => bc.integrateShot(s, request(rtol: bad)),
          throwsA(
            bcError(
              BcErrorKind.invalidArgument,
              contains('relative_tolerance'),
            ),
          ),
        );
      }
      expect(
        () => bc.integrateShot(s, request(atol: -1)),
        throwsA(
          bcError(BcErrorKind.invalidArgument, contains('absolute_tolerance')),
        ),
      );
      bc.integrateShot(
        s,
        request(atol: 0),
      ); // zero absolute tolerance is allowed
    });

    test('an engine that changed its tolerances goes back to the default', () {
      final bc = BcLibC.open();
      addTearDown(bc.dispose);
      final s = shot(method: BcIntegrationMethod.tsitouras);
      final a = bc.integrateDenseShot(s, request());
      bc.integrateDenseShot(s, request(rtol: 1e-3, atol: 1e-3));
      final b = bc.integrateDenseShot(s, request());
      expect(b.stats!.accepted, a.stats!.accepted);
      expect(b.stats!.rejected, a.stats!.rejected);
    });
  });

  group('wrapper-side argument checks', () {
    test(
      'a non-positive step multiplier is an invalid argument, NaN a runtime error',
      () {
        final bc = BcLibC.open();
        addTearDown(bc.dispose);
        expect(
          () => bc.integrateShot(
            shot(config: defaultConfig.copyWith(stepMultiplier: 0)),
            request(),
          ),
          throwsA(
            bcError(BcErrorKind.invalidArgument, contains('must be positive')),
          ),
        );
        expect(
          () => bc.integrateShot(
            shot(config: defaultConfig.copyWith(stepMultiplier: double.nan)),
            request(),
          ),
          throwsA(bcError(BcErrorKind.solverRuntime)),
        );
      },
    );

    test('a shot of another method than the engine is refused', () {
      final engine = BcNativeEngine.create(BcIntegrationMethod.rk4);
      addTearDown(engine.dispose);
      expect(
        () => engine.integrate(
          shot(method: BcIntegrationMethod.euler),
          request(),
        ),
        throwsArgumentError,
      );
    });
  });

  group('operations', () {
    test('every method runs every operation', () {
      final bc = BcLibC.open();
      addTearDown(bc.dispose);
      for (final m in BcIntegrationMethod.values) {
        final s = shot(method: m);
        final apex = bc.findApexShot(s);
        expect(apex.flag & 16, 16, reason: m.name);
        final mr = bc.findMaxRangeShot(s);
        expect(mr.maxRangeFt, greaterThan(10000), reason: m.name);
        final za = bc.findZeroAngleShot(s, 900);
        final zr = bc.findZeroAngleRidderShot(s, 900);
        expect(za, closeTo(zr, 1e-6), reason: m.name);
        final zp = bc.findZeroPointShot(s, 900);
        expect(zp.angleRad, closeTo(za, 1e-9), reason: m.name);
        expect(zp.point.distanceFt, closeTo(900, 0.5), reason: m.name);
        bc.findZeroPointRidderShot(s, 900);
        final at = bc.integrateAtShot(s, BcBaseTrajInterpKey.posX, 600);
        expect(at.rawData.px, closeTo(600, 1e-6), reason: m.name);
      }
    });

    test(
      'a close target has no trajectory point: the fast path is a solver error',
      () {
        final bc = BcLibC.open();
        addTearDown(bc.dispose);
        final s = shot(sightHeightFt: 0.2);
        // a target inside the sight height is solved geometrically: the angle is valid, no point is evaluated
        expect(
          () => bc.findZeroPointShot(s, 0.05),
          throwsA(bcError(BcErrorKind.solverRuntime, bcNoZeroPointMessage)),
        );
        expect(bc.findZeroAngleShot(s, 0.05), closeTo(1.3258, 1e-3));
        expect(
          bc.findZeroPointShot(s, 10.0).point.distanceFt,
          closeTo(10, 1e-6),
        );
      },
    );

    test(
      'a flight that stops short ends with its reason, the rows are kept',
      () {
        final bc = BcLibC.open();
        addTearDown(bc.dispose);
        final r = bc.integrateShot(
          shot(config: defaultConfig.copyWith(minimumVelocity: 2000)),
          request(range: 9000, step: 100),
        );
        expect(r.reason, BcTerminationReason.minimumVelocityReached);
        expect(r.trajectory, isNotEmpty);
      },
    );

    test('interpolation helpers are stateless', () {
      final bc = BcLibC.open();
      addTearDown(bc.dispose);
      final rows = bc
          .integrateShot(shot(), request(range: 1500, step: 100))
          .trajectory;
      final mid = bc.interpolateTrajectoryData(
        BcTrajectoryInterpKey.distance,
        (rows[1].distanceFt + rows[2].distanceFt) / 2,
        rows[0],
        rows[1],
        rows[2],
      );
      expect(mid.timeBetween(rows[1], rows[2]), isTrue);
    });
  });
}

extension on BcTrajectoryData {
  bool timeBetween(BcTrajectoryData a, BcTrajectoryData b) =>
      time > a.time && time < b.time;
}
