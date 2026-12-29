// Web binding for the bclibc C ABI (bclibc_ffi.h / BCLIBCFFI_*), compiled to
// one bare wasm module (bclibc's `make wasm-zig`, no Emscripten) and loaded through dart:js_interop.
//
// Talks directly to the same flat BCLIBCFFI_* exports the native dart:ffi
// binding (bclibc_ffi.dart) uses — no Embind, no wasm_ffi (which doesn't
// support ffi.Struct as of writing: github.com/vm75/wasm_ffi#10). The byte
// offsets of the struct members are written out below (the layout of ABI v3
// on wasm32) and compared, value by value, with BCLIBCFFI_get_layout() --
// which the compiler that built the module computed with offsetof()/sizeof()
// -- before the module is used: a module that disagrees is refused, so this
// file can never silently drift from the C struct layout.
//
// The rules are those of the native binding (see bclibc_abi.dart): the version
// and the layout of the library are checked at load time, the rows
// `engine_integrate` returns are copied out before anything else is called, the
// status of a failed call is an exception (the reserved 5 and unknown statuses
// included) and the message of an engine operation loses the core's kind
// prefix. One engine (BCLIBCFFI_Engine) per integration method is created on
// first use and lives as long as the module (at most six); `dispose()` destroys
// them.
//
// The module imports nothing and carries its own memory: it is instantiated with an
// empty import object, `_initialize` runs once, and the exports (`malloc`, `free`,
// `memory`, `BCLIBCFFI_*`) are called directly. Loading the module is the only async
// part; once loaded, every call below is a plain synchronous JS call into
// already-instantiated wasm. bclibc never throws, so it is built without C++ exceptions and
// runs on any browser with WebAssembly; BCLIBCFFI_* return the same error codes as the native library.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:bclibc/ffi/bclibc_abi.dart';
import 'package:bclibc/ffi/bclibc_types.dart';
import 'package:bclibc/ffi/bclibc_wasm.g.dart';

export 'package:bclibc/ffi/bclibc_abi.dart' show BcAbiMismatchError;
export 'package:bclibc/ffi/bclibc_types.dart';

// ============================================================================
// Module loading
// ============================================================================

/// Instantiates the wasm module and returns its exports (`malloc`, `free`,
/// `memory`, `BCLIBCFFI_*`). It imports nothing, so the import object is
/// empty; `_initialize` (the reactor's static initializers) runs once.
///
/// With no [wasmUrl] the module embedded in this package
/// (bclibc_wasm.g.dart) is used -- no fetch, no asset to bundle or serve.
Future<JSObject> _loadModule(String? wasmUrl) async {
  final JSAny bytes;
  if (wasmUrl == null) {
    bytes = base64Decode(bclibcWasmBase64).toJS;
  } else {
    final response = await web.window.fetch(wasmUrl.toJS).toDart;
    if (!response.ok) {
      throw StateError('Failed to fetch $wasmUrl: HTTP ${response.status}');
    }
    bytes = await response.arrayBuffer().toDart;
  }
  final webAssembly = globalContext.getProperty<JSObject>('WebAssembly'.toJS);
  final result = await webAssembly.callMethodVarArgs<JSPromise<JSObject>>(
    'instantiate'.toJS,
    [bytes, JSObject()],
  ).toDart;
  final exports = result
      .getProperty<JSObject>('instance'.toJS)
      .getProperty<JSObject>('exports'.toJS);
  exports.callMethodVarArgs<JSAny?>('_initialize'.toJS, []);
  return exports;
}

// ============================================================================
// ABI layout of v3 on wasm32 (bclibc_ffi.h: "Layout"; pointers are 4 bytes)
// ============================================================================

/// `BCLIBCFFI_get_layout` of a wasm32 build, for each struct of [bcLayoutStructs], in that order: `sizeof`, then the
/// offset of each member. Written out, not read back from the module: it is what the module is compared against.
const Map<String, List<int>> _wasm32Layout = {
  'BaseTrajData': [64, 0, 8, 16, 24, 32, 40, 48, 56],
  'TrajectoryData': [
    128,
    0,
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    72,
    80,
    88,
    96,
    104,
    112,
    120,
    124, //
  ],
  'Error': [744, 0, 4, 8, 520, 528, 536, 544, 548, 552, 616],
  'Config': [56, 0, 8, 16, 24, 32, 36, 40, 48],
  'Wind': [32, 0, 8, 16, 24],
  'Shot': [
    168,
    0,
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    72,
    80,
    88,
    96,
    104,
    112,
    120,
    128, //
    136, 144, 148, 152, 156, 160,
  ],
  'MaxRangeResult': [16, 0, 8],
  'ZeroPointResult': [144, 0, 8, 136, 140],
  'ZeroInit': [48, 0, 4, 8, 16, 24, 32, 40],
  'StepStats': [16, 0, 4, 8, 12],
};

/// The wasm32 layout as the flat table of `BCLIBCFFI_get_layout`.
List<int> wasm32LayoutValues() => [
  for (final name in bcLayoutStructs.keys) ..._wasm32Layout[name]!,
];

