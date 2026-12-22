import 'dart:typed_data';

import 'package:flutter_litert/src/web/default_shapes.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dynamic_shape_models.dart';
import 'tflite_model_builder.dart';

/// `withDefaultShapes` is pure Dart, so this runs on the VM and in a browser.
void main() {
  /// The little-endian int32 values [values] as bytes.
  List<int> int32Bytes(List<int> values) => [
    for (final value in values)
      for (int shift = 0; shift < 32; shift += 8) (value >> shift) & 0xff,
  ];

  /// How often the FlatBuffers vector [values] occurs in [model].
  int count(Uint8List model, List<int> values) {
    final pattern = int32Bytes([values.length, ...values]);
    int found = 0;
    for (int i = 0; i + pattern.length <= model.length; i += 4) {
      int j = 0;
      while (j < pattern.length && model[i + j] == pattern[j]) {
        j++;
      }
      if (j == pattern.length) found++;
    }
    return found;
  }

  test('writes the default sizes over a dynamic batch size', () {
    final model = dynamicBatchModel;
    final before = Uint8List.fromList(model);
    final dynamicShapes = count(model, [-1, 4]);
    final defaultShapes = count(model, [1, 4]);
    expect(dynamicShapes, greaterThanOrEqualTo(2)); // The input and output.

    final result = withDefaultShapes(model);

    expect(count(result, [-1, 4]), 0);
    expect(count(result, [1, 4]), defaultShapes + dynamicShapes);
    expect(result, hasLength(model.length));
    expect(model, before, reason: 'the caller keeps its own bytes');
    // Only the unknown dimensions changed: 4 bytes in each signature.
    int changed = 0;
    for (int i = 0; i < model.length; i++) {
      if (result[i] != model[i]) changed++;
    }
    expect(changed, 4 * dynamicShapes);
  });

  test('reads a model that does not start at the start of its buffer', () {
    final model = dynamicBatchModel;
    final padded = Uint8List(model.length + 7)..setAll(5, model);
    final view = Uint8List.sublistView(padded, 5, 5 + model.length);
    final before = Uint8List.fromList(padded);
    final result = withDefaultShapes(view);
    expect(result, withDefaultShapes(model));
    expect(result, isNot(model));
    expect(padded, before, reason: 'the whole buffer keeps its bytes');
  });

  group('returns the same object for', () {
    /// Checks that [bytes] come back as they are, not copied and not changed.
    void expectUntouched(Uint8List bytes) {
      final before = Uint8List.fromList(bytes);
      expect(identical(withDefaultShapes(bytes), bytes), isTrue);
      expect(bytes, before);
    }

    /// A model with a dynamic input, and an output with [shape] and
    /// [signature].
    Uint8List withOutput(List<int> shape, List<int>? signature) => buildModel([
      SubgraphSpec(
        tensors: [
          const TensorSpec([1, 4], signature: [-1, 4]),
          TensorSpec(shape, signature: signature),
        ],
      ),
    ]);

    test('a static model', () => expectUntouched(staticModel));

    test('tensors without a signature', () {
      expectUntouched(
        buildModel([
          const SubgraphSpec(
            tensors: [
              TensorSpec([1, 4]),
              TensorSpec([1, 4]),
            ],
          ),
        ]),
      );
    });

    test('a signature of another length than the shape', () {
      final usual = withOutput([1, 4], [-1, 4]);
      expect(identical(withDefaultShapes(usual), usual), isFalse);
      expectUntouched(withOutput([1, 4], [-1, 4, 2]));
      expectUntouched(withOutput([1, 4, 2], [-1, 4]));
      expectUntouched(withOutput([], [-1, 4]));
    });

    test('a default shape that contains 0', () {
      expectUntouched(withOutput([0, 4], [-1, 4]));
      expectUntouched(withOutput([1, 0], [-1, 0]));
    });

    test('one signature shared by tensors of different default shapes', () {
      // The builder stores equal signatures once, which the format allows.
      Uint8List sharing(List<int> first, List<int> second) => buildModel([
        SubgraphSpec(
          tensors: [
            TensorSpec(first, signature: const [-1, 4]),
            TensorSpec(second, signature: const [-1, 4]),
          ],
        ),
      ]);
      final equal = sharing([1, 4], [1, 4]);
      expect(count(equal, [-1, 4]), 1);
      expect(identical(withDefaultShapes(equal), equal), isFalse);
      expectUntouched(sharing([1, 4], [2, 4]));
    });

    test('no subgraph, and two subgraphs', () {
      const subgraph = SubgraphSpec(
        tensors: [
          TensorSpec([1, 4], signature: [-1, 4]),
          TensorSpec([1, 4], signature: [-1, 4]),
        ],
      );
      expectUntouched(buildModel([]));
      expectUntouched(buildModel([subgraph, subgraph]));
      // The same subgraph alone is rewritten.
      final single = buildModel([subgraph]);
      expect(identical(withDefaultShapes(single), single), isFalse);
    });

    test('bytes that are not a model', () {
      for (final bytes in [
        Uint8List(0),
        Uint8List(3),
        Uint8List(64),
        Uint8List.fromList(List.filled(64, 0xff)),
        Uint8List.fromList([
          for (int i = 0; i < 4096; i++) (i * 37 + 11) & 255,
        ]),
        Uint8List.fromList('<!DOCTYPE html><title>404</title>'.codeUnits),
      ]) {
        expectUntouched(bytes);
      }
    });
  });

  test('never throws or changes the bytes of a truncated model', () {
    final model = dynamicBatchModel;
    final before = Uint8List.fromList(model);
    int untouched = 0;
    for (int length = 0; length < model.length; length++) {
      final part = Uint8List.sublistView(model, 0, length);
      final result = withDefaultShapes(part);
      expect(result, hasLength(length));
      if (identical(result, part)) untouched++;
    }
    expect(model, before);
    // Only cuts in the last bytes, after everything this reads, get a rewrite.
    expect(untouched, greaterThan(model.length * 0.9));
  });

  group('integers', () {
    bool isRewritten(Uint8List model) =>
        !identical(withDefaultShapes(model), model);

    test('used as values do not stop the rewrite', () {
      for (final model in [argMaxModel, intMathModel, gatherModel]) {
        expect(isRewritten(model), isTrue);
      }
    });

    test('of a quantized model do not stop the rewrite', () {
      expect(isRewritten(quantizedModel), isTrue);
    });

    test('used as a size stop the rewrite', () {
      for (final model in [
        computedShapeModel,
        valueDependentModel,
        shapeInputModel,
      ]) {
        expect(isRewritten(model), isFalse);
      }
    });

    /// A dynamic float32 input 0 and output 1, an int32 or int64 tensor 2, and
    /// a constant int32 tensor 3.
    bool isRewrittenWith(
      List<OperatorSpec> operators, {
      int type = int32,
      List<int> inputs = const [0],
    }) => isRewritten(
      buildModel([
        SubgraphSpec(
          tensors: [
            const TensorSpec([1, 4], signature: [-1, 4]),
            const TensorSpec([1, 4], signature: [-1, 4]),
            TensorSpec(const [2], type: type),
            const TensorSpec([2], type: int32),
          ],
          inputs: inputs,
          operators: operators,
        ),
      ]),
    );

    test('are followed from the operator that computes them', () {
      for (final type in [int32, int64]) {
        const argMax = OperatorSpec(opArgMax, [0, 3], [2]);
        expect(isRewrittenWith([argMax], type: type), isTrue);
        for (final use in const [
          OperatorSpec(opReshape, [0, 2], [1]),
          OperatorSpec(opStridedSlice, [0, 3, 2, 3], [1]),
          OperatorSpec(opArgMax, [0, 2], [1]),
          OperatorSpec(opBroadcastTo, [0, 2], [1]),
          OperatorSpec(9999, [0, 2], [1]), // An operator not known here.
        ]) {
          expect(isRewrittenWith([argMax, use], type: type), isFalse);
        }
        const add = OperatorSpec(opAdd, [2, 2], [1]);
        expect(isRewrittenWith([argMax, add], type: type), isTrue);
      }
    });

    test('are followed from an input', () {
      const reshape = OperatorSpec(opReshape, [0, 2], [1]);
      expect(isRewrittenWith([reshape], inputs: [0, 2]), isFalse);
      const add = OperatorSpec(opAdd, [2, 2], [1]);
      expect(isRewrittenWith([add], inputs: [0, 2]), isTrue);
    });

    test('that are constant may set a size', () {
      const reshape = OperatorSpec(opReshape, [0, 3], [1]);
      const broadcast = OperatorSpec(opBroadcastTo, [0, 3], [1]);
      expect(isRewrittenWith([reshape, broadcast]), isTrue);
    });

    test('from SHAPE, WHERE or an unknown operator stop the rewrite', () {
      for (final code in [opShape, opWhere, 9999]) {
        final operator = OperatorSpec(code, const [0], const [2]);
        expect(isRewrittenWith([operator]), isFalse, reason: '$code');
      }
    });

    test('are followed when only the newer operator code is set', () {
      const subgraph = SubgraphSpec(
        tensors: [
          TensorSpec([1, 4], signature: [-1, 4]),
          TensorSpec([1, 4], signature: [-1, 4]),
          TensorSpec([2], type: int32),
        ],
        operators: [
          OperatorSpec(opShape, [0], [2]),
        ],
      );
      expect(isRewritten(buildModel([subgraph], byteCodes: false)), isFalse);
    });

    test('that are missing optional operands are skipped', () {
      const reshape = OperatorSpec(opReshape, [0, -1], [1]);
      expect(isRewrittenWith([reshape]), isTrue);
    });
  });

  test('RANGE stops the rewrite, also with float32 operands', () {
    final model = floatRangeModel;
    expect(identical(withDefaultShapes(model), model), isTrue);
  });
}
