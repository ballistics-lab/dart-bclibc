// Convergence of the Dart wrapper (bclibc ABI v3 through dart:ffi) with the Python spec.
//
// The fixture `convergence.json` (bclibc `tests/convergence/`, README there; the submodule `bclibc`) holds shots and, for
// every integration method and operation, the numbers the pure-Python engines of py_ballisticcalc produce, with the
// tolerance each must meet: `|actual - expected| <= abs + rel * |expected|` (flags and row counts exactly). Every case is
// run through the public API (`Calculator`, `Shot`, `Ammo`, ...); the shots are built from the raw units of the fixture
// (the key suffix is the unit) with the package's own unit classes, no shared code with the generator. A case that fails
// is a disagreement between the core (or the wrapper) and the spec: do not loosen a tolerance to hide it, report it.
//
// Where the fixture is looked for: `$BCLIBC_CONVERGENCE_DIR` (a directory with `convergence.json`), else
// `bclibc/tests/convergence`. A missing fixture skips the tests locally, with the reason, and FAILS them with `CI` set, so
// that the check can never be skipped silently there. A `schema_version` other than 1 is refused.
//
// Native only (dart:io, dart:ffi). The web backend runs the same core as a wasm module; its cases are not repeated here
// (the fixture is a file read, which the browser test runner cannot do) -- the web tests (test/web/) cover its binding.
//
// Skip list (operations or options the public API cannot express): NONE. Every op of schema 1 and every shot option
// (winds with `until`, look angle, hold, cant, powder sensitivity, custom drag table, vacuum, engine `config`) goes through
// the public API. An unknown op or config name throws; it is never skipped silently.
//
// Known disagreements ([findings]) are strict expected failures: while the core still disagrees they pass as "known
// disagreement"; as soon as the core agrees with the spec they FAIL, so that the entry is removed.
//
//   dart test test/convergence_test.dart
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:bclibc/bclibc.dart';
import 'package:test/test.dart';

const supportedSchema = 1;
const fixtureName = 'convergence.json';

bool get inCi => const [
  '1',
  'true',
  'yes',
].contains((Platform.environment['CI'] ?? '').toLowerCase());

String fixturePath() {
  final dir = Platform.environment['BCLIBC_CONVERGENCE_DIR'];
  return dir != null && dir.isNotEmpty
      ? '$dir/$fixtureName'
      : 'bclibc/tests/convergence/$fixtureName';
}

/// The fixture document, or null (with [missingReason]) when it is not there.
Map<String, dynamic>? loadFixture(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  final doc = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final schema = (doc['meta'] as Map)['schema_version'];
  if (schema != supportedSchema) {
    throw StateError(
      '$fixtureName schema $schema, this test reads $supportedSchema',
    );
  }
  return doc;
}

// ---------------------------------------------------------------------------------------------------------------------
// The comparison rule
// ---------------------------------------------------------------------------------------------------------------------

/// (path, actual, expected, error, allowed) of a value outside its tolerance
typedef Mismatch = (String, Object?, Object?, double, double);

const _rawKinds = {
  'time': 'raw_time',
  'position': 'raw_position',
  'velocity': 'raw_velocity',
  'mach': 'raw_mach',
};

/// Compares [actual] with [expected] (nested maps, lists, numbers) and appends what is outside the tolerance [tol]
/// (`kind -> {abs, rel}`) to [out]. [fieldKinds] maps a field name to its kind; `flag` is compared exactly.
void compare(
  Object? actual,
  Object? expected,
  String path,
  Map<String, dynamic> fieldKinds,
  Map<String, dynamic> tol,
  List<Mismatch> out,
) {
  if (expected is Map) {
    final a = actual as Map;
    String keys(Map m) => (m.keys.map((k) => '$k').toList()..sort()).join(',');
    if (keys(a) != keys(expected)) {
      out.add(('$path (fields)', keys(a), keys(expected), double.infinity, 0));
      return;
    }
    for (final e in expected.entries) {
      compare(a[e.key], e.value, '$path.${e.key}', fieldKinds, tol, out);
    }
    return;
  }
  if (expected is List) {
    final a = actual as List;
    if (a.length != expected.length) {
      out.add((
        '$path (length)',
        a.length,
        expected.length,
        double.infinity,
        0,
      ));
      return;
    }
    for (var i = 0; i < expected.length; i++) {
      compare(a[i], expected[i], '$path[$i]', fieldKinds, tol, out);
    }
    return;
  }
  final field = path.substring(path.lastIndexOf('.') + 1).split('[').first;
  if (field == 'flag') {
    if (actual != expected) {
      out.add((path, actual, expected, double.infinity, 0));
    }
    return;
  }
  var kindKey = field;
  final parts = path.split('.');
  final rawAt = parts.indexOf('raw');
  if (rawAt >= 0) kindKey = _rawKinds[parts[rawAt + 1].split('[').first]!;
  final t = tol[fieldKinds[kindKey]] as Map<String, dynamic>;
  final a = (actual as num).toDouble();
  final e = (expected as num).toDouble();
  final allowed = (t['abs'] as num) + (t['rel'] as num) * e.abs();
  final error = (a - e).abs();
  if (!(error <= allowed)) {
    out.add((path, a, e, error, allowed.toDouble())); // also catches NaN
  }
}

