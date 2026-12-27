// Async counterpart to [Calculator].
//
// Mirrors the same three public methods (barrelElevationForTarget,
// setWeaponZero, fire) but returns Futures.
//
// Backed by a platform-conditional engine (see async_engine_io.dart /
// async_engine_web.dart): on native, each call runs on a fresh isolate so it
// doesn't block the caller's isolate; on web, the wasm module is loaded once
// (the only inherently async part — dart:js_interop module instantiation)
// and every call after that runs synchronously through it, since Isolate.run
// isn't available on web.
//
// ignore_for_file: implementation_imports
// Deliberately reaches into bclibc's lib/src — this package and
// bclibc are versioned and published together from the same monorepo.

import 'package:bclibc/ffi/bclibc_types.dart';
import 'package:bclibc/src/calculator_core.dart';
import 'package:bclibc/src/calculator_defaults.dart' show defaultConfig;
import 'package:bclibc/src/shot.dart';
import 'package:bclibc/src/trajectory_data.dart';
import 'package:bclibc/src/unit.dart';

import 'async_engine_io.dart'
    if (dart.library.js_interop) 'async_engine_web.dart'
    as engine;

class AsyncCalculator {
  final BcIntegrationMethod method;
  final BcConfig config;

  AsyncCalculator({this.method = BcIntegrationMethod.rk4, BcConfig? config})
    : config = config ?? defaultConfig;

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Async counterpart to [Calculator.barrelElevationForTarget].
  Future<Angular> barrelElevationForTarget(
    Shot shot,
    Distance targetDistance,
  ) => engine.asyncRun(
    (e) =>
        calcBarrelElevationForTarget(e, method, config, shot, targetDistance),
  );

  /// Async counterpart to [Calculator.aimingSolutionForTarget].
  Future<(Angular, Angular, TrajectoryData)> aimingSolutionForTarget(
    Shot shot,
    Distance targetDistance,
  ) => engine.asyncRun(
    (e) => calcAimingSolutionForTarget(e, method, config, shot, targetDistance),
  );

  /// Async counterpart to [Calculator.setWeaponZero].
  ///
  /// The zero-finding itself runs off-isolate (native) or through the loaded wasm engine (web); the resulting
  /// zero elevation is then applied to [shot] on the caller's isolate, since [shot] is mutated in place and
  /// mutations made inside a spawned isolate would not be visible here.
  Future<Angular> setWeaponZero(Shot shot, Distance zeroDistance) async {
    shot.checkCant(); // fail before solving
    final elevation = await barrelElevationForTarget(shot, zeroDistance);
    final total = Angular(
      elevation.in_(Unit.radian) + shot.lookAngle.in_(Unit.radian),
      Unit.radian,
    );
    return shot.weapon.zeroElevation = shot.pitchForElevation(total);
  }

  /// Async counterpart to [Calculator.fire].
  Future<HitResult> fire({
    required Shot shot,
    required Distance trajectoryRange,
    Distance? trajectoryStep,
    double timeStep = 0.0,
    int filterFlags = 8, // BCLIBCFFI_TrajFlag.BCLIBCFFI_TRAJ_FLAG_RANGE
    bool raiseRangeError = true,
    bool denseOutput = false,
    double? relativeTolerance,
    double? absoluteTolerance,
  }) => engine.asyncRun(
    (e) => calcFire(
      e,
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
    ),
  );

  /// Async counterpart to [Calculator.getAt].
  Future<TrajectoryData> getAt(
    HitResult hit,
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime = 0.0,
    int flag = 0,
  }) => engine.asyncRun(
    (e) => calcGetAt(
      e,
      method,
      config,
      hit,
      key,
      value,
      startFromTime: startFromTime,
      flag: flag,
    ),
  );

  /// Async counterpart to [Calculator.getAtDistance].
  Future<TrajectoryData> getAtDistance(HitResult hit, Distance distance) =>
      engine.asyncRun(
        (e) => calcGetAtDistance(e, method, config, hit, distance),
      );

  /// Async counterpart to [Calculator.findApex].
  Future<TrajectoryData> findApex(Shot shot) =>
      engine.asyncRun((e) => calcFindApex(e, method, config, shot));

  /// Async counterpart to [Calculator.findMaxRange].
  Future<(Distance, Angular)> findMaxRange(
    Shot shot, {
    double lowAngleDeg = 0.0,
    double highAngleDeg = 90.0,
  }) => engine.asyncRun(
    (e) => calcFindMaxRange(
      e,
      method,
      config,
      shot,
      lowAngleDeg: lowAngleDeg,
      highAngleDeg: highAngleDeg,
    ),
  );

  /// Async counterpart to [Calculator.zeroAngle].
  Future<Angular> zeroAngle(Shot shot, Distance distance) =>
      engine.asyncRun((e) => calcZeroAngle(e, method, config, shot, distance));

  /// Async counterpart to [Calculator.findZeroAngle].
  Future<Angular> findZeroAngle(
    Shot shot,
    Distance distance, {
    bool lofted = false,
  }) => engine.asyncRun(
    (e) => calcFindZeroAngle(e, method, config, shot, distance, lofted: lofted),
  );

  /// Async counterpart to [Calculator.zeroPoint].
  Future<(Angular, TrajectoryData)> zeroPoint(Shot shot, Distance distance) =>
      engine.asyncRun((e) => calcZeroPoint(e, method, config, shot, distance));

  /// Async counterpart to [Calculator.findZeroPoint].
  Future<(Angular, TrajectoryData)> findZeroPoint(
    Shot shot,
    Distance distance, {
    bool lofted = false,
  }) => engine.asyncRun(
    (e) => calcFindZeroPoint(e, method, config, shot, distance, lofted: lofted),
  );

  /// Async counterpart to [Calculator.integrateRawAt].
  Future<(BcBaseTrajData, TrajectoryData)> integrateRawAt(
    Shot shot,
    BcBaseTrajInterpKey key,
    double value,
  ) => engine.asyncRun(
    (e) => calcIntegrateRawAt(e, method, config, shot, key, value),
  );
}
