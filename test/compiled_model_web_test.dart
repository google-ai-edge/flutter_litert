@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
// The analyzer resolves the conditional export to the platform-neutral stub,
// which does not carry the web-only watchdog seam, so the watchdog group
// addresses the web implementation directly. At runtime on the browser
// platform this is the same class the public import resolves to.
import 'package:flutter_litert/src/compiled_model/compiled_model_web.dart'
    as cm_web;
import 'package:flutter_test/flutter_test.dart';

/// `test/assets/add.tflite` (a float32 graph computing x + x + x on a
/// [1, 8, 8, 3] tensor), embedded because browser tests cannot read the
/// file system.
const _addModelBase64 =
    'JAAAAFRGTDMAAAAAAAAAABQAGAAEAAgADAAAABAAAAAAABQAFAAAAAMAAADkAQAAmAAAAIAAAAAE'
    'AAAAAQAAABAAAAAAAAoAEAAEAAgADAAKAAAAPAAAABwAAAAEAAAADwAAAHNlcnZpbmdfZGVmYXVs'
    'dAABAAAABAAAAOT///8IAAAAAgAAAAEAAAB4AAAAAQAAAAwAAAAIAAwABAAIAAgAAAAIAAAAAQAA'
    'AAEAAABhAAAAAQAAAAQAAACk/v//AAAAAAAAAAABAAAAEAAAAAwAFAAEAAgADAAQAAwAAACUAAAA'
    'iAAAAHwAAAAEAAAAAgAAAEQAAAAEAAAA0v///wAAAAsYAAAADAAAAAQAAAD4/v//AQAAAAIAAAAC'
    'AAAAAAAAAAEAAAAAAA4AFAAAAAgADAAHABAADgAAAAAAAAsYAAAADAAAAAQAAAA0////AQAAAAAA'
    'AAACAAAAAQAAAAEAAAABAAAAAgAAAAEAAAABAAAAAwAAAHAAAAA0AAAABAAAAKj///8UAAAABAAA'
    'AAYAAABvdXRwdXQAAAQAAAABAAAACAAAAAgAAAADAAAA1P///xQAAAAEAAAABQAAAGlucHV0AAAA'
    'BAAAAAEAAAAIAAAACAAAAAMAAAAMAAwABAAAAAAACAAMAAAAEAAAAAQAAAADAAAAYWRkAAQAAAAB'
    'AAAACAAAAAgAAAADAAAAAQAAAAgAAAAEAAQABAAAAA==';