// the sizes and the offsets this file reads and writes (all from the table above)
const int _baseTrajSize = 64;
const int _trajSize = 128;
const int _errorSize = 744;
const int _configSize = 56;
const int _windSize = 32;
const int _shotSize = 168;
const int _maxRangeSize = 16;
const int _zeroPointSize = 144;
const int _stepStatsSize = 16;

// BaseTrajData
const int _bTime = 0, _bPx = 8, _bPy = 16, _bPz = 24;
const int _bVx = 32, _bVy = 40, _bVz = 48, _bMach = 56;

// TrajectoryData
const int _tTime = 0, _tDistance = 8, _tVelocity = 16, _tMach = 24;
const int _tHeight = 32, _tSlantHeight = 40, _tDropAngle = 48;
const int _tWindage = 56, _tWindageAngle = 64, _tSlantDistance = 72;
const int _tAngle = 80, _tDensityRatio = 88, _tDrag = 96;
const int _tEnergy = 104, _tOgw = 112, _tFlag = 120;

// Error
const int _eMessage = 8, _eF0 = 520, _eF1 = 528, _eF2 = 536;
const int _eI0 = 544, _eRawData = 552, _eFullData = 616;

// Config
const int _cStepMultiplier = 0, _cZeroFindingAccuracy = 8;
const int _cMinimumVelocity = 16, _cMaximumDrop = 24, _cMaxIterations = 32;
const int _cGravityConstant = 40, _cMinimumAltitude = 48;

// Wind
const int _wVelocity = 0, _wDirection = 8, _wUntil = 16, _wMax = 24;

// Shot
const int _sBc = 0, _sWeight = 8, _sDiameter = 16, _sLength = 24;
const int _sMuzzleVelocity = 32, _sSightHeight = 40, _sTwist = 48;
const int _sTemp = 56, _sPressure = 64, _sAltitude = 72, _sHumidity = 80;
const int _sLook = 88, _sElevation = 96, _sAzimuth = 104, _sCant = 112;
const int _sLatitude = 120, _sAzimuthDeg = 128, _sCalcStep = 136;
const int _sDragTableSize = 144, _sWindCount = 148;
const int _sMachData = 152, _sCdData = 156, _sWinds = 160;

// MaxRangeResult, ZeroPointResult, StepStats
const int _mRange = 0, _mAngle = 8;
const int _zAngle = 0, _zPoint = 8, _zHasPoint = 136;
const int _ssCount = 0, _ssAccepted = 4, _ssRejected = 8;

// ============================================================================
// Wasm memory access
// ============================================================================

/// Re-fetched on every access rather than cached: when the module's memory grows
/// (malloc does it on its own), the old ArrayBuffer is detached and any
/// previously-fetched view is useless.
ByteData _heap(JSObject module) {
  final buffer = module
      .getProperty<JSObject>('memory'.toJS)
      .getProperty<JSArrayBuffer>('buffer'.toJS)
      .toDart;
  return buffer.asByteData();
}

class _WasmArena {
  final JSObject module;
  final List<int> _ptrs = [];
  _WasmArena(this.module);

  /// Zeroed memory of the module (the library writes the struct members it owns; `Error` and the out-parameters start
  /// clean).
  int malloc(int bytes) {
    final ptr = module.callMethodVarArgs<JSNumber>('malloc'.toJS, [
      bytes.toJS,
    ]).toDartInt;
    _ptrs.add(ptr);
    // malloc may have grown the memory: take the view after it
    final heap = _heap(module);
    heap.buffer
        .asUint8List(heap.offsetInBytes + ptr, bytes)
        .fillRange(0, bytes, 0);
    return ptr;
  }

  void freeAll() {
    for (final p in _ptrs) {
      module.callMethodVarArgs<JSAny?>('free'.toJS, [p.toJS]);
    }
    _ptrs.clear();
  }
}

T _using<T>(JSObject module, T Function(_WasmArena arena) fn) {
  final arena = _WasmArena(module);
  try {
    return fn(arena);
  } finally {
    arena.freeAll();
  }
}

/// A call into the module: JavaScript has one number type, so integer (pointer, enum) and double arguments mix.
int _call(JSObject module, String name, List<num> args) => module
    .callMethodVarArgs<JSNumber>(name.toJS, [for (final a in args) a.toJS])
    .toDartInt;

double _callDouble(JSObject module, String name, List<double> args) => module
    .callMethodVarArgs<JSNumber>(name.toJS, [for (final a in args) a.toJS])
    .toDartDouble;

void _free(JSObject module, int ptr) =>
    module.callMethodVarArgs<JSAny?>('free'.toJS, [ptr.toJS]);

// ============================================================================
// Struct marshalling
// ============================================================================

