import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// `test/assets/add.tflite`: one float32 [1, 8, 8, 3] input, one output equal
/// to x + x + x.
final File _addModel = File('test/assets/add.tflite');

/// `test/assets/training_model.tflite`, which has signatures.
final File _signatureModel = File('test/assets/training_model.tflite');

Interpreter _interpreter(File model, {required bool cancellable}) {
  final options = InterpreterOptions()..cancellable = cancellable;
  final interpreter = Interpreter.fromFile(model, options: options);
  addTearDown(() {
    interpreter.close();
    options.delete();
  });
  return interpreter;
}

void main() {
  group('InterpreterOptions.cancellable', () {
    test('defaults to false, as in the C API', () {
      final options = InterpreterOptions();
      addTearDown(options.delete);
      expect(options.cancellable, isFalse);
    });

    test('can be enabled and disabled again', () {
      final options = InterpreterOptions();
      addTearDown(options.delete);
      options.cancellable = true;
      expect(options.cancellable, isTrue);
      options.cancellable = false;
      expect(options.cancellable, isFalse);
    });

    test('is kept by copyWithoutDelegates for the CPU fallback', () {
      final options = InterpreterOptions()..cancellable = true;
      final copy = options.copyWithoutDelegates();
      addTearDown(() {
        copy.delete();
        options.delete();
      });
      expect(copy.cancellable, isTrue);
    });

    test('throws once the options are deleted', () {
      final options = InterpreterOptions()..delete();
      expect(() => options.cancellable = true, throwsStateError);
    });
  });

  group('Interpreter.cancel', () {
    test('returns false when cancellation is not enabled', () {
      final interpreter = _interpreter(_addModel, cancellable: false);
      expect(interpreter.cancel(), isFalse);
    });

    test('returns true when cancellation is enabled', () {
      final interpreter = _interpreter(_addModel, cancellable: true);
      expect(interpreter.cancel(), isTrue);
    });

    test('does not cancel a later invoke', () {
      // TfLiteInterpreterCancel only cancels invocations already in flight:
      // Interpreter::Invoke resets the flag before it runs.
      final interpreter = _interpreter(_addModel, cancellable: true);
      expect(interpreter.cancel(), isTrue);

      final input = Float32List(1 * 8 * 8 * 3);
      for (var i = 0; i < input.length; i++) {
        input[i] = i.toDouble();
      }
      final output = Float32List(input.length);
      interpreter.run(input, output);
      for (var i = 0; i < input.length; i++) {
        expect(output[i], input[i] * 3);
      }
    });

    test('throws once the interpreter is closed', () {
      final options = InterpreterOptions()..cancellable = true;
      addTearDown(options.delete);
      final interpreter = Interpreter.fromFile(_addModel, options: options)
        ..close();
      expect(interpreter.cancel, throwsStateError);
    });
  });

  group('SignatureRunner.cancel', () {
    test('returns false when cancellation is not enabled', () {
      final interpreter = _interpreter(_signatureModel, cancellable: false);
      final runner = interpreter.getSignatureRunner('infer');
      addTearDown(runner.close);
      expect(runner.cancel(), isFalse);
    });

    test('returns true when cancellation is enabled', () {
      final interpreter = _interpreter(_signatureModel, cancellable: true);
      final runner = interpreter.getSignatureRunner('infer');
      addTearDown(runner.close);
      expect(runner.cancel(), isTrue);
    });
  });
}
