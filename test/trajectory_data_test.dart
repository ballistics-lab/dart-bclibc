// The value types of a result: TrajFlag, TrajectoryData, TrajectoryRangeException and the HitResult views.
//
// The expectations are the documented rules of the types (and, for the flag names, the output of `TrajFlag.name` of
// py_ballisticcalc, the spec); the rows are synthetic, so that no number here is a recorded output of the engine.
// test/hit_result_test.dart (events and samples of coincident rows) is not repeated; this file is about the rest.
//
//   dart test test/trajectory_data_test.dart
@TestOn('vm')
library;

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

Shot makeShot() => Shot(
  weapon: Weapon(),
  ammo: Ammo(
    dm: DragModel(
      bc: 0.2,
      dragTable: const [(mach: 0.0, cd: 0.2)],
      weight: Weight.grain(100),
      diameter: Distance.inch(0.3),
      length: Distance.inch(1),
    ),
    mv: Velocity.fps(2000),
  ),
);

/// A row at [time] and [distanceFt]; every other field is a distinct number, so that a copy that mixes them up is seen.
TrajectoryData row(double time, int flag, {double distanceFt = 0}) =>
    TrajectoryData(
      time: time,
      distance: Distance.foot(distanceFt),
      velocity: Velocity.fps(2000 - time),
      mach: 1.5,
      height: Distance.foot(1.25),
      slantHeight: Distance.foot(2.5),
      dropAngle: Angular.radian(0.125),
      windage: Distance.foot(0.75),
      windageAngle: Angular.radian(0.0625),
      slantDistance: Distance.foot(distanceFt + 3),
      angle: Angular.radian(0.03125),
      densityRatio: 0.98,
      drag: 0.21,
      energy: Energy.footPound(1500),
      ogw: Weight.pound(0.5),
      flag: flag,
    );

const range = 8;
const zeroUp = 1;
const zeroDown = 2;
const machFlag = 4;
const apex = 16;
const mrt = 32;

