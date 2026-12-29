// Web (dart:js_interop against a wasm-compiled bclibc_ffi) backend for
// AsyncCalculator.
//
// Loading the wasm module is the only inherently async part (fetch +
// instantiate); once loaded, calls are plain synchronous JS calls, so this
// just awaits a cached engine and then runs the body of the call against it
// — no isolate involved (Isolate.run isn't available on web), and no
// dependency on calculator.dart (which imports dart:ffi and so can't be
// compiled for web).

import '../ffi/bclibc_ffi_web.dart';

Future<BcEngine>? _webEngineFuture;

/// The wasm module is single-threaded and reentrant once loaded, so it's fetched and instantiated once per app and
/// reused by every AsyncCalculator call (its native engines, one per method, live as long as the page).
Future<BcEngine> _openWebEngine() => _webEngineFuture ??= BcLibCWeb.open();

/// Runs [body] with the shared engine.
Future<T> asyncRun<T>(T Function(BcEngine engine) body) async =>
    body(await _openWebEngine());
