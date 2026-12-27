// Calculator — Dart port of the TypeScript Calculator class.
//
// Wraps BcLibC (FFI layer) with the same API surface as the WASM Calculator:
//   barrelElevationForTarget, setWeaponZero, fire
//
// Native-only (imports bclibc_ffi.dart, i.e. dart:ffi) — the actual
// conversion logic lives in calculator_core.dart so it can also be used by
// AsyncCalculator's web engine, which can't depend on this file.
//
// Usage:
//   final calc = Calculator();
//   final elev = calc.barrelElevationForTarget(shot, Distance.meter(1000));
//   calc.setWeaponZero(shot, Distance.meter(100));
//   final result = calc.fire(shot: shot, trajectoryRange: Distance.meter(1000));

import 'package:bclibc/ffi/bclibc_ffi.dart';
import 'package:bclibc/src/shot.dart';
import 'package:bclibc/src/trajectory_data.dart';
import 'package:bclibc/src/unit.dart';

import 'calculator_core.dart';
import 'calculator_defaults.dart';

export 'calculator_defaults.dart';

// ---------------------------------------------------------------------------
// Calculator
// ---------------------------------------------------------------------------

class Calculator {
  final BcIntegrationMethod method;
  final BcConfig config;

  late final BcEngine _engine;

  Calculator({this.method = BcIntegrationMethod.rk4, BcConfig? config})
    : config = config ?? defaultConfig {
    _engine = BcLibC.open();
  }

  /// Wraps an already-open [BcEngine] instead of opening the native library.
  Calculator.withEngine(
    BcEngine engine, {
    this.method = BcIntegrationMethod.rk4,
    BcConfig? config,
  }) : config = config ?? defaultConfig,
       _engine = engine;

  /// Destroys the native engines of this calculator. Safe to call twice; the calculator is unusable afterwards (they are
  /// also destroyed when the calculator is garbage collected).
  void dispose() => _engine.dispose();

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Returns the barrel elevation (relative to look-angle) needed to hit
  /// a target at [targetDistance].
  Angular barrelElevationForTarget(Shot shot, Distance targetDistance) =>
      calcBarrelElevationForTarget(
        _engine,
        method,
        config,
        shot,
        targetDistance,
      );

  /// Returns the vertical hold, windage, and target-range trajectory point.
  ///
  /// The point is retained by the native zero solver, avoiding a separate
  /// trajectory integration after the zero angle has been found.
  (Angular, Angular, TrajectoryData) aimingSolutionForTarget(
    Shot shot,
    Distance targetDistance,
  ) => calcAimingSolutionForTarget(
    _engine,
    method,
    config,
    shot,
    targetDistance,
  );

  /// Zeros the weapon by storing the required barrel elevation in
  /// [Weapon.zeroElevation] and resetting [shot.relativeAngle] to zero.
  ///
  /// Any subsequent [Shot] that uses the same [Weapon] instance will
  /// automatically inherit the zero elevation, matching the JS-library
  /// behaviour where `weapon.zeroElevation` is mutable.
  Angular setWeaponZero(Shot shot, Distance zeroDistance) {
    final elev = barrelElevationForTarget(shot, zeroDistance);
    shot.weapon.zeroElevation = elev;
    shot.relativeAngle = Angular.radian(0);
    return elev;
  }

  /// Fires a shot and returns the full trajectory as a [HitResult].
  ///
  /// [trajectoryRange] and [trajectoryStep] accept a [Distance] object or
  /// a raw number in the preferred distance unit.
  HitResult fire({
    required Shot shot,
    required Distance trajectoryRange,
    Distance? trajectoryStep,
    double timeStep = 0.0,
    int filterFlags = 8, // BCLIBCFFI_TrajFlag.BCLIBCFFI_TRAJ_FLAG_RANGE
    bool raiseRangeError = true,
    bool denseOutput = false,
    double? relativeTolerance,
    double? absoluteTolerance,
  }) => calcFire(
    _engine,
    method,
    config,
    shot: shot,
    trajectoryRange: trajectoryRange,
    trajectoryStep: trajectoryStep,
    timeStep: timeStep,
    filterFlags: filterFlags,
    raiseRangeError: raiseRangeError,
    denseOutput: denseOutput,
    relativeTolerance: relativeTolerance,
    absoluteTolerance: absoluteTolerance,
  );

  /// The point of [hit] where [key] reaches [value], interpolated in its dense output (fire with `denseOutput: true`).
  /// See [calcGetAt].
  TrajectoryData getAt(
    HitResult hit,
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime = 0.0,
    int flag = 0,
  }) => calcGetAt(
    _engine,
    method,
    config,
    hit,
    key,
    value,
    startFromTime: startFromTime,
    flag: flag,
  );

  /// The point of [hit] at [distance], interpolated: in its dense output when it has one, else between its rows
  /// ([HitResult.getAtDistance] is the nearest row). See [calcGetAtDistance].
  TrajectoryData getAtDistance(HitResult hit, Distance distance) =>
      calcGetAtDistance(_engine, method, config, hit, distance);

  /// The apex of the flight as a record flagged `TrajFlag.apex`. See [calcFindApex].
  TrajectoryData findApex(Shot shot) =>
      calcFindApex(_engine, method, config, shot);

  /// The maximum slant range along the look angle and the elevation that reaches it, searched between [lowAngleDeg] and
  /// [highAngleDeg]. See [calcFindMaxRange].
  (Distance, Angular) findMaxRange(
    Shot shot, {
    double lowAngleDeg = 0.0,
    double highAngleDeg = 90.0,
  }) => calcFindMaxRange(
    _engine,
    method,
    config,
    shot,
    lowAngleDeg: lowAngleDeg,
    highAngleDeg: highAngleDeg,
  );

  /// The TOTAL barrel elevation that hits the line of sight [distance] away. See [calcZeroAngle].
  Angular zeroAngle(Shot shot, Distance distance) =>
      calcZeroAngle(_engine, method, config, shot, distance);

  /// [zeroAngle] by Ridder's method only; [lofted] selects the high arc. See [calcFindZeroAngle].
  Angular findZeroAngle(Shot shot, Distance distance, {bool lofted = false}) =>
      calcFindZeroAngle(
        _engine,
        method,
        config,
        shot,
        distance,
        lofted: lofted,
      );

  /// The total elevation and the point of the iteration that found it. See [calcZeroPoint].
  (Angular, TrajectoryData) zeroPoint(Shot shot, Distance distance) =>
      calcZeroPoint(_engine, method, config, shot, distance);

  /// [zeroPoint] by Ridder's method only. See [calcFindZeroPoint].
  (Angular, TrajectoryData) findZeroPoint(
    Shot shot,
    Distance distance, {
    bool lofted = false,
  }) => calcFindZeroPoint(
    _engine,
    method,
    config,
    shot,
    distance,
    lofted: lofted,
  );

  /// Integrates until [key] reaches [value]: the interpolated raw step and its record. See [calcIntegrateRawAt].
  (BcBaseTrajData, TrajectoryData) integrateRawAt(
    Shot shot,
    BcBaseTrajInterpKey key,
    double value,
  ) => calcIntegrateRawAt(_engine, method, config, shot, key, value);
}