// ---------------------------------------------------------------------------------------------------------------------
// Shot spec (raw units) -> package objects
// ---------------------------------------------------------------------------------------------------------------------

const _methods = {
  'euler': BcIntegrationMethod.euler,
  'rk4': BcIntegrationMethod.rk4,
  'verlet': BcIntegrationMethod.velocityVerlet,
  'rkck': BcIntegrationMethod.rkck,
  'dopri': BcIntegrationMethod.dopri,
  'tsitouras': BcIntegrationMethod.tsitouras,
};

/// The operations the test implements (the fixture must not have another one).
const _operations = {
  'integrate',
  'find_apex',
  'find_max_range',
  'zero_angle',
  'find_zero_angle',
  'zero_point',
  'find_zero_point',
  'integrate_raw_at',
};

/// Operations or options the public API cannot express (documented skips). Empty on purpose: nothing is skipped.
const skipped = <String>[];

double _d(Object? v) => (v as num).toDouble();

Shot buildShot(Map<String, dynamic> spec) {
  final b = spec['bullet'] as Map<String, dynamic>;
  final List<DragDataPoint> table;
  switch (b['drag_model']) {
    case 'G1':
      table = tableG1;
    case 'G7':
      table = tableG7;
    case 'custom':
      table = [
        for (final p in b['drag_table'] as List)
          (mach: _d((p as List)[0]), cd: _d(p[1])),
      ];
    default:
      throw StateError('unknown drag model ${b['drag_model']}');
  }
  final dm = DragModel(
    bc: _d(b['bc']),
    dragTable: table,
    weight: Weight.grain(_d(b['weight_gr'])),
    diameter: Distance.inch(_d(b['diameter_in'])),
    length: Distance.inch(_d(b['length_in'])),
  );
  final mv = Velocity.mps(_d(spec['muzzle_velocity_mps']));
  final p = spec['powder'] as Map<String, dynamic>;
  final ammo = p['use_sensitivity'] == true
      ? Ammo(
          dm: dm,
          mv: mv,
          powderTemp: Temperature.celsius(_d(p['baseline_powder_temp_c'])),
          tempModifier: _d(p['temp_modifier_per_15c']),
          usePowderSensitivity: true,
        )
      : Ammo(dm: dm, mv: mv);
  final w = spec['weapon'] as Map<String, dynamic>;
  final weapon = Weapon(
    sightHeight: Distance.inch(_d(w['sight_height_in'])),
    twist: Distance.inch(_d(w['twist_in'])),
    zeroElevation: Angular.degree(_d(w['zero_elevation_deg'])),
  );
  final a = spec['atmo'] as Map<String, dynamic>;
  final Atmo atmo;
  if (_d(a['pressure_hpa']) == 0) {
    // pressure 0 is the vacuum; the Vacuum constructor has no powder temperature (it is the atmosphere's)
    expect(_d(a['powder_temp_c']), _d(a['temperature_c']));
    atmo = Vacuum(
      altitude: Distance.meter(_d(a['altitude_m'])),
      temperature: Temperature.celsius(_d(a['temperature_c'])),
    );
  } else {
    atmo = Atmo(
      altitude: Distance.meter(_d(a['altitude_m'])),
      pressure: Pressure.hPa(_d(a['pressure_hpa'])),
      temperature: Temperature.celsius(_d(a['temperature_c'])),
      humidity: _d(
        a['humidity_pct'],
      ), // a percent (0 or >= 5), the setter reads > 1 as a percent
      powderTemperature: Temperature.celsius(_d(a['powder_temp_c'])),
    );
  }
  final winds = [
    for (final x in spec['winds'] as List)
      Wind(
        velocity: Velocity.mps(_d((x as Map)['speed_mps'])),
        directionFrom: Angular.degree(_d(x['direction_from_deg'])),
        untilDistance: x['until_m'] == null
            ? null
            : Distance.meter(_d(x['until_m'])),
      ),
  ];
  return Shot(
    ammo: ammo,
    atmo: atmo,
    weapon: weapon,
    winds: winds.isEmpty ? null : winds,
    lookAngle: Angular.degree(_d(spec['look_angle_deg'])),
    relativeAngle: Angular.degree(_d(spec['relative_angle_deg'])),
    cantAngle: Angular.degree(_d(spec['cant_deg'])),
  );
}

