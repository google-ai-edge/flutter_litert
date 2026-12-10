import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// `test/assets/add.tflite`: one float32 [1, 8, 8, 3] input, one output equal
/// to x + x + x.
final File _addModel = File('test/assets/add.tflite');

const int _elements = 1 * 8 * 8 * 3;
const int _tensorBytes = _elements * 4;

List<double> _outputFloats(Interpreter interpreter, int count) {
  final bytes = interpreter.getOutputTensor(0).data;
  return bytes.buffer.asFloat32List(bytes.offsetInBytes, count);
}

Float32List _floats(CustomAllocation allocation) => allocation
    .asUint8List()
    .buffer
    .asFloat32List(allocation.asUint8List().offsetInBytes, _elements);

void main() {
  group('CustomAllocation', () {
    test('allocates zeroed memory aligned to 64 bytes', () {
      final allocation = CustomAllocation(_tensorBytes);
      expect(allocation.bytes, _tensorBytes);
      expect(allocation.ownsMemory, isTrue);
      expect(allocation.isFreed, isFalse);
      expect(
        allocation.data.address % CustomAllocation.defaultTensorAlignment,
        0,
      );
      expect(allocation.asUint8List(), everyElement(0));
      allocation.free();
      expect(allocation.isFreed, isTrue);
      expect(allocation.asUint8List, throwsStateError);
      expect(allocation.free, throwsStateError);
    });

    test('rejects a non-positive size and a null pointer', () {
      expect(() => CustomAllocation(0), throwsArgumentError);
      expect(() => CustomAllocation(-1), throwsArgumentError);
      expect(
        () => CustomAllocation.fromPointer(nullptr, 4),
        throwsArgumentError,
      );
    });

    test('fromPointer wraps caller memory without owning it', () {
      final block = calloc<Uint8>(16);
      addTearDown(() => calloc.free(block));
      final allocation = CustomAllocation.fromPointer(block.cast(), 16);
      expect(allocation.ownsMemory, isFalse);
      expect(allocation.data, block.cast<Void>());
      allocation.asUint8List()[3] = 7;
      expect(block[3], 7);
      allocation.free();
      expect(allocation.isFreed, isTrue);
    });

    test('flag values match TfLiteCustomAllocationFlags', () {
      expect(CustomAllocationFlags.none, 0);
      expect(CustomAllocationFlags.skipAlignCheck, 1);
    });
  });

  group('Interpreter tensor indices', () {
    test('map input and output positions to tensor indices', () {
      final interpreter = Interpreter.fromFile(_addModel);
      addTearDown(interpreter.close);
      final input = interpreter.getInputTensorIndex(0);
      final output = interpreter.getOutputTensorIndex(0);
      expect(input, isNonNegative);
      expect(output, isNonNegative);
      expect(input, isNot(output));
    });

    test('throw a RangeError for an invalid position', () {
      final interpreter = Interpreter.fromFile(_addModel);
      addTearDown(interpreter.close);
      expect(() => interpreter.getInputTensorIndex(-1), throwsRangeError);
      expect(() => interpreter.getInputTensorIndex(1), throwsRangeError);
      expect(() => interpreter.getOutputTensorIndex(1), throwsRangeError);
    });

    test('throw a StateError once closed', () {
      final interpreter = Interpreter.fromFile(_addModel)..close();
      expect(() => interpreter.getInputTensorIndex(0), throwsStateError);
      expect(() => interpreter.getOutputTensorIndex(0), throwsStateError);
    });
  });

  group('Interpreter.setCustomAllocationForTensor', () {
    test('runs the model in place in custom input and output buffers', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final input = CustomAllocation(_tensorBytes);
      final output = CustomAllocation(_tensorBytes);
      addTearDown(() {
        interpreter.close();
        input.free();
        output.free();
      });

      interpreter
        ..allocateTensors()
        ..setCustomAllocationForTensor(
          interpreter.getInputTensorIndex(0),
          input,
        )
        ..setCustomAllocationForTensor(
          interpreter.getOutputTensorIndex(0),
          output,
        );
      expect(interpreter.isAllocated, isFalse);
      interpreter.allocateTensors();

      final inputs = _floats(input);
      for (var i = 0; i < _elements; i++) {
        inputs[i] = i / 10;
      }
      interpreter.invoke();

      final outputs = _floats(output);
      for (var i = 0; i < _elements; i++) {
        expect(outputs[i], closeTo(3 * i / 10, 1e-4));
      }
      // The output tensor reads the same memory.
      expect(_outputFloats(interpreter, 4), outputs.sublist(0, 4));
    });

    test('run() writes inputs into the custom buffer', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final input = CustomAllocation(_tensorBytes);
      addTearDown(() {
        interpreter.close();
        input.free();
      });
      interpreter.setCustomAllocationForTensor(
        interpreter.getInputTensorIndex(0),
        input,
      );
      final data = Float32List(_elements)..fillRange(0, _elements, 2);
      final result = Float32List(_elements);
      interpreter.run(data.buffer.asUint8List(), result.buffer.asUint8List());
      expect(_floats(input), everyElement(2));
      expect(result, everyElement(6));
    });

    test('keeps the allocation alive until close', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final input = CustomAllocation(_tensorBytes);
      final replacement = CustomAllocation(_tensorBytes);
      final index = interpreter.getInputTensorIndex(0);
      interpreter.setCustomAllocationForTensor(index, input);
      expect(input.free, throwsStateError);
      // Reassigning the tensor releases the first allocation.
      interpreter.setCustomAllocationForTensor(index, replacement);
      input.free();
      expect(replacement.free, throwsStateError);
      interpreter.close();
      replacement.free();
    });

    test('a buffer smaller than the tensor makes allocateTensors fail', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final small = CustomAllocation(_tensorBytes - 4);
      addTearDown(() {
        interpreter.close();
        small.free();
      });
      interpreter.setCustomAllocationForTensor(
        interpreter.getInputTensorIndex(0),
        small,
      );
      expect(interpreter.allocateTensors, throwsStateError);
    });

    test('misaligned data needs skipAlignCheck', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final backing = CustomAllocation(_tensorBytes + 64);
      final misaligned = CustomAllocation.fromPointer(
        Pointer<Void>.fromAddress(backing.data.address + 4),
        _tensorBytes,
      );
      addTearDown(() {
        interpreter.close();
        misaligned.free();
        backing.free();
      });
      final index = interpreter.getInputTensorIndex(0);
      expect(
        () => interpreter.setCustomAllocationForTensor(index, misaligned),
        throwsStateError,
      );
      // The failed call must not hold the allocation.
      expect(misaligned.isFreed, isFalse);
      interpreter
        ..setCustomAllocationForTensor(
          index,
          misaligned,
          flags: CustomAllocationFlags.skipAlignCheck,
        )
        ..allocateTensors();
      final inputs = Float32List.view(
        backing.asUint8List().buffer,
        backing.asUint8List().offsetInBytes + 4,
        _elements,
      )..fillRange(0, _elements, 1);
      interpreter.invoke();
      expect(inputs.first, 1);
      expect(_outputFloats(interpreter, 1).first, 3);
    });

    test('rejects an invalid tensor index, a freed allocation, a closed '
        'interpreter', () {
      final interpreter = Interpreter.fromFile(_addModel);
      final allocation = CustomAllocation(_tensorBytes);
      expect(
        () => interpreter.setCustomAllocationForTensor(-1, allocation),
        throwsRangeError,
      );
      expect(
        () => interpreter.setCustomAllocationForTensor(1 << 20, allocation),
        throwsRangeError,
      );
      allocation.free();
      expect(
        () => interpreter.setCustomAllocationForTensor(
          interpreter.getInputTensorIndex(0),
          allocation,
        ),
        throwsStateError,
      );
      interpreter.close();
      expect(
        () => interpreter.setCustomAllocationForTensor(
          0,
          CustomAllocation(_tensorBytes),
        ),
        throwsStateError,
      );
    });
  });
}
