import 'dart:math' as math;
import 'package:bclibc/src/unit.dart';
import 'package:bclibc/src/conditions.dart';
import 'package:bclibc/src/munition.dart';

class Shot {
  final Ammo ammo;
  final Atmo atmo;
  final Weapon weapon;

  final Angular lookAngle;
  late Angular relativeAngle;
  final Angular cantAngle;

  List<Wind>? _winds;
  double? _azimuthDeg;
  double? _latitudeDeg;

  Shot({
    required this.weapon,
    required this.ammo,
    Angular? lookAngle,
    Angular? relativeAngle,
    Angular? cantAngle,
    Atmo? atmo,
    List<Wind>? winds,
    double? azimuthDeg,
    double? latitudeDeg,
  }) : lookAngle = lookAngle ?? Angular.radian(0),
       cantAngle = cantAngle ?? Angular.radian(0),
       atmo = atmo ?? Atmo.icao() {
    this.relativeAngle = relativeAngle ?? Angular.radian(0);
    this.winds = winds;
    this.azimuthDeg = azimuthDeg;
    this.latitudeDeg = latitudeDeg;
  }

  // --- Coriolis getters/setters ---

  double? get azimuthDeg => _azimuthDeg;
  set azimuthDeg(double? value) {
    if (value != null && (value < 0.0 || value >= 360.0)) {
      throw ArgumentError('Azimuth must be in range [0, 360).');
    }
    _azimuthDeg = value;
  }

  double? get latitudeDeg => _latitudeDeg;
  set latitudeDeg(double? value) {
    if (value != null && (value < -90.0 || value > 90.0)) {
      throw ArgumentError('Latitude must be in range [-90, 90].');
    }
    _latitudeDeg = value;
  }

  // --- Wind ---

  List<Wind> get winds {
    final list = _winds ?? [];
    return List.from(list)
      ..sort((a, b) => a.untilDistance.raw.compareTo(b.untilDistance.raw));
  }

  set winds(List<Wind>? value) => _winds = value;

  // --- Ballistic geometry ---
  //
  // The exact cant model of the Python spec (`Shot` in py_ballisticcalc): the sight plane (the plane of the line of sight
  // and the bore) is rotated about the line of sight by the cant, so a barrel pitched by `zeroElevation + relativeAngle`
  // in that plane points out of the vertical plane. In the frame of the line of sight (x forward, y up, z right) its
  // direction is `(cos r, sin r cos c, sin r sin c)`; with the look angle L the elevation is `atan2(y, hypot(x, z))`
  // and the azimuth `atan2(z, x)`, with `x = cos L cos r - sin L sin r cos c`, `y = sin L cos r + cos L sin r cos c`,
  // `z = sin r sin c`. Without a cant these are exactly `L + r` and `0`.

  (double, double) _direction() {
    final c = cantAngle.in_(Unit.radian);
    return exactDirection(
      lookAngle.in_(Unit.radian),
      math.cos(c),
      math.sin(c),
      weapon.zeroElevation.in_(Unit.radian) + relativeAngle.in_(Unit.radian),
    );
  }

  /// Horizontal angle of the barrel from the vertical plane of the line of sight (0 without a cant).
  Angular get barrelAzimuth => Angular(_direction().$2, Unit.radian);

  /// Total barrel elevation from the horizontal: `lookAngle + zeroElevation + relativeAngle` without a cant, the exact
  /// elevation of the barrel in the canted sight plane with one.
  Angular get barrelElevation => Angular(_direction().$1, Unit.radian);

  /// Sets [relativeAngle] to reach the total elevation [value] (the inverse of the getter; [weapon]'s zero elevation
  /// is not changed). Throws [ArgumentError] when no pitch in the canted sight plane reaches it (`|value| > asin(R)`,
  /// `R = hypot(sin L, cos L cos c)`).
  set barrelElevation(Angular value) {
    relativeAngle = Angular(
      pitchForElevation(value).in_(Unit.radian) -
          weapon.zeroElevation.in_(Unit.radian),
      Unit.radian,
    );
  }

  /// The pitch `r` (`zeroElevation + relativeAngle`) at which the barrel has the total elevation [elevation].
  Angular pitchForElevation(Angular elevation) {
    final c = cantAngle.in_(Unit.radian);
    return Angular(
      pitchFromElevation(
        lookAngle.in_(Unit.radian),
        math.cos(c),
        math.sin(c),
        elevation.in_(Unit.radian),
      ),
      Unit.radian,
    );
  }

