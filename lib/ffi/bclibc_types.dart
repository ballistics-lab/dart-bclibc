// Platform-agnostic value types shared by the native (dart:ffi) and web
// (dart:js_interop against the same C ABI) bclibc backends.
//
// Deliberately has no dart:ffi / dart:io / dart:js_interop imports so it can
// be imported from both bclibc_ffi.dart (native) and bclibc_ffi_web.dart
// (web) without either platform's backend leaking into the other.

// ============================================================================
// Enums (mirror BCLIBCFFI_* C enums; values must match bclibc_ffi.h exactly)
// ============================================================================

enum BcIntegrationMethod {
  rk4(0),
  euler(1),
  velocityVerlet(2),
  rkck(3),
  dopri(4),
  tsitouras(5);

  final int value;
  const BcIntegrationMethod(this.value);

  /// The embedded Runge-Kutta methods with step-size control (they take tolerances, see
  /// [BcEngine.integrateDenseShot]); the others have a fixed step.
  bool get isAdaptive => this == rkck || this == dopri || this == tsitouras;

  static BcIntegrationMethod fromValue(int value) => switch (value) {
    0 => rk4,
    1 => euler,
    2 => velocityVerlet,
    3 => rkck,
    4 => dopri,
    5 => tsitouras,
    _ => throw ArgumentError('Unknown value for BcIntegrationMethod: $value'),
  };
}

enum BcTerminationReason {
  noTerminate(0),
  targetRangeReached(1),
  minimumVelocityReached(2),
  maximumDropReached(3),
  minimumAltitudeReached(4),
  handlerRequestedStop(5);

  final int value;
  const BcTerminationReason(this.value);

  static BcTerminationReason fromValue(int value) => switch (value) {
    0 => noTerminate,
    1 => targetRangeReached,
    2 => minimumVelocityReached,
    3 => maximumDropReached,
    4 => minimumAltitudeReached,
    5 => handlerRequestedStop,
    _ => throw ArgumentError('Unknown value for BcTerminationReason: $value'),
  };
}

/// Interpolation key for [BcBaseTrajData] fields (see [BcLibC.integrateAtShot]-style calls).
enum BcBaseTrajInterpKey {
  time(0),
  mach(1),
  posX(2),
  posY(3),
  posZ(4),
  velX(5),
  velY(6),
  velZ(7);

  final int value;
  const BcBaseTrajInterpKey(this.value);
}

/// The field of a [BcTrajectoryData] row that is the independent variable of [BcEngine.interpolateTrajectoryData]
/// (`BCLIBCFFI_TrajectoryInterpKey`).
enum BcTrajectoryInterpKey {
  time(0),
  distance(1),
  velocity(2),
  mach(3),
  height(4),
  slantHeight(5),
  dropAngle(6),
  windage(7),
  windageAngle(8),
  slantDistance(9),
  angle(10),
  densityRatio(11),
  drag(12),
  energy(13),
  ogw(14),
  flag(15);

  final int value;
  const BcTrajectoryInterpKey(this.value);
}

/// `BCLIBCFFI_InterpMethod`.
enum BcInterpMethod {
  pchip(0),
  linear(1);

  final int value;
  const BcInterpMethod(this.value);
}

// ============================================================================
// Dart-side value types
// ============================================================================

/// The engine configuration (`BCLIBCFFI_Config`), plus the tolerances of the adaptive methods.
///
/// [relativeTolerance] and [absoluteTolerance] are the SciPy-style tolerances of the adaptive methods
/// ([BcIntegrationMethod.rkck], [BcIntegrationMethod.dopri], [BcIntegrationMethod.tsitouras]); they apply to EVERY
/// operation of such an engine and are ignored by the fixed-step methods. [relativeTolerance] must be finite and
/// positive, [absoluteTolerance] finite and non-negative; a call with anything else is a [BcException] of kind
/// [BcErrorKind.invalidArgument].
class BcConfig {
  final double stepMultiplier;
  final double zeroFindingAccuracy;
  final double minimumVelocity;
  final double maximumDrop;
  final int maxIterations;
  final double gravityConstant;
  final double minimumAltitude;
  final double relativeTolerance;
  final double absoluteTolerance;

  const BcConfig({
    this.stepMultiplier = 1.0,
    this.zeroFindingAccuracy = 0.000005,
    this.minimumVelocity = 50.0,
    this.maximumDrop = -10000.0,
    this.maxIterations = 40,
    this.gravityConstant = -9.80665 / 0.3048,
    this.minimumAltitude = -1500.0,
    this.relativeTolerance = 1e-6,
    this.absoluteTolerance = 1e-6,
  });