BcTrajectoryData _readTrajData(ByteData bd, int b) => BcTrajectoryData(
  time: bd.getFloat64(b + _tTime, Endian.little),
  distanceFt: bd.getFloat64(b + _tDistance, Endian.little),
  velocityFps: bd.getFloat64(b + _tVelocity, Endian.little),
  mach: bd.getFloat64(b + _tMach, Endian.little),
  heightFt: bd.getFloat64(b + _tHeight, Endian.little),
  slantHeightFt: bd.getFloat64(b + _tSlantHeight, Endian.little),
  dropAngleRad: bd.getFloat64(b + _tDropAngle, Endian.little),
  windageFt: bd.getFloat64(b + _tWindage, Endian.little),
  windageAngleRad: bd.getFloat64(b + _tWindageAngle, Endian.little),
  slantDistanceFt: bd.getFloat64(b + _tSlantDistance, Endian.little),
  angleRad: bd.getFloat64(b + _tAngle, Endian.little),
  densityRatio: bd.getFloat64(b + _tDensityRatio, Endian.little),
  drag: bd.getFloat64(b + _tDrag, Endian.little),
  energyFtLb: bd.getFloat64(b + _tEnergy, Endian.little),
  ogwLb: bd.getFloat64(b + _tOgw, Endian.little),
  flag: bd.getInt32(b + _tFlag, Endian.little),
);

BcBaseTrajData _readBaseTraj(ByteData bd, int b) => BcBaseTrajData(
  time: bd.getFloat64(b + _bTime, Endian.little),
  px: bd.getFloat64(b + _bPx, Endian.little),
  py: bd.getFloat64(b + _bPy, Endian.little),
  pz: bd.getFloat64(b + _bPz, Endian.little),
  vx: bd.getFloat64(b + _bVx, Endian.little),
  vy: bd.getFloat64(b + _bVy, Endian.little),
  vz: bd.getFloat64(b + _bVz, Endian.little),
  mach: bd.getFloat64(b + _bMach, Endian.little),
);

void _writeTrajData(ByteData bd, int b, BcTrajectoryData d) {
  bd.setFloat64(b + _tTime, d.time, Endian.little);
  bd.setFloat64(b + _tDistance, d.distanceFt, Endian.little);
  bd.setFloat64(b + _tVelocity, d.velocityFps, Endian.little);
  bd.setFloat64(b + _tMach, d.mach, Endian.little);
  bd.setFloat64(b + _tHeight, d.heightFt, Endian.little);
  bd.setFloat64(b + _tSlantHeight, d.slantHeightFt, Endian.little);
  bd.setFloat64(b + _tDropAngle, d.dropAngleRad, Endian.little);
  bd.setFloat64(b + _tWindage, d.windageFt, Endian.little);
  bd.setFloat64(b + _tWindageAngle, d.windageAngleRad, Endian.little);
  bd.setFloat64(b + _tSlantDistance, d.slantDistanceFt, Endian.little);
  bd.setFloat64(b + _tAngle, d.angleRad, Endian.little);
  bd.setFloat64(b + _tDensityRatio, d.densityRatio, Endian.little);
  bd.setFloat64(b + _tDrag, d.drag, Endian.little);
  bd.setFloat64(b + _tEnergy, d.energyFtLb, Endian.little);
  bd.setFloat64(b + _tOgw, d.ogwLb, Endian.little);
  bd.setInt32(b + _tFlag, d.flag, Endian.little);
}

void _writeBaseTraj(ByteData bd, int b, BcBaseTrajData s) {
  bd.setFloat64(b + _bTime, s.time, Endian.little);
  bd.setFloat64(b + _bPx, s.px, Endian.little);
  bd.setFloat64(b + _bPy, s.py, Endian.little);
  bd.setFloat64(b + _bPz, s.pz, Endian.little);
  bd.setFloat64(b + _bVx, s.vx, Endian.little);
  bd.setFloat64(b + _bVy, s.vy, Endian.little);
  bd.setFloat64(b + _bVz, s.vz, Endian.little);
  bd.setFloat64(b + _bMach, s.mach, Endian.little);
}

/// The exception of a failed call. [status] is what the function returned (the same value as `err.code`). The
/// interception payload is read only for the status 4: on any other code the struct keeps the caller's old bytes.
BcException _exceptionFrom(
  JSObject module,
  int status,
  int errPtr, {
  bool engineOperation = false,
}) {
  final bd = _heap(module);
  final bytes = <int>[];
  for (var i = 0; i < 512; i++) {
    final b = bd.getUint8(errPtr + _eMessage + i);
    if (b == 0) break;
    bytes.add(b);
  }
  return BcException.fromStatus(
    code: status,
    message: utf8.decode(bytes, allowMalformed: true),
    f64_0: bd.getFloat64(errPtr + _eF0, Endian.little),
    f64_1: bd.getFloat64(errPtr + _eF1, Endian.little),
    f64_2: bd.getFloat64(errPtr + _eF2, Endian.little),
    i32_0: bd.getInt32(errPtr + _eI0, Endian.little),
    engineOperation: engineOperation,
    interception: status == 4
        ? BcInterception(
            _readBaseTraj(bd, errPtr + _eRawData),
            _readTrajData(bd, errPtr + _eFullData),
          )
        : null,
  );
}

Never _throwFromError(JSObject module, int status, int errPtr) =>
    throw _exceptionFrom(module, status, errPtr);

