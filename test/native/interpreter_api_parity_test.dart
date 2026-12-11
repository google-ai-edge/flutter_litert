import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// `test/assets/add.tflite`: one float32 [1, 8, 8, 3] input, one output equal
/// to x + x + x.
final File _addModel = File('test/assets/add.tflite');

/// `test/assets/training_model.tflite` (scripts/generate_training_model.py):
/// y = wx + b with w = b = 0, and the signatures
///   train:       inputs={x:[1,1], y:[1,1]}  outputs={loss:[1]}
///   infer:       inputs={x:[1,1]}           outputs={output:[1,1]}
///   get_weights: no inputs                  outputs={w:[1,1], b:[1]}
///   set_weights: inputs={w:[1,1], b:[1]}    outputs={w:[1,1], b:[1]}
final File _signatureModel = File('test/assets/training_model.tflite');

/// `example/assets/simple_model.tflite`: a [-1, 1] float32 input and output
/// (dynamic batch), with one `serving_default` signature.
final File _dynamicBatchModel = File('example/assets/simple_model.tflite');

/// `test/assets/compiled_model_npu_unsupported_abs.tflite`: output = abs(input)
/// on a [1] float32 tensor, with no signatures.
final File _absModel = File(
  'test/assets/compiled_model_npu_unsupported_abs.tflite',
);

List<List<double>> _matrix(double value) => [
  [value],
];

void main() {
  group('Tensor.shapeSignature', () {
    test('is the shape when every dimension is known', () {
      final interpreter = Interpreter.fromFile(_addModel);
      addTearDown(interpreter.close);
      final input = interpreter.getInputTensor(0);
      expect(input.shapeSignature, [1, 8, 8, 3]);
      expect(interpreter.getOutputTensor(0).shapeSignature, [1, 8, 8, 3]);

      // "If all dimensions are known, this is the same as `t->dims`"
      // (common.h), so it follows a resize.
      interpreter.resizeInputTensor(0, [2, 8, 8, 3]);
      interpreter.allocateTensors();
      expect(interpreter.getInputTensor(0).shapeSignature, [2, 8, 8, 3]);
    });

    test('keeps -1 for unknown dimensions across a resize', () {
      // simple_model.tflite has a [-1, 1] input and output, run as [1, 1].
      final interpreter = Interpreter.fromFile(_dynamicBatchModel);
      addTearDown(interpreter.close);
      expect(interpreter.getInputTensor(0).shape, [1, 1]);
      expect(interpreter.getInputTensor(0).shapeSignature, [-1, 1]);
      expect(interpreter.getOutputTensor(0).shapeSignature, [-1, 1]);

      interpreter.resizeInputTensor(0, [4, 1]);
      interpreter.allocateTensors();
      expect(interpreter.getInputTensor(0).shape, [4, 1]);
      expect(interpreter.getInputTensor(0).shapeSignature, [-1, 1]);
    });

    test('is available on signature runner tensors', () {
      final interpreter = Interpreter.fromFile(_dynamicBatchModel);
      addTearDown(interpreter.close);
      final runner = interpreter.getSignatureRunner('serving_default');
      addTearDown(runner.close);
      expect(runner.getInputTensor(runner.inputNames.single).shapeSignature, [
        -1,
        1,
      ]);
    });
  });

  group('Interpreter.extensionApisVersion', () {
    test('is the runtime version string', () {
      // TFLITE_EXTENSION_APIS_VERSION_STRING is TFLITE_VERSION_STRING in
      // TensorFlow 2.22.0 (tensorflow/lite/version.h).
      final version = Interpreter.extensionApisVersion;
      expect(version, matches(RegExp(r'^\d+\.\d+\.\d+')));
      expect(version, Interpreter.version);
    });
  });

  group('Interpreter.runSignature', () {
    late Interpreter interpreter;

    setUp(() => interpreter = Interpreter.fromFile(_signatureModel));
    tearDown(() {
      if (!interpreter.isDeleted) interpreter.close();
    });

    test('runs the named signature', () {
      final output = _matrix(-1);
      interpreter.runSignature({'x': _matrix(5)}, {'output': output}, 'infer');
      expect(output[0][0], closeTo(0.0, 1e-6));
    });

    test('sees state changed through another signature', () {
      interpreter.runSignature(
        {
          'w': _matrix(2),
          'b': [1.0],
        },
        {
          'w': _matrix(0),
          'b': [0.0],
        },
        'set_weights',
      );
      final output = _matrix(0);
      interpreter.runSignature({'x': _matrix(3)}, {'output': output}, 'infer');
      expect(output[0][0], closeTo(7.0, 1e-5));
    });

    test('reuses one runner per key across calls', () {
      for (var i = 0; i < 3; i++) {
        final output = _matrix(-1);
        interpreter.runSignature(
          {'x': _matrix(i.toDouble())},
          {'output': output},
          'infer',
        );
        expect(output[0][0], closeTo(0.0, 1e-6));
      }
    });

    test('rejects empty inputs, as the Java API does', () {
      expect(
        () => interpreter.runSignature({}, {'w': _matrix(0)}, 'get_weights'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Input error: Inputs should not be null or empty.',
          ),
        ),
      );
    });

    test('rejects an unknown signature key', () {
      expect(
        () => interpreter.runSignature(
          {'x': _matrix(1)},
          {'output': _matrix(0)},
          'missing',
        ),
        throwsArgumentError,
      );
    });

    test('throws once the interpreter is closed', () {
      interpreter.runSignature(
        {'x': _matrix(1)},
        {'output': _matrix(0)},
        'infer',
      );
      interpreter.close();
      expect(
        () => interpreter.runSignature(
          {'x': _matrix(1)},
          {'output': _matrix(0)},
          'infer',
        ),
        throwsStateError,
      );
    });
  });

  group('Interpreter.runSignature without a key', () {
    test('runs the signature of the primary subgraph', () {
      // add.tflite has one signature, serving_default: {a} -> {x}.
      final interpreter = Interpreter.fromFile(_addModel);
      addTearDown(interpreter.close);
      final input = Float32List(8 * 8 * 3)..fillRange(0, 8 * 8 * 3, 2.0);
      final output = Float32List(8 * 8 * 3);
      interpreter.runSignature({'a': input}, {'x': output});
      expect(output, everyElement(closeTo(6.0, 1e-5)));
    });

    test('uses a placeholder signature when the model has none', () {
      // The C++ Interpreter names placeholder inputs and outputs after their
      // tensors (interpreter.cc, CreatePlaceholderSignatureDef).
      final interpreter = Interpreter.fromFile(_absModel);
      addTearDown(interpreter.close);
      expect(interpreter.signatureKeys, isEmpty);
      final output = Float32List(1);
      interpreter.runSignature(
        {
          'input': Float32List.fromList([-2.5]),
        },
        {'output': output},
      );
      expect(output[0], closeTo(2.5, 1e-6));
    });
  });
}
