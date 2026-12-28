// The rules a wrapper of the bclibc C ABI v3 follows, without any dart:ffi / dart:js_interop: shared by the native and the
// web backend, and testable on their own.
//
//  * the version rule and the layout rule of bclibc_ffi.h ("Versioning and growth", `BCLIBCFFI_get_layout`): a library
//    that breaks either is refused at load time, before anything else is called;
//  * int32 arguments: an index is clamped, an enum value or a count that does not fit is a RangeError, so a huge value
//    never wraps around to a valid one;
//  * the step of a call, the tolerances of the adaptive methods and the termination reason of a successful integration.
//
// The rules are those of the finished ports: py_ballisticcalc.ctypes (`_loader.py`, `_native.py`) and js-ballistics
// (`src/wasm/abi.ts`, `engine.ts`).

import 'package:bclibc/ffi/bclibc_types.dart';

/// The version of the C ABI this wrapper was written against (`BCLIBCFFI_ABI_VERSION_*` of bclibc_ffi.h).
const int bcAbiVersionMajor = 3;
const int bcAbiVersionMinor = 0;
const int bcAbiVersionPatch = 0;

/// How many values of `BCLIBCFFI_get_layout` this wrapper compares (`BCLIBCFFI_LAYOUT_FIELD_COUNT`).
const int bcLayoutFieldCount = 97;

/// The reference values of the Python engines (`APEX_IS_MAX_RANGE_RADIANS`, `ALLOWED_ZERO_ERROR_FEET`): the library has
/// no default for them, every call that takes them is given these.
const double bcApexIsMaxRangeRadians = 0.0003;
const double bcAllowedZeroErrorFeet = 1e-2;

/// The text of a zero search that took a fast path and evaluated no trajectory point (the Python reference engine's
/// exact text).
const String bcNoZeroPointMessage =
    'Zero-angle fast path did not evaluate a trajectory point';

/// The library is refused: its version or its layout is not the one this wrapper was written for. A [StateError] so that
/// an app that catches the load failure of `BcLibC.open()` as such keeps working.
class BcAbiMismatchError extends StateError {
  BcAbiMismatchError(super.message);
}

// ============================================================================
// The layout rule
// ============================================================================

/// The structs of `BCLIBCFFI_get_layout`, in the order of the table, with their members in declaration order (the
/// table lists `sizeof` of each struct, then the `offsetof` of each member).
const Map<String, List<String>> bcLayoutStructs = {
  'BaseTrajData': ['time', 'px', 'py', 'pz', 'vx', 'vy', 'vz', 'mach'],
  'TrajectoryData': [
    'time',
    'distance_ft',
    'velocity_fps',
    'mach',
    'height_ft',
    'slant_height_ft',
    'drop_angle_rad',
    'windage_ft',
    'windage_angle_rad',
    'slant_distance_ft',
    'angle_rad',
    'density_ratio',
    'drag',
    'energy_ft_lb',
    'ogw_lb',
    'flag',
    'reserved',
  ],
  'Error': [
    'code',
    'reserved0',
    'message',
    'f64_0',
    'f64_1',
    'f64_2',
    'i32_0',
    'reserved1',
    'raw_data',
    'full_data',
  ],
  'Config': [
    'cStepMultiplier',
    'cZeroFindingAccuracy',
    'cMinimumVelocity',
    'cMaximumDrop',
    'cMaxIterations',
    'reserved',
    'cGravityConstant',
    'cMinimumAltitude',
  ],
  'Wind': [
    'velocity_fps',
    'direction_from_rad',
    'until_distance_ft',
    'max_distance_ft',
  ],
  'Shot': [
    'bc',
    'weight_grain',
    'diameter_inch',
    'length_inch',
    'muzzle_velocity_fps',
    'sight_height_ft',
    'twist_inch',
    'temp_c',
    'pressure_hpa',
    'altitude_ft',
    'humidity',
    'look_angle_rad',
    'barrel_elevation_rad',
    'barrel_azimuth_rad',
    'cant_angle_rad',
    'latitude_deg',
    'azimuth_deg',
    'calc_step',
    'drag_table_size',
    'wind_count',
    'mach_data',
    'cd_data',
    'winds',
  ],
  'MaxRangeResult': ['max_range_ft', 'angle_at_max_rad'],
  'ZeroPointResult': ['angle_rad', 'point', 'has_point', 'reserved'],
  'ZeroInit': [
    'status',
    'reserved',
    'look_angle_rad',
    'slant_range_ft',
    'target_x_ft',
    'target_y_ft',
    'start_height_ft',
  ],
  'StepStats': ['integration_step_count', 'accepted', 'rejected', 'reserved'],
};

