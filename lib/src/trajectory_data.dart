import 'dart:math' as math;

import 'package:bclibc/ffi/bclibc_types.dart'
    show BcBaseTrajData, BcStepStats, BcTerminationReason;
import 'package:bclibc/src/unit.dart';
import 'package:bclibc/src/shot.dart';

enum TrajFlag {
  none(0),
  zeroUp(1),
  zeroDown(2),
  zero(3),
  mach(4),
  range(8),
  apex(16),
  mrt(32);

  final int value;
  const TrajFlag(this.value);

  // The names of `TrajFlag` of py_ballisticcalc, by ascending value (ZERO and ALL are names of their own, as in the spec).
  static const _names = <(int, String)>[
    (1, 'ZERO_UP'),
    (2, 'ZERO_DOWN'),
    (3, 'ZERO'),
    (4, 'MACH'),
    (8, 'RANGE'),
    (16, 'APEX'),
    (31, 'ALL'),
    (32, 'MRT'),
  ];

  /// The name of a flag value, as `TrajFlag.name` of the spec: a value that is a flag itself (0, 1, 2, 3, 4, 8, 16, 31,
  /// 32) gives its name, anything else the names of the flags it contains joined with `|` (ZERO_UP and ZERO_DOWN
  /// together are `ZERO`, the other flags are listed as they are), or `UNKNOWN` when it contains none.
  static String getName(int flagValue) {
    if (flagValue == 0) return 'NONE';
    for (final (bit, name) in _names) {
      if (flagValue == bit) return name;
    }
    final parts = [
      for (final (bit, name) in _names)
        if (flagValue & bit == bit) name,
    ];
    if (parts.contains('ZERO_UP') && parts.contains('ZERO_DOWN')) {
      parts
        ..remove('ZERO_UP')
        ..remove('ZERO_DOWN');
    }
    return parts.isEmpty ? 'UNKNOWN' : parts.join('|');
  }
}

class TrajectoryData {
  final double time;
  final Distance distance;
  final Velocity velocity;
  final double mach;
  final Distance height;
  final Distance slantHeight;
  final Angular dropAngle;
  final Distance windage;
  final Angular windageAngle;
  final Distance slantDistance;
  final Angular angle;
  final double densityRatio;
  final double drag;
  final Energy energy;
  final Weight ogw;
  final int flag;

  TrajectoryData({
    required this.time,
    required this.distance,
    required this.velocity,
    required this.mach,
    required this.height,
    required this.slantHeight,
    required this.dropAngle,
    required this.windage,
    required this.windageAngle,
    required this.slantDistance,
    required this.angle,
    required this.densityRatio,
    required this.drag,
    required this.energy,
    required this.ogw,
    required this.flag,
  });

  List<String> formatted() {
    return [
      "${time.toStringAsFixed(3)} s",
      distance.toString(),
      velocity.toString(),
      "${mach.toStringAsFixed(2)} mach",
      height.toString(),
      windage.toString(),
      dropAngle.toString(),
      TrajFlag.getName(flag),
    ];
  }

  TrajectoryData copyWithFlag(int flag) => TrajectoryData(
    time: time,
    distance: distance,
    velocity: velocity,
    mach: mach,
    height: height,
    slantHeight: slantHeight,
    dropAngle: dropAngle,
    windage: windage,
    windageAngle: windageAngle,
    slantDistance: slantDistance,
    angle: angle,
    densityRatio: densityRatio,
    drag: drag,
    energy: energy,
    ogw: ogw,
    flag: flag,
  );
}

/// The flight ended before the requested range: the minimum velocity, the maximum drop or the minimum altitude of the
/// engine config was reached (`RangeError` of py_ballisticcalc). The rows up to there are in [records]; they are also
/// in [HitResult.records] of the result when it is returned instead of thrown (`raiseRangeError: false`).
class TrajectoryRangeException implements Exception {
  final BcTerminationReason reason;
  final List<TrajectoryData> records;
  const TrajectoryRangeException(this.reason, this.records);

  String get description => switch (reason) {
    BcTerminationReason.minimumVelocityReached => 'Minimum velocity reached',
    BcTerminationReason.maximumDropReached => 'Maximum drop reached',
    BcTerminationReason.minimumAltitudeReached => 'Minimum altitude reached',
    _ => 'Terminated: ${reason.name}',
  };

  @override
  String toString() => 'TrajectoryRangeException: $description';
}

class HitResult extends Iterable<TrajectoryData> {
  static final _eventFlags =
      TrajFlag.zero.value |
      TrajFlag.mach.value |
      TrajFlag.apex.value |
      TrajFlag.mrt.value;
  static const _sameInstantRelativeTolerance = 1e-3;
  static const _sameInstantAbsoluteTolerance = 1e-6;