/// The engine config of a shot: the package defaults with the overrides of the fixture (named as in the core).
BcConfig buildConfig(Map<String, dynamic> spec) {
  var config = defaultConfig;
  for (final e in (spec['config'] as Map<String, dynamic>).entries) {
    final v = _d(e.value);
    config = switch (e.key) {
      'cGravityConstant' => config.copyWith(gravityConstant: v),
      'cMinimumVelocity' => config.copyWith(minimumVelocity: v),
      'cMinimumAltitude' => config.copyWith(minimumAltitude: v),
      'cMaximumDrop' => config.copyWith(maximumDrop: v),
      'cStepMultiplier' => config.copyWith(stepMultiplier: v),
      'cZeroFindingAccuracy' => config.copyWith(zeroFindingAccuracy: v),
      'cMaxIterations' => config.copyWith(maxIterations: v.toInt()),
      _ => throw StateError('convergence: unknown engine config name ${e.key}'),
    };
  }
  return config;
}

final _calculators = <String, Calculator>{};
Calculator calculator(String method, Map<String, dynamic> spec) {
  final config = buildConfig(spec);
  final key = '$method/${jsonEncode(spec['config'])}';
  return _calculators.putIfAbsent(
    key,
    () => Calculator(method: _methods[method]!, config: config),
  );
}

// ---------------------------------------------------------------------------------------------------------------------
// Results -> the fixture's expected structure (feet, seconds, fps, radians, ft.lbf)
// ---------------------------------------------------------------------------------------------------------------------

Map<String, Object?> row(TrajectoryData t) => {
  'time': t.time,
  'distance': t.distance.in_(Unit.foot),
  'height': t.height.in_(Unit.foot),
  'slant_height': t.slantHeight.in_(Unit.foot),
  'drop_angle': t.dropAngle.in_(Unit.radian),
  'windage': t.windage.in_(Unit.foot),
  'windage_angle': t.windageAngle.in_(Unit.radian),
  'slant_distance': t.slantDistance.in_(Unit.foot),
  'angle': t.angle.in_(Unit.radian),
  'velocity': t.velocity.in_(Unit.fps),
  'mach': t.mach,
  'energy': t.energy.in_(Unit.footPound),
  'density_ratio': t.densityRatio,
  'drag': t.drag,
  'flag': t.flag,
};

Map<String, Object?> raw(BcBaseTrajData b) => {
  'time': b.time,
  'position': [b.px, b.py, b.pz],
  'velocity': [b.vx, b.vy, b.vz],
  'mach': b.mach,
};

BcBaseTrajInterpKey _rawKey(String key) => switch (key) {
  'time' => BcBaseTrajInterpKey.time,
  'mach' => BcBaseTrajInterpKey.mach,
  'position.x' => BcBaseTrajInterpKey.posX,
  'position.y' => BcBaseTrajInterpKey.posY,
  'position.z' => BcBaseTrajInterpKey.posZ,
  'velocity.x' => BcBaseTrajInterpKey.velX,
  'velocity.y' => BcBaseTrajInterpKey.velY,
  'velocity.z' => BcBaseTrajInterpKey.velZ,
  _ => throw StateError('convergence: unknown integrate_raw_at key $key'),
};