Never _throwFromEngineError(JSObject module, int status, int errPtr) =>
    throw _exceptionFrom(module, status, errPtr, engineOperation: true);

/// The steps as an array in the module's memory. Never NULL, also for no steps (a NULL `steps` is an invalid argument of
/// the library, while an empty one is its "fewer than 3 steps" answer).
int _writeSteps(_WasmArena arena, List<BcBaseTrajData> steps) {
  final ptr = arena.malloc((steps.isEmpty ? 1 : steps.length) * _baseTrajSize);
  final bd = _heap(arena.module);
  for (var i = 0; i < steps.length; i++) {
    _writeBaseTraj(bd, ptr + i * _baseTrajSize, steps[i]);
  }
  return ptr;
}

/// The shot in the module's memory. `calc_step` is NaN: `set_shot` resolves it to the method's default step times
/// `cStepMultiplier`, with the method and the config of the engine (set before).
int _writeShot(_WasmArena arena, BcShot shot) {
  final dragCount = shot.dragTable.length;
  final windCount = shot.winds.length;
  final shotPtr = arena.malloc(_shotSize);
  final machPtr = dragCount > 0 ? arena.malloc(dragCount * 8) : 0;
  final cdPtr = dragCount > 0 ? arena.malloc(dragCount * 8) : 0;
  final windsPtr = windCount > 0 ? arena.malloc(windCount * _windSize) : 0;
  // after the last allocation: malloc may have grown (and detached) the memory
  final bd = _heap(arena.module);
  for (var i = 0; i < dragCount; i++) {
    bd.setFloat64(machPtr + i * 8, shot.dragTable[i].mach, Endian.little);
    bd.setFloat64(cdPtr + i * 8, shot.dragTable[i].cd, Endian.little);
  }
  for (var i = 0; i < windCount; i++) {
    final w = windsPtr + i * _windSize;
    final wind = shot.winds[i];
    bd.setFloat64(w + _wVelocity, wind.velocityFps, Endian.little);
    bd.setFloat64(w + _wDirection, wind.directionFromRad, Endian.little);
    bd.setFloat64(w + _wUntil, wind.untilDistanceFt, Endian.little);
    bd.setFloat64(w + _wMax, wind.maxDistanceFt, Endian.little);
  }
  void d(int at, double v) => bd.setFloat64(shotPtr + at, v, Endian.little);
  d(_sBc, shot.bc);
  d(_sWeight, shot.weightGrain);
  d(_sDiameter, shot.diameterInch);
  d(_sLength, shot.lengthInch);
  d(_sMuzzleVelocity, shot.muzzleVelocityFps);
  d(_sSightHeight, shot.sightHeightFt);
  d(_sTwist, shot.twistInch);
  d(_sTemp, shot.tempC);
  d(_sPressure, shot.pressureHpa);
  d(_sAltitude, shot.altitudeFt);
  d(_sHumidity, shot.humidity);
  d(_sLook, shot.lookAngleRad);
  d(_sElevation, shot.barrelElevationRad);
  d(_sAzimuth, shot.barrelAzimuthRad);
  d(_sCant, shot.cantAngleRad);
  d(_sLatitude, shot.latitudeDeg);
  d(_sAzimuthDeg, shot.azimuthDeg);
  d(_sCalcStep, double.nan);
  bd.setInt32(shotPtr + _sDragTableSize, dragCount, Endian.little);
  bd.setInt32(shotPtr + _sWindCount, windCount, Endian.little);
  bd.setUint32(shotPtr + _sMachData, machPtr, Endian.little);
  bd.setUint32(shotPtr + _sCdData, cdPtr, Endian.little);
  bd.setUint32(shotPtr + _sWinds, windsPtr, Endian.little);
  return shotPtr;
}

int _writeConfig(_WasmArena arena, BcConfig c) {
  final ptr = arena.malloc(_configSize);
  final bd = _heap(arena.module);
  bd.setFloat64(ptr + _cStepMultiplier, c.stepMultiplier, Endian.little);
  bd.setFloat64(
    ptr + _cZeroFindingAccuracy,
    c.zeroFindingAccuracy,
    Endian.little,
  );
  bd.setFloat64(ptr + _cMinimumVelocity, c.minimumVelocity, Endian.little);
  bd.setFloat64(ptr + _cMaximumDrop, c.maximumDrop, Endian.little);
  bd.setInt32(
    ptr + _cMaxIterations,
    toInt32('maxIterations', c.maxIterations),
    Endian.little,
  );
  bd.setFloat64(ptr + _cGravityConstant, c.gravityConstant, Endian.little);
  bd.setFloat64(ptr + _cMinimumAltitude, c.minimumAltitude, Endian.little);
  return ptr;
}

// ============================================================================
// Version and layout
// ============================================================================

