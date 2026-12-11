import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/bindings/tensorflow_lite_bindings_generated.dart';
import 'package:flutter_litert/src/custom_ops/custom_ops_library.dart';
import 'package:flutter_litert/src/native/error_reporter.dart';
import 'package:flutter_test/flutter_test.dart';

/// `example/assets/simple_model.tflite`: one `serving_default` signature.
final File _model = File('example/assets/simple_model.tflite');

/// The reporter needs flutter_litert's native helper library
/// (tflite_custom_ops). Apps bundle it, and
/// example/integration_test/interpreter_error_reporter_test.dart covers it
/// there. A host `flutter test` finds it only through TFLITE_CUSTOM_OPS_PATH,
/// so without that these tests check the UnsupportedError instead.
final bool _hasHelper =
    loadCustomOpsLibrary()?.providesSymbol('TfLiteFlutter_ReportError') ??
    false;

Future<void> _waitForMessages(List<String> messages, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (messages.length < count && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(messages, hasLength(count));
}

void _reportMissingInput(Interpreter interpreter, String name) {
  final runner = interpreter.getSignatureRunner('serving_default');
  try {
    expect(() => runner.getInputTensor(name), throwsArgumentError);
  } finally {
    runner.close();
  }
}

int _failingPrepareCalls = 0;

/// A `TfLiteDelegate.Prepare` that fails, returning `kTfLiteError` (1).
int _failingPrepare(
  Pointer<TfLiteContext> context,
  Pointer<TfLiteDelegate> delegate,
) {
  _failingPrepareCalls++;
  return 1;
}

/// A delegate that cannot be applied to any model, so interpreter creation
/// fails with it and [Interpreter] retries on the CPU.
final class _FailingDelegate implements Delegate {
  _FailingDelegate() : base = calloc<TfLiteDelegate>() {
    base.ref.Prepare =
        Pointer.fromFunction<
          Int32 Function(Pointer<TfLiteContext>, Pointer<TfLiteDelegate>)
        >(_failingPrepare, 1);
  }

  @override
  final Pointer<TfLiteDelegate> base;

  @override
  void delete() => calloc.free(base);
}

void main() {
  test('defaults to null', () {
    final options = InterpreterOptions();
    addTearDown(options.delete);
    expect(options.errorReporter, isNull);
  });

  test('throws UnsupportedError without the native helper library', () {
    final options = InterpreterOptions();
    addTearDown(options.delete);
    expect(() => options.errorReporter = (_) {}, throwsUnsupportedError);
    expect(options.errorReporter, isNull);
    // The options stay usable.
    Interpreter.fromFile(_model, options: options).close();
  }, skip: _hasHelper ? 'the native helper library is loaded' : false);

  group('with the native helper library', () {
    test('receives the formatted runtime error', () async {
      final messages = <String>[];
      final options = InterpreterOptions()..errorReporter = messages.add;
      final interpreter = Interpreter.fromFile(_model, options: options);
      addTearDown(() {
        interpreter.close();
        options.delete();
      });
      _reportMissingInput(interpreter, 'no_such_input');
      await _waitForMessages(messages, 1);
      expect(messages.single, 'Input name no_such_input was not found');
    });

    test('reaches the setting isolate from another isolate', () async {
      final messages = <String>[];
      final options = InterpreterOptions()..errorReporter = messages.add;
      final interpreter = Interpreter.fromFile(_model, options: options);
      addTearDown(() {
        interpreter.close();
        options.delete();
      });
      await _reportFromIsolate(interpreter.address, 'from_isolate');
      await _waitForMessages(messages, 1);
      expect(messages.single, 'Input name from_isolate was not found');
    });

    test('copyWithoutDelegates shares the listener with the copy', () {
      final options = InterpreterOptions()..errorReporter = (_) {};
      final handle = interpreterOptionsErrorReporter[options]!;
      final copy = options.copyWithoutDelegates();
      expect(interpreterOptionsErrorReporter[copy], same(handle));
      // Deleting one of them leaves the listener open for the other.
      copy.delete();
      expect(handle.isClosed, isFalse);
      options.delete();
      expect(handle.isClosed, isTrue);
    });

    test('keeps reporting after a CPU fallback', () async {
      // The delegate fails, so the interpreter is created from a copy of the
      // options that Interpreter deletes straight away. Its reporter must
      // outlive that copy, and the original options too.
      final messages = <String>[];
      final delegate = _FailingDelegate();
      final options = InterpreterOptions()
        ..errorReporter = messages.add
        ..addDelegate(delegate);
      final callsBefore = _failingPrepareCalls;
      final interpreter = Interpreter.fromFile(_model, options: options);
      addTearDown(() {
        interpreter.close();
        delegate.delete();
      });
      expect(_failingPrepareCalls, greaterThan(callsBefore));
      options.delete();

      _reportMissingInput(interpreter, 'after_fallback');
      // The failed first attempt may have reported errors of its own.
      const expected = 'Input name after_fallback was not found';
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!messages.contains(expected) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(messages, contains(expected));
    });
  }, skip: _hasHelper ? false : 'TFLITE_CUSTOM_OPS_PATH is not set');
}

Future<void> _reportFromIsolate(int address, String name) => Isolate.run(() {
  final remote = Interpreter.fromAddress(address);
  final runner = remote.getSignatureRunner('serving_default');
  try {
    runner.getInputTensor(name);
  } on ArgumentError {
    // Expected: the signature has no such input.
  } finally {
    runner.close();
  }
});
