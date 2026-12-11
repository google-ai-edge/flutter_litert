import 'dart:io';

import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('schemaVersion reports the TFLite flatbuffer schema version', () {
    // TFLITE_SCHEMA_VERSION has been 3 since TensorFlow 1.x and is 3 in
    // TensorFlow 2.22.0 (tensorflow/compiler/mlir/lite/version.h).
    expect(Interpreter.schemaVersion, 3);
  });

  group('tensor counts', () {
    late Interpreter interpreter;

    setUp(() {
      interpreter = Interpreter.fromFile(File('test/assets/add.tflite'));
    });

    tearDown(() {
      if (!interpreter.isDeleted) interpreter.close();
    });

    test('match the input and output tensor lists', () {
      expect(interpreter.inputTensorCount, 1);
      expect(interpreter.outputTensorCount, 1);
      expect(
        interpreter.inputTensorCount,
        interpreter.getInputTensors().length,
      );
      expect(
        interpreter.outputTensorCount,
        interpreter.getOutputTensors().length,
      );
    });

    test('are unchanged by a resize', () {
      interpreter.resizeInputTensor(0, [2, 8, 8, 3]);
      expect(interpreter.inputTensorCount, 1);
      expect(interpreter.outputTensorCount, 1);
    });

    test('throw once the interpreter is closed', () {
      interpreter.close();
      expect(() => interpreter.inputTensorCount, throwsStateError);
      expect(() => interpreter.outputTensorCount, throwsStateError);
    });
  });
}