  /// A copy with the given members replaced.
  BcConfig copyWith({
    double? stepMultiplier,
    double? zeroFindingAccuracy,
    double? minimumVelocity,
    double? maximumDrop,
    int? maxIterations,
    double? gravityConstant,
    double? minimumAltitude,
    double? relativeTolerance,
    double? absoluteTolerance,
  }) => BcConfig(
    stepMultiplier: stepMultiplier ?? this.stepMultiplier,
    zeroFindingAccuracy: zeroFindingAccuracy ?? this.zeroFindingAccuracy,
    minimumVelocity: minimumVelocity ?? this.minimumVelocity,
    maximumDrop: maximumDrop ?? this.maximumDrop,
    maxIterations: maxIterations ?? this.maxIterations,
    gravityConstant: gravityConstant ?? this.gravityConstant,
    minimumAltitude: minimumAltitude ?? this.minimumAltitude,
    relativeTolerance: relativeTolerance ?? this.relativeTolerance,
    absoluteTolerance: absoluteTolerance ?? this.absoluteTolerance,
  );
}

class BcWind {
  final double velocityFps;
  final double directionFromRad;
  final double untilDistanceFt;
  final double maxDistanceFt;

  const BcWind({
    required this.velocityFps,
    required this.directionFromRad,
    this.untilDistanceFt = 1e9,
    this.maxDistanceFt = 1e9,
  });
}

class BcDragPoint {
  final double mach;
  final double cd;
  const BcDragPoint(this.mach, this.cd);
}

/// Shot descriptor in natural units (`BCLIBCFFI_Shot`).
///
/// All physics conversions (atmosphere density, Coriolis trig, PCHIP drag
/// curve, the Miller stability coefficient) are performed inside the library when the
/// shot is set on an engine; this class only carries the numbers.
///
/// [config] and [method] are engine state in the C ABI (`set_config`, `set_method`); they travel with the shot here so
/// that a backend can pick (or create) the engine of the method and set the config before every call.
///
/// [latitudeDeg] / [azimuthDeg]: pass double.nan to disable Coriolis (flat-fire only).
/// [pressureHpa] == 0: vacuum (zero drag).
class BcShot {
  final double bc;
  final double weightGrain;
  final double diameterInch;
  final double lengthInch;
  final double muzzleVelocityFps;
  final double sightHeightFt;
  final double twistInch;

  final double tempC;
  final double pressureHpa;
  final double altitudeFt;
  final double humidity;

  final List<BcDragPoint> dragTable;
  final List<BcWind> winds;

  final double lookAngleRad;
  final double barrelElevationRad;
  final double barrelAzimuthRad;
  final double cantAngleRad;

  final double latitudeDeg;
  final double azimuthDeg;

  final BcConfig config;
  final BcIntegrationMethod method;

  const BcShot({
    required this.bc,
    required this.weightGrain,
    required this.diameterInch,
    required this.lengthInch,
    required this.muzzleVelocityFps,
    required this.sightHeightFt,
    required this.twistInch,
    required this.tempC,
    required this.pressureHpa,
    required this.altitudeFt,
    this.humidity = 0.0,
    required this.dragTable,
    this.winds = const [],
    required this.lookAngleRad,
    required this.barrelElevationRad,
    this.barrelAzimuthRad = 0.0,
    this.cantAngleRad = 0.0,
    this.latitudeDeg = double.nan,
    this.azimuthDeg = double.nan,
    this.config = const BcConfig(),
    this.method = BcIntegrationMethod.rk4,
  });
}

class BcTrajectoryRequest {
  final double rangeLimitFt;
  final double rangeStepFt;
  final double timeStep;

  /// BCLIBCFFI_TrajFlag bitmask (may combine multiple flags via bitwise OR)
  final int filterFlags;

  /// Tolerances of the adaptive methods for this call: they replace [BcConfig.relativeTolerance] and
  /// [BcConfig.absoluteTolerance] (null: use the config's). Ignored by the fixed-step methods.
  final double? relativeTolerance, absoluteTolerance;

  const BcTrajectoryRequest({
    required this.rangeLimitFt,
    required this.rangeStepFt,
    this.timeStep = 0.0,
    this.filterFlags = 8, // BCLIBCFFI_TrajFlag.BCLIBCFFI_TRAJ_FLAG_RANGE
    this.relativeTolerance,
    this.absoluteTolerance,
  });
}

// ============================================================================
// Result types
// ============================================================================

