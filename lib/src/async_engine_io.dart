// Native (dart:ffi) backend for AsyncCalculator.
//
// Runs each call on a fresh isolate via Isolate.run, opening its own
// BcLibC there — keeps heavy trajectory integration off the
// caller's isolate (e.g. the UI isolate in a Flutter app).
//
// The engines of the C ABI belong to the isolate that created them and are never shared (a native engine is a
// Finalizable, which the VM refuses to send to another isolate): each call opens a BcLibC in its own isolate, runs
// the operation, and destroys the engines before the isolate ends.

import 'dart:isolate';

import 'package:bclibc/ffi/bclibc_ffi.dart';

/// Runs [body] with an engine opened in a fresh isolate; the engine is disposed when [body] returns or throws.
Future<T> asyncRun<T>(T Function(BcEngine engine) body) => Isolate.run(() {
  final engine = BcLibC.open();
  try {
    return body(engine);
  } finally {
    engine.dispose();
  }
});