Map<String, Object?> runCase(
  Calculator calc,
  Shot shot,
  Map<String, dynamic> c,
) {
  final p = c['params'] as Map<String, dynamic>;
  Distance dist(String k) => Distance.meter(_d(p[k]));
  switch (c['op']) {
    case 'integrate':
      final res = calc.fire(
        shot: shot,
        trajectoryRange: dist('max_range_m'),
        trajectoryStep: dist('step_m'),
        timeStep: _d(p['time_step_s']),
        filterFlags: (p['flags'] as num).toInt(),
        raiseRangeError: false,
      );
      if (res.error != null && res.error is! TrajectoryRangeException) {
        throw res.error!;
      }
      return {'rows': res.trajectory.map(row).toList()};
    case 'find_apex':
      return {'row': row(calc.findApex(shot))};
    case 'find_max_range':
      final bracket = p['angle_bracket_deg'] as List?;
      final (d, a) = bracket == null
          ? calc.findMaxRange(shot)
          : calc.findMaxRange(
              shot,
              lowAngleDeg: _d(bracket[0]),
              highAngleDeg: _d(bracket[1]),
            );
      return {
        'max_range': d.in_(Unit.foot),
        'max_range_angle': a.in_(Unit.radian),
      };
    case 'zero_angle':
      return {
        'zero_angle': calc.zeroAngle(shot, dist('distance_m')).in_(Unit.radian),
      };
    case 'find_zero_angle':
      return {
        'zero_angle': calc
            .findZeroAngle(
              shot,
              dist('distance_m'),
              lofted: p['lofted'] == true,
            )
            .in_(Unit.radian),
      };
    case 'zero_point':
      final (a, t) = calc.zeroPoint(shot, dist('distance_m'));
      return {'zero_angle': a.in_(Unit.radian), 'row': row(t)};
    case 'find_zero_point':
      final (a, t) = calc.findZeroPoint(
        shot,
        dist('distance_m'),
        lofted: p['lofted'] == true,
      );
      return {'zero_angle': a.in_(Unit.radian), 'row': row(t)};
    case 'integrate_raw_at':
      final (base, t) = calc.integrateRawAt(
        shot,
        _rawKey(p['key'] as String),
        _d(p['value']),
      );
      return {'raw': raw(base), 'row': row(t)};
  }
  throw StateError('convergence: unknown operation ${c['op']}');
}

// ---------------------------------------------------------------------------------------------------------------------
// Known disagreements with the spec (findings)
// ---------------------------------------------------------------------------------------------------------------------

class Finding {
  final String id;
  final String reason;
  final bool Function(Map<String, dynamic> c) applies;
  final bool Function(String path) covers;
  const Finding(this.id, this.reason, this.applies, this.covers);
}

final List<Finding> findings = [
  Finding(
    'adaptive-stop-overshoot',
    'a flight that ends on cMinimumAltitude or cMinimumVelocity is carried by the adaptive engines to the end of the last '
        'accepted (large) step, where the spec stops within one small step of the limit: the last row is off by up to ~10 % '
        'in a steep downhill shot, and tsitouras emits one more range row past the speed limit',
    (c) =>
        c['op'] == 'integrate' &&
        const ['steep_down_45', 'min_velocity_stop'].contains(c['shot']) &&
        c['tolerance'] == 'adaptive',
    (path) => path.startsWith('.rows'),
  ),
];

List<Mismatch> unexplained(
  List<Finding> known,
  Map<String, dynamic> c,
  List<Mismatch> bad,
) => [
  for (final m in bad)
    if (!known.any((f) => f.applies(c) && f.covers(m.$1))) m,
];

String describeMismatches(Map<String, dynamic> c, List<Mismatch> bad) {
  double rank(Mismatch m) => m.$5 != 0 ? m.$4 / m.$5 : double.infinity;
  final sorted = [...bad]..sort((x, y) => rank(y).compareTo(rank(x)));
  final lines = sorted
      .take(8)
      .map(
        (m) =>
            '${m.$1.isEmpty ? '<root>' : m.$1}: actual ${m.$2} expected ${m.$3} '
            '|err| ${m.$4.toStringAsExponential(3)} > allowed ${m.$5.toStringAsExponential(3)}',
      );
  return '${c['id']} (${c['tolerance']} tolerance, oracle ${c['oracle']}): '
      '${bad.length} value(s) outside tolerance\n${lines.join('\n')}';
}