class BcTrajectoryData {
  final double time, distanceFt, velocityFps, mach;
  final double heightFt, slantHeightFt, dropAngleRad;
  final double windageFt, windageAngleRad;
  final double slantDistanceFt, angleRad;
  final double densityRatio, drag;
  final double energyFtLb, ogwLb;
  final int flag; // BCLIBCFFI_TrajFlag

  const BcTrajectoryData({
    required this.time,
    required this.distanceFt,
    required this.velocityFps,
    required this.mach,
    required this.heightFt,
    required this.slantHeightFt,
    required this.dropAngleRad,
    required this.windageFt,
    required this.windageAngleRad,
    required this.slantDistanceFt,
    required this.angleRad,
    required this.densityRatio,
    required this.drag,
    required this.energyFtLb,
    required this.ogwLb,
    required this.flag,
  });
}

class BcBaseTrajData {
  final double time, px, py, pz, vx, vy, vz, mach;
  const BcBaseTrajData({
    required this.time,
    required this.px,
    required this.py,
    required this.pz,
    required this.vx,
    required this.vy,
    required this.vz,
    required this.mach,
  });
}

class BcMaxRangeResult {
  final double maxRangeFt;
  final double angleAtMaxRad;
  const BcMaxRangeResult(this.maxRangeFt, this.angleAtMaxRad);
}

/// Result of a lower-arc zero solve, including the point at the requested
/// target range.
class BcZeroPointResult {
  final double angleRad;
  final BcTrajectoryData point;
  const BcZeroPointResult(this.angleRad, this.point);
}

/// What [BcEngine.integrateShot] returns. [reason] is one of the four reasons a successful integration ends with
/// ([BcTerminationReason.targetRangeReached] .. [BcTerminationReason.minimumAltitudeReached]); any other value is a
/// [BcException]. [integrationStepCount] is the number of steps of this integration, [stats] the accepted and rejected
/// steps of an adaptive method (null for a fixed-step one).
class BcHitResult {
  final List<BcTrajectoryData> trajectory;
  final BcTerminationReason reason;
  final int integrationStepCount;
  final BcStepStats? stats;
  const BcHitResult(
    this.trajectory,
    this.reason, [
    this.integrationStepCount = 0,
    this.stats,
  ]);
}

class BcInterception {
  final BcBaseTrajData rawData;
  final BcTrajectoryData fullData;
  const BcInterception(this.rawData, this.fullData);
}

/// Accepted and rejected steps of an adaptive integration (`BCLIBCFFI_StepStats`).
class BcStepStats {
  final int accepted, rejected;
  const BcStepStats(this.accepted, this.rejected);
}

/// What [BcEngine.integrateDenseShot] returns: the filtered rows of [BcHitResult] and the accepted steps of the
/// integrator (dense output), in time order. [stats] is set for the adaptive methods only.
class BcDenseResult {
  final List<BcTrajectoryData> trajectory;
  final BcTerminationReason reason;
  final List<BcBaseTrajData> steps;
  final BcStepStats? stats;
  final int integrationStepCount;
  const BcDenseResult(
    this.trajectory,
    this.reason,
    this.steps,
    this.stats, [
    this.integrationStepCount = 0,
  ]);
}

// ============================================================================
// Engine contract
//
// Implemented by BcLibC (native, dart:ffi) and BcLibCWeb (web,
// dart:js_interop against the same BCLIBCFFI_* C ABI compiled to wasm), so
// Calculator's conversion logic can run unmodified against either backend.
//
// Each backend owns native engines (`BCLIBCFFI_Engine`), one per integration method, created on first use. An engine
// is used by one isolate (or, on the web, the one JavaScript thread): never share a backend object between isolates,
// open one in each. [dispose] destroys the native engines; any call after it throws a [StateError].
// ============================================================================

abstract class BcEngine {
  double getCorrection(double distanceFt, double offsetFt);
  double calculateEnergy(double bulletWeightGrain, double velocityFps);
  double calculateOgw(double bulletWeightGrain, double velocityFps);

  /// Destroys the native engines of this backend. Safe to call twice; the engine is unusable afterwards.
  void dispose();

  /// The apex of the trajectory as a full record flagged `TrajFlag.apex`.
  BcTrajectoryData findApexShot(BcShot shot);

  /// The maximum slant range along the look angle and the elevation that reaches it, searched between [lowAngleDeg]
  /// and [highAngleDeg] (degrees; the defaults are those of the Python spec, 0 and 90).
  BcMaxRangeResult findMaxRangeShot(
    BcShot shot, {
    double lowAngleDeg,
    double highAngleDeg,
  });

