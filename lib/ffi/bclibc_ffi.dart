// ignore_for_file: dangling_library_doc_comments
/// Thin Dart wrapper over the bclibc C ABI v3 (`bclibc_ffi.h`, `BCLIBCFFI_*`), native side (dart:ffi).
///
/// The library owns the engines: [BcNativeEngine] is a `BCLIBCFFI_Engine` (method, config, shot, integrator), [BcTrajSeq]
/// a `BCLIBCFFI_TrajSeq` (dense trajectory), each destroyed exactly once, by `dispose()` or, if that was not called, by a
/// `NativeFinalizer` when the object is collected. Nothing here computes anything ballistic: a call uploads the config
/// and the shot (`set_config`, `set_shot`), runs one `BCLIBCFFI_engine_*` operation and copies the result out.
///
/// The rules it follows (they are those of the header and of py_ballisticcalc.ctypes / js-ballistics):
///  * the version and the layout of the library are checked before it is used ([BcLibC.open]);
///  * the rows `engine_integrate` returns are borrowed from the engine (valid until its next integrate): they are
///    copied into Dart objects before anything else is called on the engine;
///  * one engine is used by one isolate at a time. An engine (a [Finalizable]) cannot be sent to another isolate; open a
///    [BcLibC] in each isolate that needs one;
///  * a status that is not 0 is an exception ([BcException]), the reserved status 5 and unknown ones included; the
///    message is the library's, verbatim, except that the core's kind prefix is stripped from the messages of engine
///    operations;
///  * int32 arguments that do not fit are a [RangeError], an index is clamped.
///
/// Usage:
///   final bc = BcLibC.open();
///   final hit = bc.integrateShot(shot, request);
///   bc.dispose();

import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

import 'bclibc_abi.dart';
import 'bclibc_bindings.g.dart';
import 'bclibc_types.dart';

export 'bclibc_abi.dart' show BcAbiMismatchError;
export 'bclibc_types.dart';

// ============================================================================
// Reading the library's structs
// ============================================================================

// ffi.Array<ffi.Char> → Dart String (null-terminated)
String _charArrayToString(ffi.Array<ffi.Char> arr, int maxLen) {
  final codes = <int>[];
  for (var i = 0; i < maxLen; i++) {
    final c = arr[i];
    if (c == 0) break;
    codes.add(c);
  }
  return String.fromCharCodes(codes);
}

BcTrajectoryData _trajDataFromNative(BCLIBCFFI_TrajectoryData s) =>
    BcTrajectoryData(
      time: s.time,
      distanceFt: s.distance_ft,
      velocityFps: s.velocity_fps,
      mach: s.mach,
      heightFt: s.height_ft,
      slantHeightFt: s.slant_height_ft,
      dropAngleRad: s.drop_angle_rad,
      windageFt: s.windage_ft,
      windageAngleRad: s.windage_angle_rad,
      slantDistanceFt: s.slant_distance_ft,
      angleRad: s.angle_rad,
      densityRatio: s.density_ratio,
      drag: s.drag,
      energyFtLb: s.energy_ft_lb,
      ogwLb: s.ogw_lb,
      flag: s.flag,
    );

BcBaseTrajData _baseTrajFromNative(BCLIBCFFI_BaseTrajData s) => BcBaseTrajData(
  time: s.time,
  px: s.px,
  py: s.py,
  pz: s.pz,
  vx: s.vx,
  vy: s.vy,
  vz: s.vz,
  mach: s.mach,
);

/// The exception of a failed call. [status] is what the function returned (the same value as `err.code`). The
/// interception payload is read only for the status 4: on any other code the struct keeps the caller's old bytes.
BcException _exceptionFrom(
  int status,
  BCLIBCFFI_Error err, {
  bool engineOperation = false,
}) => BcException.fromStatus(
  code: status,
  message: _charArrayToString(err.message, 512),
  f64_0: err.f64_0,
  f64_1: err.f64_1,
  f64_2: err.f64_2,
  i32_0: err.i32_0,
  engineOperation: engineOperation,
  interception: status == BCLIBCFFI_Status.BCLIBCFFI_ERR_INTERCEPTION.value
      ? BcInterception(
          _baseTrajFromNative(err.raw_data),
          _trajDataFromNative(err.full_data),
        )
      : null,
);

/// Throws the exception of a failed non-engine call (set-up, sequence and interpolation functions: the message is
/// verbatim).
Never _throwFromError(int status, BCLIBCFFI_Error err) =>
    throw _exceptionFrom(status, err);

/// Throws the exception of a failed `BCLIBCFFI_engine_*` operation (the core's kind prefix is stripped).
Never _throwFromEngineError(int status, BCLIBCFFI_Error err) =>
    throw _exceptionFrom(status, err, engineOperation: true);

// ============================================================================
// Writing the library's structs
// ============================================================================

void _fillBaseTraj(BCLIBCFFI_BaseTrajData d, BcBaseTrajData s) {
  d.time = s.time;
  d.px = s.px;
  d.py = s.py;
  d.pz = s.pz;
  d.vx = s.vx;
  d.vy = s.vy;
  d.vz = s.vz;
  d.mach = s.mach;
}

