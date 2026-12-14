import 'dart:typed_data';

import 'package:flutter_litert/src/compiled_model/typed_tensor_data.dart';
import 'package:flutter_litert/src/tensor_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('typed tensor data', () {
    test('maps every element type to a typed list', () {
      final expected = {
        TensorType.float32: ('Float32List', 4),
        TensorType.float64: ('Float64List', 8),
        TensorType.int8: ('Int8List', 1),
        TensorType.uint8: ('Uint8List', 1),
        TensorType.boolean: ('Uint8List', 1),
        TensorType.int16: ('Int16List', 2),
        TensorType.uint16: ('Uint16List', 2),
        TensorType.float16: ('Uint16List', 2),
        TensorType.bfloat16: ('Uint16List', 2),
        TensorType.int32: ('Int32List', 4),
        TensorType.uint32: ('Uint32List', 4),
        TensorType.int64: ('Int64List', 8),
        TensorType.uint64: ('Uint64List', 8),
      };
      expected.forEach((type, value) {
        expect(typedDataNameFor(type), value.$1, reason: '$type');
        expect(typedDataElementSizeFor(type), value.$2, reason: '$type');
      });
      for (final type in [
        TensorType.noType,
        TensorType.string,
        TensorType.resource,
        TensorType.variant,
      ]) {
        expect(typedDataNameFor(type), isNull, reason: '$type');
        expect(typedDataElementSizeFor(type), isNull, reason: '$type');
      }
    });

    test('matches only the expected list type', () {
      expect(typedDataMatches(TensorType.int8, Int8List(1)), isTrue);
      expect(typedDataMatches(TensorType.int8, Uint8List(1)), isFalse);
      expect(typedDataMatches(TensorType.boolean, Uint8List(1)), isTrue);
      expect(typedDataMatches(TensorType.float16, Uint16List(1)), isTrue);
      expect(typedDataMatches(TensorType.float32, Float64List(1)), isFalse);
      expect(typedDataMatches(TensorType.string, Uint8List(1)), isFalse);
    });

    test('round-trips bytes and copies them', () {
      final source = Int32List.fromList([-1, 2, 3]);
      final bytes = typedDataBytes(source);
      expect(bytes.lengthInBytes, 12);
      final copy = typedDataFromBytes(TensorType.int32, bytes);
      expect(copy, isA<Int32List>());
      expect(copy, [-1, 2, 3]);
      source[0] = 9;
      expect((copy as Int32List)[0], -1);

      // An unaligned view still reads back as an aligned list.
      final padded = Uint8List(9)
        ..setRange(1, 9, typedDataBytes(Float64List.fromList([1.5])));
      expect(
        typedDataFromBytes(
          TensorType.float64,
          Uint8List.sublistView(padded, 1),
        ),
        [1.5],
      );
      expect(
        typedDataFromBytes(TensorType.boolean, Uint8List.fromList([1, 0])),
        isA<Uint8List>(),
      );
    });

    test('typedDataBytes honours the view offset', () {
      final whole = Uint16List.fromList([1, 2, 3]);
      final view = Uint16List.sublistView(whole, 1);
      expect(typedDataBytes(view), [2, 0, 3, 0]);
    });

    test('rejects partial elements and unsupported types', () {
      expect(
        () => typedDataFromBytes(TensorType.int32, Uint8List(3)),
        throwsArgumentError,
      );
      expect(
        () => typedDataFromBytes(TensorType.string, Uint8List(4)),
        throwsUnsupportedError,
      );
    });

    test('checkTypedInput checks type and byte size', () {
      checkTypedInput(TensorType.int16, 8, Int16List(4), 'inputs[0]');
      expect(
        () => checkTypedInput(TensorType.int16, 8, Uint16List(4), 'inputs[0]'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Int16List'),
          ),
        ),
      );
      expect(
        () => checkTypedInput(TensorType.int16, 8, Int16List(3), 'inputs[0]'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Expected 4 Int16List elements (8 bytes)'),
          ),
        ),
      );
      expect(
        () => checkTypedInput(TensorType.resource, 8, Uint8List(8), 'x'),
        throwsUnsupportedError,
      );
    });
  });
}
