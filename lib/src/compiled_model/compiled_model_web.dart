/*
 * Copyright 2026 flutter_litert authors. All Rights Reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *             http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../tensor_type.dart';
import '../util/async_lock.dart';
import '../web/js_interop/litertjs_bindings.dart' as lrt;
import '../web/litertjs_interpreter.dart' show LiteRtRuntimeError;
import 'compiled_model_types.dart';
import 'typed_tensor_data.dart';

export 'compiled_model_types.dart';

/// LiteRT Next CompiledModel inference API, backed by LiteRT.js on the web.
///
/// Compilation and inference are Promise-based in LiteRT.js, so only the
/// asynchronous half of the CompiledModel API is available here:
/// [fromBufferAsync], [fromBufferWithConfigAsync], or
/// [fromBufferWithGpuFallbackAsync] to build a model and [runAsync] to run it.
/// The synchronous factories and [run] throw [UnsupportedError] on the web;
/// portable code should use the async variants, which work on every platform.
///
/// [Accelerator.cpu] maps to the LiteRT.js WASM backend and [Accelerator.gpu]
/// to WebGPU. When a requested accelerator set contains both, WebGPU is tried
/// first with a WASM fallback, mirroring the native GPU-with-CPU-fallback
/// behavior; [accelerators] reports which backend actually compiled.
///
/// Failures at inference time (most commonly WebGPU device loss or GPU OOM)
/// surface as [LiteRtRuntimeError], matching the web `LiteRtInterpreter`, so
/// callers can dispose the model and rebuild it on the CPU backend.
class CompiledModel {
  CompiledModel._(
    this._model,
    this._inputs,
    this._outputs,
    this._accelerator,
    this._accelerators,
    this._requestedAccelerators,
    this._requestedConfig,
    this._didFallback,
  );

  final lrt.CompiledModelJS _model;
  final List<_TensorDetails> _inputs;
  final List<_TensorDetails> _outputs;
  final Accelerator _accelerator;
  final Set<Accelerator> _accelerators;
  final Set<Accelerator> _requestedAccelerators;
  final CompiledModelConfig? _requestedConfig;
  final bool _didFallback;

  // Whole runAsync cycles are serialized in FIFO order to match the native
  // implementation's semantics (there they share native I/O buffers; here we
  // avoid overlapping run() calls on one LiteRT.js model).
  final AsyncLock _runLock = AsyncLock();
  bool _dispatchInFlight = false;
  bool _closed = false;

  String get _acceleratorName =>
      _accelerator == Accelerator.gpu ? 'webgpu' : 'wasm';

  /// Not supported on the web: there is no file system. Load the model bytes
  /// (e.g. via `rootBundle.load` or an HTTP fetch) and use [fromBufferAsync].
  static CompiledModel fromFile(
    String path, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision precision = Precision.fp32,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) {
    throw UnsupportedError(
      'CompiledModel.fromFile is not supported on the web (no file system). '
      'Load the model bytes and use CompiledModel.fromBufferAsync instead.',
    );
  }

  /// Not supported on the web: there is no file system. Load the model bytes
  /// and use [fromBufferWithConfigAsync].
  static CompiledModel fromFileWithConfig(
    String path, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) {
    throw UnsupportedError(
      'CompiledModel.fromFileWithConfig is not supported on the web (no file '
      'system). Load the model bytes and use '
      'CompiledModel.fromBufferWithConfigAsync instead.',
    );
  }

  /// Not supported on the web: LiteRT.js compilation is Promise-based and
  /// cannot complete synchronously. Use [fromBufferAsync].
  static CompiledModel fromBuffer(
    Uint8List bytes, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision precision = Precision.fp32,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) {
    throw UnsupportedError(
      'CompiledModel.fromBuffer is synchronous and cannot be implemented on '
      'the web, where LiteRT.js compilation is Promise-based. Use '
      'CompiledModel.fromBufferAsync instead.',
    );
  }

  /// Not supported on the web. Use [fromBufferWithConfigAsync].
  static CompiledModel fromBufferWithConfig(
    Uint8List bytes, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) {
    throw UnsupportedError(
      'CompiledModel.fromBufferWithConfig is synchronous and cannot be '
      'implemented on the web, where LiteRT.js compilation is Promise-based. '
      'Use CompiledModel.fromBufferWithConfigAsync instead.',
    );
  }

  /// Not supported on the web. Use [fromBufferWithGpuFallbackAsync].
  static CompiledModel fromBufferWithGpuFallback(
    Uint8List bytes, {
    bool forceCpu = false,
    Precision? precision,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
    void Function(Object error)? onFallback,
  }) {
    throw UnsupportedError(
      'CompiledModel.fromBufferWithGpuFallback is synchronous and cannot be '
      'implemented on the web, where LiteRT.js compilation is Promise-based. '
      'Use CompiledModel.fromBufferWithGpuFallbackAsync instead.',
    );
  }

  /// Creates a compiled model from model bytes via LiteRT.js.
  ///
  /// [accelerators] selects the backend: `{cpu}` compiles on WASM, `{gpu}` on
  /// WebGPU (throwing if that fails, including when LiteRT.js would place the
  /// model on WASM instead), and `{gpu, cpu}` tries WebGPU first and falls
  /// back to WASM. [Accelerator.npu] is not available on the web.
  ///
  /// [precision] is sent to LiteRT.js as `gpuOptions.precision` for the
  /// WebGPU attempt; WASM has no precision option and ignores it. When
  /// [precision] is null (the default on the web), no precision is sent and
  /// LiteRT.js picks fp16 if the GPU supports `shader-f16` and fp32
  /// otherwise, as in releases before 4.0.0. Pass [Precision.fp32] to match
  /// the native default. An explicit [Precision.fp16] on a GPU without fp16
  /// support can fail the WebGPU compile. [tensorBufferMode] must be
  /// [TensorBufferMode.managed]; host-memory buffers are a native-only
  /// concept.
  ///
  /// When the set contains both accelerators, the WebGPU attempt is also
  /// bounded by a watchdog: if the LiteRT.js compile promise neither
  /// resolves nor rejects within 60 seconds (observed on GPU-less headless
  /// Chrome, where the promise can occasionally never settle), the attempt
  /// is abandoned and compilation proceeds on WASM. Strict `{gpu}` requests
  /// are never timed out; they surface whatever the runtime does.
  ///
  /// The first call auto-loads the LiteRT.js runtime (see
  /// `configureLiteRtWebLoader` to self-host or disable that).
  static Future<CompiledModel> fromBufferAsync(
    Uint8List bytes, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision? precision,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) {
    // Capture the async request before the first await so caller mutation of a
    // non-const Set cannot change the backend choice or reported metadata.
    final requested = Set<Accelerator>.unmodifiable(accelerators);
    return _fromBufferAsyncImpl(
      bytes,
      accelerators: requested,
      precision: precision,
      tensorBufferMode: tensorBufferMode,
      requestedAccelerators: requested,
    );
  }

  /// Creates a policy-configured model from bytes via LiteRT.js.
  ///
  /// Auto tries WebGPU first and retries the complete model on WASM when the
  /// WebGPU construction fails or does not settle before the watchdog. NPU is
  /// never selected by Auto. A strict NPU policy is unsupported on the web;
  /// `npuWithCpuFallback` reports that failure through [onFallback] and builds
  /// on WASM.
  ///
  /// [CompiledModelConfig.requestedPrecision] is sent for WebGPU attempts as
  /// in [fromBufferAsync]; when it is unset, LiteRT.js picks the precision.
  ///
  /// LiteRT.js has no GPU storage type or backend option: when the policy
  /// uses the GPU, a [CompiledModelConfig.gpuStorageType] or
  /// [CompiledModelConfig.gpuBackend] other than `auto`, or a non-empty
  /// [CompiledModelConfig.gpuOptions], throws [UnsupportedError] before any
  /// attempt.
  ///
  /// [CompiledModelConfig.cpuOptions] supports only [CpuOptions.numThreads],
  /// sent as LiteRT.js 2.6.0 `cpuOptions.numThreads` with every attempt; any
  /// other [CpuOptions] field throws [UnsupportedError] before any attempt.
  static Future<CompiledModel> fromBufferWithConfigAsync(
    Uint8List bytes, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) async {
    _validateCommonBufferArguments(
      bytes,
      tensorBufferMode: config.tensorBufferMode,
    );

    final primary = config.primaryAccelerators;
    if (primary.contains(Accelerator.gpu)) {
      _checkGpuOptions(config);
    }
    final numThreads = _checkCpuOptions(config.cpuOptions);
    // LiteRT.js accepts one backend name rather than a native accelerator
    // mask. A mixed policy therefore maps to a preferred backend attempt plus
    // the same complete WASM retry used by Auto. Keep [primary] as the public
    // request so metadata still reflects the policy the caller selected.
    final firstAttempt = config.allowsCpuFallback && primary.length > 1
        ? (Set<Accelerator>.of(primary)..remove(Accelerator.cpu))
        : primary;
    try {
      return await _fromBufferAsyncImpl(
        bytes,
        accelerators: firstAttempt,
        precision: config.requestedPrecision,
        tensorBufferMode: config.tensorBufferMode,
        requestedAccelerators: primary,
        requestedConfig: config,
        useGpuCompileWatchdog: config.allowsCpuFallback,
        numThreads: numThreads,
      );
    } catch (error) {
      final fallback = config.fallbackAccelerators;
      if (fallback == null) rethrow;
      onFallback?.call(error);
      return _fromBufferAsyncImpl(
        bytes,
        accelerators: fallback,
        precision: config.requestedPrecision,
        tensorBufferMode: config.tensorBufferMode,
        requestedAccelerators: primary,
        requestedConfig: config,
        didFallback: true,
        numThreads: numThreads,
      );
    }
  }

  /// Throws [UnsupportedError] when [config] asks for a GPU storage type,
  /// backend or [GpuOptions], which LiteRT.js cannot set.
  static void _checkGpuOptions(CompiledModelConfig config) {
    final gpuOptions = config.gpuOptions;
    if (gpuOptions != null && !gpuOptions.isEmpty) {
      throw UnsupportedError(
        'GpuOptions are not supported on the web: LiteRT.js 2.6.0 '
        'gpuOptions only take a precision. Leave CompiledModelConfig.'
        'gpuOptions null or empty.',
      );
    }
    if (config.gpuStorageType != GpuStorageType.auto) {
      throw UnsupportedError(
        'GpuStorageType.${config.gpuStorageType.name} is not supported on the '
        'web; use GpuStorageType.auto.',
      );
    }
    if (config.gpuBackend != GpuBackend.auto) {
      throw UnsupportedError(
        'GpuBackend.${config.gpuBackend.name} is not supported on the web; '
        'use GpuBackend.auto.',
      );
    }
  }

  /// The LiteRT.js `cpuOptions.numThreads` for [options], or null to send
  /// none. Throws [UnsupportedError] for any other [CpuOptions] field, which
  /// LiteRT.js 2.6.0 `CpuOptions` does not have, and [ArgumentError] for a
  /// negative thread count, as on native platforms.
  static int? _checkCpuOptions(CpuOptions? options) {
    if (options == null) return null;
    final unsupported = <String>[
      if (options.xnnPackFlags != null) 'xnnPackFlags',
      if (options.xnnPackWeightCachePath != null) 'xnnPackWeightCachePath',
      if (options.kernelMode != null) 'kernelMode',
      if (options.enableYnnpack != null) 'enableYnnpack',
      if (options.hintFullyDelegatedToSingleDelegate != null)
        'hintFullyDelegatedToSingleDelegate',
    ];
    if (unsupported.isNotEmpty) {
      throw UnsupportedError(
        'CpuOptions.${unsupported.join(', CpuOptions.')} '
        '${unsupported.length == 1 ? 'is' : 'are'} not supported on the web: '
        'LiteRT.js 2.6.0 cpuOptions only take numThreads.',
      );
    }
    final numThreads = options.numThreads;
    if (numThreads != null && numThreads < 0) {
      throw ArgumentError.value(
        numThreads,
        'cpuOptions.numThreads',
        'Must not be negative.',
      );
    }
    return numThreads;
  }

  static Future<CompiledModel> _fromBufferAsyncImpl(
    Uint8List bytes, {
    required Set<Accelerator> accelerators,
    required Precision? precision,
    required TensorBufferMode tensorBufferMode,
    required Set<Accelerator> requestedAccelerators,
    CompiledModelConfig? requestedConfig,
    bool didFallback = false,
    bool useGpuCompileWatchdog = false,
    int? numThreads,
  }) async {
    if (accelerators.isEmpty) {
      throw ArgumentError.value(
        accelerators,
        'accelerators',
        'Must contain at least one accelerator.',
      );
    }
    if (accelerators.contains(Accelerator.npu)) {
      throw ArgumentError.value(
        accelerators,
        'accelerators',
        'Accelerator.npu is not supported on the web.',
      );
    }
    _validateCommonBufferArguments(bytes, tensorBufferMode: tensorBufferMode);

    await lrt.waitForLiteRt();

    lrt.CompiledModelJS compiled;
    Accelerator requested;
    // A strict request has no CPU fallback here or in a policy caller.
    final bool strictGpu =
        accelerators.contains(Accelerator.gpu) &&
        !accelerators.contains(Accelerator.cpu) &&
        !useGpuCompileWatchdog;
    if (accelerators.contains(Accelerator.gpu)) {
      final bool canFallBack = accelerators.contains(Accelerator.cpu);
      try {
        // Bound the WebGPU attempt only when this method or its policy caller
        // owns a WASM fallback. A strict request surfaces the runtime's own
        // behavior without a synthetic timeout.
        compiled = canFallBack || useGpuCompileWatchdog
            ? await _compileGpuWithWatchdog(bytes, precision, numThreads)
            : await _compile(
                bytes,
                'webgpu',
                gpuPrecision: precision,
                numThreads: numThreads,
              );
        requested = Accelerator.gpu;
      } catch (e) {
        if (!canFallBack) rethrow;
        didFallback = true;
        compiled = await _compile(bytes, 'wasm', numThreads: numThreads);
        requested = Accelerator.cpu;
      }
    } else {
      compiled = await _compile(bytes, 'wasm', numThreads: numThreads);
      requested = Accelerator.cpu;
    }
    return _fromCompiled(
      compiled,
      requested,
      requestedAccelerators: requestedAccelerators,
      requestedConfig: requestedConfig,
      didFallback: didFallback,
      strictGpu: strictGpu,
    );
  }

  static void _validateCommonBufferArguments(
    Uint8List bytes, {
    required TensorBufferMode tensorBufferMode,
  }) {
    if (tensorBufferMode != TensorBufferMode.managed) {
      throw UnsupportedError(
        'TensorBufferMode.${tensorBufferMode.name} is not supported on the '
        'web; use TensorBufferMode.managed.',
      );
    }
    if (bytes.isEmpty) {
      throw ArgumentError.value(
        bytes.length,
        'bytes.length',
        'Must be non-zero.',
      );
    }
  }

  /// How long a WebGPU compile attempt may stay unsettled before a pending
  /// WASM fallback abandons it. LiteRT.js 2.4.0's compile promise can, very
  /// rarely, neither resolve nor reject on machines without a usable GPU
  /// (observed on GPU-less headless Chrome in CI); without a bound, the
  /// fallback contract of [fromBufferWithGpuFallbackAsync] and of a
  /// `{gpu, cpu}` accelerator set would silently hang with it.
  @visibleForTesting
  static Duration debugGpuCompileWatchdog = const Duration(seconds: 60);

  /// Compiles on WebGPU, throwing [TimeoutException] if the LiteRT.js
  /// compile promise does not settle within [debugGpuCompileWatchdog].
  /// Callers only use this when they hold a WASM fallback. The abandoned
  /// promise cannot be cancelled; if it settles later, its model is deleted
  /// so a late success cannot leak a WebGPU model.
  static Future<lrt.CompiledModelJS> _compileGpuWithWatchdog(
    Uint8List bytes,
    Precision? precision,
    int? numThreads,
  ) {
    final attempt = _compile(
      bytes,
      'webgpu',
      gpuPrecision: precision,
      numThreads: numThreads,
    );
    return attempt.timeout(
      debugGpuCompileWatchdog,
      onTimeout: () {
        attempt
            .then((m) => m.delete())
            .catchError((Object _) {}); // Late failures need no cleanup.
        throw TimeoutException(
          'LiteRT.js loadAndCompile on webgpu did not settle within '
          '${debugGpuCompileWatchdog.inSeconds}s; treating WebGPU as '
          'unavailable.',
        );
      },
    );
  }

  /// Compiles via LiteRT.js, normalizing failures to [StateError] so web
  /// compile errors carry the same type as native ones.
  ///
  /// [gpuPrecision] is only sent for `webgpu`; a null value leaves the
  /// precision to LiteRT.js. [numThreads] is sent for both backends, like
  /// native CPU options, since a WebGPU model can run some ops on WASM.
  static Future<lrt.CompiledModelJS> _compile(
    Uint8List bytes,
    String accelerator, {
    Precision? gpuPrecision,
    int? numThreads,
  }) async {
    try {
      return await lrt.loadAndCompile(
        bytes,
        accelerator: accelerator,
        gpuPrecision: accelerator == 'webgpu' ? gpuPrecision?.name : null,
        numThreads: numThreads,
      );
    } on StateError {
      rethrow;
    } catch (e) {
      throw StateError('LiteRT.js loadAndCompile failed on $accelerator: $e');
    }
  }

  /// Creates a compiled model from [bytes], preferring WebGPU with a WASM
  /// fallback.
  ///
  /// Web counterpart of the native `fromBufferWithGpuFallback`: tries the
  /// WebGPU backend and retries on WASM if compilation throws (no WebGPU
  /// support, unsupported op, adapter failure) or fails to settle within
  /// the 60-second compile watchdog, so callers always get a working model.
  /// Pass [forceCpu] to skip the WebGPU attempt. [onFallback] is invoked
  /// with the WebGPU error ([TimeoutException] for a watchdog abandonment)
  /// when the WASM retry happens. [precision] behaves as in
  /// [fromBufferAsync]: null leaves the WebGPU precision to LiteRT.js.
  static Future<CompiledModel> fromBufferWithGpuFallbackAsync(
    Uint8List bytes, {
    bool forceCpu = false,
    Precision? precision,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
    void Function(Object error)? onFallback,
  }) {
    final config = forceCpu
        ? CompiledModelConfig.cpu(
            precision: precision,
            tensorBufferMode: tensorBufferMode,
          )
        : CompiledModelConfig.gpuWithCpuFallback(
            precision: precision,
            tensorBufferMode: tensorBufferMode,
          );
    return fromBufferWithConfigAsync(
      bytes,
      config: config,
      onFallback: onFallback,
    );
  }

  static CompiledModel _fromCompiled(
    lrt.CompiledModelJS compiled,
    Accelerator requested, {
    required Set<Accelerator> requestedAccelerators,
    CompiledModelConfig? requestedConfig,
    required bool didFallback,
    bool strictGpu = false,
  }) {
    try {
      final resolved = _resolvedAccelerator(compiled, requested);
      debugCheckStrictGpuResolution(strictGpu: strictGpu, resolved: resolved);
      final inputs = _parseDetails(compiled.getInputDetails(), 'input');
      final outputs = _parseDetails(compiled.getOutputDetails(), 'output');
      final acceleratorSet = <Accelerator>{resolved};
      if (resolved == Accelerator.gpu && !_isFullyAccelerated(compiled)) {
        // The runtime placed some ops on the CPU (partial delegation),
        // mirroring how a native {gpu, cpu} set reports op-level fallback.
        acceleratorSet.add(Accelerator.cpu);
      }
      return CompiledModel._(
        compiled,
        inputs,
        outputs,
        resolved,
        Set.unmodifiable(acceleratorSet),
        Set.unmodifiable(Set<Accelerator>.of(requestedAccelerators)),
        requestedConfig,
        didFallback ||
            (requested == Accelerator.gpu && resolved == Accelerator.cpu),
      );
    } catch (_) {
      compiled.delete();
      rethrow;
    }
  }

  /// Rejects a strict WebGPU request that LiteRT.js resolved on WASM.
  ///
  /// Since LiteRT.js 2.5.0, browsers without JSPI recompile a model that
  /// WebGPU cannot fully place on WASM instead of throwing. A strict `{gpu}`
  /// request has no CPU fallback, so surface that as the same [StateError] a
  /// failed WebGPU compile produces. A partially delegated WebGPU model is
  /// still accepted; [isFullyAccelerated] reports it.
  @visibleForTesting
  static void debugCheckStrictGpuResolution({
    required bool strictGpu,
    required Accelerator resolved,
  }) {
    if (strictGpu && resolved != Accelerator.gpu) {
      throw StateError(
        'LiteRT.js compiled a strict {Accelerator.gpu} request on WASM '
        'because WebGPU could not place the whole model in this browser. '
        'Use CompiledModelConfig.gpuWithCpuFallback() to accept WASM.',
      );
    }
  }

  /// The accelerator the model was actually compiled with.
  ///
  /// Since LiteRT.js 2.5.0, a WebGPU compile that cannot place every op no
  /// longer throws: browsers without JSPI silently recompile on WASM, and
  /// JSPI browsers return a partially delegated WebGPU model. The final
  /// compile options live on the model, so prefer those over [requested];
  /// fall back to [requested] if the property shape ever changes.
  static Accelerator _resolvedAccelerator(
    lrt.CompiledModelJS compiled,
    Accelerator requested,
  ) {
    try {
      final options = compiled.getProperty<JSObject?>('options'.toJS);
      final accelerator = options?.getProperty<JSAny?>('accelerator'.toJS);
      if (accelerator != null && accelerator.isA<JSString>()) {
        switch ((accelerator as JSString).toDart) {
          case 'wasm':
            return Accelerator.cpu;
          case 'webgpu':
            return Accelerator.gpu;
        }
      }
    } catch (_) {
      // Fall through to the requested accelerator.
    }
    return requested;
  }

  /// Whether every op was placed on the requested accelerator. Unknown (older
  /// or reshaped runtimes) is treated as fully accelerated, matching LiteRT.js
  /// 2.4.0 and earlier, where a WebGPU compile that cannot place ops throws.
  static bool _isFullyAccelerated(lrt.CompiledModelJS compiled) {
    try {
      final value = compiled.getProperty<JSAny?>('isFullyAccelerated'.toJS);
      if (value != null && value.isA<JSBoolean>()) {
        return (value as JSBoolean).toDart;
      }
    } catch (_) {
      // Treat as fully accelerated.
    }
    return true;
  }

  static List<_TensorDetails> _parseDetails(
    JSArray<JSObject> detailsJs,
    String kind,
  ) {
    final details = detailsJs.toDart;
    return List<_TensorDetails>.generate(details.length, (i) {
      final d = _TensorDetails.parse(details[i]);
      if (d.shape.any((dim) => dim <= 0)) {
        throw UnsupportedError(
          'CompiledModel on the web requires fully static tensor shapes; '
          '$kind[$i] has shape ${d.shape}.',
        );
      }
      return d;
    }, growable: false);
  }

  /// Tensor buffer allocation mode used by this model (always
  /// [TensorBufferMode.managed] on the web).
  TensorBufferMode get tensorBufferMode => TensorBufferMode.managed;

  /// Policy configuration used to construct this model.
  ///
  /// This is also populated by the legacy GPU-fallback convenience factory.
  /// Null means [fromBufferAsync] was called with an exact accelerator set.
  CompiledModelConfig? get requestedConfig => _requestedConfig;

  /// Accelerators requested before any complete fallback.
  Set<Accelerator> get requestedAccelerators => _requestedAccelerators;

  /// Whether construction retried the complete model on WASM, or LiteRT.js
  /// silently resolved a WebGPU request to WASM.
  ///
  /// This does not report partial WebGPU operation placement; use
  /// [isFullyAccelerated] for that.
  bool get didFallback => _didFallback;

  /// Accelerators this model was compiled with.
  ///
  /// On the web this reports what LiteRT.js actually resolved rather than the
  /// requested set: `{Accelerator.gpu}` for a fully accelerated WebGPU model,
  /// `{Accelerator.cpu}` for WASM, and `{Accelerator.gpu, Accelerator.cpu}`
  /// when the runtime reports a WebGPU model as only partially accelerated
  /// (some ops delegated to WASM). It may differ from the requested set when
  /// WebGPU compilation failed and the WASM fallback was used.
  Set<Accelerator> get accelerators => _accelerators;

  /// Whether the **whole** graph runs on the selected accelerator.
  ///
  /// False is ambiguous: it covers both partial delegation and no acceleration
  /// at all, so this is not a way to tell whether acceleration happened. See
  /// the native implementation for the reasoning and the alternative.
  ///
  /// Reports true when the runtime does not expose the property, matching how
  /// [accelerators] only adds a CPU entry when partial delegation is
  /// affirmatively reported.
  bool get isFullyAccelerated => _isFullyAccelerated(_model);

  /// Number of input tensors for the default signature.
  int get inputCount => _inputs.length;

  /// Number of output tensors for the default signature.
  int get outputCount => _outputs.length;

  /// Byte size of each input tensor, index-aligned with [runAsync].
  List<int> get inputByteSizes =>
      List.unmodifiable(_inputs.map((d) => d.byteSize));

  /// Byte size of each output tensor, index-aligned with [runAsync]'s result.
  List<int> get outputByteSizes =>
      List.unmodifiable(_outputs.map((d) => d.byteSize));

  /// Element type of each input tensor, index-aligned with [runAsync].
  ///
  /// On the web this maps LiteRT.js 2.6.0 `TensorDetails.dtype` (`float32`,
  /// `int32`, `uint8`, `int8`, `bool`, `uint16`, `int16`, `float16`,
  /// `int64`, `uint64`, `float64`) to [TensorType]; an unknown dtype is
  /// [TensorType.noType]. [runAsync] needs [TensorType.float32] tensors;
  /// [runTypedAsync] takes the others.
  List<TensorType> get inputTensorTypes =>
      List.unmodifiable(_inputs.map((d) => d.type));

  /// Element type of each output tensor, index-aligned with [runAsync]'s
  /// result. See [inputTensorTypes].
  List<TensorType> get outputTensorTypes =>
      List.unmodifiable(_outputs.map((d) => d.type));

  /// Shape of each input tensor (LiteRT.js `TensorDetails.shape`),
  /// index-aligned with [runAsync].
  List<List<int>> get inputShapes =>
      List.unmodifiable(_inputs.map((d) => List<int>.unmodifiable(d.shape)));

  /// Shape of each output tensor (LiteRT.js `TensorDetails.shape`),
  /// index-aligned with [runAsync]'s result.
  List<List<int>> get outputShapes =>
      List.unmodifiable(_outputs.map((d) => List<int>.unmodifiable(d.shape)));

  /// Whether the whole graph runs on non-CPU accelerators.
  ///
  /// Mirrors C++ `CompiledModel::IsNonCpuFullyAccelerated()` (LiteRT 2.4.1).
  /// LiteRT.js has no such call; on the web this is true only for a WebGPU
  /// model that LiteRT.js reports as fully accelerated, and false for WASM.
  bool get isNonCpuFullyAccelerated {
    _ensureOpen();
    return _accelerator == Accelerator.gpu && isFullyAccelerated;
  }

  /// Not supported on the web: LiteRT.js 2.6.0 does not report inference
  /// durations (native: `LiteRtGetCompiledModelLastInferenceDuration`).
  /// Always throws [UnsupportedError]; time [runAsync] instead.
  int get lastInferenceDurationNanoseconds {
    _ensureOpen();
    throw UnsupportedError(
      'CompiledModel.lastInferenceDurationNanoseconds is not supported on '
      'the web: LiteRT.js does not report inference durations.',
    );
  }

  /// Not supported on the web: LiteRT.js 2.6.0 does not report delegation
  /// metrics (native: `LiteRtCompiledModelGetDelegationMetrics`). Always
  /// throws [UnsupportedError]; [isFullyAccelerated] and [accelerators]
  /// report what LiteRT.js does expose.
  DelegationMetrics get delegationMetrics {
    _ensureOpen();
    throw UnsupportedError(
      'CompiledModel.delegationMetrics is not supported on the web: '
      'LiteRT.js does not report delegation metrics.',
    );
  }

  /// Registers input [index]'s buffer with the NPU (native:
  /// `LiteRtCompiledModelRegisterTensorBuffer`, LiteRT 2.4.1).
  ///
  /// LiteRT says "Other accelerators ignore" registrations, and the web has
  /// no NPU, so on the web this only checks [index] and does nothing.
  void registerInputBuffer(int index) =>
      _registration('registerInputBuffer', index, inputCount);

  /// Releases a [registerInputBuffer] registration. Does nothing on the web
  /// beyond checking [index]; see [registerInputBuffer].
  void unregisterInputBuffer(int index) =>
      _registration('unregisterInputBuffer', index, inputCount);

  /// [registerInputBuffer] for output [index]. Does nothing on the web
  /// beyond checking [index].
  void registerOutputBuffer(int index) =>
      _registration('registerOutputBuffer', index, outputCount);

  /// [unregisterInputBuffer] for output [index]. Does nothing on the web
  /// beyond checking [index].
  void unregisterOutputBuffer(int index) =>
      _registration('unregisterOutputBuffer', index, outputCount);

  void _registration(String method, int index, int count) {
    _ensureOpen();
    if (_dispatchInFlight) {
      throw StateError(
        'CompiledModel.$method called while an async dispatch is in flight; '
        'await the pending runAsync future first.',
      );
    }
    RangeError.checkValidIndex(index, this, 'index', count);
  }

  /// Not supported on the web: LiteRT.js 2.6.0 has no runtime ABI version
  /// (native: `LiteRtGetRuntimeAbiVersion`). Always throws
  /// [UnsupportedError].
  static String get runtimeAbiVersion => throw UnsupportedError(
    'CompiledModel.runtimeAbiVersion is not supported on the web: LiteRT.js '
    'has no runtime ABI version.',
  );

  /// Not supported on the web: LiteRT.js inference is Promise-based and
  /// cannot complete synchronously. Use [runAsync].
  List<Float32List> run(List<Float32List> inputs) {
    throw UnsupportedError(
      'CompiledModel.run is synchronous and cannot be implemented on the web, '
      'where LiteRT.js inference is Promise-based. Use runAsync instead.',
    );
  }

  /// Runs inference with Float32 input tensors and returns Float32 outputs.
  ///
  /// Concurrent calls are serialized in FIFO order, matching the native
  /// implementation. [inputs] are copied into LiteRT.js tensors when this
  /// call's turn in the queue arrives, not at call time; do not mutate them
  /// until the returned future completes.
  ///
  /// On the WASM backend the returned future is asynchronous in shape only:
  /// the non-threaded WASM build still computes on the main thread. WebGPU
  /// executes genuinely off the main thread.
  ///
  /// Throws [UnsupportedError] when a tensor is not [TensorType.float32];
  /// use [runTypedAsync] for other element types.
  Future<List<Float32List>> runAsync(List<Float32List> inputs) async {
    _ensureOpen();
    _ensureAllFloat32('runAsync');
    if (inputs.length != inputCount) {
      throw ArgumentError.value(
        inputs.length,
        'inputs.length',
        'Expected $inputCount input tensors.',
      );
    }

    return _runLock.run(() async {
      _ensureOpen();
      _dispatchInFlight = true;
      try {
        return await _runOnce(inputs);
      } finally {
        _dispatchInFlight = false;
      }
    });
  }

  Future<List<Float32List>> _runOnce(List<Float32List> inputs) async {
    final tensorsJs = <lrt.LiteRtTensorJS>[];
    JSArray<lrt.LiteRtTensorJS> resultJs;
    try {
      for (var i = 0; i < inputs.length; i++) {
        final expectedFloats = _inputs[i].elementCount;
        if (inputs[i].length != expectedFloats) {
          throw ArgumentError.value(
            inputs[i].length,
            'inputs[$i].length',
            'Expected $expectedFloats float32 values.',
          );
        }
        tensorsJs.add(lrt.makeInputTensor(inputs[i], _inputs[i].shape));
      }
      final JSAny callArg = tensorsJs.length == 1
          ? tensorsJs[0] as JSAny
          // A list literal is a real JS array under dart2js; a `cast()` view is not,
          // and `.toJS` on it hands LiteRT.js a Dart object instead of a JSArray.
          : <JSAny>[for (final t in tensorsJs) t].toJS;
      try {
        resultJs = await _model.run(callArg).toDart;
      } catch (e) {
        // WebGPU can fail at inference time (device lost, GPU OOM) rather
        // than at compile time; surface the same typed error as the web
        // LiteRtInterpreter so callers can rebuild on the CPU backend.
        throw LiteRtRuntimeError(accelerator: _acceleratorName, cause: e);
      }
    } finally {
      for (final t in tensorsJs) {
        t.delete();
      }
    }

    final resultDart = resultJs.toDart;
    try {
      final outputs = <Float32List>[];
      for (final t in resultDart) {
        try {
          outputs.add(await _readOwnedFloat32(t));
        } catch (e) {
          if (e is LiteRtRuntimeError) rethrow;
          throw LiteRtRuntimeError(accelerator: _acceleratorName, cause: e);
        }
      }
      return outputs;
    } finally {
      for (final t in resultDart) {
        t.delete();
      }
    }
  }

  /// Reads [t]'s data as a caller-owned [Float32List]. The sync
  /// `toTypedArray()` path returns a view into WASM-heap memory that dies
  /// with the tensor, so it is copied; the async `data()` path already
  /// returns a fresh copy.
  static Future<Float32List> _readOwnedFloat32(lrt.LiteRtTensorJS t) async {
    try {
      final JSAny v = t.toTypedArray();
      if (v.isA<JSFloat32Array>()) {
        return Float32List.fromList((v as JSFloat32Array).toDart);
      }
    } catch (_) {
      // GPU tensor: fall through to async data().
    }
    final JSAny v = await t.dataAsync().toDart;
    if (v.isA<JSFloat32Array>()) {
      return (v as JSFloat32Array).toDart;
    }
    throw StateError(
      'LiteRT.js Tensor.data() returned unexpected type ${v.runtimeType}',
    );
  }

  /// Not supported on the web: LiteRT.js inference is Promise-based and
  /// cannot complete synchronously. Use [runTypedAsync].
  List<TypedData> runTyped(List<TypedData> inputs) {
    throw UnsupportedError(
      'CompiledModel.runTyped is synchronous and cannot be implemented on the '
      'web, where LiteRT.js inference is Promise-based. Use runTypedAsync '
      'instead.',
    );
  }

  /// Runs inference with input tensors of any element type LiteRT.js
  /// supports, and returns each output as a new typed list.
  ///
  /// The typed list for each element type is the one the native [runTyped]
  /// uses (for example [Int32List] for int32 and [Uint8List] for bool).
  /// Each list must hold exactly the tensor's byte size ([inputByteSizes]);
  /// the wrong list type or length throws [ArgumentError].
  ///
  /// On the web this follows LiteRT.js 2.6.0 `DType`: float32, int32,
  /// uint8, int8, bool, uint16, int16 and float64 work. int64 and uint64
  /// tensors throw [UnsupportedError], since dart2js has no [Int64List] or
  /// [Uint64List]. float16 tensors throw [UnsupportedError] too: LiteRT.js
  /// holds them as a `Float16Array`, which not every browser has and which
  /// this plugin does not convert to raw bits yet. Concurrent calls are queued with [runAsync].
  Future<List<TypedData>> runTypedAsync(List<TypedData> inputs) async {
    _ensureOpen();
    if (inputs.length != inputCount) {
      throw ArgumentError.value(
        inputs.length,
        'inputs.length',
        'Expected $inputCount input tensors.',
      );
    }
    for (final (kind, details) in [('input', _inputs), ('output', _outputs)]) {
      for (var i = 0; i < details.length; i++) {
        _ensureWebTypedSupported('runTypedAsync', kind, i, details[i]);
      }
    }
    for (var i = 0; i < inputs.length; i++) {
      checkTypedInput(
        _inputs[i].type,
        _inputs[i].byteSize,
        inputs[i],
        'inputs[$i]',
      );
    }

    return _runLock.run(() async {
      _ensureOpen();
      _dispatchInFlight = true;
      try {
        return await _runTypedOnce(inputs);
      } finally {
        _dispatchInFlight = false;
      }
    });
  }

  Future<List<TypedData>> _runTypedOnce(List<TypedData> inputs) async {
    final tensorsJs = <lrt.LiteRtTensorJS>[];
    JSArray<lrt.LiteRtTensorJS> resultJs;
    try {
      for (var i = 0; i < inputs.length; i++) {
        tensorsJs.add(
          lrt.makeTypedInputTensor(
            inputs[i],
            _inputs[i].shape,
            _inputs[i].dtype,
          ),
        );
      }
      final JSAny callArg = tensorsJs.length == 1
          ? tensorsJs[0] as JSAny
          : <JSAny>[for (final t in tensorsJs) t].toJS;
      try {
        resultJs = await _model.run(callArg).toDart;
      } catch (e) {
        throw LiteRtRuntimeError(accelerator: _acceleratorName, cause: e);
      }
    } finally {
      for (final t in tensorsJs) {
        t.delete();
      }
    }

    final resultDart = resultJs.toDart;
    try {
      final outputs = <TypedData>[];
      for (var i = 0; i < resultDart.length; i++) {
        try {
          final type = i < _outputs.length
              ? _outputs[i].type
              : TensorType.float32;
          outputs.add(
            typedDataFromBytes(type, await _readBytes(resultDart[i])),
          );
        } catch (e) {
          if (e is LiteRtRuntimeError) rethrow;
          throw LiteRtRuntimeError(accelerator: _acceleratorName, cause: e);
        }
      }
      return outputs;
    } finally {
      for (final t in resultDart) {
        t.delete();
      }
    }
  }

  /// A copy of [t]'s bytes, through the sync WASM-heap view when there is one
  /// and the async `data()` copy for GPU tensors.
  static Future<Uint8List> _readBytes(lrt.LiteRtTensorJS t) async {
    JSAny? view;
    try {
      view = t.toTypedArray();
    } catch (_) {
      // GPU tensor: fall through to async data().
    }
    return lrt.copyTypedArrayBytes(view ?? await t.dataAsync().toDart);
  }

  void _ensureAllFloat32(String method) {
    for (final (kind, details) in [('input', _inputs), ('output', _outputs)]) {
      for (var i = 0; i < details.length; i++) {
        if (details[i].type == TensorType.float32) continue;
        throw UnsupportedError(
          'CompiledModel.$method supports Float32 tensors only; $kind[$i] is '
          '${details[i].type.name}. Use runTypedAsync for other element '
          'types.',
        );
      }
    }
  }

  static void _ensureWebTypedSupported(
    String method,
    String kind,
    int index,
    _TensorDetails d,
  ) {
    if (typedDataNameFor(d.type) == null) {
      throw UnsupportedError(
        'CompiledModel.$method cannot handle $kind[$index]: LiteRT.js dtype '
        '${d.dtype} holds no fixed-size data.',
      );
    }
    if (d.type == TensorType.int64 || d.type == TensorType.uint64) {
      throw UnsupportedError(
        'CompiledModel.$method does not support ${d.type.name} tensors on the '
        'web ($kind[$index]): dart2js has no 64-bit integer typed lists.',
      );
    }
    if (d.type == TensorType.float16) {
      throw UnsupportedError(
        'CompiledModel.$method does not support float16 tensors on the web '
        '($kind[$index]): LiteRT.js holds them as a Float16Array, which this '
        'plugin does not convert yet.',
      );
    }
  }

  /// Host-memory tensor buffers are native-only; always throws on the web.
  void writeInput(int index, void Function(Float32List input) write) {
    _hostMemoryUnsupported('writeInput');
  }

  /// Host-memory tensor buffers are native-only; always throws on the web.
  void dispatch() {
    _hostMemoryUnsupported('dispatch');
  }

  /// Host-memory tensor buffers are native-only; always throws on the web.
  Future<void> dispatchAsync() async {
    _hostMemoryUnsupported('dispatchAsync');
  }

  /// Host-memory tensor buffers are native-only; always throws on the web.
  R readOutput<R>(int index, R Function(Float32List output) read) {
    _hostMemoryUnsupported('readOutput');
  }

  /// Releases the underlying LiteRT.js model.
  ///
  /// Throws [StateError] while a [runAsync] call is in flight; await pending
  /// futures first.
  void close() {
    if (_closed) return;
    if (_dispatchInFlight) {
      throw StateError(
        'CompiledModel.close() called while an async dispatch is in flight.',
      );
    }
    _closed = true;
    _model.delete();
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('CompiledModel is already closed.');
    }
  }

  Never _hostMemoryUnsupported(String method) {
    _ensureOpen();
    throw StateError(
      'CompiledModel.$method requires '
      'TensorBufferMode.${TensorBufferMode.hostMemory.name}, which is not '
      'supported on the web.',
    );
  }
}

class _TensorDetails {
  _TensorDetails({required this.name, required this.dtype, required this.shape})
    : elementCount = shape.fold(1, (a, b) => a * b),
      type = _typeOfDtype(dtype);

  final String name;
  final String dtype;
  final List<int> shape;
  final int elementCount;
  final TensorType type;

  /// Byte size: the element count times the LiteRT.js `DType` byte width.
  int get byteSize => elementCount * (typedDataElementSizeFor(type) ?? 0);

  /// LiteRT.js 2.6.0 `DType` to [TensorType]; unknown names are
  /// [TensorType.noType].
  static TensorType _typeOfDtype(String dtype) => switch (dtype) {
    'float32' => TensorType.float32,
    'int32' => TensorType.int32,
    'uint8' => TensorType.uint8,
    'int8' => TensorType.int8,
    'bool' => TensorType.boolean,
    'uint16' => TensorType.uint16,
    'int16' => TensorType.int16,
    'float16' => TensorType.float16,
    'int64' => TensorType.int64,
    'uint64' => TensorType.uint64,
    'float64' => TensorType.float64,
    _ => TensorType.noType,
  };

  static _TensorDetails parse(JSObject d) {
    final JSAny? shapeAny = d.getProperty('shape'.toJS);
    final List<int> shape;
    if (shapeAny != null && shapeAny.isA<JSInt32Array>()) {
      shape = (shapeAny as JSInt32Array).toDart.toList(growable: false);
    } else {
      final dyn = shapeAny?.dartify();
      shape = (dyn as List).map((e) => (e as num).toInt()).toList();
    }
    final String dtype =
        ((d.getProperty('dtype'.toJS) as JSString?) ?? 'float32'.toJS).toDart;
    final String name = (d.getProperty('name'.toJS) as JSString?)?.toDart ?? '';
    return _TensorDetails(name: name, dtype: dtype, shape: shape);
  }
}