/// Which struct and member the [index]-th value of the layout table is (`sizeof` for the member `null`).
(String struct, String? member) layoutValueName(int index) {
  var position = 0;
  for (final entry in bcLayoutStructs.entries) {
    final size = 1 + entry.value.length;
    if (index < position + size) {
      final i = index - position;
      return (entry.key, i == 0 ? null : entry.value[i - 1]);
    }
    position += size;
  }
  throw RangeError.index(index, bcLayoutStructs, 'layout value');
}

/// Throws a [BcAbiMismatchError] unless the first [fieldCount] values of the library's layout table ([library]) equal the
/// wrapper's own ([ours]). Values beyond [fieldCount] (structs that a later minor version appends) are not compared. A
/// library that returns fewer values than [fieldCount] is older than the wrapper.
void checkLayout(
  List<int> library,
  List<int> ours, {
  int fieldCount = bcLayoutFieldCount,
}) {
  if (library.length < fieldCount) {
    throw BcAbiMismatchError(
      'the bclibc library is older than this wrapper: its layout table has ${library.length} values, '
      '$fieldCount expected',
    );
  }
  for (var i = 0; i < fieldCount; i++) {
    if (i < ours.length && library[i] == ours[i]) continue;
    final (struct, member) = layoutValueName(i);
    final what = member == null ? 'sizeof' : 'offset of $member';
    throw BcAbiMismatchError(
      'the layout of BCLIBCFFI_$struct differs from the library\'s ($what: library ${library[i]}, wrapper '
      '${i < ours.length ? ours[i] : 'none'}): the bindings do not match the library',
    );
  }
}

// ============================================================================
// The version rule
// ============================================================================

final RegExp _versionPrefix = RegExp(r'^(\d+)\.(\d+)\.(\d+)');
// what `git describe` appends to the last tag when the checkout is past it: "-<commits since the tag>-g<hash>"
final RegExp _describeTail = RegExp(r'^-\d+-g[0-9a-f]+');
// what hook/build.dart writes into version.h of a build that has no tag to describe (a pub archive, a shallow clone):
// 0.1.0-git-<hash> or 0.1.0-dev
final RegExp _untaggedBuild = RegExp(r'^0\.1\.0-(?:git-[0-9a-zA-Z]+|dev)$');

/// Throws a [BcAbiMismatchError] unless the library is usable by a wrapper written for the C ABI [major].[minor].
///
/// The library's version is the numeric MAJOR.MINOR.PATCH prefix of `BCLIBCFFI_get_version()`; it is compatible when its
/// MAJOR equals [major] and its MINOR is at least [minor] (a newer minor only adds); PATCH is ignored. Not an error: a
/// string without a numeric prefix, a development build before the v3.0.0 tag (it reports the `git describe` of its
/// checkout, for example `2.2.1-132-g637e0f3`: the previous major plus a describe tail), and the two forms of a build
/// that has no tag at all (`0.1.0-git-<hash>`, `0.1.0-dev`).
void checkAbiVersion(
  String version, {
  int major = bcAbiVersionMajor,
  int minor = bcAbiVersionMinor,
}) {
  final found = _versionPrefix.firstMatch(version);
  if (found == null) return;
  final libraryMajor = int.parse(found.group(1)!);
  final libraryMinor = int.parse(found.group(2)!);
  if (libraryMajor == major) {
    if (libraryMinor < minor) {
      throw BcAbiMismatchError(
        'bclibc $version is older than the C ABI $major.$minor this wrapper was written for',
      );
    }
    return;
  }
  final rest = version.substring(found.end);
  if (libraryMajor < major &&
      (_describeTail.hasMatch(rest) || _untaggedBuild.hasMatch(version))) {
    return; // a development build before the v3.0.0 tag
  }
  throw BcAbiMismatchError(
    'bclibc $version is not of the C ABI $major this wrapper was written for ($major.$minor)',
  );
}