String _readCString(JSObject module, int ptr) {
  final bd = _heap(module);
  final bytes = <int>[];
  for (var i = 0; ; i++) {
    final b = bd.getUint8(ptr + i);
    if (b == 0) break;
    bytes.add(b);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

/// The library's version string (`BCLIBCFFI_get_version`).
String _libraryVersion(JSObject module) => _readCString(
  module,
  module
      .callMethodVarArgs<JSNumber>('BCLIBCFFI_get_version'.toJS, [])
      .toDartInt,
);

/// The library's own layout table (`BCLIBCFFI_get_layout`): all of its values.
List<int> _libraryLayout(JSObject module) {
  final count = _call(module, 'BCLIBCFFI_get_layout', [0, 0]);
  if (count <= 0) return const [];
  final buf = module.callMethodVarArgs<JSNumber>('malloc'.toJS, [
    (count * 4).toJS,
  ]).toDartInt;
  try {
    final n = _call(module, 'BCLIBCFFI_get_layout', [buf, count]);
    final bd = _heap(module);
    return [
      for (var i = 0; i < n && i < count; i++)
        bd.getInt32(buf + i * 4, Endian.little),
    ];
  } finally {
    _free(module, buf);
  }
}

/// Throws a [BcAbiMismatchError] unless the module is the C ABI this wrapper was written for: the version rule, then the
/// layout rule (the first `BCLIBCFFI_LAYOUT_FIELD_COUNT` values of `BCLIBCFFI_get_layout` equal [wasm32LayoutValues]).
/// [version] and [layout] are for tests; by default they are the module's.
void verifyWasmModule(JSObject module, {String? version, List<int>? layout}) {
  checkAbiVersion(version ?? _libraryVersion(module));
  checkLayout(layout ?? _libraryLayout(module), wasm32LayoutValues());
}

// ============================================================================
// Handles
// ============================================================================

/// The safety net of an engine that is never disposed: the finalizer holds the module and the handle, never the engine.
final Finalizer<(JSObject, int)> _engineFinalizer = Finalizer(
  (held) => held.$1.callMethodVarArgs<JSAny?>('BCLIBCFFI_engine_destroy'.toJS, [
    held.$2.toJS,
  ]),
);

/// An engine of the module (`BCLIBCFFI_Engine`) for one integration method: [dispose] destroys it, once (a second call
/// does nothing); a use after [dispose] is a [StateError]. JavaScript is single-threaded: no lock.
///
/// Every operation uploads the config and the shot first (the engine keeps no state of ours: a search overwrites the
/// aim of the engine's shot), then runs one `BCLIBCFFI_engine_*` function and copies the result out of the module's
/// memory.
class BcWebEngine {
  final JSObject _module;

  /// The integration method of this engine (`set_method`, once, at creation).
  final BcIntegrationMethod method;
  int _handle;

  // the tolerances the core holds (set_method installed 1e-6 / 1e-6); set_tolerances is called only when they change
  double _rtol = 1e-6, _atol = 1e-6;

  BcWebEngine._(this._module, this.method, this._handle) {
    _engineFinalizer.attach(this, (_module, _handle), detach: this);
  }

  /// `engine_create` and `set_method`. A failed creation leaves nothing to destroy.
  factory BcWebEngine.create(JSObject module, BcIntegrationMethod method) {
    final handle = _using(module, (arena) {
      final out = arena.malloc(4);
      final err = arena.malloc(_errorSize);
      final st = _call(module, 'BCLIBCFFI_engine_create', [out, err]);
      if (st != 0) _throwFromError(module, st, err);
      return _heap(module).getUint32(out, Endian.little);
    });
    if (handle == 0) {
      throw BcException.of(
        BcErrorKind.runtime,
        'BCLIBCFFI_engine_create returned no handle',
      );
    }
    final engine = BcWebEngine._(module, method, handle);
    try {
      _using(module, (arena) {
        final err = arena.malloc(_errorSize);
        final st = _call(module, 'BCLIBCFFI_engine_set_method', [
          handle,
          method.value,
          err,
        ]);
        if (st != 0) _throwFromError(module, st, err);
      });
    } on Object {
      engine.dispose();
      rethrow;
    }
    return engine;
  }

  /// Whether [dispose] was called.
  bool get isDisposed => _handle == 0;

  /// Destroys the native engine. Idempotent.
  void dispose() {
    final handle = _handle;
    if (handle == 0) return;
    _handle = 0;
    _engineFinalizer.detach(this);
    _module.callMethodVarArgs<JSAny?>('BCLIBCFFI_engine_destroy'.toJS, [
      handle.toJS,
    ]);
  }

  int get _live {
    if (_handle == 0) throw StateError('engine is disposed');
    return _handle;
  }

  /// See `BcNativeEngine._upload`: the step and the tolerances are checked, then set (tolerances, config, shot).
  void _upload(
    _WasmArena arena,
    BcShot shot, {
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
    final err = arena.malloc(_errorSize);
    if (adaptive && (rtol != _rtol || atol != _atol)) {
      final st = _call(_module, 'BCLIBCFFI_engine_set_tolerances', [
        h,
        rtol,
        atol,
        err,
      ]);
      if (st != 0) _throwFromError(_module, st, err);
      _rtol = rtol;
      _atol = atol;
    }
    var st = _call(_module, 'BCLIBCFFI_engine_set_config', [
      h,
      _writeConfig(arena, config),
      err,
    ]);
    if (st != 0) _throwFromError(_module, st, err);
    st = _call(_module, 'BCLIBCFFI_engine_set_shot', [
      h,
      _writeShot(arena, shot),
      err,
    ]);
    if (st != 0) _throwFromError(_module, st, err);
  }

  ({int integrationStepCount, int accepted, int rejected}) _stepStats(
    _WasmArena arena,
  ) {
    final out = arena.malloc(_stepStatsSize);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_get_step_stats', [
      _live,
      out,
      err,
    ]);
    if (st != 0) _throwFromError(_module, st, err);
    final bd = _heap(_module);
    return (
      integrationStepCount: bd.getInt32(out + _ssCount, Endian.little),
      accepted: bd.getInt32(out + _ssAccepted, Endian.little),
      rejected: bd.getInt32(out + _ssRejected, Endian.little),
    );
  }

  /// The step statistics of the last integration (of any operation).
  ({int integrationStepCount, int accepted, int rejected}) get stepStats =>
      _using(_module, _stepStats);

  /// `engine_integrate`; with [denseSteps] the accepted steps of the integrator are copied out too (a `TrajSeq` made for
  /// this call and destroyed before it returns). The rows are borrowed from the engine until its next integrate: they
  /// are copied before anything else is called on it.
  BcDenseResult integrate(
    BcShot shot,
    BcTrajectoryRequest request, {
    bool denseSteps = false,
  }) => _using(_module, (arena) {
    final flags = toInt32('filterFlags', request.filterFlags);
    _upload(
      arena,
      shot,
      relativeTolerance: request.relativeTolerance,
      absoluteTolerance: request.absoluteTolerance,
    );
    var seq = 0;
    try {
      if (denseSteps) {
        final out = arena.malloc(4);
        final err = arena.malloc(_errorSize);
        final st = _call(_module, 'BCLIBCFFI_traj_seq_create', [out, err]);
        if (st != 0) _throwFromError(_module, st, err);
        seq = _heap(_module).getUint32(out, Endian.little);
        if (seq == 0) {
          throw BcException.of(
            BcErrorKind.runtime,
            'BCLIBCFFI_traj_seq_create returned no handle',
          );
        }
      }
      final recs = arena.malloc(4);
      final count = arena.malloc(4);
      final reason = arena.malloc(4);
      final err = arena.malloc(_errorSize);
      final st = _call(_module, 'BCLIBCFFI_engine_integrate', [
        _live,
        request.rangeLimitFt,
        request.rangeStepFt,
        request.timeStep,
        flags,
        seq,
        recs,
        count,
        reason,
        err,
      ]);
      if (st != 0) _throwFromEngineError(_module, st, err);
      final bd = _heap(_module);
      final rowsPtr = bd.getUint32(recs, Endian.little);
      final n = bd.getInt32(count, Endian.little);
      final trajectory = <BcTrajectoryData>[
        for (var i = 0; i < n; i++) _readTrajData(bd, rowsPtr + i * _trajSize),
      ];
      final why = checkTerminationReason(bd.getInt32(reason, Endian.little));
      final steps = seq == 0 ? <BcBaseTrajData>[] : _seqToList(arena, seq);
      final stats = _stepStats(arena);
      return BcDenseResult(
        trajectory,
        why,
        steps,
        method.isAdaptive ? BcStepStats(stats.accepted, stats.rejected) : null,
        stats.integrationStepCount,
      );
    } finally {
      if (seq != 0) {
        _module.callMethodVarArgs<JSAny?>('BCLIBCFFI_traj_seq_destroy'.toJS, [
          seq.toJS,
        ]);
      }
    }
  });

  /// The steps of a sequence, copied out of its (borrowed) buffer.
  List<BcBaseTrajData> _seqToList(_WasmArena arena, int seq) {
    final countPtr = arena.malloc(4);
    final data = _call(_module, 'BCLIBCFFI_traj_seq_data', [seq, countPtr]);
    final bd = _heap(_module);
    final n = bd.getInt32(countPtr, Endian.little);
    if (n <= 0 || data == 0) return <BcBaseTrajData>[];
    return [
      for (var i = 0; i < n; i++) _readBaseTraj(bd, data + i * _baseTrajSize),
    ];
  }

  /// `engine_integrate_at`.
  BcInterception integrateAt(
    BcShot shot,
    BcBaseTrajInterpKey key,
    double targetValue,
  ) => _using(_module, (arena) {
    _upload(arena, shot);
    final raw = arena.malloc(_baseTrajSize);
    final full = arena.malloc(_trajSize);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_integrate_at', [
      _live,
      key.value,
      targetValue,
      raw,
      full,
      err,
    ]);
    if (st != 0) _throwFromEngineError(_module, st, err);
    final bd = _heap(_module);
    return BcInterception(_readBaseTraj(bd, raw), _readTrajData(bd, full));
  });

  /// `engine_trajectory_data_from_base` for a shot (uploads it first).
  BcTrajectoryData trajectoryDataFromBase(
    BcShot shot,
    BcBaseTrajData step,
    int flag,
  ) => _using(_module, (arena) {
    final f = toInt32('flag', flag);
    _upload(arena, shot);
    return _fromBase(arena, step, f);
  });

  BcTrajectoryData _fromBase(_WasmArena arena, BcBaseTrajData step, int flag) {
    final raw = arena.malloc(_baseTrajSize);
    final out = arena.malloc(_trajSize);
    final err = arena.malloc(_errorSize);
    _writeBaseTraj(_heap(_module), raw, step);
    final st = _call(_module, 'BCLIBCFFI_engine_trajectory_data_from_base', [
      _live,
      raw,
      flag,
      out,
      err,
    ]);
    if (st != 0) _throwFromError(_module, st, err);
    return _readTrajData(_heap(_module), out);
  }

  /// `engine_find_apex`, as a full record flagged APEX.
  BcTrajectoryData findApex(BcShot shot) => _using(_module, (arena) {
    _upload(arena, shot);
    final apex = arena.malloc(_baseTrajSize);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_find_apex', [_live, apex, err]);
    if (st != 0) _throwFromEngineError(_module, st, err);
    return _fromBase(arena, _readBaseTraj(_heap(_module), apex), 16);
  });

  /// `engine_find_max_range`.
  BcMaxRangeResult findMaxRange(
    BcShot shot,
    double lowAngleDeg,
    double highAngleDeg,
  ) => _using(_module, (arena) {
    _upload(arena, shot);
    final out = arena.malloc(_maxRangeSize);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_find_max_range', [
      _live,
      lowAngleDeg,
      highAngleDeg,
      bcApexIsMaxRangeRadians,
      out,
      err,
    ]);
    if (st != 0) _throwFromEngineError(_module, st, err);
    final bd = _heap(_module);
    return BcMaxRangeResult(
      bd.getFloat64(out + _mRange, Endian.little),
      bd.getFloat64(out + _mAngle, Endian.little),
    );
  });

  /// `engine_zero_angle_with_fallback`: the total elevation, in radians.
  double zeroAngle(BcShot shot, double distanceFt) => _using(_module, (arena) {
    _upload(arena, shot);
    final out = arena.malloc(8);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_zero_angle_with_fallback', [
      _live,
      distanceFt,
      bcApexIsMaxRangeRadians,
      bcAllowedZeroErrorFeet,
      out,
      err,
    ]);
    if (st != 0) _throwFromEngineError(_module, st, err);
    return _heap(_module).getFloat64(out, Endian.little);
  });

  /// `engine_find_zero_angle` (Ridder's method; [lofted] selects the high arc).
  double findZeroAngle(BcShot shot, double distanceFt, bool lofted) =>
      _using(_module, (arena) {
        _upload(arena, shot);
        final out = arena.malloc(8);
        final err = arena.malloc(_errorSize);
        final st = _call(_module, 'BCLIBCFFI_engine_find_zero_angle', [
          _live,
          distanceFt,
          lofted ? 1 : 0,
          bcApexIsMaxRangeRadians,
          bcAllowedZeroErrorFeet,
          out,
          err,
        ]);
        if (st != 0) _throwFromEngineError(_module, st, err);
        return _heap(_module).getFloat64(out, Endian.little);
      });

  BcZeroPointResult _readZeroPoint(int ptr) {
    final bd = _heap(_module);
    // a fast path (a close target, a vertical shot, ...): the angle is valid, there is no point
    if (bd.getInt32(ptr + _zHasPoint, Endian.little) == 0) {
      throw BcException.of(BcErrorKind.solverRuntime, bcNoZeroPointMessage);
    }
    return BcZeroPointResult(
      bd.getFloat64(ptr + _zAngle, Endian.little),
      _readTrajData(bd, ptr + _zPoint),
    );
  }

  /// `engine_zero_point_with_fallback`.
  BcZeroPointResult zeroPoint(BcShot shot, double distanceFt) =>
      _using(_module, (arena) {
        _upload(arena, shot);
        final out = arena.malloc(_zeroPointSize);
        final err = arena.malloc(_errorSize);
        final st = _call(_module, 'BCLIBCFFI_engine_zero_point_with_fallback', [
          _live,
          distanceFt,
          bcApexIsMaxRangeRadians,
          bcAllowedZeroErrorFeet,
          out,
          err,
        ]);
        if (st != 0) _throwFromEngineError(_module, st, err);
        return _readZeroPoint(out);
      });

  /// `engine_find_zero_point` (Ridder's method).
  BcZeroPointResult findZeroPoint(
    BcShot shot,
    double distanceFt,
    bool lofted,
  ) => _using(_module, (arena) {
    _upload(arena, shot);
    final out = arena.malloc(_zeroPointSize);
    final err = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_engine_find_zero_point', [
      _live,
      distanceFt,
      lofted ? 1 : 0,
      bcApexIsMaxRangeRadians,
      bcAllowedZeroErrorFeet,
      out,
      err,
    ]);
    if (st != 0) _throwFromEngineError(_module, st, err);
    return _readZeroPoint(out);
  });
}