void _fillTraj(BCLIBCFFI_TrajectoryData d, BcTrajectoryData s) {
  d.time = s.time;
  d.distance_ft = s.distanceFt;
  d.velocity_fps = s.velocityFps;
  d.mach = s.mach;
  d.height_ft = s.heightFt;
  d.slant_height_ft = s.slantHeightFt;
  d.drop_angle_rad = s.dropAngleRad;
  d.windage_ft = s.windageFt;
  d.windage_angle_rad = s.windageAngleRad;
  d.slant_distance_ft = s.slantDistanceFt;
  d.angle_rad = s.angleRad;
  d.density_ratio = s.densityRatio;
  d.drag = s.drag;
  d.energy_ft_lb = s.energyFtLb;
  d.ogw_lb = s.ogwLb;
  d.flag = s.flag;
}

void _fillConfig(BCLIBCFFI_Config c, BcConfig config) {
  c.cStepMultiplier = config.stepMultiplier;
  c.cZeroFindingAccuracy = config.zeroFindingAccuracy;
  c.cMinimumVelocity = config.minimumVelocity;
  c.cMaximumDrop = config.maximumDrop;
  c.cMaxIterations = toInt32('maxIterations', config.maxIterations);
  c.cGravityConstant = config.gravityConstant;
  c.cMinimumAltitude = config.minimumAltitude;
}

/// Fills the shot. `calc_step` is NaN: `set_shot` resolves it to the method's default step times `cStepMultiplier`, with
/// the method and the config of the engine (set before).
void _fillShot(BCLIBCFFI_Shot p, BcShot s, Arena arena) {
  p.bc = s.bc;
  p.weight_grain = s.weightGrain;
  p.diameter_inch = s.diameterInch;
  p.length_inch = s.lengthInch;
  p.muzzle_velocity_fps = s.muzzleVelocityFps;
  p.sight_height_ft = s.sightHeightFt;
  p.twist_inch = s.twistInch;
  p.temp_c = s.tempC;
  p.pressure_hpa = s.pressureHpa;
  p.altitude_ft = s.altitudeFt;
  p.humidity = s.humidity;
  p.look_angle_rad = s.lookAngleRad;
  p.barrel_elevation_rad = s.barrelElevationRad;
  p.barrel_azimuth_rad = s.barrelAzimuthRad;
  p.cant_angle_rad = s.cantAngleRad;
  p.latitude_deg = s.latitudeDeg;
  p.azimuth_deg = s.azimuthDeg;
  p.calc_step = double.nan;

  final table = s.dragTable;
  if (table.isEmpty) {
    p.mach_data = ffi.nullptr;
    p.cd_data = ffi.nullptr;
    p.drag_table_size = 0;
  } else {
    final mach = arena<ffi.Double>(table.length);
    final cd = arena<ffi.Double>(table.length);
    for (var i = 0; i < table.length; i++) {
      mach[i] = table[i].mach;
      cd[i] = table[i].cd;
    }
    p.mach_data = mach;
    p.cd_data = cd;
    p.drag_table_size = table.length;
  }

  final winds = s.winds;
  if (winds.isEmpty) {
    p.winds = ffi.nullptr;
    p.wind_count = 0;
  } else {
    final ws = arena<BCLIBCFFI_Wind>(winds.length);
    for (var i = 0; i < winds.length; i++) {
      ws[i].velocity_fps = winds[i].velocityFps;
      ws[i].direction_from_rad = winds[i].directionFromRad;
      ws[i].until_distance_ft = winds[i].untilDistanceFt;
      ws[i].max_distance_ft = winds[i].maxDistanceFt;
    }
    p.winds = ws;
    p.wind_count = winds.length;
  }
}

/// The steps as a C array in the [arena]. Never NULL, also for no steps: a NULL `steps` is an invalid argument of the
/// library, while an empty one is its "fewer than 3 steps" answer.
ffi.Pointer<BCLIBCFFI_BaseTrajData> _stepsToNative(
  List<BcBaseTrajData> steps,
  Arena arena,
) {
  final a = arena<BCLIBCFFI_BaseTrajData>(steps.isEmpty ? 1 : steps.length);
  for (var i = 0; i < steps.length; i++) {
    _fillBaseTraj(a[i], steps[i]);
  }
  return a;
}

// ============================================================================
// Version and layout
// ============================================================================