// ============================================================================
// int32 arguments
// ============================================================================

const int int32Max = 2147483647;
const int int32Min = -2147483648;

/// An index for an int32 parameter, clamped to +-[int32Max]: a huge index is out of bounds (an error of the library) and
/// never wraps around to a valid one (2^32 would be 0). The library normalises a negative index once.
int clampIndex(int index) =>
    index < -int32Max ? -int32Max : (index > int32Max ? int32Max : index);

/// A count, a flag mask or an enum value for an int32 parameter: a [RangeError] when it does not fit (dart:ffi would
/// silently truncate it).
int toInt32(String name, int value) {
  if (value < int32Min || value > int32Max) {
    throw RangeError.range(value, int32Min, int32Max, name);
  }
  return value;
}

// ============================================================================
// What the wrapper checks before it calls the library
// ============================================================================

/// The base step of each method (`DEFAULT_TIME_STEP` of the Python engines): seconds for all but Euler, whose step is a
/// distance in feet. `set_shot` replaces a NaN or non-positive step by this times `cStepMultiplier`.
double baseStep(BcIntegrationMethod method) => switch (method) {
  BcIntegrationMethod.rk4 => 0.0025,
  BcIntegrationMethod.euler => 0.5,
  BcIntegrationMethod.velocityVerlet => 0.001,
  BcIntegrationMethod.rkck => 0.0025,
  BcIntegrationMethod.dopri => 0.0025,
  BcIntegrationMethod.tsitouras => 0.0025,
};

/// The check `_calc_step` of py_ballisticcalc_ctypes makes before anything is set: `set_shot` would replace a step that is
/// NaN or not positive by the method's default, which hides a bad `stepMultiplier`. NaN is a
/// [BcErrorKind.solverRuntime] error with the text of a non-finite integration, 0 or less a [BcErrorKind.invalidArgument]
/// one (`ValueError` in Python).
void checkCalcStep(BcIntegrationMethod method, double stepMultiplier) {
  final step = baseStep(method) * stepMultiplier;
  if (step.isNaN) {
    throw BcException.of(
      BcErrorKind.solverRuntime,
      'Non-finite integration state (NaN or Inf in position or velocity): check the shot, atmosphere and '
      'configuration inputs',
    );
  }
  if (step <= 0.0) {
    throw BcException.of(
      BcErrorKind.invalidArgument,
      'DEFAULT_TIME_STEP (times cStepMultiplier) must be positive, got $step',
    );
  }
}

/// The checks of the tolerance setters of the adaptive engines of py_ballisticcalc_ctypes, with their texts: the relative
/// tolerance finite and positive, the absolute one finite and non-negative. Made before anything is set, so the message is
/// the spec's (the library's own check, which names the method, is behind them).
void checkTolerances(double relative, double absolute) {
  if (!relative.isFinite || relative <= 0.0) {
    throw BcException.of(
      BcErrorKind.invalidArgument,
      'relative_tolerance must be finite and positive',
    );
  }
  if (!absolute.isFinite || absolute < 0.0) {
    throw BcException.of(
      BcErrorKind.invalidArgument,
      'absolute_tolerance must be finite and non-negative',
    );
  }
}

/// The reason a SUCCESSFUL integration ended with: 1..4. NO_TERMINATE (0), HANDLER_REQUESTED_STOP (5) and any other value
/// are not returned by a successful integrate: an error of kind [BcErrorKind.runtime], never a silent success.
BcTerminationReason checkTerminationReason(int reason) {
  if (reason < 1 || reason > 4) {
    throw BcException.of(
      BcErrorKind.runtime,
      'Unexpected termination reason $reason of a successful integration',
    );
  }
  return BcTerminationReason.fromValue(reason);
}