  /// Throws [ArgumentError] for a cant of +-90 degrees (`|cos| < 1e-9`): the sight plane is horizontal, no zero can be set.
  void checkCant() {
    if (math.cos(cantAngle.in_(Unit.radian)).abs() < 1e-9) {
      throw ArgumentError(
        'cos(cant_angle) is zero (cant of 90 degrees): the sight plane is horizontal, no zero can be set',
      );
    }
  }

  Angular get slantAngle => lookAngle;

  /// Calculate the Miller stability coefficient.
  ///
  /// Returns:
  ///   double: The Miller stability coefficient, or 0.0 if insufficient data.
  double calculateStabilityCoefficient() {
    return calculateMillerStability(
      twistInch: weapon.twist.in_(Unit.inch),
      bulletLenInch: ammo.dm.length.in_(Unit.inch),
      bulletDiamInch: ammo.dm.diameter.in_(Unit.inch),
      bulletWghtGrains: ammo.dm.weight.in_(Unit.grain),
      muzzleVelocityFps: ammo.mv.in_(Unit.fps),
      tempF: atmo.temperature.in_(Unit.fahrenheit),
      pressureInHg: atmo.pressure.in_(Unit.inHg),
    );
  }
}

double calculateMillerStability({
  required double twistInch,
  bulletLenInch,
  bulletDiamInch,
  bulletWghtGrains,
  muzzleVelocityFps,
  tempF,
  pressureInHg,
}) {
  twistInch = twistInch.abs();

  // Check for zero values (Python equivalent: if value)
  if (twistInch == 0.0 ||
      bulletLenInch == 0.0 ||
      bulletDiamInch == 0.0 ||
      bulletWghtGrains == 0.0 ||
      pressureInHg == 0.0) {
    return 0.0;
  }

  // Calculate twist rate and length ratios
  final twistRate = twistInch / bulletDiamInch;
  final length = bulletLenInch / bulletDiamInch;

  // Base Miller stability formula
  final sd =
      30.0 *
      bulletWghtGrains /
      (math.pow(twistRate, 2) *
          math.pow(bulletDiamInch, 3) *
          length *
          (1 + math.pow(length, 2)));

  // Velocity correction factor
  final fv = math.pow(muzzleVelocityFps / 2800.0, 1.0 / 3.0);

  // Atmospheric correction
  final ftp = ((tempF + 460.0) / (59.0 + 460.0)) * (29.92 / pressureInHg);

  return sd * fv * ftp;
}

/// Elevation and azimuth (radians) of a barrel pitched by [pitch] in a sight plane canted by `atan2(cantSin, cantCos)`,
/// at the look angle [look] (see [Shot.barrelElevation]).
(double, double) exactDirection(
  double look,
  double cantCos,
  double cantSin,
  double pitch,
) {
  if (cantSin == 0.0) return (look + pitch, 0.0);
  final cosR = math.cos(pitch), sinR = math.sin(pitch);
  final x = math.cos(look) * cosR - math.sin(look) * sinR * cantCos;
  final y = math.sin(look) * cosR + math.cos(look) * sinR * cantCos;
  final z = sinR * cantSin;
  return (math.atan2(y, math.sqrt(x * x + z * z)), math.atan2(z, x));
}

/// The pitch whose barrel elevation is [elevation] (the inverse of [exactDirection]): `sin E = R sin(r + phi)` with
/// `R = hypot(sin L, cos L cos c)`, `phi = atan2(sin L, cos L cos c)`. Throws [ArgumentError] when [elevation] is not
/// reachable (with [clamp] the nearest reachable pitch is returned instead).
double pitchFromElevation(
  double look,
  double cantCos,
  double cantSin,
  double elevation, {
  bool clamp = false,
}) {
  if (cantSin == 0.0) return elevation - look;
  final a = math.sin(look), b = math.cos(look) * cantCos;
  final bigR = _hypot(a, b);
  var ratio = bigR > 1e-12 ? math.sin(elevation) / bigR : 2.0;
  if (ratio.abs() > 1.0 + 1e-12) {
    if (!clamp) {
      throw ArgumentError(
        'barrel elevation ${elevation * 180 / math.pi} deg is not reachable with this cant and look angle '
        '(|elevation| <= ${math.asin(math.min(1.0, bigR)) * 180 / math.pi} deg)',
      );
    }
    ratio = ratio.isNegative ? -1.0 : 1.0;
  }
  return math.asin(math.max(-1.0, math.min(1.0, ratio))) - math.atan2(a, b);
}

double _hypot(double a, double b) => math.sqrt(a * a + b * b);