/// The `BCLIBCFFI_get_layout` table as the Dart structs lay themselves out: `sizeof` of each struct, then the offset of
/// each member, in the order of [bcLayoutStructs]. dart:ffi has no `offsetof`, so each member is written with a mark
/// (the smallest subnormal double, the integer 1, the address 1) into a zeroed buffer and the first byte that is not
/// zero is its offset; a nested struct member is the offset of its first member.
List<int> nativeLayoutValues() {
  const mark =
      5e-324; // the double with the bit pattern 1: its first byte is set, at the offset of the member
  final out = <int>[];

  void struct<T extends ffi.NativeType>(
    String name,
    int size,
    ffi.Pointer<T> p,
    List<void Function()> setters,
  ) {
    final members = bcLayoutStructs[name]!;
    if (members.length != setters.length) {
      throw StateError(
        '$name: ${setters.length} members probed, ${members.length} listed',
      );
    }
    out.add(size);
    final bytes = p.cast<ffi.Uint8>();
    for (final set in setters) {
      for (var i = 0; i < size; i++) {
        bytes[i] = 0;
      }
      set();
      var offset = -1;
      for (var i = 0; i < size; i++) {
        if (bytes[i] != 0) {
          offset = i;
          break;
        }
      }
      if (offset < 0) {
        throw StateError('$name: a member did not change the struct');
      }
      out.add(offset);
    }
  }

  final base = calloc<BCLIBCFFI_BaseTrajData>();
  final traj = calloc<BCLIBCFFI_TrajectoryData>();
  final error = calloc<BCLIBCFFI_Error>();
  final config = calloc<BCLIBCFFI_Config>();
  final wind = calloc<BCLIBCFFI_Wind>();
  final shot = calloc<BCLIBCFFI_Shot>();
  final maxRange = calloc<BCLIBCFFI_MaxRangeResult>();
  final zeroPoint = calloc<BCLIBCFFI_ZeroPointResult>();
  final zeroInit = calloc<BCLIBCFFI_ZeroInit>();
  final stats = calloc<BCLIBCFFI_StepStats>();
  try {
    final b = base.ref;
    struct('BaseTrajData', ffi.sizeOf<BCLIBCFFI_BaseTrajData>(), base, [
      () => b.time = mark,
      () => b.px = mark,
      () => b.py = mark,
      () => b.pz = mark,
      () => b.vx = mark,
      () => b.vy = mark,
      () => b.vz = mark,
      () => b.mach = mark,
    ]);
    final t = traj.ref;
    struct('TrajectoryData', ffi.sizeOf<BCLIBCFFI_TrajectoryData>(), traj, [
      () => t.time = mark,
      () => t.distance_ft = mark,
      () => t.velocity_fps = mark,
      () => t.mach = mark,
      () => t.height_ft = mark,
      () => t.slant_height_ft = mark,
      () => t.drop_angle_rad = mark,
      () => t.windage_ft = mark,
      () => t.windage_angle_rad = mark,
      () => t.slant_distance_ft = mark,
      () => t.angle_rad = mark,
      () => t.density_ratio = mark,
      () => t.drag = mark,
      () => t.energy_ft_lb = mark,
      () => t.ogw_lb = mark,
      () => t.flag = 1,
      () => t.reserved = 1,
    ]);
    final e = error.ref;
    struct('Error', ffi.sizeOf<BCLIBCFFI_Error>(), error, [
      () => e.code = 1,
      () => e.reserved0 = 1,
      () => e.message[0] = 1,
      () => e.f64_0 = mark,
      () => e.f64_1 = mark,
      () => e.f64_2 = mark,
      () => e.i32_0 = 1,
      () => e.reserved1 = 1,
      () => e.raw_data.time = mark,
      () => e.full_data.time = mark,
    ]);
    final c = config.ref;
    struct('Config', ffi.sizeOf<BCLIBCFFI_Config>(), config, [
      () => c.cStepMultiplier = mark,
      () => c.cZeroFindingAccuracy = mark,
      () => c.cMinimumVelocity = mark,
      () => c.cMaximumDrop = mark,
      () => c.cMaxIterations = 1,
      () => c.reserved = 1,
      () => c.cGravityConstant = mark,
      () => c.cMinimumAltitude = mark,
    ]);
    final w = wind.ref;
    struct('Wind', ffi.sizeOf<BCLIBCFFI_Wind>(), wind, [
      () => w.velocity_fps = mark,
      () => w.direction_from_rad = mark,
      () => w.until_distance_ft = mark,
      () => w.max_distance_ft = mark,
    ]);
    final s = shot.ref;
    final one = ffi.Pointer<ffi.Double>.fromAddress(1);
    struct('Shot', ffi.sizeOf<BCLIBCFFI_Shot>(), shot, [
      () => s.bc = mark,
      () => s.weight_grain = mark,
      () => s.diameter_inch = mark,
      () => s.length_inch = mark,
      () => s.muzzle_velocity_fps = mark,
      () => s.sight_height_ft = mark,
      () => s.twist_inch = mark,
      () => s.temp_c = mark,
      () => s.pressure_hpa = mark,
      () => s.altitude_ft = mark,
      () => s.humidity = mark,
      () => s.look_angle_rad = mark,
      () => s.barrel_elevation_rad = mark,
      () => s.barrel_azimuth_rad = mark,
      () => s.cant_angle_rad = mark,
      () => s.latitude_deg = mark,
      () => s.azimuth_deg = mark,
      () => s.calc_step = mark,
      () => s.drag_table_size = 1,
      () => s.wind_count = 1,
      () => s.mach_data = one,
      () => s.cd_data = one,
      () => s.winds = ffi.Pointer<BCLIBCFFI_Wind>.fromAddress(1),
    ]);
    final m = maxRange.ref;
    struct('MaxRangeResult', ffi.sizeOf<BCLIBCFFI_MaxRangeResult>(), maxRange, [
      () => m.max_range_ft = mark,
      () => m.angle_at_max_rad = mark,
    ]);
    final z = zeroPoint.ref;
    struct(
      'ZeroPointResult',
      ffi.sizeOf<BCLIBCFFI_ZeroPointResult>(),
      zeroPoint,
      [
        () => z.angle_rad = mark,
        () => z.point.time = mark,
        () => z.has_point = 1,
        () => z.reserved = 1,
      ],
    );
    final zi = zeroInit.ref;
    struct('ZeroInit', ffi.sizeOf<BCLIBCFFI_ZeroInit>(), zeroInit, [
      () => zi.status = 1,
      () => zi.reserved = 1,
      () => zi.look_angle_rad = mark,
      () => zi.slant_range_ft = mark,
      () => zi.target_x_ft = mark,
      () => zi.target_y_ft = mark,
      () => zi.start_height_ft = mark,
    ]);
    final st = stats.ref;
    struct('StepStats', ffi.sizeOf<BCLIBCFFI_StepStats>(), stats, [
      () => st.integration_step_count = 1,
      () => st.accepted = 1,
      () => st.rejected = 1,
      () => st.reserved = 1,
    ]);
  } finally {
    for (final p in [
      base,
      traj,
      error,
      config,
      wind,
      shot,
      maxRange,
      zeroPoint,
      zeroInit,
      stats,
    ]) {
      calloc.free(p);
    }
  }
  return out;
}