// ============================================================================
// Main API class
// ============================================================================

class BcLibCWeb implements BcEngine {
  final JSObject _module;
  final Map<BcIntegrationMethod, BcWebEngine> _engines = {};
  bool _disposed = false;

  BcLibCWeb._(this._module);

  /// Loads and instantiates the wasm module and checks that it is the C ABI this wrapper was written for (the version
  /// and the layout, see [verifyWasmModule]: a [BcAbiMismatchError] otherwise). Call once per app; the result can be
  /// reused for any number of shots/calls.
  ///
  /// By default the wasm module embedded in this package is used, so this
  /// works the same in Dart web, Flutter web and `dart test -p chrome`.
  /// Pass [wasmUrl] only to load a differently-built or differently-hosted
  /// artifact instead.
  static Future<BcLibCWeb> open({String? wasmUrl}) async {
    final module = await _loadModule(wasmUrl);
    verifyWasmModule(module);
    return BcLibCWeb._(module);
  }

  /// The engine of [method] of this module, created on first use (one per method).
  BcWebEngine engineFor(BcIntegrationMethod method) {
    if (_disposed) throw StateError('BcLibCWeb is disposed');
    return _engines[method] ??= BcWebEngine.create(_module, method);
  }

  /// Destroys the engines. Idempotent; any call afterwards is a [StateError].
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
      _callDouble(_module, 'BCLIBCFFI_get_correction', [distanceFt, offsetFt]);

