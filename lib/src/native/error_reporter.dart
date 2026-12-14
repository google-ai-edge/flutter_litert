import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../custom_ops/custom_ops_library.dart';

typedef _ErrorSinkNative = Void Function(Pointer<Char> message);
typedef _FreeMessageNative = Void Function(Pointer<Char> message);
typedef _FreeMessage = void Function(Pointer<Char> message);

/// The native side of an `InterpreterOptions.errorReporter`.
///
/// TensorFlow Lite calls an error reporter synchronously, with a printf-style
/// format and a `va_list`, on whichever thread hit the error: the thread of
/// the isolate that called into the interpreter, which need not be the isolate
/// that set the reporter (an interpreter can be used from another isolate
/// through `Interpreter.fromAddress`). So the reporter passed to TensorFlow
/// Lite is `TfLiteFlutter_ReportError` from flutter_litert's native helper
/// library, which formats the message on that thread and passes the string to
/// a [NativeCallable.listener]. The listener may be called from any thread and
/// runs the Dart callback later, in order, on the isolate that created it.
///
/// The listener must stay open while any interpreter created with it is
/// alive, so the handle is reference counted: the options hold one reference
/// and every interpreter created from them holds another.
final class ErrorReporterHandle {
  ErrorReporterHandle._(this.callback, this._callable, this.reporter);

  /// The Dart callback messages are delivered to.
  final void Function(String message) callback;

  final NativeCallable<_ErrorSinkNative> _callable;

  /// `TfLiteFlutter_ReportError`, the reporter function to pass to
  /// `TfLiteInterpreterOptionsSetErrorReporter`.
  final Pointer<Void> reporter;

  int _references = 1;

  /// The `user_data` to pass with [reporter]: the listener's function pointer.
  Pointer<Void> get userData => _callable.nativeFunction.cast();

  /// Whether the listener has been closed.
  bool get isClosed => _references == 0;

  /// Creates a handle that delivers messages to [callback].
  ///
  /// Throws an [UnsupportedError] if flutter_litert's native helper library,
  /// or the trampoline in it, cannot be loaded.
  factory ErrorReporterHandle(void Function(String message) callback) {
    final library = loadCustomOpsLibrary();
    if (library == null ||
        !library.providesSymbol('TfLiteFlutter_ReportError') ||
        !library.providesSymbol('TfLiteFlutter_FreeErrorMessage')) {
      throw UnsupportedError(
        'InterpreterOptions.errorReporter needs flutter_litert\'s native '
        'helper library (tflite_custom_ops) with TfLiteFlutter_ReportError, '
        'which could not be loaded on this platform.',
      );
    }
    final freeMessage = library
        .lookupFunction<_FreeMessageNative, _FreeMessage>(
          'TfLiteFlutter_FreeErrorMessage',
        );
    final callable = NativeCallable<_ErrorSinkNative>.listener((
      Pointer<Char> message,
    ) {
      final String text;
      try {
        final bytes = message.cast<Uint8>();
        text = utf8.decode(
          bytes.asTypedList(message.cast<Utf8>().length),
          allowMalformed: true,
        );
      } finally {
        freeMessage(message);
      }
      callback(text);
    });
    // A reporter that is never called must not keep the isolate running.
    callable.keepIsolateAlive = false;
    return ErrorReporterHandle._(
      callback,
      callable,
      library.lookup<Void>('TfLiteFlutter_ReportError'),
    );
  }

  /// Adds a reference, for an interpreter or options that use this handle.
  void retain() {
    if (isClosed) {
      throw StateError('The error reporter has already been released.');
    }
    _references++;
  }

  /// Drops a reference, closing the listener when none are left.
  ///
  /// Messages still queued for the listener when it closes are dropped.
  void release() {
    if (isClosed) return;
    _references--;
    if (_references == 0) _callable.close();
  }
}

/// The error reporter handle of each `InterpreterOptions`, kept out of the
/// public API.
final Expando<ErrorReporterHandle> interpreterOptionsErrorReporter = Expando(
  'InterpreterOptions.errorReporter',
);