/// A model with one [4] input per element type LiteRT.js runs (int8, uint8,
/// int16, uint16, int32, bool, float32 and float64, in that order); each
/// output `y_<input>` is `x * 2 + 1` in the input's type (`!x` for bool).
const _typedIoModelBase64 =
    'HAAAAFRGTDMUACAAHAAYABQAEAAMAAAACAAEABQAAAAcAAAANAIAAIwCAABsBAAAfAQAAJQSAAAD'
    'AAAAAQAAAAQAAAB29///DAAAABwAAAAcAQAADwAAAHNlcnZpbmdfZGVmYXVsdAAIAAAA5AAAAMQA'
    'AACkAAAAhAAAAGQAAABEAAAAJAAAAAQAAAAE/v//JAAAAAQAAAALAAAAeV9oX2Zsb2F0NjQAIP7/'
    '/yEAAAAEAAAACwAAAHlfZ19mbG9hdDMyADz+//8PAAAABAAAAAgAAAB5X2ZfYm9vbAAAAABY/v//'
    'HwAAAAQAAAAJAAAAeV9lX2ludDMyAAAAdP7//xwAAAAEAAAACgAAAHlfZF91aW50MTYAAJD+//8Z'
    'AAAABAAAAAkAAAB5X2NfaW50MTYAAACs/v//FgAAAAQAAAAJAAAAeV9iX3VpbnQ4AAAAyP7//xMA'
    'AAAEAAAACAAAAHlfYV9pbnQ4AAAAAAgAAADQAAAAuAAAAJwAAAB8AAAAYAAAAEQAAAAkAAAABAAA'
    'AAj///8HAAAABAAAAAkAAABoX2Zsb2F0NjQAAAAk////AwAAAAQAAAAJAAAAZ19mbG9hdDMyAAAA'
    'QP///wIAAAAEAAAABgAAAGZfYm9vbAAAWP///wQAAAAEAAAABwAAAGVfaW50MzIAcP///wEAAAAE'
    'AAAACAAAAGRfdWludDE2AAAAAIz///8FAAAABAAAAAcAAABjX2ludDE2AM79//8EAAAABwAAAGJf'
    'dWludDgAuP///wYAAAAEAAAABgAAAGFfaW50OAAAAgAAADQAAAAEAAAA3P///ycAAAAEAAAAEwAA'
    'AENPTlZFUlNJT05fTUVUQURBVEEACAAMAAgABAAIAAAAJgAAAAQAAAATAAAAbWluX3J1bnRpbWVf'
    'dmVyc2lvbgAoAAAA3AEAANQBAADMAQAAxAEAALwBAAC0AQAArAEAAKQBAACcAQAAiAEAAGwBAABk'
    'AQAAXAEAAFQBAABMAQAARAEAADwBAAA0AQAALAEAACQBAAAcAQAAFAEAAAwBAAAEAQAA/AAAAPQA'
    'AADsAAAA5AAAANwAAADUAAAAzAAAAMQAAAC8AAAAtAAAAKwAAACkAAAAnAAAAJQAAAB0AAAABAAA'
    'APr+//8EAAAAYAAAABAAAAAAAAAACAAOAAgABAAIAAAAEAAAACQAAAAAAAYACAAEAAYAAAAEAAAA'
    'AAAAAAwAGAAUABAADAAEAAwAAABqCAm9ZT1i0gMAAAACAAAABAAAAAYAAAAyLjIwLjAAAGb///8E'
    'AAAAEAAAADIuMTIuMAAAAAAAAAAAAAAE8f//CPH//wzx//8Q8f//FPH//xjx//8c8f//IPH//yTx'
    '//8o8f//LPH//zDx//808f//OPH//zzx//9A8f//RPH//0jx//9M8f//UPH//1Tx//9Y8f//XPH/'
    '/2Dx//9k8f//aPH//2zx///u////BAAAAAQAAAAAAIA/AAAGAAgABAAGAAAABAAAAAQAAAAAAABA'
    'mPH//5zx//+g8f//pPH//6jx//+s8f//sPH//7Tx//+48f//DwAAAE1MSVIgQ29udmVydGVkLgAB'
    'AAAAFAAAAAAADgAYABQAEAAMAAgABAAOAAAAFAAAABwAAADABAAA4AQAAAAFAAAEAAAAbWFpbgAA'
    'AAAbAAAAiAQAAFwEAAA8BAAAHAQAAPwDAADYAwAArAMAAHgDAAA0AwAAFAMAAOACAACsAgAAjAIA'
    'AFgCAAAkAgAABAIAANABAACcAQAAfAEAAEgBAAAUAQAA9AAAAMAAAACMAAAAWAAAACQAAAAEAAAA'
    '7vv//wgAAAAMAAAAAQAAACQAAAABAAAAIwAAAAL9//8UAAAAAAAACxAAAAAUAAAAAwAAALDy//8B'
    'AAAAIwAAAAIAAAAiAAAACQAAADL9//8UAAAAAAAAFRAAAAAUAAAAAgAAAODy//8BAAAAIgAAAAIA'
    'AAAQAAAACAAAAGL9//8UAAAAAAAACxAAAAAUAAAAAwAAABDz//8BAAAAIQAAAAIAAAAgAAAACQAA'
    'AJL9//8UAAAAAAAAFRAAAAAUAAAAAgAAAEDz//8BAAAAIAAAAAIAAAADAAAACAAAAMr8//8IAAAA'
    'DAAAAAEAAAAfAAAAAQAAAB4AAADe/f//FAAAAAAAAAsQAAAAFAAAAAMAAACM8///AQAAAB4AAAAC'
    'AAAAHQAAAAkAAAAO/v//FAAAAAAAABUQAAAAFAAAAAIAAAC88///AQAAAB0AAAACAAAADgAAAAgA'
    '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';

