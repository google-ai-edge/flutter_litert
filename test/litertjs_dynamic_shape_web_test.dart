@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dynamic_shape_models.dart';

void main() {
  // These tests exercise the real LiteRT.js runtime, auto-loaded from
  // cdn.jsdelivr.net on first use; they need network access.
  group('LiteRtInterpreter with LiteRT.js (network)', () {
    /// Checks the shapes of a model computing `x * 2 + 1` on [1, 4], and two
    /// runs in a row with different values.
    Future<void> expectRuns(Uint8List model) async {
      final interpreter = await LiteRtInterpreter.fromBytes(model);
      addTearDown(interpreter.close);
      for (final tensor in [
        interpreter.getInputTensor(0),
        interpreter.getOutputTensor(0),
        interpreter.getOutputTensors().single,
      ]) {
        expect(tensor.shape, [1, 4]);
        expect(tensor.numElements(), 4);
        expect(tensor.numBytes(), 16);
      }

      final output = Float32List(4);
      final input = Float32List.fromList([1, 2, 3, 4]);
      await interpreter.runForMultipleInputs([input], {0: output});
      expect(output, [3, 5, 7, 9]);

      final second = Float32List.fromList([-1, 0, 10, 0.5]);
      await interpreter.runForMultipleInputs([second], {0: output});
      expect(output, [-1, 1, 21, 2]);

      expect(interpreter.getOutputTensor(0).shape, [1, 4]);
    }

    test('runs a model with a dynamic batch size at its default size', () {
      return expectRuns(dynamicBatchModel);
    });

    test('runs the same model with a fixed batch size', () {
      return expectRuns(staticModel);
    });

    test('rejects a batch size other than the default one', () async {
      final interpreter = await LiteRtInterpreter.fromBytes(dynamicBatchModel);
      addTearDown(interpreter.close);
      final output = Float32List(8);
      await expectLater(
        interpreter.runForMultipleInputs([Float32List(8)], {0: output}),
        throwsA(anything),
      );

      // The interpreter still works afterwards.
      final input = Float32List.fromList([1, 2, 3, 4]);
      final one = Float32List(4);
      await interpreter.runForMultipleInputs([input], {0: one});
      expect(one, [3, 5, 7, 9]);
    });

    // The expected values below are those of TFLite on the same input.

    /// Runs [model] on [input] and returns [length] values of output 0.
    Future<Float32List> run(Uint8List model, List<double> input, int length) {
      return LiteRtInterpreter.fromBytes(model).then((interpreter) async {
        addTearDown(interpreter.close);
        final output = Float32List(length);
        final values = Float32List.fromList(input);
        await interpreter.runForMultipleInputs([values], {0: output});
        return output;
      });
    }

    test('runs a model that computes int32 values', () async {
      final output = await run(intMathModel, [-0.75, 0.25, 1.25, -0.25], 4);
      expect(output, [-23, 4, 34, -8]);
    });

    test('runs a model that uses an ARG_MAX result as an index', () async {
      final output = await run(gatherModel, [-0.75, 0.25, 1.25, -0.25], 4);
      expect(output, [2, 2.25, 2.5, 2.75]);
    });

    test('runs a model with an int64 ARG_MAX output', () async {
      final interpreter = await LiteRtInterpreter.fromBytes(argMaxModel);
      addTearDown(interpreter.close);
      expect(interpreter.getOutputTensor(0).shape, [1, 4]);
      expect(interpreter.getOutputTensor(1).shape, [1]);
      final output = Float32List(4);
      final input = Float32List.fromList([-0.75, 0.25, 1.25, -0.25]);
      await interpreter.runForMultipleInputs([input], {0: output});
      for (final (i, value) in [
        0.231574,
        0.243447,
        0.255929,
        0.26905,
      ].indexed) {
        expect(output[i], closeTo(value, 1e-5));
      }
    });

    test('runs a fully quantized model', () async {
      final input = [for (int i = 0; i < 32; i++) ((i * 7) % 5 - 1.5) / 2];
      final output = await run(quantizedModel, input, 5);
      const expected = [
        0.20703125,
        0.05859375,
        0.56640625,
        0.16015625,
        0.01171875,
      ];
      for (final (i, value) in expected.indexed) {
        // One step of the int8 output: kernels may round differently.
        expect(output[i], closeTo(value, 1 / 256));
      }
    });

    test('refuses a model whose sizes may depend on computed values', () async {
      for (final model in [
        computedShapeModel,
        valueDependentModel,
        shapeInputModel,
        floatRangeModel,
      ]) {
        await expectLater(
          LiteRtInterpreter.fromBytes(model),
          throwsA(
            isA<UnsupportedError>().having(
              (e) => e.message,
              'message',
              contains('dynamic shape'),
            ),
          ),
        );
      }
    });
  });
}
