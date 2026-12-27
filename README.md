# bclibc

Dart FFI bindings for the [bclibc](https://github.com/ballistics-lab/bclibc) ballistics engine.

[![Made in Ukraine]][SWUBadge]

[![License]](LICENSE)
[![Pub Version]][pub package]
[![powered by bclibc]][bclibc repo]

![Linux] ![Windows] ![macOS] ![iOS] ![Android] ![WebAssembly]

[![coverage]][CodecovUrl]
[![CI](https://github.com/ballistics-lab/dart-bclibc/actions/workflows/ci.yml/badge.svg)](https://github.com/ballistics-lab/dart-bclibc/actions/workflows/ci.yml)

A thin Dart wrapper around `libbclibc_ffi` (bclibc **C ABI v3**) — a high-performance 3-DOF + spin drift ballistic solver engine with six integration methods (RK4, Euler, Velocity Verlet, and the adaptive Cash-Karp, Dormand-Prince and Tsitouras). The wrapper marshals units and arguments and calls the library; the ballistics is the library's, and the authority order is the Python spec ([py-ballisticcalc](https://github.com/o-murphy/py-ballisticcalc)) → bclibc → this package. Ships the [bclibc](https://github.com/ballistics-lab/bclibc) C++ source in the package; no pre-built binaries and no downloads.

One package for Dart, Flutter and the web — no companion package. Native targets get the library from a build hook that compiles the bundled sources (`dart run`, `dart test`, `flutter build` and `flutter test` all work, offline, no setup); web targets run the engine as a wasm module embedded in the package.

---

## Table of Contents

- [bclibc](#bclibc)
  - [Table of Contents](#table-of-contents)
  - [Quick start](#quick-start)
  - [API](#api)
    - [Input types](#input-types)
    - [Result types](#result-types)
    - [`BcLibC` methods](#bclibc-methods)
    - [Enums](#enums)
  - [Async API](#async-api)
  - [Atmosphere and Coriolis](#atmosphere-and-coriolis)
  - [Unit system](#unit-system)
  - [Building](#building)
    - [Prerequisites](#prerequisites)
    - [Clone](#clone)
    - [Native library](#native-library)
    - [Regenerate FFI bindings](#regenerate-ffi-bindings)
    - [Run tests](#run-tests)
  - [Native library](#native-library-1)
  - [Dependencies](#dependencies)
  - [License](#license)

---

## Quick start

```dart
import 'package:bclibc/bclibc.dart';

final bc = BcLibC.open(); // loads the native library once and checks its version and layout

final shot = BcShot(
  bc: 0.295,
  weightGrain: 168.0,
  diameterInch: 0.308,
  lengthInch: 1.22,
  muzzleVelocityFps: 2750.0,
  sightHeightFt: 0.1148,
  twistInch: 10.0,
  tempC: 15.0,
  pressureHpa: 1013.25,
  altitudeFt: 0.0,
  dragTable: [BcDragPoint(0.0, 0.0), /* … Mach / CD pairs … */],
  lookAngleRad: 0.0,
  barrelElevationRad: 0.0,
);

final hit = bc.integrateShot(
  shot,
  BcTrajectoryRequest(rangeLimitFt: 3000.0, rangeStepFt: 100.0),
);

for (final pt in hit.trajectory) {
  print('${pt.distanceFt} ft  ${pt.velocityFps} fps  ${pt.heightFt} ft');
}

bc.dispose(); // destroys the engines (also done by a finalizer when `bc` is garbage collected)
```

### Engines, lifetime and isolates

The library hands out opaque handles. `BcLibC` (native) and `BcLibCWeb` (web) keep **one engine per integration method**, created
on first use; `dispose()` destroys them (idempotent; a call afterwards is a `StateError`). `BcNativeEngine` / `BcWebEngine` and
`BcTrajSeq` can also be used directly; they are `Finalizable` and have an explicit `dispose()` too. An engine belongs to the
isolate that created it: the VM refuses to send one to another isolate (`AsyncCalculator` opens its own in each isolate it
runs a call on and destroys it afterwards), so there is nothing to lock.

`BcLibC.open()` / `BcLibCWeb.open()` verify the library before use and throw `BcAbiMismatchError` when it is not the C ABI v3
this package was written for: the version (same major, library minor not older, patch ignored; a development build such as
`2.2.1-130-gab68dd7` is accepted) and the layout (`BCLIBCFFI_get_layout`: 97 values, compared with the offsets of the Dart structs
on native and with the wasm32 table on the web).

---

## API

### Input types

| Dart type             | Description                                                                                                                                                                               |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `BcShot`              | The shot input (natural units). All physics — atmosphere density, Coriolis, the PCHIP drag curve, the exact cant model — is the library's. The step is the library's too (`cStepMultiplier` times the method's base step). |
| `BcTrajectoryRequest` | Step size, range limit, and `BCLIBCFFI_TrajFlag` filter bitmask.                                                                                                                          |
| `BcConfig`            | Solver knobs (step multiplier, accuracy, gravity constant, ...) with the defaults of the Python engine config, and `relativeTolerance` / `absoluteTolerance` (default 1e-6) of the adaptive methods, which apply to every operation of such an engine. |
| `BcDragPoint`         | One Mach / CD entry for the drag table.                                                                                                                                                   |
| `BcWind`              | One wind segment (velocity, direction, distance bounds).                                                                                                                                  |

### Result types

| Dart type          | Description                                           |
| ------------------ | ----------------------------------------------------- |
| `BcTrajectoryData` | One filtered trajectory record.                       |
| `BcHitResult`      | Full trajectory list + `BcTerminationReason`, `integrationStepCount` and, for the adaptive methods, `BcStepStats`. The rows are copies: the library's own buffer is reused by its next integrate. |
| `BcInterception`   | Single interpolated point from `integrateAtShot`.     |
| `BcMaxRangeResult` | Max range (ft) + angle (rad) from `findMaxRangeShot`. |
| `BcDenseResult`    | Filtered rows + the accepted steps of the integrator (`BcBaseTrajData`) + `BcStepStats` (adaptive methods), from `integrateDenseShot`. |

### `BcLibC` methods

| Method                                       | Description                                     |
| -------------------------------------------- | ----------------------------------------------- |
| `BcLibC.open()`                              | Load the native library (call once at startup); `dispose()` when done. |
| `integrateShot(BcShot, BcTrajectoryRequest)` | Full filtered trajectory (a request can override the adaptive tolerances). |
| `integrateAtShot(BcShot, key, value)`        | Single interpolated point at a trajectory key; a value that is never reached is a `BcException` of kind `interception` with the last valid point. |
| `integrateDenseShot(BcShot, BcTrajectoryRequest)` | Filtered rows and the accepted steps of the integrator (dense output), for every method. |
| `denseGetAt(steps, key, value)`              | The step where a key reaches a value, interpolated in the dense output. |
| `denseGetAtSlantHeight(steps, lookAngleRad, value)` | The step where the height above the line of sight reaches a value. |
| `trajectoryDataFromStep(BcShot, step, flag:)` | The full record (distance, drop, windage, energy, ...) of one dense step. |
| `findZeroAngleShot(BcShot, distanceFt)`      | Barrel elevation (total) to zero at distance: Newton's method, Ridder's as the fallback. |
| `findZeroAngleRidderShot(BcShot, distanceFt, lofted:)` | The same by Ridder's method; `lofted` selects the high arc. |
| `findZeroPointShot` / `findZeroPointRidderShot` | The same, with the trajectory point the zero was determined at. A close target or a vertical shot has an angle but no point: a `BcException` of kind `solverRuntime`. |
| `findApexShot(BcShot)`                       | Highest point of the trajectory arc.            |
| `findMaxRangeShot(BcShot, lowAngleDeg:, highAngleDeg:)` | Maximum range and corresponding angle (default bracket 0..90). |
| `getCorrection(distanceFt, offsetFt)`        | Angular correction (rad) for a linear offset.   |
| `calculateEnergy(grains, fps)`               | Kinetic energy (ft-lb).                         |
| `calculateOgw(grains, fps)`                  | Optimal Game Weight.                            |

`Calculator` / `AsyncCalculator` wrap them in the unit types (`Shot`, `Distance`, `Angular`, ...): `fire`, `getAt`, `getAtDistance`,
`findApex`, `findMaxRange`, `zeroAngle`, `findZeroAngle`, `zeroPoint`, `findZeroPoint`, `integrateRawAt`,
`barrelElevationForTarget`, `aimingSolutionForTarget`, `setWeaponZero`. `fire` throws a `TrajectoryRangeException` (with the rows
up to there) when the flight ends on the minimum velocity, the maximum drop or the minimum altitude, unless
`raiseRangeError: false`.

### Errors

A failed call throws a `BcException`; `BcException.kind` is a `BcErrorKind` (`outOfRange`, `zeroFinding`, `interception`,
`solverRuntime`, `domain`, `invalidArgument`, `outOfBounds`, `logic`, `runtime`; the reserved status 5 and a status this
package does not know are `runtime`). The fields that go with a
kind are set: `requestedDistanceFt` / `maxRangeFt` / `lookAngleRad` (`outOfRange`), `zeroFindingError` /
`lastBarrelElevationRad` / `iterationsCount` (`zeroFinding`), `requestedValue` / `minimumValue` / `maximumValue`
(`outOfBounds`: a key beyond the dense output), `lhs` / `rhs` (`domain`). The native and the web backend throw the same
thing for the same failure.

### Enums

| Dart enum             | Description                                                                          |
| --------------------- | ------------------------------------------------------------------------------------ |
| `BCLIBCFFI_TrajFlag`  | Trajectory filter flags (`BCLIBCFFI_TRAJ_FLAG_RANGE`, `BCLIBCFFI_TRAJ_FLAG_APEX`, …) |
| `BcTerminationReason` | Why integration stopped (`BcHitResult.reason`).                                      |
| `BcBaseTrajInterpKey` | Key field selector for `integrateAtShot` (`.posX`, `.time`, `.mach`, …).             |
| `BcIntegrationMethod` | `.rk4` (default), `.euler`, `.velocityVerlet`, `.rkck`, `.dopri`, `.tsitouras` (`BcShot.method`). |

`BcTerminationReason`, `BcBaseTrajInterpKey`, and `BcIntegrationMethod` (from
`lib/ffi/bclibc_types.dart`) are platform-agnostic — the same types work with
both `BcLibC` (native) and `BcLibCWeb` (web). They replace the raw
ffigen-generated `BCLIBCFFI_*` enum classes in the public API; those still
exist in `bclibc_bindings.g.dart` but are native-internal implementation
detail now.

---

## Async API

`AsyncCalculator` is the `Future`-returning counterpart to `Calculator` and the
one to use on the web. On native targets each call runs on a fresh isolate; on
the web the embedded wasm module is instantiated once (the only inherently async
part) and every call after that is a plain synchronous call into it.

```dart
import 'package:bclibc/bclibc.dart';

final result = await AsyncCalculator().fire(
  shot: shot,
  trajectoryRange: Distance.meter(1000),
);
```

### Dense output and points between the rows

`fire` returns the rows you asked for (every `trajectoryStep`, and the events). With `denseOutput: true` the result also
carries the accepted steps of the integrator (`HitResult.denseSteps`), and `getAt` / `getAtDistance` interpolate in them
(the interpolation is bclibc's, the same on the native and the web backend) and give a full record at any point:

```dart
final calc = Calculator(method: BcIntegrationMethod.dopri); // or AsyncCalculator()
final hit = calc.fire(
  shot: shot,
  trajectoryRange: Distance.meter(1000),
  trajectoryStep: Distance.meter(100),
  denseOutput: true, // the adaptive methods also take relativeTolerance / absoluteTolerance (default 1e-6)
);

final at150 = calc.getAtDistance(hit, Distance.meter(150));              // downrange
final at1s = calc.getAt(hit, BcBaseTrajInterpKey.time, 1.0);             // any BcBaseTrajInterpKey
```

Without `denseOutput`, `getAtDistance` interpolates between the rows (three-point PCHIP through the rows around the
distance), and `getAt` throws a `StateError`; a distance outside the rows is a `RangeError`. `HitResult.getAtDistance` is
the nearest row, not an interpolation. A key the trajectory does not reach is a `BcException` of kind `outOfBounds`.

---

## Atmosphere and Coriolis

When using `BcShot`:

- Pass `pressureHpa: 0` for vacuum (zero drag).
- Pass `latitudeDeg: double.nan` to disable Coriolis (default `BcShot` value).
- Pass `azimuthDeg: double.nan` for flat-fire drift only.

---

## Unit system

`lib/unit.dart` provides typed unit wrappers with an `in_()` / `toDouble()` API; the factors are the exact definitions of
py-ballisticcalc (the tests compare them bit for bit), and `Angular` is normalised to (−π, π] as there:

```dart
import 'package:bclibc/unit.dart';

final t = Temperature.celsius(15.0);
print(t.in_(Unit.fahrenheit)); // 59.0

final d = Distance.meter(100.0);
print(d.in_(Unit.foot));       // 328.0839...
```

Available types: `Distance`, `Velocity`, `Temperature`, `Pressure`, `Angular`, `Weight`, `Energy`.

---

## Building

> [!NOTE]
> `example/` is a Flutter app, and a plain `dart pub get` in the repository root
> resolves it too. Without the Flutter SDK use `dart pub get --no-example` (the
> Makefile and CI do).

### Prerequisites

- Dart SDK ≥ 3.11.4
- C++17 compiler (GCC / Clang on Linux/macOS, MSVC 2022 on Windows) — the build hook drives it directly, no CMake needed
- LLVM/Clang dev headers (only for regenerating FFI bindings)
- zig (via `uv run --with ziglang`) — only for rebuilding the embedded wasm module

### Clone

```bash
git clone --recurse-submodules https://github.com/ballistics-lab/dart-bclibc.git
cd dart-bclibc
```

If you cloned without `--recurse-submodules`:

```bash
git submodule update --init
```

### Native library

There is no build step. `hook/build.dart` compiles `libbclibc_ffi` from the
bundled `bclibc/` sources whenever Dart or Flutter needs it (`dart run`,
`dart test`, `flutter run/build/test`), and the `@Native` bindings in
`lib/ffi/bclibc_bindings.g.dart` resolve it through the resulting code asset —
the same way in every mode. A C++ toolchain (clang/gcc, MSVC or Xcode) must be
installed; nothing is downloaded.

### Regenerate FFI bindings

```bash
# Install LLVM first:
#   Linux:   sudo apt install libclang-dev clang
#   macOS:   brew install llvm
#   Windows: winget install LLVM

make ffigen
```

The generated file is `lib/ffi/bclibc_bindings.g.dart`.

### Run tests

```bash
make test        # native tests (the build hook compiles the library)
make web-test    # web tests in Chrome, against the embedded wasm module
make py-test     # py-ballisticcalc's own tests through the Dart package (python/, tool/py_bridge)
```

`test/convergence_test.dart` runs the shared convergence fixture of bclibc (`bclibc/tests/convergence/convergence.json`: 24 shots,
1278 cases, the numbers of the pure-Python spec) through the public API on the native backend. It reads
`$BCLIBC_CONVERGENCE_DIR/convergence.json` if the variable is set; a missing fixture skips it locally and fails it when `CI` is
set. The cases of the known disagreement `adaptive-stop-overshoot` (the adaptive methods end a flight that stops on a limit at the
end of the last large step) are strict expected failures: they fail when the core starts to agree with the spec. The web backend
runs the same core as a wasm module and is covered by `test/web/`; the fixture is a file, which the browser test runner cannot read.

After bumping the `bclibc` submodule, rebuild the embedded wasm module with
`uv run --with ziglang make build-wasm`; `make verify-bclibc` (also run in CI,
and as a pre-commit hook after `make install-hooks`) checks that the submodule,
the wasm module and this package's changelog agree on one bclibc commit.

---

## Native library

| Platform | Library name          |
| -------- | --------------------- |
| Linux    | `libbclibc_ffi.so`    |
| macOS    | `libbclibc_ffi.dylib` |
| Windows  | `bclibc_ffi.dll`      |

Android and iOS are built by the same hook (the Flutter tool drives it for
those targets). WebAssembly uses the module embedded in
`lib/ffi/bclibc_wasm.g.dart` instead, rebuilt with `make build-wasm`.

---

## Dependencies

| Dependency                                                                                                                                                      | Role                                                                                         |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| [bclibc](https://github.com/ballistics-lab/bclibc)                                                                                                              | C++ ballistic solver engine (3-DOF + spin drift, RK4) — LGPL-3.0, bundled as a git submodule |
| [ffi](https://pub.dev/packages/ffi)                                                                                                                             | Dart ↔ C FFI bindings                                                                        |
| [hooks](https://pub.dev/packages/hooks), [code_assets](https://pub.dev/packages/code_assets), [native_toolchain_c](https://pub.dev/packages/native_toolchain_c) | Build hook that compiles the bundled sources into a native asset                             |
| [web](https://pub.dev/packages/web)                                                                                                                             | `dart:js_interop` bindings used by the web (wasm) backend                                    |

---

## License

Copyright (C) 2026 Yaroshenko Dmytro (o-murphy)

This library is free software: you can redistribute it and/or modify it under the terms of the **GNU Lesser General Public License v3.0** as published by the Free Software Foundation.

See [LICENSE](LICENSE) for the full text. See [CHANGELOG](CHANGELOG.md) for release history.

> [!NOTE]
> `bclibc` (the ballistic solver engine, located in `bclibc/`) is licensed separately under the **GNU Lesser General Public License v3.0**. See [`bclibc/LICENSE`](bclibc/LICENSE).

> [!WARNING]
> **Risk notice.** This package performs approximate simulations of complex physical processes. Calculation results must not be considered as completely or reliably reflecting actual projectile behaviour. Results may be used for educational purposes only and must not be relied upon in any context where an incorrect calculation could cause financial harm or put a human life at risk.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.


<!-- REUSABLE LINKS -->


[Made in Ukraine]: https://img.shields.io/badge/made_in-Ukraine-ffd700.svg?labelColor=0057b7&style=flat-square
[SWUBadge]: https://stand-with-ukraine.pp.ua

[License]: https://img.shields.io/badge/License-LGPL%20v3-blue.svg

[Pub Version]: https://img.shields.io/pub/v/bclibc?logo=dart&cacheSeconds=0
[pub package]: https://pub.dev/packages/bclibc

[coverage]:
https://codecov.io/gh/ballistics-lab/dart-bclibc/graph/badge.svg

[CodecovUrl]:
https://codecov.io/gh/ballistics-lab/dart-bclibc

[Linux]: https://img.shields.io/badge/Linux-x86__64%20%7C%20arm64-grey?logo=linux&logoColor=black&labelColor=FCC624
[Windows]: https://img.shields.io/badge/x86__64-grey?logo=windows&logoColor=black&label=Windows&labelColor=0078D4
[Android]: https://img.shields.io/badge/Android-arm64%20%7C%20armv7%20%7C%20x86__64-grey?logo=android&logoColor=white&labelColor=3DDC84
[iOS]: https://img.shields.io/badge/iOS-arm64-grey?logo=apple&logoColor=white&labelColor=000000
[macOS]: https://img.shields.io/badge/macOS-arm64%20%7C%20x86__64-grey?logo=apple&logoColor=white&labelColor=000000
[WebAssembly]: https://img.shields.io/badge/WebAssembly-grey?logo=webassembly&logoColor=white&labelColor=654FF0

[bclibc repo]: https://github.com/ballistics-lab/bclibc
[powered by bclibc]:
https://img.shields.io/badge/bclibc-0d1228?logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPD94bWwgdmVyc2lvbj0iMS4wIiBzdGFuZGFsb25lPSJubyI%2FPgo8IURPQ1RZUEUgc3ZnIFBVQkxJQyAiLS8vVzNDLy9EVEQgU1ZHIDIwMDEwOTA0Ly9FTiIgImh0dHA6Ly93d3cudzMub3JnL1RSLzIwMDEvUkVDLVNWRy0yMDAxMDkwNC9EVEQvc3ZnMTAuZHRkIj4KPHN2ZyB2ZXJzaW9uPSIxLjAiIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIgd2lkdGg9IjEwMjQuMDAwMDAwcHQiIGhlaWdodD0iMTAyNC4wMDAwMDBwdCIgdmlld0JveD0iMCAwIDEwMjQuMDAwMDAwIDEwMjQuMDAwMDAwIiBwcmVzZXJ2ZUFzcGVjdFJhdGlvPSJ4TWlkWU1pZCBtZWV0Ij4KCTxjaXJjbGUgY3g9IjUxMiIgY3k9IjUxMiIgcj0iNTEyIiBmaWxsPSIjMGQxMjI4IiAvPgoJPGcgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoLTEwMCwxMTI0KSBzY2FsZSgwLjEyMDAwMCwtMC4xMjAwMDApIiBmaWxsPSIjRkZGRkZGIiBzdHJva2U9Im5vbmUiPgoJCTxwYXRoIGQ9Ik01MDU1IDgwNzEgYy0xNjcgLTMzMyAtMjczIC03NjggLTI5MiAtMTE5OCBsLTYgLTE0MyAzNDYgMCAzNDcgMCAwCjYzIGMwIDI3NSAtODAgNzMxIC0xNzUgMTAwNyAtMzkgMTEyIC0xNDUgMzQzIC0xNjMgMzU0IC03IDQgLTI5IC0yOCAtNTcgLTgzegptLTE1IC0yODkgYy00NiAtMjI1IC05MCAtNjYzIC05MCAtODk0IDAgLTEwNCAtMiAtMTA4IC02MSAtMTA4IGwtNDkgMCAwIDc4CmMxIDE1OSA0OCA0ODIgMTAxIDY5MCAzNCAxMzQgMTE5IDM5NiAxMjUgMzg5IDMgLTMgLTkgLTcyIC0yNiAtMTU1eiIgLz4KCQk8cGF0aCBkPSJNNDcxMCA2NDA2IGwwIC0yNDQgMjMgLTYgYzEyIC0zIDMyIC02IDQ1IC02IGwyMiAwIDAgMjI1IDAgMjI1IDY1IDAKNjUgMCAwIC0yMjUgMCAtMjI1IDI4MyAyIDI4MiAzIDMgMjQ4IDIgMjQ3IC0zOTUgMCAtMzk1IDAgMCAtMjQ0eiIgLz4KCQk8cGF0aCBkPSJNNDQyNCA2MTExIGMtMTggLTUgLTQ4IC0xOCAtNjggLTMwIC0xMzcgLTg1IC0xMjAgLTMwMCAyOSAtMzcwIGw0NgotMjEgLTMgLTUzMyAtMyAtNTMyIC0yMyAtNTggYy0xOCAtNDUgLTU0NSAtODUwIC04NzkgLTEzNDMgLTc2IC0xMTMgLTExMgotMjkxIC04MyAtNDE1IDQxIC0xNzcgMTY5IC0zMTIgMzQwIC0zNTkgNTkgLTE3IDI1OTMgLTE1IDI2NTUgMiAxMTQgMzAgMjMzCjEyMiAyODcgMjI0IDc2IDE0MiA3NyAzNDMgMyA0ODYgLTI4IDU0IC0xMzMgMjEzIC01NzMgODc1IC0xNzYgMjY2IC0zMzEgNTA5Ci0zNDQgNTQwIC0yMyA1OCAtMjMgNjAgLTI2IDU4OCBsLTMgNTMwIDQ1IDE4IGM1MiAyMiAxMDEgODAgMTE3IDE0MSAyNCA5MAotMjMgMTk2IC0xMDYgMjM2IC01NCAyNiAtMTk5IDM1IC0yMDEgMTMgLTEgLTcgLTIgLTE3IC0zIC0yMiAwIC01IC04OCAtNwotMjA4IC0zIC0xNTQgNCAtMjA0IDIgLTE5OSAtNiA0IC03IDE1IC0xMiAyNiAtMTIgMTAgMCA5MiAtMTMgMTgxIC0yOSA5MCAtMTYKMjA2IC0zMyAyNTggLTM3IDEwOSAtNyAxNDEgLTI3IDE0MSAtODYgLTEgLTYwIC00OCAtOTggLTEyNSAtOTggbC00NiAwIDMKLTU5MiAzIC01OTMgMjUgLTcwIGMxOCAtNTIgODAgLTE1NCAyNDEgLTM5NSA0NzYgLTcxNCA2ODkgLTEwNDMgNzEwIC0xMDk3IDE2Ci00NCAyMiAtNzkgMjIgLTE0MyAwIC0xNzQgLTgxIC0yOTMgLTIzNyAtMzQ3IC00OCAtMTcgLTEyNSAtMTggLTEzMzEgLTE4CmwtMTI4MCAwIC02NSAzMSBjLTc5IDM4IC0xMzEgODkgLTE2OCAxNjMgLTI1IDUxIC0yNyA2NiAtMjcgMTcxIDAgOTggMyAxMjIKMjIgMTYzIDEzIDI3IDExNiAxODkgMjI5IDM2MCAxMTQgMTcyIDMwOCA0NjQgNDMyIDY1MCAxMjMgMTg1IDIzNiAzNjMgMjUyCjM5NSA1NCAxMTEgNTUgMTIwIDU1IDc0MiBsMCA1NzUgLTUwIDYgYy0yNyAzIC01OCA5IC02OCAxNCAtMjcgMTEgLTQ5IDYyIC00Mgo5NCAxMCA0OCA0MyA2OSAxMTAgNzMgbDYwIDMgMCA2MCAwIDYwIC01MCAyIGMtMjcgMSAtNjQgLTIgLTgxIC02eiIgLz4KCQk8cGF0aCBkPSJNNDcwMCA1MzY5IGMwIC00MjggLTQgLTcwNyAtMTEgLTc1MiAtMjMgLTE1NyAtNTggLTIzMCAtMjYzIC01NDAKLTg0IC0xMjggLTE5NSAtMjk3IC0yNDggLTM3NyAtNTIgLTgwIC0xNjYgLTI1MyAtMjUzIC0zODUgLTg3IC0xMzIgLTE2OSAtMjYwCi0xODIgLTI4NCAtNDMgLTgyIC0yNiAtMTk3IDM5IC0yNTggNTkgLTU2IC03IC01MyAxMzI3IC01MyBsMTIyOSAwIDUyIDI4IGM5OAo1MSAxMzIgMTc2IDc3IDI4MiAtMjMgNDUgLTI2MSA0MTAgLTYzMyA5NzUgLTIzOCAzNjEgLTI1OCAzOTUgLTMwMiA1NDQgLTE0CjQ5IC0xNyAxMzkgLTIyIDcxNiBsLTUgNjYwIC0xMTUgMTcgYy02MyAxMCAtMTg1IDI5IC0yNzEgNDMgLTIxNyAzNSAtMTk5IDM5Ci0xOTkgLTQ4IDAgLTQxIC00IC0xNTQgLTEwIC0yNTMgLTUgLTk4IC0xNyAtMzEyIC0yNSAtNDc0IC05IC0xNjIgLTIwIC0zNDcKLTI1IC00MTAgLTUgLTYzIC0xMCAtMTQ1IC0xMCAtMTgyIDAgLTM4IC00IC02OCAtOCAtNjggLTggMCAtMjggNTcwIC0zOSAxMTU3CmwtNiAzMzEgLTMwIDYgYy0xNiAzIC0zOCA2IC00OCA2IC0xOCAwIC0xOSAtMjIgLTE5IC02ODF6IG0xMDMyIC0xNDI2IGM5IC0xMAo3NCAtMTA2IDE0NCAtMjE1IDcxIC0xMDggMjAzIC0zMDkgMjk0IC00NDcgMjEwIC0zMTggMjAyIC0zMDUgMjA0IC0zNTMgMSAtMzIKLTUgLTQ1IC0yNyAtNjQgbC0yOCAtMjQgLTEyMTUgMCAtMTIxNSAwIC0yNCAyNSBjLTE5IDE4IC0yNSAzNSAtMjUgNjggMCA0MQoxNyA2OSAyMDYgMzU4IDExNCAxNzMgMjU5IDM5NCAzMjMgNDkxIGwxMTYgMTc4IDYxNiAwIGM1NzQgMCA2MTcgLTEgNjMxIC0xN3oiIC8%2BCgk8L2c%2BCjwvc3ZnPgo%3D&label=powered%20by
