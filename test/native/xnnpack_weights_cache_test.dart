import 'dart:io';

import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/bindings/tensorflow_lite_bindings_generated.dart';
import 'package:flutter_test/flutter_test.dart';

/// `test/assets/face_detection_short_range.tflite`: a float32 convolutional
/// model, so the XNNPack delegate packs its weights into the cache.
final File _convModel = File('test/assets/face_detection_short_range.tflite');

Interpreter _interpreter(XNNPackDelegate delegate) => Interpreter.fromFile(
  _convModel,
  options: InterpreterOptions()..addDelegate(delegate),
);

void main() {
  group('XNNPackDelegateFlags', () {
    test('match TFLITE_XNNPACK_DELEGATE_FLAG_* in TF 2.22.0', () {
      expect(XNNPackDelegateFlags.qs8, TFLITE_XNNPACK_DELEGATE_FLAG_QS8);
      expect(XNNPackDelegateFlags.qu8, TFLITE_XNNPACK_DELEGATE_FLAG_QU8);
      expect(
        XNNPackDelegateFlags.forceFp16,
        TFLITE_XNNPACK_DELEGATE_FLAG_FORCE_FP16,
      );
      expect(
        XNNPackDelegateFlags.dynamicFullyConnected,
        TFLITE_XNNPACK_DELEGATE_FLAG_DYNAMIC_FULLY_CONNECTED,
      );
      expect(
        XNNPackDelegateFlags.variableOperators,
        TFLITE_XNNPACK_DELEGATE_FLAG_VARIABLE_OPERATORS,
      );
      expect(
        XNNPackDelegateFlags.transientIndirectionBuffer,
        TFLITE_XNNPACK_DELEGATE_FLAG_TRANSIENT_INDIRECTION_BUFFER,
      );
      expect(
        XNNPackDelegateFlags.enableLatestOperators,
        TFLITE_XNNPACK_DELEGATE_FLAG_ENABLE_LATEST_OPERATORS,
      );
      expect(
        XNNPackDelegateFlags.enableSubgraphReshaping,
        TFLITE_XNNPACK_DELEGATE_FLAG_ENABLE_SUBGRAPH_RESHAPING,
      );
      expect(
        XNNPackDelegateFlags.slowConsistentArithmetic,
        TFLITE_XNNPACK_DELEGATE_FLAG_SLOW_CONSISTENT_ARITHMETIC,
      );
      expect(
        XNNPackDelegateFlags.disableSubgraphReshaping,
        TFLITE_XNNPACK_DELEGATE_FLAG_DISABLE_SUBGRAPH_RESHAPING,
      );
      expect(
        XNNPackDelegateFlags.disableDynamicallyQuantizedOps,
        TFLITE_XNNPACK_DELEGATE_FLAG_DISABLE_DYNAMICALLY_QUANTIZED_OPS,
      );
      expect(XNNPackDelegateFlags.disableDynamicallyQuantizedOps, 0x800);
    });
  });

  group('XNNPackDelegate.flags', () {
    test('reports the flags the delegate was created with', () {
      final options = XNNPackDelegateOptions(
        flags:
            XNNPackDelegateFlags.qs8 |
            XNNPackDelegateFlags.qu8 |
            XNNPackDelegateFlags.disableDynamicallyQuantizedOps,
      );
      addTearDown(options.delete);
      final delegate = XNNPackDelegate(options: options);
      addTearDown(delegate.delete);
      expect(
        delegate.flags,
        XNNPackDelegateFlags.qs8 |
            XNNPackDelegateFlags.qu8 |
            XNNPackDelegateFlags.disableDynamicallyQuantizedOps,
      );
    });

    test('defaults include qs8 and qu8', () {
      final options = XNNPackDelegateOptions();
      addTearDown(options.delete);
      final delegate = XNNPackDelegate(options: options);
      addTearDown(delegate.delete);
      const quantized = XNNPackDelegateFlags.qs8 | XNNPackDelegateFlags.qu8;
      expect(delegate.flags & quantized, quantized);
    });

    test('throws once the delegate is deleted', () {
      final delegate = XNNPackDelegate()..delete();
      expect(() => delegate.flags, throwsStateError);
    });
  });

  group('XNNPack in-memory weight cache', () {
    test('inMemoryFilePath is a non-empty path', () {
      expect(XNNPackDelegate.inMemoryFilePath, isNotEmpty);
    });

    test('canUseInMemoryWeightCacheProvider answers', () {
      expect(XNNPackDelegate.canUseInMemoryWeightCacheProvider, isA<bool>());
    });
  });

  group('XNNPackWeightsCache', () {
    test('an interpreter cannot run before the cache is finalized', () {
      // The official weights_cache_test.cc: "Invoking before finalization
      // fails."
      final cache = XNNPackWeightsCache();
      final options = XNNPackDelegateOptions(weightsCache: cache);
      final delegate = XNNPackDelegate(options: options);
      final interpreter = _interpreter(delegate);
      addTearDown(() {
        interpreter.close();
        delegate.delete();
        options.delete();
        cache.delete();
      });
      expect(interpreter.hasActiveDelegate, isTrue);
      expect(interpreter.invoke, throwsStateError);
    });

    test('hard finalization runs the interpreter and blocks new delegates', () {
      final cache = XNNPackWeightsCache(size: 4 * 1024 * 1024);
      final options = XNNPackDelegateOptions(weightsCache: cache);
      final first = XNNPackDelegate(options: options);
      final second = XNNPackDelegate(options: options);
      final interpreter = _interpreter(first);
      Interpreter? blocked;
      addTearDown(() {
        blocked?.close();
        interpreter.close();
        second.delete();
        first.delete();
        options.delete();
        cache.delete();
      });
      expect(interpreter.hasActiveDelegate, isTrue);
      expect(cache.finalizeHard(), isTrue);
      interpreter.invoke();

      // The official weights_cache_test.cc: "We cannot create new instances
      // using the same weights cache after hard finalization." Depending on
      // the runtime, the delegate fails while it is applied (and creation
      // falls back to CPU) or while tensors are allocated.
      try {
        blocked = _interpreter(second);
      } on StateError {
        blocked = null;
      }
      expect(blocked?.hasActiveDelegate ?? false, isFalse);
    });

    test('soft finalization lets later delegates share the cache', () {
      final cache = XNNPackWeightsCache();
      final options = XNNPackDelegateOptions(weightsCache: cache);
      final first = XNNPackDelegate(options: options);
      final second = XNNPackDelegate(options: options);
      final interpreter = _interpreter(first);
      Interpreter? later;
      addTearDown(() {
        later?.close();
        interpreter.close();
        second.delete();
        first.delete();
        options.delete();
        cache.delete();
      });
      expect(cache.finalizeSoft(), isTrue);
      interpreter.invoke();

      later = _interpreter(second);
      expect(later.hasActiveDelegate, isTrue);
      later.invoke();
    });

    test('rejects a negative size', () {
      expect(() => XNNPackWeightsCache(size: -1), throwsArgumentError);
    });

    test('blocks use once deleted', () {
      final cache = XNNPackWeightsCache();
      expect(cache.isDeleted, isFalse);
      cache.delete();
      expect(cache.isDeleted, isTrue);
      expect(cache.delete, throwsStateError);
      expect(cache.finalizeHard, throwsStateError);
      expect(
        () => XNNPackDelegateOptions(weightsCache: cache),
        throwsStateError,
      );
    });
  });
}