/// The library's own layout table (`BCLIBCFFI_get_layout`): all of its values, however many it has.
List<int> libraryLayoutValues() {
  final count = BCLIBCFFI_get_layout(ffi.nullptr, 0);
  if (count <= 0) return const [];
  final buf = calloc<ffi.Int32>(count);
  try {
    BCLIBCFFI_get_layout(buf, count);
    return [for (var i = 0; i < count; i++) buf[i]];
  } finally {
    calloc.free(buf);
  }
}

/// The library's version string (`BCLIBCFFI_get_version`).
String libraryVersion() => BCLIBCFFI_get_version().cast<Utf8>().toDartString();

/// Throws a [BcAbiMismatchError] unless the loaded library is the C ABI this wrapper was generated for: the version rule,
/// then the layout rule (the first `BCLIBCFFI_LAYOUT_FIELD_COUNT` values of `BCLIBCFFI_get_layout` equal the layout of
/// the Dart structs). [version] and [layout] are for tests; by default they are the library's.
void verifyLibrary({String? version, List<int>? layout}) {
  // the constants of the bindings and the rules agree (they are generated from the header the rules were written for)
  assert(BCLIBCFFI_ABI_VERSION_MAJOR == bcAbiVersionMajor);
  assert(BCLIBCFFI_ABI_VERSION_MINOR == bcAbiVersionMinor);
  assert(BCLIBCFFI_LAYOUT_FIELD_COUNT == bcLayoutFieldCount);
  checkAbiVersion(
    version ?? libraryVersion(),
    major: BCLIBCFFI_ABI_VERSION_MAJOR,
    minor: BCLIBCFFI_ABI_VERSION_MINOR,
  );
  checkLayout(
    layout ?? libraryLayoutValues(),
    nativeLayoutValues(),
    fieldCount: BCLIBCFFI_LAYOUT_FIELD_COUNT,
  );
}

// ============================================================================
// Handles
// ============================================================================

// The finalizers get the address of the library's destroy functions (`void(T*)`, NULL-safe), so the handle is destroyed
// by the VM when its owner is collected, without a Dart callback.
final ffi.NativeFinalizer _engineFinalizer = ffi.NativeFinalizer(
  ffi.Native.addressOf<
        ffi.NativeFunction<ffi.Void Function(ffi.Pointer<BCLIBCFFI_Engine>)>
      >(BCLIBCFFI_engine_destroy)
      .cast(),
);
final ffi.NativeFinalizer _seqFinalizer = ffi.NativeFinalizer(
  ffi.Native.addressOf<
        ffi.NativeFunction<ffi.Void Function(ffi.Pointer<BCLIBCFFI_TrajSeq>)>
      >(BCLIBCFFI_traj_seq_destroy)
      .cast(),
);

// what the VM is told about the native memory behind a handle (a hint for the garbage collector)
const int _engineExternalSize = 64 * 1024;
const int _seqExternalSize = 16 * 1024;

/// A dense trajectory: a `BCLIBCFFI_TrajSeq` owned by the library, destroyed once by [dispose] or, if that was not
/// called, when this object is collected. The steps the library hands out ([toList], [operator []], ...) are copied.
///
/// A sequence is used by one isolate; it cannot be sent to another one (it is a [Finalizable]).
class BcTrajSeq implements ffi.Finalizable {
  ffi.Pointer<BCLIBCFFI_TrajSeq> _handle;

  BcTrajSeq._(this._handle) {
    _seqFinalizer.attach(
      this,
      _handle.cast(),
      detach: this,
      externalSize: _seqExternalSize,
    );
  }

  /// `traj_seq_create`.
  factory BcTrajSeq.create() => using((arena) {
    final out = arena<ffi.Pointer<BCLIBCFFI_TrajSeq>>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_seq_create(out, err);
    if (st != 0) _throwFromError(st, err.ref);
    final handle = out.value;
    if (handle == ffi.nullptr) {
      throw BcException.of(
        BcErrorKind.runtime,
        'BCLIBCFFI_traj_seq_create returned no handle',
      );
    }
    return BcTrajSeq._(handle);
  });

  /// Whether [dispose] was called.
  bool get isDisposed => _handle == ffi.nullptr;

  /// Destroys the native sequence. Idempotent: a second call does nothing.
  void dispose() {
    final handle = _handle;
    if (handle == ffi.nullptr) return;
    _handle = ffi.nullptr;
    _seqFinalizer.detach(this);
    BCLIBCFFI_traj_seq_destroy(handle);
  }

  /// The handle for a call into the library: a [StateError] after [dispose], so a destroyed handle never reaches it.
  ffi.Pointer<BCLIBCFFI_TrajSeq> get _live {
    if (_handle == ffi.nullptr) {
      throw StateError('trajectory sequence is disposed');
    }
    return _handle;
  }