  /// The total barrel elevation (radians above the horizontal) that hits the line of sight [distanceFt] away (a SLANT
  /// distance along the look angle): Newton's method with Ridder's as the fallback (`zero_angle` of the Python spec).
  double findZeroAngleShot(BcShot shot, double distanceFt);

  /// The same with Ridder's method only (`find_zero_angle` of the Python spec): [lofted] selects the high arc.
  double findZeroAngleRidderShot(
    BcShot shot,
    double distanceFt, {
    bool lofted = false,
  });

  /// The zero angle and the terminal point of the iteration (Newton with Ridder's fallback, `zero_point`). A fast path
  /// (a target closer than the allowed zero error, a vertical shot, ...) evaluates no point: a [BcException] of kind
  /// [BcErrorKind.solverRuntime] with the message of the Python spec; use [findZeroAngleShot] for the angle alone.
  BcZeroPointResult findZeroPointShot(BcShot shot, double distanceFt);

  /// The same with Ridder's method only (`find_zero_point`).
  BcZeroPointResult findZeroPointRidderShot(
    BcShot shot,
    double distanceFt, {
    bool lofted = false,
  });

  BcHitResult integrateShot(BcShot shot, BcTrajectoryRequest request);

  /// Integrates until [key] reaches [targetValue]; a trajectory that never does is a [BcException] of kind
  /// [BcErrorKind.interception] whose [BcException.interception] holds the last valid point.
  BcInterception integrateAtShot(
    BcShot shot,
    BcBaseTrajInterpKey key,
    double targetValue,
  );

  /// [integrateShot] that also returns the accepted steps of the integrator (dense output), for any method. The
  /// adaptive methods run at the tolerances of [BcTrajectoryRequest] (or those of the shot's [BcConfig]).
  BcDenseResult integrateDenseShot(
    BcShot shot,
    BcTrajectoryRequest request, {
    double? relativeTolerance,
    double? absoluteTolerance,
  });

  /// The step where [key] reaches [value], interpolated in dense output ([steps], time-ordered: what
  /// [integrateDenseShot] returned), or the exact step when one matches. See `BCLIBCFFI_traj_get_at` for what
  /// [startFromTime] does (it does not restrict the search). A value beyond the stream is a [BcErrorKind.outOfBounds]
  /// error with the range of the stream; fewer than 3 steps, [BcErrorKind.domain].
  BcBaseTrajData denseGetAt(
    List<BcBaseTrajData> steps,
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime,
  });

  /// The step where the height above the line of sight at [lookAngleRad] reaches [value].
  BcBaseTrajData denseGetAtSlantHeight(
    List<BcBaseTrajData> steps,
    double lookAngleRad,
    double value,
  );

  /// The row where [key] has the value [value], interpolated from three rows ([t0], [t1], [t2], ordered by the key:
  /// what [BcDenseResult.trajectory] and [BcHitResult.trajectory] hold). Every field is interpolated, the key field is
  /// set to [value] and [flag] is the flag of the result. Two rows with the same key is a [BcErrorKind.domain] error.
  BcTrajectoryData interpolateTrajectoryData(
    BcTrajectoryInterpKey key,
    double value,
    BcTrajectoryData t0,
    BcTrajectoryData t1,
    BcTrajectoryData t2, {
    int flag,
    BcInterpMethod method,
  });

  /// The full record (distance, drop, windage, energy, ...) of one dense [step], with the atmosphere, drag and Coriolis
  /// data of [shot]; [flag] is the `BCLIBCFFI_TrajFlag` value stored in it.
  BcTrajectoryData trajectoryDataFromStep(
    BcShot shot,
    BcBaseTrajData step, {
    int flag,
  });
}

/// The kinds of failure of a call into bclibc: `BCLIBCFFI_Status`.
///
/// The reserved status 5 and any status this package does not know (a newer library) are [runtime]: an error of the
/// most general kind, never a success. [BcException.code] keeps the number.
enum BcErrorKind {
  solverRuntime(1),
  outOfRange(2),
  zeroFinding(3),
  interception(4),

  /// Inputs the operation cannot work with: a degenerate interpolation segment, too few points ([BcException.lhs], [BcException.rhs]).
  domain(6),

  /// An argument that is not acceptable: a drag table of fewer than 2 points, a tolerance out of range, an unknown key.
  invalidArgument(7),

  /// An index or a value outside the data: a key beyond the trajectory ([BcException.requestedValue],
  /// [BcException.minimumValue], [BcException.maximumValue]).
  outOfBounds(8),
  logic(9),
  runtime(10);

