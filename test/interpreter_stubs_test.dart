import 'package:flutter_litert/src/custom_allocation_flags.dart';
import 'package:flutter_litert/src/delegates/xnnpack_delegate_flags.dart';
import 'package:flutter_litert/src/delegates/xnnpack_delegate_unsupported.dart'
    as unsupported_xnnpack;
import 'package:flutter_litert/src/delegates/xnnpack_delegate_web.dart'
    as web_xnnpack;
import 'package:flutter_litert/src/tensor_type.dart';
import 'package:flutter_litert/src/unsupported/custom_allocation.dart'
    as unsupported_alloc;
import 'package:flutter_litert/src/unsupported/interpreter.dart' as unsupported;
import 'package:flutter_litert/src/unsupported/interpreter_options.dart'
    as unsupported_options;
import 'package:flutter_litert/src/web/custom_allocation.dart' as web_alloc;
import 'package:flutter_litert/src/web/interpreter_options.dart' as web;
import 'package:flutter_litert/src/web/tensor.dart' as web_tensor;
import 'package:flutter_test/flutter_test.dart';

/// The web and unsupported-platform stubs must expose the same members as the
/// native Interpreter API. Both files are pure Dart, so this runs on the VM.
void main() {
  group('web InterpreterOptions', () {
    test('records cancellable, which TFLite.js ignores', () {
      final options = web.InterpreterOptions();
      expect(options.cancellable, isFalse);
      options.cancellable = true;
      expect(options.cancellable, isTrue);
      options.cancellable = false;
      expect(options.cancellable, isFalse);
    });

    test('copyWithoutDelegates keeps cancellable and threads', () {
      final options = web.InterpreterOptions()
        ..threads = 2
        ..cancellable = true;
      final copy = options.copyWithoutDelegates();
      expect(copy.cancellable, isTrue);
      expect(copy.threads, 2);
    });

    test('records errorReporter, which TFLite.js never calls', () {
      void reporter(String message) {}
      final options = web.InterpreterOptions();
      expect(options.errorReporter, isNull);
      options.errorReporter = reporter;
      expect(options.errorReporter, same(reporter));
      expect(options.copyWithoutDelegates().errorReporter, same(reporter));
      options.errorReporter = null;
      expect(options.errorReporter, isNull);
    });
  });

  group('web Tensor', () {
    test('shapeSignature throws UnsupportedError', () {
      final tensor = web_tensor.Tensor.fromMetadata(
        name: 'input',
        type: TensorType.float32,
        shape: [1, 4],
      );
      expect(() => tensor.shapeSignature, throwsUnsupportedError);
    });

    test('sizes its buffer from the shape', () {
      web_tensor.Tensor create(TensorType type, List<int> shape) =>
          web_tensor.Tensor.fromMetadata(name: 't', type: type, shape: shape);

      for (final (type, shape, elements, bytes) in [
        (TensorType.float32, [1, 8], 8, 32),
        (TensorType.uint8, [2, 3], 6, 6),
        (TensorType.float32, <int>[], 1, 4),
        (TensorType.float32, [0, 8], 0, 0),
        // A negative dimension is not known yet.
        (TensorType.float32, [-1, 8], 0, 0),
        (TensorType.float32, [-1, -1], 0, 0),
        (TensorType.uint8, [2, -1, 3], 0, 0),
      ]) {
        final tensor = create(type, shape);
        expect(tensor.shape, shape);
        expect(tensor.numElements(), elements, reason: '$type $shape');
        expect(tensor.numBytes(), bytes, reason: '$type $shape');
      }
    });
  });

  group('web XNNPack', () {
    test('the delegate echoes its flags, defaulting to qs8 | qu8', () {
      expect(
        web_xnnpack.XNNPackDelegate().flags,
        XNNPackDelegateFlags.qs8 | XNNPackDelegateFlags.qu8,
      );
      expect(
        web_xnnpack.XNNPackDelegate(
          options: web_xnnpack.XNNPackDelegateOptions(
            flags: XNNPackDelegateFlags.forceFp16,
          ),
        ).flags,
        XNNPackDelegateFlags.forceFp16,
      );
    });

    test('has no in-memory weight cache or weights cache', () {
      expect(
        web_xnnpack.XNNPackDelegate.canUseInMemoryWeightCacheProvider,
        isFalse,
      );
      expect(
        () => web_xnnpack.XNNPackDelegate.inMemoryFilePath,
        throwsUnsupportedError,
      );
      expect(web_xnnpack.XNNPackWeightsCache.new, throwsUnsupportedError);
    });
  });

  group('CustomAllocation stubs', () {
    test('cannot be created on web or unsupported platforms', () {
      expect(() => web_alloc.CustomAllocation(64), throwsUnsupportedError);
      expect(
        () => unsupported_alloc.CustomAllocation(64),
        throwsUnsupportedError,
      );
      expect(web_alloc.CustomAllocation.defaultTensorAlignment, 64);
      expect(unsupported_alloc.CustomAllocation.defaultTensorAlignment, 64);
    });

    test('flag values match TfLiteCustomAllocationFlags', () {
      expect(CustomAllocationFlags.none, 0);
      expect(CustomAllocationFlags.skipAlignCheck, 1);
    });
  });

  group('unsupported platform', () {
    test('Interpreter.schemaVersion throws UnsupportedError', () {
      expect(
        () => unsupported.Interpreter.schemaVersion,
        throwsUnsupportedError,
      );
    });

    test('Interpreter.extensionApisVersion throws UnsupportedError', () {
      expect(
        () => unsupported.Interpreter.extensionApisVersion,
        throwsUnsupportedError,
      );
    });

    test('XNNPack statics and weights cache throw UnsupportedError', () {
      expect(
        () => unsupported_xnnpack.XNNPackDelegate.inMemoryFilePath,
        throwsUnsupportedError,
      );
      expect(
        () => unsupported_xnnpack
            .XNNPackDelegate
            .canUseInMemoryWeightCacheProvider,
        throwsUnsupportedError,
      );
      expect(
        unsupported_xnnpack.XNNPackWeightsCache.new,
        throwsUnsupportedError,
      );
    });

    test('InterpreterOptions cannot be created', () {
      expect(
        unsupported_options.InterpreterOptions.new,
        throwsUnsupportedError,
      );
    });
  });
}