  /// The number of steps.
  int get length => BCLIBCFFI_traj_seq_length(_live);

  /// `traj_seq_append`.
  void append(BcBaseTrajData step) => using((arena) {
    final p = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    _fillBaseTraj(p.ref, step);
    final st = BCLIBCFFI_traj_seq_append(_live, p, err);
    if (st != 0) _throwFromError(st, err.ref);
  });

  /// All the steps, copied out of the library's buffer (which is borrowed: valid until the next append, an integrate
  /// into this sequence, or destroy).
  List<BcBaseTrajData> toList() => using((arena) {
    final count = arena<ffi.Int32>();
    final data = BCLIBCFFI_traj_seq_data(_live, count);
    final n = count.value;
    if (n <= 0 || data == ffi.nullptr) return <BcBaseTrajData>[];
    return List<BcBaseTrajData>.generate(
      n,
      (i) => _baseTrajFromNative(data[i]),
    );
  });

  /// The step at [index]; a negative index counts from the end (the library normalises it once). An index outside the
  /// data is a [BcErrorKind.outOfBounds] error; one outside 32 bits is clamped, so it is out of bounds like any other.
  BcBaseTrajData operator [](int index) => using((arena) {
    final out = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_seq_get(_live, clampIndex(index), out, err);
    if (st != 0) _throwFromError(st, err.ref);
    return _baseTrajFromNative(out.ref);
  });