  final int code;
  const BcErrorKind(this.code);

  /// The kind of a status code; the reserved 5 and codes unknown to this package are [runtime].
  static BcErrorKind fromCode(int code) {
    for (final k in values) {
      if (k.code == code) return k;
    }
    return runtime;
  }
}

class BcException implements Exception {
  final int code; // BCLIBCFFI_Status
  final String message;
  // OutOfRange extras
  final double? requestedDistanceFt, maxRangeFt, lookAngleRad;
  // ZeroFinding extras
  final double? zeroFindingError, lastBarrelElevationRad;
  final int? iterationsCount;
  // OutOfBounds extras: the value or index asked for and the range the data allows
  final double? requestedValue, minimumValue, maximumValue;
  // Domain extras: the two values the operation could not tell apart or work with
  final double? lhs, rhs;

  /// The last valid point of an [BcErrorKind.interception] failure.
  final BcInterception? interception;

  const BcException({
    required this.code,
    required this.message,
    this.requestedDistanceFt,
    this.maxRangeFt,
    this.lookAngleRad,
    this.zeroFindingError,
    this.lastBarrelElevationRad,
    this.iterationsCount,
    this.requestedValue,
    this.minimumValue,
    this.maximumValue,
    this.lhs,
    this.rhs,
    this.interception,
  });

  /// The exception of a failed call, from the fields of `BCLIBCFFI_Error` (what `f64_0`..`f64_2` and `i32_0` mean
  /// depends on the code, see the table at `BCLIBCFFI_Error` in bclibc_ffi.h): shared by the native and the web
  /// backend, so both throw the same thing for the same failure.
  ///
  /// [code] is the status the function returned. The message is the library's, verbatim, except when [engineOperation]
  /// is set (the `BCLIBCFFI_engine_*` operations): then the core's kind prefix is stripped, see [stripCoreDecoration].
  /// [interception] is read by the caller only when the code is 4 (the Error struct keeps stale bytes otherwise).
  factory BcException.fromStatus({
    required int code,
    required String message,
    required double f64_0,
    required double f64_1,
    required double f64_2,
    required int i32_0,
    bool engineOperation = false,
    BcInterception? interception,
  }) {
    final text = engineOperation ? stripCoreDecoration(message) : message;
    return switch (BcErrorKind.fromCode(code)) {
      BcErrorKind.outOfRange => BcException(
        code: code,
        message: text,
        requestedDistanceFt: f64_0,
        maxRangeFt: f64_1,
        lookAngleRad: f64_2,
      ),
      BcErrorKind.zeroFinding => BcException(
        code: code,
        message: text,
        zeroFindingError: f64_0,
        lastBarrelElevationRad: f64_1,
        iterationsCount: i32_0,
      ),
      BcErrorKind.interception => BcException(
        code: code,
        message: text,
        interception: interception,
      ),
      BcErrorKind.outOfBounds => BcException(
        code: code,
        message: text,
        requestedValue: f64_0,
        minimumValue: f64_1,
        maximumValue: f64_2,
      ),
      BcErrorKind.domain => BcException(
        code: code,
        message: text,
        lhs: f64_0,
        rhs: f64_1,
      ),
      _ => BcException(code: code, message: text),
    };
  }

  /// An error that originates in this wrapper (an argument it rejects before calling the library), with the kind's
  /// status code.
  factory BcException.of(BcErrorKind kind, String message) =>
      BcException(code: kind.code, message: message);

  BcErrorKind get kind => BcErrorKind.fromCode(code);

  @override
  String toString() => 'BcException($code): $message';
}

/// The core puts a kind prefix on some messages (`Value error (X).`, `Runtime error (X)`). The messages of the
/// `BCLIBCFFI_engine_*` operations lose it here, by the rule of bclibc_ffi.h ("Error messages are verbatim"): for each
/// prefix `Value error (` and `Runtime error (`, when the message starts with it and has a `)` strictly after the
/// prefix, the result is the text between the prefix and the LAST `)` followed by what comes after that `)`; anything
/// else is returned unchanged. `Value error (X).` gives `X.`; `Value error (a) b (c)` gives `a) b (c`; `Value error ()`
/// and `Value error(X)` stay as they are.
String stripCoreDecoration(String message) {
  for (final prefix in const ['Value error (', 'Runtime error (']) {
    if (message.startsWith(prefix)) {
      final close = message.lastIndexOf(')');
      if (close > prefix.length) {
        return message.substring(prefix.length, close) +
            message.substring(close + 1);
      }
    }
  }
  return message;
}