  @override
  double calculateEnergy(double bulletWeightGrain, double velocityFps) =>
      _callDouble(_module, 'BCLIBCFFI_calculate_energy', [
        bulletWeightGrain,
        velocityFps,
      ]);

  @override
  double calculateOgw(double bulletWeightGrain, double velocityFps) =>
      _callDouble(_module, 'BCLIBCFFI_calculate_ogw', [
        bulletWeightGrain,
        velocityFps,
      ]);

  // ── BcShot-based API ────────────────────────────────────────────────────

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
  BcHitResult integrateShot(BcShot shot, BcTrajectoryRequest request) {
    final r = engineFor(shot.method).integrate(shot, request);
    return BcHitResult(r.trajectory, r.reason, r.integrationStepCount, r.stats);
  }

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
  }) => engineFor(shot.method).integrate(
    shot,
    BcTrajectoryRequest(
      rangeLimitFt: request.rangeLimitFt,
      rangeStepFt: request.rangeStepFt,
      timeStep: request.timeStep,
      filterFlags: request.filterFlags,
      relativeTolerance: relativeTolerance ?? request.relativeTolerance,
      absoluteTolerance: absoluteTolerance ?? request.absoluteTolerance,
    ),
    denseSteps: true,
  );

  @override
  BcBaseTrajData denseGetAt(
    List<BcBaseTrajData> steps,
    BcBaseTrajInterpKey key,
    double value, {
    double startFromTime = 0.0,
  }) => _using(_module, (arena) {
    if (_disposed) throw StateError('BcLibCWeb is disposed');
    final stepsPtr = _writeSteps(arena, steps);
    final outPtr = arena.malloc(_baseTrajSize);
    final errPtr = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_traj_get_at', [
      stepsPtr,
      steps.length,
      key.value,
      value,
      startFromTime,
      outPtr,
      errPtr,
    ]);
    if (st != 0) _throwFromError(_module, st, errPtr);
    return _readBaseTraj(_heap(_module), outPtr);
  });

  @override
  BcBaseTrajData denseGetAtSlantHeight(
    List<BcBaseTrajData> steps,
    double lookAngleRad,
    double value,
  ) => _using(_module, (arena) {
    if (_disposed) throw StateError('BcLibCWeb is disposed');
    final stepsPtr = _writeSteps(arena, steps);
    final outPtr = arena.malloc(_baseTrajSize);
    final errPtr = arena.malloc(_errorSize);
    final st = _call(_module, 'BCLIBCFFI_traj_get_at_slant_height', [
      stepsPtr,
      steps.length,
      lookAngleRad,
      value,
      outPtr,
      errPtr,
    ]);
    if (st != 0) _throwFromError(_module, st, errPtr);
    return _readBaseTraj(_heap(_module), outPtr);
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
  }) => _using(_module, (arena) {
    final f = toInt32('flag', flag);
    final p0 = arena.malloc(_trajSize);
    final p1 = arena.malloc(_trajSize);
    final p2 = arena.malloc(_trajSize);
    final outPtr = arena.malloc(_trajSize);
    final errPtr = arena.malloc(_errorSize);
    // after the last allocation: malloc may have grown (and detached) the memory
    final bd = _heap(_module);
    _writeTrajData(bd, p0, t0);
    _writeTrajData(bd, p1, t1);
    _writeTrajData(bd, p2, t2);
    final st = _call(_module, 'BCLIBCFFI_interpolate_trajectory_data', [
      key.value,
      value,
      p0,
      p1,
      p2,
      f,
      method.value,
      outPtr,
      errPtr,
    ]);
    if (st != 0) _throwFromError(_module, st, errPtr);
    return _readTrajData(_heap(_module), outPtr);
  });
}