List<Mismatch> checkCase(Map<String, dynamic> doc, Map<String, dynamic> c) {
  final shots = {
    for (final s in doc['shots'] as List) (s as Map<String, dynamic>)['id']: s,
  };
  final spec = shots[c['shot']]!;
  final actual = runCase(
    calculator(c['method'] as String, spec),
    buildShot(spec),
    c,
  );
  final out = <Mismatch>[];
  final tolerances =
      (doc['tolerances'] as Map)[c['tolerance']] as Map<String, dynamic>;
  compare(
    actual,
    c['expected'],
    '',
    doc['field_kinds'] as Map<String, dynamic>,
    tolerances,
    out,
  );
  return out;
}

// ---------------------------------------------------------------------------------------------------------------------
// The tests
// ---------------------------------------------------------------------------------------------------------------------

void main() {
  final path = fixturePath();
  final doc = loadFixture(path);
  final cases = [
    if (doc != null)
      for (final c in doc['cases'] as List) c as Map<String, dynamic>,
  ];

  group('convergence fixture (bclibc tests/convergence)', () {
    test(
      'fixture is available (skipped locally, failed in CI, when it is not)',
      () {
        if (doc == null) {
          final reason =
              'no $fixtureName at $path: set BCLIBC_CONVERGENCE_DIR or init the bclibc submodule (tests/convergence)';
          if (inCi) fail('convergence fixture missing: $reason');
          markTestSkipped('SKIPPED convergence tests: $reason');
          return;
        }
        expect(cases, isNotEmpty);
        expect(cases.map((c) => c['method']).toSet(), _methods.keys.toSet());
        expect(cases.map((c) => c['id']).toSet().length, cases.length);
        // nothing is skipped silently: every op is implemented, every config name is known, every shot builds
        expect(cases.map((c) => c['op']).toSet(), _operations);
        for (final s in doc['shots'] as List) {
          buildConfig(s as Map<String, dynamic>);
          buildShot(s);
        }
        expect(skipped, isEmpty);
      },
    );

    if (doc != null) {
      for (final c in cases) {
        test('${c['id']}', () {
          final bad = unexplained(findings, c, checkCase(doc, c));
          expect(bad.isEmpty ? '' : describeMismatches(c, bad), '');
        });
      }

      group('known disagreements (strict expected failures)', () {
        for (final f in findings) {
          for (final c in cases.where(f.applies)) {
            test('${f.id}::${c['id']}', () {
              final explained = checkCase(doc, c).where((m) => f.covers(m.$1));
              expect(
                explained.isEmpty
                    ? 'XPASS(strict): ${c['id']} agrees with the spec now, remove finding ${f.id} (${f.reason})'
                    : '',
                '',
              );
            });
          }
        }
      });
    }
  });

  // The comparison rule itself, on made-up numbers (guards against a comparator that accepts anything).
  group('convergence comparator', () {
    const kinds = {'time': 'time', 'flag': 'flag', 'distance': 'length'};
    const tol = {
      'time': {'abs': 1e-9, 'rel': 1e-7},
      'length': {'abs': 1e-7, 'rel': 1e-7},
    };
    List<String> cmp(Object? a, Object? e) {
      final out = <Mismatch>[];
      compare(a, e, '', kinds, tol, out);
      return out.map((m) => m.$1).toList();
    }

    test('number: |a-e| <= abs + rel*|e|', () {
      expect(cmp({'time': 100 + 9e-6}, {'time': 100}), isEmpty);
      expect(cmp({'time': 100 + 2e-5}, {'time': 100}), ['.time']);
      expect(cmp({'time': double.nan}, {'time': 1}), ['.time']);
    });
    test('flags and row counts exactly', () {
      expect(
        cmp(
          {
            'rows': [
              {'flag': 8},
            ],
          },
          {
            'rows': [
              {'flag': 9},
            ],
          },
        ),
        ['.rows[0].flag'],
      );
      expect(
        cmp(
          {
            'rows': [
              {'flag': 8},
            ],
          },
          {
            'rows': [
              {'flag': 8},
              {'flag': 8},
            ],
          },
        ),
        ['.rows (length)'],
      );
    });
    test('a perturbed expected value fails the matching field only', () {
      expect(
        cmp(
          {
            'rows': [
              {'distance': 1000, 'time': 1},
            ],
          },
          {
            'rows': [
              {'distance': 1000.01, 'time': 1},
            ],
          },
        ),
        ['.rows[0].distance'],
      );
    });
    test('fields must be the same', () {
      expect(cmp({'time': 1}, {'time': 1, 'distance': 2}), [' (fields)']);
    });
  });
}