void main() {
  final Uint8List modelBytes = base64Decode(_addModelBase64);
  final Uint8List typedModelBytes = base64Decode(_typedIoModelBase64);

  group('web CompiledModel sync API', () {
    test('sync factories throw UnsupportedError', () {
      expect(() => CompiledModel.fromFile('m.tflite'), throwsUnsupportedError);
      expect(
        () => CompiledModel.fromBuffer(modelBytes),
        throwsUnsupportedError,
      );
      expect(
        () => CompiledModel.fromFileWithConfig('m.tflite'),
        throwsUnsupportedError,
      );
      expect(
        () => CompiledModel.fromBufferWithConfig(modelBytes),
        throwsUnsupportedError,
      );
      expect(
        () => CompiledModel.fromBufferWithGpuFallback(modelBytes),
        throwsUnsupportedError,
      );
    });

    test('fromBufferAsync validates arguments before loading the runtime', () {
      expect(
        () => CompiledModel.fromBufferAsync(modelBytes, accelerators: {}),
        throwsArgumentError,
      );
      expect(
        () => CompiledModel.fromBufferAsync(
          modelBytes,
          accelerators: {Accelerator.npu},
        ),
        throwsArgumentError,
      );
      expect(
        () => CompiledModel.fromBufferAsync(
          modelBytes,
          tensorBufferMode: TensorBufferMode.hostMemory,
        ),
        throwsUnsupportedError,
      );
      expect(
        () => CompiledModel.fromBufferAsync(Uint8List(0)),
        throwsArgumentError,
      );
    });

    test(
      'policy validation happens before fallback or runtime loading',
      () async {
        var callbackCount = 0;
        await expectLater(
          CompiledModel.fromBufferWithConfigAsync(
            Uint8List(0),
            onFallback: (_) => callbackCount++,
          ),
          throwsArgumentError,
        );
        expect(callbackCount, 0);

        await expectLater(
          CompiledModel.fromBufferWithConfigAsync(
            modelBytes,
            config: const CompiledModelConfig.npu(),
            onFallback: (_) => callbackCount++,
          ),
          throwsArgumentError,
        );
        expect(callbackCount, 0);
      },
    );

    test('a GPU storage type or backend throws before any attempt', () async {
      var callbackCount = 0;
      for (final config in const [
        CompiledModelConfig.auto(gpuStorageType: GpuStorageType.buffer),
        CompiledModelConfig.gpuWithCpuFallback(gpuBackend: GpuBackend.openGl),
        CompiledModelConfig.gpu(gpuBackend: GpuBackend.openCl),
      ]) {
        await expectLater(
          CompiledModel.fromBufferWithConfigAsync(
            modelBytes,
            config: config,
            onFallback: (_) => callbackCount++,
          ),
          throwsUnsupportedError,
          reason: '$config',
        );
      }
      expect(callbackCount, 0);
    });

    test('CPU options LiteRT.js cannot apply throw before loading', () async {
      for (final options in const [
        CpuOptions(xnnPackFlags: 0),
        CpuOptions(xnnPackWeightCachePath: '/w.bin'),
        CpuOptions(kernelMode: CpuKernelMode.builtin),
        CpuOptions(enableYnnpack: true),
        CpuOptions(numThreads: 2, hintFullyDelegatedToSingleDelegate: true),
      ]) {
        await expectLater(
          CompiledModel.fromBufferWithConfigAsync(
            modelBytes,
            config: CompiledModelConfig.cpu(cpuOptions: options),
          ),
          throwsUnsupportedError,
          reason: '$options',
        );
      }
      await expectLater(
        CompiledModel.fromBufferWithConfigAsync(
          modelBytes,
          config: const CompiledModelConfig.cpu(
            cpuOptions: CpuOptions(numThreads: -1),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('GPU options throw for a policy that tries WebGPU', () async {
      for (final config in const [
        CompiledModelConfig.auto(
          gpuOptions: GpuOptions(priority: GpuPriority.low),
        ),
        CompiledModelConfig.gpuWithCpuFallback(
          gpuOptions: GpuOptions(waitType: GpuWaitType.active),
        ),
        CompiledModelConfig.gpu(gpuOptions: GpuOptions(benchmarkMode: true)),
      ]) {
        await expectLater(
          CompiledModel.fromBufferWithConfigAsync(modelBytes, config: config),
          throwsUnsupportedError,
          reason: '$config',
        );
      }
    });

    test('runtimeAbiVersion is native only', () {
      expect(() => CompiledModel.runtimeAbiVersion, throwsUnsupportedError);
    });
  });

  // These tests exercise the real LiteRT.js runtime, auto-loaded from
  // cdn.jsdelivr.net by the first fromBufferAsync call; they need network
  // access.
  group('web CompiledModel with LiteRT.js (network)', () {
    test('compiles on WASM, runs, and reports geometry', () async {
      final cm = await CompiledModel.fromBufferAsync(modelBytes);
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.requestedAccelerators, {Accelerator.cpu});
      expect(cm.requestedConfig, isNull);
      expect(cm.didFallback, isFalse);
      expect(cm.tensorBufferMode, TensorBufferMode.managed);
      expect(cm.inputCount, 1);
      expect(cm.outputCount, 1);
      expect(cm.inputByteSizes, [8 * 8 * 3 * 4]);
      expect(cm.outputByteSizes, [8 * 8 * 3 * 4]);

      final len = cm.inputByteSizes[0] ~/ 4;
      final input = Float32List(len)..fillRange(0, len, 1.0);
      final outputs = await cm.runAsync([input]);
      expect(outputs, hasLength(1));
      expect(outputs[0], hasLength(len));
      // add.tflite computes x + x + x.
      expect(outputs[0][0], closeTo(3.0, 1e-6));
      expect(outputs[0][len - 1], closeTo(3.0, 1e-6));
      cm.close();
    });

    test('CPU policy reports requested and effective state', () async {
      const config = CompiledModelConfig.cpu();
      final cm = await CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: config,
      );

      expect(cm.requestedConfig, config);
      expect(cm.requestedAccelerators, {Accelerator.cpu});
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isFalse);
      cm.close();
    });

    test(
      'NPU with CPU fallback reports unsupported NPU then uses WASM',
      () async {
        Object? fallbackError;
        const config = CompiledModelConfig.npuWithCpuFallback();
        final cm = await CompiledModel.fromBufferWithConfigAsync(
          modelBytes,
          config: config,
          onFallback: (error) => fallbackError = error,
        );

        expect(fallbackError, isA<ArgumentError>());
        expect(cm.requestedConfig, config);
        expect(cm.requestedAccelerators, {Accelerator.npu, Accelerator.cpu});
        expect(cm.accelerators, {Accelerator.cpu});
        expect(cm.didFallback, isTrue);
        cm.close();
      },
    );

    test('queued runAsync calls serialize and both complete', () async {
      final cm = await CompiledModel.fromBufferAsync(modelBytes);
      final len = cm.inputByteSizes[0] ~/ 4;
      final a = Float32List(len)..fillRange(0, len, 1.0);
      final b = Float32List(len)..fillRange(0, len, 2.0);

      final results = await Future.wait([
        cm.runAsync([a]),
        cm.runAsync([b]),
      ]);
      expect(results[0][0][0], closeTo(3.0, 1e-6));
      expect(results[1][0][0], closeTo(6.0, 1e-6));
      cm.close();
    });

    test('guards match the native implementation', () async {
      final cm = await CompiledModel.fromBufferAsync(modelBytes);
      final len = cm.inputByteSizes[0] ~/ 4;
      final input = Float32List(len);

      // Sync inference is unimplementable on the web.
      expect(() => cm.run([input]), throwsUnsupportedError);

      // Host-memory APIs require a mode the web cannot provide.
      expect(() => cm.writeInput(0, (i) {}), throwsStateError);
      expect(() => cm.dispatch(), throwsStateError);
      expect(() => cm.dispatchAsync(), throwsStateError);
      expect(() => cm.readOutput(0, (o) => o[0]), throwsStateError);

      // Input count / length validation.
      expect(() => cm.runAsync([input, input]), throwsArgumentError);
      expect(
        () => cm.runAsync([Float32List(len - 1)]),
        throwsA(isA<ArgumentError>()),
      );

      // close() refuses while a dispatch is in flight, then works after.
      final pending = cm.runAsync([input]);
      await null;
      expect(cm.close, throwsStateError);
      await pending;
      cm.close();
      cm.close(); // Idempotent.
      expect(() => cm.runAsync([input]), throwsStateError);
    });

    test('compile failure surfaces as StateError', () async {
      final garbage = Uint8List.fromList([1, 2, 3, 4]);
      await expectLater(
        CompiledModel.fromBufferAsync(garbage),
        throwsStateError,
      );
    });

    test(
      'fromBufferWithGpuFallbackAsync always yields a working model',
      () async {
        Object? fallbackError;
        final cm = await CompiledModel.fromBufferWithGpuFallbackAsync(
          modelBytes,
          onFallback: (e) => fallbackError = e,
        );
        // Headless Chrome may or may not expose WebGPU; any resolution is
        // valid ({gpu, cpu} means partial WebGPU acceleration), but the
        // fallback callback must fire iff the WebGPU compile attempt failed.
        expect(
          cm.accelerators,
          anyOf(
            equals({Accelerator.gpu}),
            equals({Accelerator.cpu}),
            equals({Accelerator.gpu, Accelerator.cpu}),
          ),
        );
        expect(
          fallbackError,
          cm.accelerators.contains(Accelerator.gpu) ? isNull : isNotNull,
        );
        expect(
          cm.requestedConfig,
          const CompiledModelConfig.gpuWithCpuFallback(),
        );
        expect(cm.requestedAccelerators, {Accelerator.gpu, Accelerator.cpu});
        expect(cm.didFallback, !cm.accelerators.contains(Accelerator.gpu));

        final len = cm.inputByteSizes[0] ~/ 4;
        final input = Float32List(len)..fillRange(0, len, 1.0);
        final outputs = await cm.runAsync([input]);
        expect(outputs[0][0], closeTo(3.0, 1e-6));
        cm.close();
      },
    );

    test('forceCpu skips the WebGPU attempt', () async {
      final cm = await CompiledModel.fromBufferWithGpuFallbackAsync(
        modelBytes,
        forceCpu: true,
      );
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.requestedConfig, const CompiledModelConfig.cpu());
      expect(cm.requestedAccelerators, {Accelerator.cpu});
      expect(cm.didFallback, isFalse);
      cm.close();
    });
  });

  // LiteRT.js 2.4.0's compile promise can, very rarely, neither resolve nor
  // reject on GPU-less machines. These tests stand in a fake `window.LiteRt`
  // whose WebGPU compile hangs on purpose (WASM compiles delegate to the
  // real, network-loaded runtime) and assert the watchdog semantics: bounded
  // fallback where one exists, untouched strict requests, no leaked model.
  group('web CompiledModel typed I/O with LiteRT.js (network)', () {
    late CompiledModel cm;

    setUpAll(() async {
      cm = await CompiledModel.fromBufferWithConfigAsync(
        typedModelBytes,
        config: const CompiledModelConfig.cpu(),
      );
    });

    tearDownAll(() => cm.close());

    // LiteRT.js lists the tensors in its own order, so the tests follow the
    // types it reports.
    const types = {
      TensorType.int8,
      TensorType.uint8,
      TensorType.int16,
      TensorType.uint16,
      TensorType.int32,
      TensorType.boolean,
      TensorType.float32,
      TensorType.float64,
    };

    int size(TensorType t) => switch (t) {
      TensorType.int8 || TensorType.uint8 || TensorType.boolean => 1,
      TensorType.int16 || TensorType.uint16 => 2,
      TensorType.float64 => 8,
      _ => 4,
    };

    /// `[0, 1, 2, 3]` as a [t] list (`[true, false, true, false]` for bool).
    TypedData ramp(TensorType t) => switch (t) {
      TensorType.int8 => Int8List.fromList([0, 1, 2, 3]),
      TensorType.uint8 => Uint8List.fromList([0, 1, 2, 3]),
      TensorType.int16 => Int16List.fromList([0, 1, 2, 3]),
      TensorType.uint16 => Uint16List.fromList([0, 1, 2, 3]),
      TensorType.int32 => Int32List.fromList([0, 1, 2, 3]),
      TensorType.boolean => Uint8List.fromList([1, 0, 1, 0]),
      TensorType.float32 => Float32List.fromList([0, 1, 2, 3]),
      TensorType.float64 => Float64List.fromList([0, 1, 2, 3]),
      _ => throw ArgumentError.value(t),
    };

    List<TypedData> inputs() => [for (final t in cm.inputTensorTypes) ramp(t)];

    test('reports element types, shapes and byte sizes', () {
      expect(cm.inputCount, types.length);
      expect(cm.outputCount, types.length);
      expect(cm.inputTensorTypes.toSet(), types);
      expect(cm.outputTensorTypes.toSet(), types);
      expect(cm.inputShapes, List.filled(types.length, [4]));
      expect(cm.outputShapes, List.filled(types.length, [4]));
      expect(cm.inputByteSizes, [
        for (final t in cm.inputTensorTypes) 4 * size(t),
      ]);
      expect(cm.outputByteSizes, [
        for (final t in cm.outputTensorTypes) 4 * size(t),
      ]);
    });

    test('runTypedAsync reads and writes every element type', () async {
      final outputs = await cm.runTypedAsync(inputs());
      expect(outputs, hasLength(cm.outputCount));
      for (var i = 0; i < outputs.length; i++) {
        final t = cm.outputTensorTypes[i];
        expect(_listKind(outputs[i]), _listKind(ramp(t)), reason: '$t');
        expect(
          outputs[i],
          t == TensorType.boolean ? [0, 1, 0, 1] : [1, 3, 5, 7],
          reason: '$t',
        );
      }
    });

    test('the Float32-only and sync paths refuse the model', () async {
      await expectLater(
        cm.runAsync([for (final _ in types) Float32List(4)]),
        throwsUnsupportedError,
      );
      expect(() => cm.runTyped(inputs()), throwsUnsupportedError);
    });

    test('rejects the wrong list type, length or count', () async {
      final int8 = cm.inputTensorTypes.indexOf(TensorType.int8);
      final int32 = cm.inputTensorTypes.indexOf(TensorType.int32);
      await expectLater(
        cm.runTypedAsync(inputs()..[int8] = Uint8List(4)),
        throwsArgumentError,
      );
      await expectLater(
        cm.runTypedAsync(inputs()..[int32] = Int32List(3)),
        throwsArgumentError,
      );
      await expectLater(
        cm.runTypedAsync(inputs().sublist(1)),
        throwsArgumentError,
      );
      // The model still runs after the rejected calls.
      expect(await cm.runTypedAsync(inputs()), hasLength(types.length));
    });

    test('native-only runtime information throws UnsupportedError', () {
      expect(cm.isNonCpuFullyAccelerated, isFalse);
      expect(() => cm.lastInferenceDurationNanoseconds, throwsUnsupportedError);
      expect(() => cm.delegationMetrics, throwsUnsupportedError);
    });

    test('buffer registration is checked and otherwise ignored', () {
      cm.registerInputBuffer(0);
      cm.registerOutputBuffer(types.length - 1);
      cm.unregisterInputBuffer(0);
      cm.unregisterOutputBuffer(types.length - 1);
      expect(() => cm.registerInputBuffer(types.length), throwsRangeError);
      expect(() => cm.unregisterOutputBuffer(-1), throwsRangeError);
    });

    test('runTypedAsync matches runAsync on a float32 model', () async {
      final add = await CompiledModel.fromBufferAsync(modelBytes);
      addTearDown(add.close);
      expect(add.inputTensorTypes, [TensorType.float32]);
      final len = add.inputByteSizes[0] ~/ 4;
      final input = Float32List(len)..fillRange(0, len, 2.0);
      final typed = await add.runTypedAsync([input]);
      expect(typed.single, isA<Float32List>());
      expect(typed.single, (await add.runAsync([input])).single);
    });

    test('CpuOptions.numThreads compiles and runs on WASM', () async {
      final threaded = await CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.cpu(
          cpuOptions: CpuOptions(numThreads: 1),
        ),
      );
      addTearDown(threaded.close);
      final len = threaded.inputByteSizes[0] ~/ 4;
      final out = await threaded.runAsync([
        Float32List(len)..fillRange(0, len, 1.0),
      ]);
      expect(out[0][0], closeTo(3.0, 1e-6));
    });

    test('a closed model rejects the new members', () async {
      final closed = await CompiledModel.fromBufferAsync(modelBytes);
      closed.close();
      expect(() => closed.registerInputBuffer(0), throwsStateError);
      expect(() => closed.delegationMetrics, throwsStateError);
      await expectLater(
        closed.runTypedAsync([Float32List(8 * 8 * 3)]),
        throwsStateError,
      );
    });
  });

  group('web CompiledModel WebGPU compile watchdog (network)', () {
    late JSObject realRoot;
    final Duration savedWatchdog = cm_web.CompiledModel.debugGpuCompileWatchdog;

    setUpAll(() async {
      // Load the real runtime once so the stub can delegate WASM compiles.
      (await cm_web.CompiledModel.fromBufferAsync(modelBytes)).close();
      realRoot = globalContext.getProperty<JSObject>('LiteRt'.toJS);
    });

    setUp(() {
      cm_web.CompiledModel.debugGpuCompileWatchdog = const Duration(
        milliseconds: 400,
      );
    });

    tearDown(() {
      cm_web.CompiledModel.debugGpuCompileWatchdog = savedWatchdog;
      globalContext.setProperty('LiteRt'.toJS, realRoot);
    });

    /// Replaces `window.LiteRt` with a stub whose webgpu `loadAndCompile`
    /// returns a promise that never settles on its own; wasm compiles
    /// delegate to the real runtime. The returned function settles the hung
    /// promise with the given model object.
    void Function(JSObject model) installHangingGpuRuntime() {
      JSFunction? gpuResolve;
      final stub = JSObject();
      stub.setProperty('Tensor'.toJS, realRoot.getProperty('Tensor'.toJS));
      stub.setProperty(
        'loadAndCompile'.toJS,
        ((JSAny bytes, JSObject options) {
          final accelerator =
              (options.getProperty('accelerator'.toJS) as JSString).toDart;
          if (accelerator == 'webgpu') {
            final promiseCtor = globalContext.getProperty<JSFunction>(
              'Promise'.toJS,
            );
            return promiseCtor.callAsConstructor<JSPromise<JSAny?>>(
              ((JSFunction resolve, JSFunction reject) {
                gpuResolve = resolve;
              }).toJS,
            );
          }
          return realRoot.callMethod<JSPromise<JSAny?>>(
            'loadAndCompile'.toJS,
            bytes,
            options,
          );
        }).toJS,
      );
      globalContext.setProperty('LiteRt'.toJS, stub);
      return (JSObject model) => gpuResolve!.callAsFunction(null, model);
    }

    test('a {gpu, cpu} request abandons a hung WebGPU compile and lands '
        'on WASM', () async {
      installHangingGpuRuntime();
      final cm = await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
      ).timeout(const Duration(seconds: 20));
      expect(cm.accelerators, {Accelerator.cpu});
      final len = cm.inputByteSizes[0] ~/ 4;
      final input = Float32List(len)..fillRange(0, len, 1.0);
      expect((await cm.runAsync([input]))[0][0], closeTo(3.0, 1e-6));
      cm.close();
    });

    test('fromBufferWithGpuFallbackAsync surfaces the abandonment via '
        'onFallback', () async {
      installHangingGpuRuntime();
      Object? fallbackError;
      final cm = await cm_web.CompiledModel.fromBufferWithGpuFallbackAsync(
        modelBytes,
        onFallback: (e) => fallbackError = e,
      ).timeout(const Duration(seconds: 20));
      expect(cm.accelerators, {Accelerator.cpu});
      expect(fallbackError, isA<TimeoutException>());
      expect(cm.didFallback, isTrue);
      cm.close();
    });

    test(
      'Auto abandons hung WebGPU then reports a complete WASM retry',
      () async {
        installHangingGpuRuntime();
        Object? fallbackError;
        const config = CompiledModelConfig.auto();
        final cm = await cm_web.CompiledModel.fromBufferWithConfigAsync(
          modelBytes,
          config: config,
          onFallback: (error) => fallbackError = error,
        ).timeout(const Duration(seconds: 20));

        expect(fallbackError, isA<TimeoutException>());
        expect(cm.requestedConfig, config);
        expect(cm.requestedAccelerators, {Accelerator.gpu});
        expect(cm.accelerators, {Accelerator.cpu});
        expect(cm.didFallback, isTrue);
        cm.close();
      },
    );

    test('mixed GPU fallback invokes its callback exactly once', () async {
      installHangingGpuRuntime();
      var callbackCount = 0;
      final cm = await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.gpuWithCpuFallback(),
        onFallback: (_) => callbackCount++,
      ).timeout(const Duration(seconds: 20));

      expect(callbackCount, 1);
      expect(cm.requestedAccelerators, {Accelerator.gpu, Accelerator.cpu});
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isTrue);
      cm.close();
    });

    test('strict {gpu} requests are never timed out', () async {
      installHangingGpuRuntime();
      var settled = false;
      final pending = cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu},
      );
      unawaited(
        pending.then(
          (m) {
            settled = true;
            m.close();
          },
          onError: (Object _) {
            settled = true;
          },
        ),
      );
      // Wait out four watchdog windows; the strict request must still be
      // pending, surfacing the runtime's behavior rather than a synthetic
      // timeout.
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      expect(settled, isFalse);
    });

    test('a late-settling abandoned WebGPU compile is disposed', () async {
      final settleGpu = installHangingGpuRuntime();
      final cm = await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
      ).timeout(const Duration(seconds: 20));
      expect(cm.accelerators, {Accelerator.cpu});
      cm.close();

      var deleted = false;
      final fake = JSObject();
      fake.setProperty(
        'delete'.toJS,
        (() {
          deleted = true;
        }).toJS,
      );
      settleGpu(fake);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!deleted && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        deleted,
        isTrue,
        reason: 'the abandoned WebGPU model must be deleted when it settles',
      );
    });
  });

  group('strict GPU resolution check', () {
    test('rejects only a strict request that resolved on WASM', () {
      expect(
        () => cm_web.CompiledModel.debugCheckStrictGpuResolution(
          strictGpu: true,
          resolved: Accelerator.cpu,
        ),
        throwsStateError,
      );
      for (final (strict, resolved) in [
        (true, Accelerator.gpu),
        (false, Accelerator.cpu),
        (false, Accelerator.gpu),
      ]) {
        expect(
          () => cm_web.CompiledModel.debugCheckStrictGpuResolution(
            strictGpu: strict,
            resolved: resolved,
          ),
          returnsNormally,
          reason: 'strictGpu: $strict, resolved: $resolved',
        );
      }
    });
  });

  group('web CompiledModel LiteRT.js WASM recompile (network)', () {
    late JSObject realRoot;

    setUpAll(() async {
      // Load the real runtime once so the stub can delegate compiles.
      (await cm_web.CompiledModel.fromBufferAsync(modelBytes)).close();
      realRoot = globalContext.getProperty<JSObject>('LiteRt'.toJS);
    });

    tearDown(() {
      globalContext.setProperty('LiteRt'.toJS, realRoot);
    });

    /// Replaces `window.LiteRt` with a stub that answers every webgpu
    /// `loadAndCompile` with a real WASM model, as LiteRT.js 2.5.x does on
    /// browsers without JSPI when WebGPU cannot place the whole model.
    /// Returns counters for compile calls and deleted models.
    ({int Function() compiles, int Function() deletes})
    installWasmRecompilingRuntime() {
      var compiles = 0;
      var deletes = 0;
      final stub = JSObject();
      stub.setProperty('Tensor'.toJS, realRoot.getProperty('Tensor'.toJS));
      stub.setProperty(
        'loadAndCompile'.toJS,
        ((JSAny bytes, JSObject options) {
          compiles++;
          final wasmOptions = JSObject()
            ..setProperty('accelerator'.toJS, 'wasm'.toJS);
          final promise = realRoot.callMethod<JSPromise<JSObject>>(
            'loadAndCompile'.toJS,
            bytes,
            wasmOptions,
          );
          return promise.toDart.then((model) {
            final realDelete = model.getProperty<JSFunction>('delete'.toJS);
            model.setProperty(
              'delete'.toJS,
              (() {
                deletes++;
                realDelete.callAsFunction(model);
              }).toJS,
            );
            return model;
          }).toJS;
        }).toJS,
      );
      globalContext.setProperty('LiteRt'.toJS, stub);
      return (compiles: () => compiles, deletes: () => deletes);
    }

    test('a strict {gpu} request throws and disposes the WASM model', () async {
      final counts = installWasmRecompilingRuntime();
      await expectLater(
        cm_web.CompiledModel.fromBufferAsync(
          modelBytes,
          accelerators: const {Accelerator.gpu},
        ),
        throwsStateError,
      );
      expect(counts.compiles(), 1);
      expect(counts.deletes(), 1);
    });

    test('the strict GPU policy throws without a CPU retry', () async {
      final counts = installWasmRecompilingRuntime();
      var callbackCount = 0;
      await expectLater(
        cm_web.CompiledModel.fromBufferWithConfigAsync(
          modelBytes,
          config: const CompiledModelConfig.gpu(),
          onFallback: (_) => callbackCount++,
        ),
        throwsStateError,
      );
      expect(callbackCount, 0);
      expect(counts.compiles(), 1);
      expect(counts.deletes(), 1);
    });

    test('a {gpu, cpu} request accepts the WASM model', () async {
      final counts = installWasmRecompilingRuntime();
      final cm = await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
      );
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isTrue);
      final len = cm.inputByteSizes[0] ~/ 4;
      final input = Float32List(len)..fillRange(0, len, 1.0);
      expect((await cm.runAsync([input]))[0][0], closeTo(3.0, 1e-6));
      cm.close();
      expect(counts.compiles(), 1);
    });

    test('Auto accepts the WASM model without compiling twice', () async {
      final counts = installWasmRecompilingRuntime();
      var callbackCount = 0;
      final cm = await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.auto(),
        onFallback: (_) => callbackCount++,
      );
      expect(cm.requestedAccelerators, {Accelerator.gpu});
      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isTrue);
      expect(callbackCount, 0);
      expect(counts.compiles(), 1);
      cm.close();
    });
  });

  // LiteRT.js 2.6.0 takes the WebGPU precision as `gpuOptions.precision`.
  // These tests stand in a fake `window.LiteRt` that records the options of
  // every `loadAndCompile` call and compiles each one on the real runtime's
  // WASM backend, so they run on GPU-less machines too.
  group('web CompiledModel precision forwarding (network)', () {
    late JSObject realRoot;

    setUpAll(() async {
      // Load the real runtime once so the stub can delegate compiles.
      (await cm_web.CompiledModel.fromBufferAsync(modelBytes)).close();
      realRoot = globalContext.getProperty<JSObject>('LiteRt'.toJS);
    });

    tearDown(() {
      globalContext.setProperty('LiteRt'.toJS, realRoot);
    });

    /// Installs the recording stub. Each entry is the accelerator and the
    /// `gpuOptions.precision` of one call (null when no `gpuOptions` was
    /// sent). With [failGpu], webgpu calls reject instead of compiling.
    List<(String, String?)> installRecordingRuntime({bool failGpu = false}) {
      final calls = <(String, String?)>[];
      final stub = JSObject();
      stub.setProperty('Tensor'.toJS, realRoot.getProperty('Tensor'.toJS));
      stub.setProperty(
        'loadAndCompile'.toJS,
        ((JSAny bytes, JSObject options) {
          final accelerator =
              (options.getProperty('accelerator'.toJS) as JSString).toDart;
          final gpuOptions = options.getProperty<JSObject?>('gpuOptions'.toJS);
          final precision = gpuOptions?.getProperty<JSString?>(
            'precision'.toJS,
          );
          calls.add((accelerator, precision?.toDart));
          if (failGpu && accelerator == 'webgpu') {
            return Future<JSObject>.error(StateError('stub: no WebGPU')).toJS;
          }
          final wasmOptions = JSObject()
            ..setProperty('accelerator'.toJS, 'wasm'.toJS);
          return realRoot.callMethod<JSPromise<JSObject>>(
            'loadAndCompile'.toJS,
            bytes,
            wasmOptions,
          );
        }).toJS,
      );
      globalContext.setProperty('LiteRt'.toJS, stub);
      return calls;
    }

    test('an unset precision sends no gpuOptions', () async {
      final calls = installRecordingRuntime();
      (await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
      )).close();
      (await cm_web.CompiledModel.fromBufferWithGpuFallbackAsync(
        modelBytes,
      )).close();
      expect(calls, [('webgpu', null), ('webgpu', null), ('webgpu', null)]);
    });

    test('an explicit precision reaches every WebGPU compile', () async {
      final calls = installRecordingRuntime();
      (await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
        precision: Precision.fp16,
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.gpuWithCpuFallback(
          precision: Precision.fp32,
        ),
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.auto(precision: Precision.fp16),
      )).close();
      (await cm_web.CompiledModel.fromBufferWithGpuFallbackAsync(
        modelBytes,
        precision: Precision.fp32,
      )).close();
      await expectLater(
        cm_web.CompiledModel.fromBufferAsync(
          modelBytes,
          accelerators: const {Accelerator.gpu},
          precision: Precision.fp16,
        ),
        // The stub resolves on WASM, which a strict request rejects.
        throwsStateError,
      );
      expect(calls, [
        ('webgpu', 'fp16'),
        ('webgpu', 'fp32'),
        ('webgpu', 'fp16'),
        ('webgpu', 'fp32'),
        ('webgpu', 'fp16'),
      ]);
    });

    test('WASM compiles never send a precision', () async {
      final calls = installRecordingRuntime(failGpu: true);
      (await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        precision: Precision.fp16,
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.cpu(precision: Precision.fp16),
      )).close();
      // The WebGPU attempt fails, so the fallback compiles on WASM.
      (await cm_web.CompiledModel.fromBufferWithGpuFallbackAsync(
        modelBytes,
        precision: Precision.fp16,
      )).close();
      (await cm_web.CompiledModel.fromBufferAsync(
        modelBytes,
        accelerators: const {Accelerator.gpu, Accelerator.cpu},
        precision: Precision.fp32,
      )).close();
      expect(calls, [
        ('wasm', null),
        ('wasm', null),
        ('webgpu', 'fp16'),
        ('wasm', null),
        ('webgpu', 'fp32'),
        ('wasm', null),
      ]);
    });

    test('CpuOptions.numThreads reaches every compile', () async {
      final threads = <(String, int?)>[];
      final stub = JSObject();
      stub.setProperty('Tensor'.toJS, realRoot.getProperty('Tensor'.toJS));
      stub.setProperty(
        'loadAndCompile'.toJS,
        ((JSAny bytes, JSObject options) {
          final accelerator =
              (options.getProperty('accelerator'.toJS) as JSString).toDart;
          final cpuOptions = options.getProperty<JSObject?>('cpuOptions'.toJS);
          final numThreads = cpuOptions?.getProperty<JSNumber?>(
            'numThreads'.toJS,
          );
          threads.add((accelerator, numThreads?.toDartInt));
          if (accelerator == 'webgpu') {
            return Future<JSObject>.error(StateError('stub: no WebGPU')).toJS;
          }
          return realRoot.callMethod<JSPromise<JSObject>>(
            'loadAndCompile'.toJS,
            bytes,
            options,
          );
        }).toJS,
      );
      globalContext.setProperty('LiteRt'.toJS, stub);

      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.cpu(
          cpuOptions: CpuOptions(numThreads: 1),
        ),
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.gpuWithCpuFallback(
          cpuOptions: CpuOptions(numThreads: 2),
        ),
      )).close();
      (await cm_web.CompiledModel.fromBufferWithConfigAsync(
        modelBytes,
        config: const CompiledModelConfig.cpu(),
      )).close();
      expect(threads, [
        ('wasm', 1),
        ('webgpu', 2),
        ('wasm', 2),
        ('wasm', null),
      ]);
    });
  });
}

/// The typed list interface [d] implements. Compared instead of
/// `runtimeType`, which is a private view class (such as `_Int32ArrayView`)
/// when the list is a view on a larger buffer.
String _listKind(TypedData d) => switch (d) {
  Int8List() => 'Int8List',
  Uint8List() => 'Uint8List',
  Int16List() => 'Int16List',
  Uint16List() => 'Uint16List',
  Int32List() => 'Int32List',
  Uint32List() => 'Uint32List',
  Int64List() => 'Int64List',
  Uint64List() => 'Uint64List',
  Float32List() => 'Float32List',
  Float64List() => 'Float64List',
  _ => d.runtimeType.toString(),
};
