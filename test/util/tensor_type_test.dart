import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_litert/src/bindings/tensorflow_lite_bindings_generated.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TensorType.fromValue', () {
    test('round-trips every declared type', () {
      for (final t in TensorType.values) {
        expect(TensorType.fromValue(t.value), same(t));
      }
    });

    test('enum declaration order matches TfLiteType values', () {
      // fromValue relies on value == declaration index; this pins the
      // invariant against future enum reordering or gaps.
      for (var i = 0; i < TensorType.values.length; i++) {
        expect(TensorType.values[i].value, i);
      }
    });

    test('unknown values map to noType', () {
      expect(TensorType.fromValue(-1), TensorType.noType);
      expect(TensorType.fromValue(TensorType.values.length), TensorType.noType);
      expect(TensorType.fromValue(99), TensorType.noType);
    });
  });

  group('TensorType values', () {
    test('match the TfLiteType constants of TensorFlow 2.22.0', () {
      // tensorflow/compiler/mlir/lite/core/c/tflite_types.h at v2.22.0.
      const expected = {
        TensorType.int4: 18,
        TensorType.bfloat16: 19,
        TensorType.int2: 20,
        TensorType.uint4: 21,
        TensorType.float8e4m3fn: 22,
        TensorType.float8e5m2: 23,
      };
      expected.forEach((type, value) {
        expect(type.value, value, reason: type.name);
        expect(TensorType.fromValue(value), same(type));
      });
      expect(TensorType.values.last, TensorType.float8e5m2);
    });

    test('match the generated TfLiteType bindings', () {
      expect(TensorType.bfloat16.value, TfLiteType.kTfLiteBFloat16);
      expect(TensorType.int2.value, TfLiteType.kTfLiteInt2);
      expect(TensorType.uint4.value, TfLiteType.kTfLiteUInt4);
      expect(TensorType.float8e4m3fn.value, TfLiteType.kTfLiteFloat8E4M3FN);
      expect(TensorType.float8e5m2.value, TfLiteType.kTfLiteFloat8E5M2);
    });
  });
}