  final Shot shot;
  final List<TrajectoryData> records;
  final int filterFlags;
  final Exception? error;

  /// Why the integration ended (null for a result that failed: see [error]). A [TrajectoryRangeException] is in [error]
  /// when it ended before the requested range.
  final BcTerminationReason? terminationReason;

  /// The number of integration steps of this run, and, for an adaptive method, how many were accepted and rejected.
  final int integrationStepCount;
  final BcStepStats? stepStats;

  /// The accepted steps of the integrator (dense output), in time order; null unless the shot was fired with
  /// `denseOutput: true`. `Calculator.getAt` / `getAtDistance` interpolate in them (the interpolation is the library's).
  final List<BcBaseTrajData>? denseSteps;

  HitResult(
    this.shot,
    List<TrajectoryData> records, {
    this.filterFlags = 0,
    this.error,
    List<BcBaseTrajData>? denseSteps,
    this.terminationReason,
    this.integrationStepCount = 0,
    this.stepStats,
  }) : records = List.unmodifiable(records),
       denseSteps = denseSteps == null ? null : List.unmodifiable(denseSteps);

  /// Exact physical event roots (ZERO, MACH, APEX, and MRT).
  late final List<TrajectoryData> events = List.unmodifiable(
    records.where((row) => (row.flag & _eventFlags) != 0),
  );

  /// Scheduled samples, with an event flag attached only at the same instant.
  late final List<TrajectoryData> samples = _buildSamples();

  @Deprecated('Use records for exact results or samples for scheduled output.')
  List<TrajectoryData> get trajectory => records;

  @override
  int get length => records.length;

  @override
  Iterator<TrajectoryData> get iterator => records.iterator;

  TrajectoryData operator [](int index) => records[index];

  List<TrajectoryData> _buildSamples() {
    final scheduled = records
        .where(
          (row) =>
              (row.flag & TrajFlag.range.value) != 0 ||
              (row.flag & _eventFlags) == 0,
        )
        .toList();
    if (scheduled.isEmpty) return const [];

    final projected = List<TrajectoryData>.of(scheduled);
    for (final event in events) {
      final index = _nearestSampleIndex(scheduled, event.time);
      if (_isSameInstant(scheduled[index].time, event.time)) {
        final sample = projected[index];
        projected[index] = sample.copyWithFlag(sample.flag | event.flag);
      }
    }
    return List.unmodifiable(projected);
  }

  int _nearestSampleIndex(List<TrajectoryData> scheduled, double time) {
    var right = 0;
    while (right < scheduled.length && scheduled[right].time < time) {
      right++;
    }
    if (right == 0) return 0;
    if (right == scheduled.length) return scheduled.length - 1;
    final left = right - 1;
    return time - scheduled[left].time < scheduled[right].time - time
        ? left
        : right;
  }

  bool _isSameInstant(double first, double second) {
    final difference = (first - second).abs();
    return difference <= _sameInstantAbsoluteTolerance ||
        difference <=
            _sameInstantRelativeTolerance * math.max(first.abs(), second.abs());
  }

  void _checkFlag(TrajFlag requested) {
    if ((filterFlags & requested.value) == 0) {
      throw StateError(
        '${TrajFlag.getName(requested.value)} was not requested in trajectory.',
      );
    }
  }

  /// Returns the first exact row matching [requested], or null when absent.
  TrajectoryData? flag(TrajFlag requested) {
    _checkFlag(requested);
    final rows = (requested.value & _eventFlags) != 0 ? events : records;
    for (final row in rows) {
      if ((row.flag & requested.value) != 0) return row;
    }
    return null;
  }

  /// The first row at or beyond [d] (the last row when [d] is beyond them): the nearest row, not an interpolated
  /// point. `Calculator.getAtDistance` interpolates, in the dense output of the integrator when there is one and between
  /// the rows otherwise.
  TrajectoryData getAtDistance(Distance d) {
    final target = d.in_(Unit.foot);
    final index = records.indexWhere(
      (step) => step.distance.in_(Unit.foot) >= target,
    );
    if (index == -1) {
      return records.last;
    }
    return records[index];
  }

  List<TrajectoryData> get zeros {
    _checkFlag(TrajFlag.zero);
    final result = events
        .where((step) => (step.flag & TrajFlag.zero.value) != 0)
        .toList();
    if (result.isEmpty) throw StateError("Can't find zero crossing points");
    return List.unmodifiable(result);
  }
}