  /// `traj_seq_get_at`: the step where [key] equals [value] (the exact step, or the Hermite interpolant of the
  /// bracketing one).
  BcBaseTrajData getAt(
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime = 0.0,
  }) => using((arena) {
    final out = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_seq_get_at(
      _live,
      key.value,
      value,
      startFromTime,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _baseTrajFromNative(out.ref);
  });

  /// `traj_seq_get_at_slant_height`.
  BcBaseTrajData getAtSlantHeight(double lookAngleRad, double value) =>
      using((arena) {
        final out = arena<BCLIBCFFI_BaseTrajData>();
        final err = arena<BCLIBCFFI_Error>();
        final st = BCLIBCFFI_traj_seq_get_at_slant_height(
          _live,
          lookAngleRad,
          value,
          out,
          err,
        );
        if (st != 0) _throwFromError(st, err.ref);
        return _baseTrajFromNative(out.ref);
      });

  /// `traj_seq_interpolate_at`: interpolates around the step [index] (a negative index counts from the end, normalised
  /// once by the library).
  BcBaseTrajData interpolateAt(
    int index,
    BcBaseTrajInterpKey key,
    double value,
  ) => using((arena) {
    final out = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_seq_interpolate_at(
      _live,
      clampIndex(index),
      key.value,
      value,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _baseTrajFromNative(out.ref);
  });
}

/// An engine of the library (`BCLIBCFFI_Engine`) for one integration method: created with the method, destroyed once by
/// [dispose] or, if that was not called, by a `NativeFinalizer` when this object is collected.
///
/// Every operation uploads the config and the shot first (the engine keeps no state of ours: a search overwrites the
/// aim of the engine's shot, and `set_method` resets the tolerances of an adaptive method), then runs one
/// `BCLIBCFFI_engine_*` function. Use after [dispose] is a [StateError]; [dispose] twice is fine.
///
/// An engine is used by one isolate at a time and cannot be sent to another one (it is a [Finalizable]).
class BcNativeEngine implements ffi.Finalizable {
  /// The integration method of this engine (`set_method`, once, at creation).
  final BcIntegrationMethod method;

  ffi.Pointer<BCLIBCFFI_Engine> _handle;

  // the tolerances the core holds (set_method installed 1e-6 / 1e-6); set_tolerances is called only when they change
  double _rtol = 1e-6, _atol = 1e-6;

  BcNativeEngine._(this.method, this._handle) {
    _engineFinalizer.attach(
      this,
      _handle.cast(),
      detach: this,
      externalSize: _engineExternalSize,
    );
  }

  /// `engine_create` and `set_method`. A failed creation leaves nothing to destroy.
  factory BcNativeEngine.create(BcIntegrationMethod method) {
    final handle = using((arena) {
      final out = arena<ffi.Pointer<BCLIBCFFI_Engine>>();
      final err = arena<BCLIBCFFI_Error>();
      final st = BCLIBCFFI_engine_create(out, err);
      if (st != 0) _throwFromError(st, err.ref);
      return out.value;
    });
    if (handle == ffi.nullptr) {
      throw BcException.of(
        BcErrorKind.runtime,
        'BCLIBCFFI_engine_create returned no handle',
      );
    }
    final engine = BcNativeEngine._(method, handle);
    try {
      using((arena) {
        final err = arena<BCLIBCFFI_Error>();
        final st = BCLIBCFFI_engine_set_method(handle, method.value, err);
        if (st != 0) _throwFromError(st, err.ref);
      });
    } on Object {
      engine.dispose();
      rethrow;
    }
    return engine;
  }

  /// Whether [dispose] was called.
  bool get isDisposed => _handle == ffi.nullptr;

  /// Destroys the native engine. Idempotent: a second call does nothing.
  void dispose() {
    final handle = _handle;
    if (handle == ffi.nullptr) return;
    _handle = ffi.nullptr;
    _engineFinalizer.detach(this);
    BCLIBCFFI_engine_destroy(handle);
  }

  ffi.Pointer<BCLIBCFFI_Engine> get _live {
    if (_handle == ffi.nullptr) throw StateError('engine is disposed');
    return _handle;
  }

  /// `engine_get_method`.
  int get methodValue => BCLIBCFFI_engine_get_method(_live);

  // ── set-up ─────────────────────────────────────────────────────────────────

  /// What a call needs before its operation: the step and the tolerances are checked (before anything is set), then the
  /// tolerances of an adaptive method (they are the config's, or [relativeTolerance] / [absoluteTolerance] over them,
  /// on EVERY operation), then the config, then the shot. The method is the engine's own: a shot of another method is
  /// a mistake of the caller.
  void _upload(
    BcShot shot,
    Arena arena, {
    double? relativeTolerance,
    double? absoluteTolerance,
  }) {
    final h = _live;
    if (shot.method != method) {
      throw ArgumentError(
        'a shot of the method ${shot.method.name} was given to an engine of ${method.name}',
      );
    }
    final config = shot.config;
    checkCalcStep(method, config.stepMultiplier);
    final adaptive = method.isAdaptive;
    final rtol = relativeTolerance ?? config.relativeTolerance;
    final atol = absoluteTolerance ?? config.absoluteTolerance;
    if (adaptive) checkTolerances(rtol, atol);
    final err = arena<BCLIBCFFI_Error>();
    if (adaptive && (rtol != _rtol || atol != _atol)) {
      final st = BCLIBCFFI_engine_set_tolerances(h, rtol, atol, err);
      if (st != 0) _throwFromError(st, err.ref);
      _rtol = rtol;
      _atol = atol;
    }
    final cfg = arena<BCLIBCFFI_Config>();
    _fillConfig(cfg.ref, config);
    var st = BCLIBCFFI_engine_set_config(h, cfg, err);
    if (st != 0) _throwFromError(st, err.ref);
    final p = arena<BCLIBCFFI_Shot>();
    _fillShot(p.ref, shot, arena);
    st = BCLIBCFFI_engine_set_shot(h, p, err);
    if (st != 0) _throwFromError(st, err.ref);
  }

  // ── operations ─────────────────────────────────────────────────────────────

  /// `engine_integrate`. The rows are borrowed from the engine until its next integrate: they are copied here, before
  /// anything else is called on it. With [dense] the accepted steps are appended to it.
  BcHitResult integrate(
    BcShot shot,
    BcTrajectoryRequest request, {
    BcTrajSeq? dense,
  }) => using((arena) {
    final flags = toInt32('filterFlags', request.filterFlags);
    _upload(
      shot,
      arena,
      relativeTolerance: request.relativeTolerance,
      absoluteTolerance: request.absoluteTolerance,
    );
    final recs = arena<ffi.Pointer<BCLIBCFFI_TrajectoryData>>();
    final count = arena<ffi.Int32>();
    final reason = arena<ffi.Int32>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_integrate(
      _live,
      request.rangeLimitFt,
      request.rangeStepFt,
      request.timeStep,
      flags,
      dense == null ? ffi.nullptr : dense._live,
      recs,
      count,
      reason,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    final rows = recs.value;
    final n = count.value;
    final trajectory = List<BcTrajectoryData>.generate(
      n,
      (i) => _trajDataFromNative(rows[i]),
    );
    final why = checkTerminationReason(reason.value);
    final stats = _stepStats(arena);
    return BcHitResult(
      trajectory,
      why,
      stats.integrationStepCount,
      method.isAdaptive ? BcStepStats(stats.accepted, stats.rejected) : null,
    );
  });

  ({int integrationStepCount, int accepted, int rejected}) _stepStats(
    Arena arena,
  ) {
    final out = arena<BCLIBCFFI_StepStats>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_get_step_stats(_live, out, err);
    if (st != 0) _throwFromError(st, err.ref);
    return (
      integrationStepCount: out.ref.integration_step_count,
      accepted: out.ref.accepted,
      rejected: out.ref.rejected,
    );
  }

  /// The step statistics of the last integration (of any operation).
  ({int integrationStepCount, int accepted, int rejected}) get stepStats =>
      using(_stepStats);

  /// `engine_integrate_at`.
  BcInterception integrateAt(
    BcShot shot,
    BcBaseTrajInterpKey key,
    double targetValue,
  ) => using((arena) {
    _upload(shot, arena);
    final raw = arena<BCLIBCFFI_BaseTrajData>();
    final full = arena<BCLIBCFFI_TrajectoryData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_integrate_at(
      _live,
      key.value,
      targetValue,
      raw,
      full,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    return BcInterception(
      _baseTrajFromNative(raw.ref),
      _trajDataFromNative(full.ref),
    );
  });

  /// `engine_trajectory_data_from_base` for a shot (uploads it first).
  BcTrajectoryData trajectoryDataFromBase(
    BcShot shot,
    BcBaseTrajData step,
    int flag,
  ) => using((arena) {
    final f = toInt32('flag', flag);
    _upload(shot, arena);
    return _fromBase(arena, step, f);
  });

  BcTrajectoryData _fromBase(Arena arena, BcBaseTrajData step, int flag) {
    final raw = arena<BCLIBCFFI_BaseTrajData>();
    final out = arena<BCLIBCFFI_TrajectoryData>();
    final err = arena<BCLIBCFFI_Error>();
    _fillBaseTraj(raw.ref, step);
    final st = BCLIBCFFI_engine_trajectory_data_from_base(
      _live,
      raw,
      flag,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _trajDataFromNative(out.ref);
  }

  /// `engine_find_apex`, as a full record flagged APEX.
  BcTrajectoryData findApex(BcShot shot) => using((arena) {
    _upload(shot, arena);
    final apex = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_find_apex(_live, apex, err);
    if (st != 0) _throwFromEngineError(st, err.ref);
    return _fromBase(
      arena,
      _baseTrajFromNative(apex.ref),
      BCLIBCFFI_TrajFlag.BCLIBCFFI_TRAJ_FLAG_APEX.value,
    );
  });

  /// `engine_find_max_range`.
  BcMaxRangeResult findMaxRange(
    BcShot shot,
    double lowAngleDeg,
    double highAngleDeg,
  ) => using((arena) {
    _upload(shot, arena);
    final out = arena<BCLIBCFFI_MaxRangeResult>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_find_max_range(
      _live,
      lowAngleDeg,
      highAngleDeg,
      bcApexIsMaxRangeRadians,
      out,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    return BcMaxRangeResult(out.ref.max_range_ft, out.ref.angle_at_max_rad);
  });

  /// `engine_zero_angle_with_fallback`: the total elevation, in radians.
  double zeroAngle(BcShot shot, double distanceFt) => using((arena) {
    _upload(shot, arena);
    final out = arena<ffi.Double>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_zero_angle_with_fallback(
      _live,
      distanceFt,
      bcApexIsMaxRangeRadians,
      bcAllowedZeroErrorFeet,
      out,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    return out.value;
  });

  /// `engine_find_zero_angle` (Ridder's method; [lofted] selects the high arc).
  double findZeroAngle(BcShot shot, double distanceFt, bool lofted) =>
      using((arena) {
        _upload(shot, arena);
        final out = arena<ffi.Double>();
        final err = arena<BCLIBCFFI_Error>();
        final st = BCLIBCFFI_engine_find_zero_angle(
          _live,
          distanceFt,
          lofted ? 1 : 0,
          bcApexIsMaxRangeRadians,
          bcAllowedZeroErrorFeet,
          out,
          err,
        );
        if (st != 0) _throwFromEngineError(st, err.ref);
        return out.value;
      });

  BcZeroPointResult _zeroPoint(BCLIBCFFI_ZeroPointResult r) {
    // a fast path (a close target, a vertical shot, ...): the angle is valid, there is no point
    if (r.has_point == 0) {
      throw BcException.of(BcErrorKind.solverRuntime, bcNoZeroPointMessage);
    }
    return BcZeroPointResult(r.angle_rad, _trajDataFromNative(r.point));
  }

  /// `engine_zero_point_with_fallback`.
  BcZeroPointResult zeroPoint(BcShot shot, double distanceFt) => using((arena) {
    _upload(shot, arena);
    final out = arena<BCLIBCFFI_ZeroPointResult>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_zero_point_with_fallback(
      _live,
      distanceFt,
      bcApexIsMaxRangeRadians,
      bcAllowedZeroErrorFeet,
      out,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    return _zeroPoint(out.ref);
  });

  /// `engine_find_zero_point` (Ridder's method).
  BcZeroPointResult findZeroPoint(
    BcShot shot,
    double distanceFt,
    bool lofted,
  ) => using((arena) {
    _upload(shot, arena);
    final out = arena<BCLIBCFFI_ZeroPointResult>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_engine_find_zero_point(
      _live,
      distanceFt,
      lofted ? 1 : 0,
      bcApexIsMaxRangeRadians,
      bcAllowedZeroErrorFeet,
      out,
      err,
    );
    if (st != 0) _throwFromEngineError(st, err.ref);
    return _zeroPoint(out.ref);
  });
}

// ============================================================================
// Main API class
// ============================================================================

class BcLibC implements BcEngine {
  final Map<BcIntegrationMethod, BcNativeEngine> _engines = {};
  bool _disposed = false;

  BcLibC._();

  /// Opens the native library and checks that it is the C ABI this wrapper was written for. Call once per
  /// isolate.
  ///
  /// The `@Native` bindings resolve the library lazily, on the first call into it, so a missing or unloadable
  /// `libbclibc_ffi` would otherwise only show up later, as an `ArgumentError` out of the first calculation. This calls
  /// the version function right away, then checks the version and the layout of the library ([verifyLibrary]), so that
  /// the failure happens here, where callers (and startup checks) expect it.
  ///
  /// Throws a [StateError] if the library cannot be loaded, a [BcAbiMismatchError] (a [StateError]) if it is not the
  /// C ABI 3 of this wrapper.
  factory BcLibC.open() {
    try {
      BCLIBCFFI_get_version();
    } on Object catch (e) {
      throw StateError(
        'Could not load the native bclibc library (libbclibc_ffi): $e',
      );
    }
    verifyLibrary();
    return BcLibC._();
  }

  /// The engine of [method] of this backend, created on first use (one per method).
  BcNativeEngine engineFor(BcIntegrationMethod method) {
    if (_disposed) throw StateError('BcLibC is disposed');
    return _engines[method] ??= BcNativeEngine.create(method);
  }

  /// Destroys the native engines. Idempotent; any call afterwards is a [StateError].
  @override
  void dispose() {
    _disposed = true;
    for (final e in _engines.values) {
      e.dispose();
    }
    _engines.clear();
  }

  // ── Utility functions ──────────────────────────────────────────────────────

  @override
  double getCorrection(double distanceFt, double offsetFt) =>
      BCLIBCFFI_get_correction(distanceFt, offsetFt);

  @override
  double calculateEnergy(double bulletWeightGrain, double velocityFps) =>
      BCLIBCFFI_calculate_energy(bulletWeightGrain, velocityFps);

  @override
  double calculateOgw(double bulletWeightGrain, double velocityFps) =>
      BCLIBCFFI_calculate_ogw(bulletWeightGrain, velocityFps);

  // ── BcShot-based API ──────────────────────────────────────────────────────

  @override
  BcTrajectoryData findApexShot(BcShot shot) =>
      engineFor(shot.method).findApex(shot);

  @override
  BcMaxRangeResult findMaxRangeShot(
    BcShot shot, {
    double lowAngleDeg = 0.0,
    double highAngleDeg = 90.0,
  }) => engineFor(shot.method).findMaxRange(shot, lowAngleDeg, highAngleDeg);

  @override
  double findZeroAngleShot(BcShot shot, double distanceFt) =>
      engineFor(shot.method).zeroAngle(shot, distanceFt);

  @override
  double findZeroAngleRidderShot(
    BcShot shot,
    double distanceFt, {
    bool lofted = false,
  }) => engineFor(shot.method).findZeroAngle(shot, distanceFt, lofted);

  @override
  BcZeroPointResult findZeroPointShot(BcShot shot, double distanceFt) =>
      engineFor(shot.method).zeroPoint(shot, distanceFt);

  @override
  BcZeroPointResult findZeroPointRidderShot(
    BcShot shot,
    double distanceFt, {
    bool lofted = false,
  }) => engineFor(shot.method).findZeroPoint(shot, distanceFt, lofted);

  @override
  BcHitResult integrateShot(BcShot shot, BcTrajectoryRequest request) =>
      engineFor(shot.method).integrate(shot, request);

  @override
  BcInterception integrateAtShot(
    BcShot shot,
    BcBaseTrajInterpKey key,
    double targetValue,
  ) => engineFor(shot.method).integrateAt(shot, key, targetValue);

  // ── Dense output (the accepted steps of the integrator) ───────────────────

  @override
  BcDenseResult integrateDenseShot(
    BcShot shot,
    BcTrajectoryRequest request, {
    double? relativeTolerance,
    double? absoluteTolerance,
  }) {
    final engine = engineFor(shot.method);
    final seq = BcTrajSeq.create();
    try {
      final hit = engine.integrate(
        shot,
        BcTrajectoryRequest(
          rangeLimitFt: request.rangeLimitFt,
          rangeStepFt: request.rangeStepFt,
          timeStep: request.timeStep,
          filterFlags: request.filterFlags,
          relativeTolerance: relativeTolerance ?? request.relativeTolerance,
          absoluteTolerance: absoluteTolerance ?? request.absoluteTolerance,
        ),
        dense: seq,
      );
      return BcDenseResult(
        hit.trajectory,
        hit.reason,
        seq.toList(),
        hit.stats,
        hit.integrationStepCount,
      );
    } finally {
      seq.dispose();
    }
  }

  @override
  BcBaseTrajData denseGetAt(
    List<BcBaseTrajData> steps,
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime = 0.0,
  }) => using((arena) {
    if (_disposed) throw StateError('BcLibC is disposed');
    final out = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_get_at(
      _stepsToNative(steps, arena),
      steps.length,
      key.value,
      value,
      startFromTime,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _baseTrajFromNative(out.ref);
  });

  @override
  BcBaseTrajData denseGetAtSlantHeight(
    List<BcBaseTrajData> steps,
    double lookAngleRad,
    double value,
  ) => using((arena) {
    if (_disposed) throw StateError('BcLibC is disposed');
    final out = arena<BCLIBCFFI_BaseTrajData>();
    final err = arena<BCLIBCFFI_Error>();
    final st = BCLIBCFFI_traj_get_at_slant_height(
      _stepsToNative(steps, arena),
      steps.length,
      lookAngleRad,
      value,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _baseTrajFromNative(out.ref);
  });

  @override
  BcTrajectoryData trajectoryDataFromStep(
    BcShot shot,
    BcBaseTrajData step, {
    int flag = 0,
  }) => engineFor(shot.method).trajectoryDataFromBase(shot, step, flag);

  @override
  BcTrajectoryData interpolateTrajectoryData(
    BcTrajectoryInterpKey key,
    double value,
    BcTrajectoryData t0,
    BcTrajectoryData t1,
    BcTrajectoryData t2, {
    int flag = 0,
    BcInterpMethod method = BcInterpMethod.pchip,
  }) => using((arena) {
    final f = toInt32('flag', flag);
    final p0 = arena<BCLIBCFFI_TrajectoryData>();
    final p1 = arena<BCLIBCFFI_TrajectoryData>();
    final p2 = arena<BCLIBCFFI_TrajectoryData>();
    final out = arena<BCLIBCFFI_TrajectoryData>();
    final err = arena<BCLIBCFFI_Error>();
    _fillTraj(p0.ref, t0);
    _fillTraj(p1.ref, t1);
    _fillTraj(p2.ref, t2);
    final st = BCLIBCFFI_interpolate_trajectory_data(
      key.value,
      value,
      p0,
      p1,
      p2,
      f,
      method.value,
      out,
      err,
    );
    if (st != 0) _throwFromError(st, err.ref);
    return _trajDataFromNative(out.ref);
  });
}