void main() {
  group('TrajFlag', () {
    test('the values of the spec', () {
      expect(TrajFlag.values.map((f) => f.value), [0, 1, 2, 3, 4, 8, 16, 32]);
      expect(
        TrajFlag.zero.value,
        TrajFlag.zeroUp.value | TrajFlag.zeroDown.value,
      );
    });

    test(
      'getName: the names of the spec for the single flags and the combinations without ZERO and MRT',
      () {
        // TrajFlag.name of py_ballisticcalc
        expect(TrajFlag.getName(0), 'NONE');
        expect(TrajFlag.getName(1), 'ZERO_UP');
        expect(TrajFlag.getName(2), 'ZERO_DOWN');
        expect(TrajFlag.getName(4), 'MACH');
        expect(TrajFlag.getName(8), 'RANGE');
        expect(TrajFlag.getName(16), 'APEX');
        expect(TrajFlag.getName(12), 'MACH|RANGE');
        expect(TrajFlag.getName(24), 'RANGE|APEX');
        expect(TrajFlag.getName(5), 'ZERO_UP|MACH');
        expect(TrajFlag.getName(6), 'ZERO_DOWN|MACH');
        expect(TrajFlag.getName(64), 'UNKNOWN'); // no known bit
      },
    );
  });

  group('TrajectoryData', () {
    test(
      'formatted: the time, the mach and the flag in the format of the spec, the quantities as strings',
      () {
        final r = row(1.23456, range | apex, distanceFt: 300);
        final f = r.formatted();
        expect(f.length, 8);
        expect(f[0], '1.235 s'); // `f"{time:.3f} s"`
        expect(f[1], r.distance.toString());
        expect(f[2], r.velocity.toString());
        expect(f[3], '1.50 mach'); // `f"{mach:.2f} mach"`
        expect(f[4], r.height.toString());
        expect(f[5], r.windage.toString());
        expect(f[6], r.dropAngle.toString());
        expect(f[7], 'RANGE|APEX');
        expect(row(0, 0).formatted().last, 'NONE');
      },
    );

    test('copyWithFlag changes the flag and nothing else', () {
      final r = row(2, range, distanceFt: 100);
      final c = r.copyWithFlag(range | machFlag);
      expect(c.flag, range | machFlag);
      expect(r.flag, range); // the original is untouched
      expect(c, isNot(same(r)));
      expect(c.time, r.time);
      expect(c.distance.in_(Unit.foot), 100);
      expect(c.velocity.in_(Unit.fps), 1998);
      expect(c.mach, 1.5);
      expect(c.height.in_(Unit.foot), 1.25);
      expect(c.slantHeight.in_(Unit.foot), 2.5);
      expect(c.dropAngle.in_(Unit.radian), 0.125);
      expect(c.windage.in_(Unit.foot), 0.75);
      expect(c.windageAngle.in_(Unit.radian), 0.0625);
      expect(c.slantDistance.in_(Unit.foot), 103);
      expect(c.angle.in_(Unit.radian), 0.03125);
      expect(c.densityRatio, 0.98);
      expect(c.drag, 0.21);
      expect(c.energy.in_(Unit.footPound), 1500);
      expect(c.ogw.in_(Unit.pound), 0.5);
    });
  });

  group('TrajectoryRangeException', () {
    test('describes the three ways a flight stops short, with its rows', () {
      final rows = [row(0, range), row(1, range)];
      final cases = {
        BcTerminationReason.minimumVelocityReached: 'Minimum velocity reached',
        BcTerminationReason.maximumDropReached: 'Maximum drop reached',
        BcTerminationReason.minimumAltitudeReached: 'Minimum altitude reached',
      };
      cases.forEach((reason, text) {
        final e = TrajectoryRangeException(reason, rows);
        expect(e.reason, reason);
        expect(e.description, text);
        expect(e.toString(), 'TrajectoryRangeException: $text');
        expect(e.records, same(rows));
        expect(e, isA<Exception>());
      });
    });

    test('any other reason is described by its name', () {
      const e = TrajectoryRangeException(
        BcTerminationReason.handlerRequestedStop,
        [],
      );
      expect(e.description, 'Terminated: handlerRequestedStop');
      expect(
        e.toString(),
        'TrajectoryRangeException: Terminated: handlerRequestedStop',
      );
      expect(
        const TrajectoryRangeException(
          BcTerminationReason.noTerminate,
          [],
        ).description,
        'Terminated: noTerminate',
      );
    });
  });

  group('HitResult', () {
    HitResult rangeRows({int flags = range}) => HitResult(makeShot(), [
      row(0, range, distanceFt: 0),
      row(1, range, distanceFt: 100),
      row(2, range, distanceFt: 200),
      row(3, range, distanceFt: 300),
    ], filterFlags: flags);

    test('defaults: no error, no reason, no steps, no dense output', () {
      final hit = HitResult(makeShot(), [row(0, range)]);
      expect(hit.filterFlags, 0);
      expect(hit.error, isNull);
      expect(hit.terminationReason, isNull);
      expect(hit.integrationStepCount, 0);
      expect(hit.stepStats, isNull);
      expect(hit.denseSteps, isNull);
      expect(hit.shot, isNotNull);
      expect(hit.isNotEmpty, isTrue);
    });

    test(
      'it is an Iterable of its rows, indexable, and the rows cannot be changed',
      () {
        final hit = rangeRows();
        expect(hit.length, 4);
        expect(hit.first.time, 0);
        expect(hit.last.time, 3);
        expect(hit[2].distance.in_(Unit.foot), 200);
        expect(hit.map((r) => r.time).toList(), [0, 1, 2, 3]);
        expect(hit.toList(), hit.records);
        // the list given to the constructor is copied, the views are unmodifiable
        final source = [row(0, range), row(1, range)];
        final copy = HitResult(makeShot(), source);
        source.add(row(2, range));
        expect(copy.length, 2);
        expect(() => copy.records.add(row(9, range)), throwsUnsupportedError);
        expect(() => copy.events.add(row(9, apex)), throwsUnsupportedError);
        // ignore: deprecated_member_use_from_same_package
        expect(copy.trajectory, copy.records);
      },
    );

    test('a result without rows has no samples and no events', () {
      final hit = HitResult(
        makeShot(),
        const [],
        error: const BcException(code: 7, message: 'x'),
      );
      expect(hit.isEmpty, isTrue);
      expect(hit.samples, isEmpty);
      expect(hit.events, isEmpty);
      expect(hit.error, isA<BcException>());
    });

    test('dense steps are kept, in order, and cannot be changed', () {
      final steps = [
        for (var i = 0; i < 3; i++)
          BcBaseTrajData(
            time: i * 0.1,
            px: i * 10.0,
            py: 0,
            pz: 0,
            vx: 100,
            vy: 0,
            vz: 0,
            mach: 1100,
          ),
      ];
      final hit = HitResult(makeShot(), [row(0, range)], denseSteps: steps);
      expect(hit.denseSteps!.map((s) => s.px), [0, 10, 20]);
      expect(() => hit.denseSteps!.add(steps.first), throwsUnsupportedError);
    });

    test(
      'getAtDistance is the first row at or beyond the distance, the last row beyond them all',
      () {
        final hit = rangeRows();
        expect(hit.getAtDistance(Distance.foot(0)).time, 0);
        expect(
          hit.getAtDistance(Distance.foot(-50)).time,
          0,
        ); // before the first: the first
        expect(
          hit.getAtDistance(Distance.foot(100)).time,
          1,
        ); // a row at the distance
        expect(
          hit.getAtDistance(Distance.foot(100.5)).time,
          2,
        ); // between: the next one
        expect(hit.getAtDistance(Distance.foot(299.999)).time, 3);
        expect(hit.getAtDistance(Distance.foot(300)).time, 3);
        expect(
          hit.getAtDistance(Distance.foot(1e6)).time,
          3,
        ); // beyond: the last
        // any unit of distance
        expect(
          hit.getAtDistance(Distance.meter(30.4)).time,
          1,
        ); // 99.7 ft: the row at 100 ft
      },
    );

    test(
      'flag: the first exact row with a scheduled flag, the first event row with an event flag; null when none',
      () {
        final hit = HitResult(makeShot(), [
          row(0, range, distanceFt: 0),
          row(0.5, zeroUp, distanceFt: 50),
          row(1, range, distanceFt: 100),
          row(1.5, zeroDown | machFlag, distanceFt: 150),
          row(2, range, distanceFt: 200),
          row(2.5, mrt, distanceFt: 250),
        ], filterFlags: range | zeroUp | zeroDown | machFlag | mrt | apex);
        expect(hit.flag(TrajFlag.range)!.time, 0);
        expect(hit.flag(TrajFlag.zeroUp)!.time, 0.5);
        expect(hit.flag(TrajFlag.zeroDown)!.time, 1.5);
        expect(hit.flag(TrajFlag.zero)!.time, 0.5); // either of the two
        expect(hit.flag(TrajFlag.mach)!.time, 1.5);
        expect(hit.flag(TrajFlag.mrt)!.time, 2.5);
        expect(hit.flag(TrajFlag.apex), isNull); // requested, not found
        expect(hit.events.map((r) => r.time), [0.5, 1.5, 2.5]);
      },
    );

    test(
      'zeros: the rows with a ZERO flag; a StateError when it was not requested or nothing crossed',
      () {
        final none = rangeRows(flags: range | zeroUp | zeroDown);
        expect(
          () => none.zeros,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains("Can't find zero"),
            ),
          ),
        );
        expect(
          () => rangeRows().zeros,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('was not requested'),
            ),
          ),
        );
        final hit = HitResult(makeShot(), [
          row(0, range),
          row(0.2, zeroUp),
          row(1, range),
          row(1.4, machFlag),
          row(1.8, zeroDown),
          row(2, range),
        ], filterFlags: range | zeroUp | zeroDown | machFlag);
        expect(hit.zeros.map((r) => r.time), [0.2, 1.8]);
        expect(() => hit.zeros.add(row(5, zeroUp)), throwsUnsupportedError);
      },
    );

    test('a flag that was not requested is a StateError that names it', () {
      final hit = rangeRows();
      expect(
        () => hit.flag(TrajFlag.mach),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'MACH was not requested in trajectory.',
          ),
        ),
      );
      expect(() => hit.flag(TrajFlag.zeroUp), throwsStateError);
      expect(() => hit.flag(TrajFlag.mrt), throwsStateError);
    });

    group('samples', () {
      const all = range | zeroUp | zeroDown | machFlag | apex | mrt;

      test(
        'a row without a flag is a scheduled sample (a time step); a row of events only is not',
        () {
          final hit = HitResult(makeShot(), [
            row(0, range),
            row(0.5, 0),
            row(1, range),
            row(1.2, machFlag),
            row(2, range),
          ], filterFlags: all);
          expect(hit.samples.map((r) => r.time), [0, 0.5, 1, 2]);
          expect(hit.events.map((r) => r.time), [1.2]);
          expect(
            hit.samples.every((r) => r.flag & machFlag == 0),
            isTrue,
          ); // 1.2 is not at the instant of a sample
        },
      );

      test(
        'an event is added to the sample of its instant, whatever its kind; the rows themselves are not changed',
        () {
          final hit = HitResult(makeShot(), [
            row(0, range),
            row(1, range),
            row(1, zeroDown),
            row(1, mrt),
            row(2, range),
            row(2, machFlag),
          ], filterFlags: all);
          expect(hit.length, 6);
          expect(hit.samples.map((r) => r.flag), [
            range,
            range | zeroDown | mrt,
            range | machFlag,
          ]);
          expect(hit.records.map((r) => r.flag), [
            range,
            range,
            zeroDown,
            mrt,
            range,
            machFlag,
          ]);
          // the projected sample keeps the other fields of the row
          expect(hit.samples[1].velocity.in_(Unit.fps), 1999);
        },
      );

      test('the same instant is to 1e-6 s, or to 1e-3 of the time', () {
        HitResult at(double sample, double event) => HitResult(makeShot(), [
          row(0, range),
          row(sample, range),
          row(event, apex),
        ], filterFlags: all);
        // absolute: near zero time
        expect(at(1e-9, 5e-7).samples[1].flag, range | apex);
        expect(at(1e-9, 2e-6).samples[1].flag, range);
        // relative: 1000 s and 1000.5 s are 5e-4 of the time apart, 1002 s is 2e-3
        expect(at(1000, 1000.5).samples[1].flag, range | apex);
        expect(at(1000, 1002).samples[1].flag, range);
      });

      test(
        'an event before the first sample or after the last is projected on them only at their instant',
        () {
          final hit = HitResult(makeShot(), [
            row(1, range),
            row(2, range),
            row(1e-7 + 1, apex),
            row(2.0 + 1e-7, machFlag),
          ], filterFlags: all);
          expect(hit.samples.map((r) => r.flag), [
            range | apex,
            range | machFlag,
          ]);
          final far = HitResult(makeShot(), [
            row(1, range),
            row(2, range),
            row(0.2, apex),
            row(5, machFlag),
          ], filterFlags: all);
          expect(far.samples.map((r) => r.flag), [range, range]);
          expect(far.events.map((r) => r.time), [0.2, 5]);
        },
      );

      test('an event goes to the nearer of the two samples around it', () {
        final hit = HitResult(
          makeShot(),
          // 10.0 and 10.4 are neither of them within 1e-3 of the event at 10.2, so nobody takes it
          [row(10, range), row(10.4, range), row(10.2, apex)],
          filterFlags: all,
        );
        expect(hit.samples.map((r) => r.flag), [range, range]);
        final near = HitResult(makeShot(), [
          row(10, range),
          row(10.0004, range),
          row(10.0003, apex),
        ], filterFlags: all);
        expect(near.samples.map((r) => r.flag), [range, range | apex]);
        final nearLeft = HitResult(makeShot(), [
          row(10, range),
          row(10.0004, range),
          row(10.0001, apex),
        ], filterFlags: all);
        expect(nearLeft.samples.map((r) => r.flag), [range | apex, range]);
      });

      test('a result of events only has no samples', () {
        final hit = HitResult(makeShot(), [
          row(1, apex),
          row(2, machFlag),
        ], filterFlags: all);
        expect(hit.samples, isEmpty);
        expect(hit.events.length, 2);
      });
    });
  });
}
