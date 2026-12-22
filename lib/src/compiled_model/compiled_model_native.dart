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
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../bindings/android_runtime_shim.dart';
import '../bindings/litert_ffi.dart';
import '../bindings/litert_loader.dart';
import '../tensor_type.dart';
import '../util/async_lock.dart';
import 'compiled_model_types.dart';
import 'litert_status.dart';
import 'typed_tensor_data.dart';
import 'windows_software_gpu.dart';

export 'compiled_model_types.dart';

const int _kLiteRtStatusOk = 0;
// The iOS Core ML NPU bridge returns this when the OS is below iOS 16, the
// first release that defines MLComputeUnitsCPUAndNeuralEngine.
const int _kLiteRtStatusErrorUnsupportedRuntimeVersion = 4000;
const int _kLiteRtHwAcceleratorCpu = 1;
const int _kLiteRtHwAcceleratorGpu = 2;
const int _kLiteRtHwAcceleratorNpu = 4;
const int _kLiteRtTensorBufferLockModeRead = 0;
const int _kLiteRtTensorBufferLockModeWrite = 1;
const int _kLiteRtAnySize = 16;
const int _kLiteRtAnyValueOffset = 8;
const int _kLiteRtEnvOptionSize = 24;
const int _kLiteRtEnvOptionValueOffset = 8;
const int _kHostMemoryAlignment = 64;

/// LiteRT Next CompiledModel inference API.
class CompiledModel {
  CompiledModel._(
    this._rt,
    this._environment,
    this._options,
    this._model,
    this._modelBuffer,
    this._compiledModel,
    this._inputBuffers,
    this._outputBuffers,
    this._inputHostMemory,
    this._outputHostMemory,
    this._hostMemoryAllocations,
    this._inputByteSizes,
    this._outputByteSizes,
    this._tensorBufferMode,
    this._accelerators,
    this._requestedAccelerators,
    this._requestedConfig,
    this._didFallback,
    this._gpuOptionsIdentifier,
    this._cpuOptionsIdentifier,
    this._inputTensorTypes,
    this._outputTensorTypes,
    this._inputShapes,
    this._outputShapes,
  ) : _inputCount = _inputByteSizes.length,
      _outputCount = _outputByteSizes.length;

  final LiteRtBindings _rt;
  final Pointer<Void> _environment;
  final Pointer<Void> _options;
  final Pointer<Void> _model;
  final Pointer<Uint8>? _modelBuffer;
  final Pointer<Void> _compiledModel;
  final Pointer<Pointer<Void>> _inputBuffers;
  final Pointer<Pointer<Void>> _outputBuffers;
  final List<_HostMemoryAllocation?> _inputHostMemory;
  final List<_HostMemoryAllocation?> _outputHostMemory;
  final List<_HostMemoryAllocation> _hostMemoryAllocations;
  final List<int> _inputByteSizes;
  final List<int> _outputByteSizes;
  final TensorBufferMode _tensorBufferMode;
  final Set<Accelerator> _accelerators;
  final Set<Accelerator> _requestedAccelerators;
  final CompiledModelConfig? _requestedConfig;
  final bool _didFallback;
  final Pointer<Utf8>? _gpuOptionsIdentifier;
  final Pointer<Utf8>? _cpuOptionsIdentifier;
  final List<TensorType> _inputTensorTypes;
  final List<TensorType> _outputTensorTypes;
  final List<List<int>> _inputShapes;
  final List<List<int>> _outputShapes;
  final int _inputCount;
  final int _outputCount;

  bool _closed = false;

  // Per-dispatch native out-param, allocated once instead of per call.
  late final Pointer<Pointer<Void>> _lockScratch = calloc<Pointer<Void>>();

  // Async dispatch state: whole runAsync cycles (write, dispatch, read) are
  // serialized because they share this model's native I/O buffers, and the
  // blocking native call runs on a lazily-spawned helper isolate.
  final AsyncLock _runAsyncLock = AsyncLock();
  _AsyncDispatcher? _asyncDispatcher;
  bool _dispatchInFlight = false;

  /// Number of input tensors for the default signature.
  int get inputCount => _inputCount;

  /// Number of output tensors for the default signature.
  int get outputCount => _outputCount;

  /// Byte size of each input tensor's managed buffer, index-aligned with [run].
  List<int> get inputByteSizes => List.unmodifiable(_inputByteSizes);

  /// Byte size of each output tensor's managed buffer, index-aligned with [run]'s result.
  List<int> get outputByteSizes => List.unmodifiable(_outputByteSizes);

  /// Element type of each input tensor, index-aligned with [run].
  ///
  /// The LiteRT `LiteRtElementType` of each input (`LiteRtRankedTensorType
  /// .element_type`, LiteRT 2.4.1 `litert/c/litert_model_types.h`), whose
  /// values are the TensorFlow Lite types [TensorType] mirrors. [run],
  /// [runAsync], [writeInput] and [readOutput] need [TensorType.float32]
  /// tensors; [runTyped] takes every fixed-size type.
  List<TensorType> get inputTensorTypes => _inputTensorTypes;

  /// Element type of each output tensor, index-aligned with [run]'s result.
  /// See [inputTensorTypes].
  List<TensorType> get outputTensorTypes => _outputTensorTypes;

  /// Shape of each input tensor (`LiteRtLayout.dimensions`, after the
  /// compiled model's own layout for it), index-aligned with [run].
  List<List<int>> get inputShapes => _inputShapes;

  /// Shape of each output tensor (`LiteRtLayout.dimensions`), index-aligned
  /// with [run]'s result.
  List<List<int>> get outputShapes => _outputShapes;

  /// Tensor buffer allocation mode used by this model.
  TensorBufferMode get tensorBufferMode => _tensorBufferMode;

  /// Policy configuration used to construct this model.
  ///
  /// This is also populated by the legacy GPU-fallback convenience factories,
  /// which map to [CompiledModelConfig.gpuWithCpuFallback]. Null means the
  /// model was created through a low-level constructor with an exact
  /// `Set<Accelerator>`.
  CompiledModelConfig? get requestedConfig => _requestedConfig;

  /// Accelerators requested before any complete fallback or runtime narrowing.
  Set<Accelerator> get requestedAccelerators =>
      Set.unmodifiable(_requestedAccelerators);

  /// Whether construction fell back from the requested accelerator selection.
  ///
  /// This becomes true when a policy retries the complete model on CPU or when
  /// a mixed NPU request is narrowed because its runtime is unavailable. It
  /// does not report operation-level placement: a successfully constructed
  /// mixed GPU+CPU or NPU+CPU graph can place some operations on CPU while this
  /// remains false. Use [isFullyAccelerated] for whole-graph placement.
  bool get didFallback => _didFallback;

  /// Accelerators this model was compiled with.
  ///
  /// This is the *effective* set, which can be narrower than what was
  /// requested. On Android, a mixed request such as `{npu, cpu}` drops
  /// [Accelerator.npu] when no vendor NPU runtime is installed, because
  /// device-targeted Play delivery intentionally ships none to unsupported
  /// SoCs and the caller already asked for a fallback. Strict `{npu}` throws
  /// instead. Compare this against what you passed to detect that narrowing.
  ///
  /// Compiling successfully is not the same as running on that hardware, so
  /// use [isFullyAccelerated] to find out whether the accelerator actually
  /// took the graph.
  Set<Accelerator> get accelerators => Set.unmodifiable(_accelerators);

  /// Whether the **whole** graph runs on a selected hardware accelerator.
  ///
  /// True is a strong signal that the selected delegates together accepted the
  /// entire model. It does not identify which delegate ran which operations.
  /// In mixed `{npu, cpu}` mode, for example, the vendor NPU delegate and the
  /// CPU delegate can together make this true.
  ///
  /// **False is ambiguous, and deliberately not a fallback detector.** It means
  /// "not everything was accelerated", which covers both partial delegation and
  /// none at all. Measured on macOS arm64, every model in the cat/dog/animal
  /// pipelines reports false under `{gpu, cpu}`, including ones where the GPU
  /// demonstrably did run: these graphs get partially delegated (a handful of
  /// ops to the GPU, the rest to the CPU), which is enough to make this false
  /// while the GPU is genuinely active.
  ///
  /// So do not use this to decide whether acceleration happened. To detect a
  /// silent CPU fallback, compare output against a bare-CPU reference and look
  /// for a *nonzero* deviation, which is what [verifyCompiledModel] does:
  /// bit-identical output means the accelerator contributed nothing.
  ///
  /// Reports false rather than throwing when the runtime cannot answer, so a
  /// diagnostic call never takes down a working model.
  bool get isFullyAccelerated {
    _ensureOpen();
    final out = calloc<Uint8>();
    try {
      final status = _rt.isFullyAccelerated(_compiledModel, out);
      if (status != _kLiteRtStatusOk) return false;
      return out.value != 0;
    } finally {
      calloc.free(out);
    }
  }

  /// Whether the whole graph runs on non-CPU accelerators, with no CPU
  /// execution at all.
  ///
  /// Mirrors C++ `CompiledModel::IsNonCpuFullyAccelerated()` and
  /// `LiteRtCompiledModelIsNonCpuFullyAccelerated` (LiteRT 2.4.1
  /// `litert/c/litert_compiled_model.h`): "Returns true if the model is fully
  /// accelerated on non-CPU accelerators (e.g. 100% delegated on GPU or NPU
  /// with zero CPU execution)." Unlike [isFullyAccelerated], a `{cpu}` or
  /// CPU fallback model is never fully accelerated here.
  ///
  /// Like [isFullyAccelerated] it reports false rather than throwing when
  /// the runtime returns an error. Throws [UnsupportedError] when the loaded
  /// LiteRT runtime predates 2.4.1 (for example the Play services runtime on
  /// Android).
  bool get isNonCpuFullyAccelerated {
    _ensureOpen();
    final fn = _require(
      _rt.isNonCpuFullyAccelerated,
      'isNonCpuFullyAccelerated',
    );
    final out = calloc<Uint8>();
    try {
      if (fn(_compiledModel, out) != _kLiteRtStatusOk) return false;
      return out.value != 0;
    } finally {
      calloc.free(out);
    }
  }

  /// Duration of the last inference in nanoseconds, or -1 when no inference
  /// has run yet or the last one failed.
  ///
  /// Mirrors C++ `CompiledModel::LastInferenceDurationNanoseconds()` and
  /// `LiteRtGetCompiledModelLastInferenceDuration` (LiteRT 2.4.1): "Returns
  /// the duration of the last native inference in nanoseconds. If no
  /// inference has been executed yet, or if the last inference failed,
  /// *duration_nanoseconds will be set to -1." The time is measured inside
  /// the native run, so it excludes the input copies of [run] and the isolate
  /// hop of [runAsync].
  ///
  /// Throws [UnsupportedError] when the loaded LiteRT runtime predates 2.4.1.
  int get lastInferenceDurationNanoseconds {
    _ensureOpen();
    final fn = _require(
      _rt.getCompiledModelLastInferenceDuration,
      'lastInferenceDurationNanoseconds',
    );
    final out = calloc<Int64>();
    try {
      _check(
        'LiteRtGetCompiledModelLastInferenceDuration',
        fn(_compiledModel, out),
      );
      return out.value;
    } finally {
      calloc.free(out);
    }
  }

  /// How many operations of the graph each accelerator took.
  ///
  /// Mirrors C++ `CompiledModel::GetDelegationMetrics()` and
  /// `LiteRtCompiledModelGetDelegationMetrics` with its getters (LiteRT
  /// 2.4.1): "delegation metrics (total node count and per-accelerator
  /// delegated node counts and partition counts) for the compiled model."
  /// The result is a copy, valid after [close].
  ///
  /// Unlike [isFullyAccelerated] this says how much of a partially delegated
  /// graph went where. Throws [UnsupportedError] when the loaded LiteRT
  /// runtime predates 2.4.1.
  DelegationMetrics get delegationMetrics {
    _ensureOpen();
    final rt = _rt;
    final get = _require(rt.getDelegationMetrics, 'delegationMetrics');
    final totalNodes = _require(
      rt.getDelegationMetricsTotalNodeCount,
      'delegationMetrics',
    );
    final count = _require(
      rt.getNumDelegationMetricsAccelerators,
      'delegationMetrics',
    );
    final at = _require(
      rt.getDelegationMetricsAccelerator,
      'delegationMetrics',
    );
    final name = _require(
      rt.getAcceleratorDelegationMetricsName,
      'delegationMetrics',
    );
    final hardware = _require(
      rt.getAcceleratorDelegationMetricsHardwareType,
      'delegationMetrics',
    );
    final delegated = _require(
      rt.getAcceleratorDelegationMetricsDelegatedNodeCount,
      'delegationMetrics',
    );
    final partitions = _require(
      rt.getAcceleratorDelegationMetricsPartitionCount,
      'delegationMetrics',
    );
    final handle = calloc<Pointer<Void>>();
    final intOut = calloc<Int32>();
    final sizeOut = calloc<IntPtr>();
    final nameOut = calloc<Pointer<Utf8>>();
    try {
      _check(
        'LiteRtCompiledModelGetDelegationMetrics',
        get(_compiledModel, handle),
      );
      final metrics = handle.value;
      _check(
        'LiteRtGetDelegationMetricsTotalNodeCount',
        totalNodes(metrics, intOut),
      );
      final totalNodeCount = intOut.value;
      _check(
        'LiteRtGetNumDelegationMetricsAccelerators',
        count(metrics, sizeOut),
      );
      final accelerators = <AcceleratorDelegationMetrics>[];
      for (var i = 0; i < sizeOut.value; i++) {
        _check('LiteRtGetDelegationMetricsAccelerator', at(metrics, i, handle));
        final accelerator = handle.value;
        _check(
          'LiteRtGetAcceleratorDelegationMetricsName',
          name(accelerator, nameOut),
        );
        // CompiledModel owns the string; copy it before returning.
        final acceleratorName = nameOut.value == nullptr
            ? ''
            : nameOut.value.toDartString();
        _check(
          'LiteRtGetAcceleratorDelegationMetricsHardwareType',
          hardware(accelerator, intOut),
        );
        final hardwareType = _acceleratorsFromMask(intOut.value);
        _check(
          'LiteRtGetAcceleratorDelegationMetricsDelegatedNodeCount',
          delegated(accelerator, intOut),
        );
        final delegatedNodeCount = intOut.value;
        _check(
          'LiteRtGetAcceleratorDelegationMetricsPartitionCount',
          partitions(accelerator, intOut),
        );
        accelerators.add(
          AcceleratorDelegationMetrics(
            acceleratorName: acceleratorName,
            hardwareType: hardwareType,
            delegatedNodeCount: delegatedNodeCount,
            partitionCount: intOut.value,
          ),
        );
      }
      return DelegationMetrics(
        totalNodeCount: totalNodeCount,
        accelerators: List.unmodifiable(accelerators),
      );
    } finally {
      calloc.free(handle);
      calloc.free(intOut);
      calloc.free(sizeOut);
      calloc.free(nameOut);
    }
  }

  /// Registers input [index]'s tensor buffer with the NPU right away.
  ///
  /// Mirrors C++ `CompiledModel::RegisterBuffer` and
  /// `LiteRtCompiledModelRegisterTensorBuffer` (LiteRT 2.4.1): "Registers a
  /// tensor buffer with the NPU (Dispatch API) of the compiled model right
  /// away, so that runs reuse the registration whichever tensors the buffer
  /// is bound to. Registrations are counted. Other accelerators ignore them,
  /// and a buffer that the NPU fails to register is registered when it is
  /// bound instead." Here the buffers are the model's own I/O buffers, so
  /// the call moves the NPU registration cost from the first run to now.
  ///
  /// "This function must not be called concurrently with other functions on
  /// the same `compiled_model`": it throws [StateError] while an async
  /// dispatch is in flight. Throws [UnsupportedError] when the loaded LiteRT
  /// runtime predates 2.4.1.
  void registerInputBuffer(int index) =>
      _registration(index, input: true, register: true);

  /// Releases a registration made by [registerInputBuffer].
  ///
  /// Mirrors C++ `CompiledModel::UnregisterBuffer` and
  /// `LiteRtCompiledModelUnregisterTensorBuffer` (LiteRT 2.4.1): "Once the
  /// buffer has been unregistered as many times as it was registered, it is
  /// unregistered from the NPU right away, or once it is no longer bound to
  /// an I/O tensor". Succeeds "even if the buffer is not registered".
  void unregisterInputBuffer(int index) =>
      _registration(index, input: true, register: false);

  /// [registerInputBuffer] for output [index]'s tensor buffer.
  void registerOutputBuffer(int index) =>
      _registration(index, input: false, register: true);

  /// [unregisterInputBuffer] for output [index]'s tensor buffer.
  void unregisterOutputBuffer(int index) =>
      _registration(index, input: false, register: false);

  void _registration(int index, {required bool input, required bool register}) {
    final method =
        '${register ? 'register' : 'unregister'}'
        '${input ? 'Input' : 'Output'}Buffer';
    _ensureOpen();
    _ensureNoAsyncDispatch(method);
    final fn = _require(
      register ? _rt.registerTensorBuffer : _rt.unregisterTensorBuffer,
      method,
    );
    RangeError.checkValidIndex(
      index,
      this,
      'index',
      input ? _inputCount : _outputCount,
    );
    final buffer = input ? _inputBuffers[index] : _outputBuffers[index];
    _check(
      register
          ? 'LiteRtCompiledModelRegisterTensorBuffer'
          : 'LiteRtCompiledModelUnregisterTensorBuffer',
      fn(_compiledModel, buffer),
    );
  }

  /// ABI version of the loaded LiteRT runtime, such as `"2.4.1"`.
  ///
  /// Mirrors `LiteRtGetRuntimeAbiVersion` (LiteRT 2.4.1
  /// `litert/c/litert_environment.h`): "Returns the ABI version of the
  /// LiteRT runtime. This API was added in version 1.3.0." Loads the runtime
  /// if needed. Throws [UnsupportedError] when the runtime does not export
  /// it (for example the Play services runtime on Android).
  static String get runtimeAbiVersion {
    final fn = litert.getRuntimeAbiVersion;
    if (fn == null) {
      throw UnsupportedError(
        'CompiledModel.runtimeAbiVersion needs a LiteRT runtime that exports '
        'LiteRtGetRuntimeAbiVersion; the loaded runtime does not.',
      );
    }
    final out = calloc<Pointer<Utf8>>();
    try {
      _check('LiteRtGetRuntimeAbiVersion', fn(out));
      return out.value == nullptr ? '' : out.value.toDartString();
    } finally {
      calloc.free(out);
    }
  }

  static T _require<T extends Object>(T? fn, String member) {
    if (fn != null) return fn;
    throw UnsupportedError(
      'CompiledModel.$member needs LiteRT 2.4.1 or later; the loaded LiteRT '
      'runtime does not export it.',
    );
  }

  /// Creates a compiled model from a model file.
  ///
  /// [precision] defaults to [Precision.fp32]. Measured across the 29 published
  /// detection models on four GPU architectures, strict-GPU fp32 matched a
  /// plain-CPU reference for every model that compiled, while fp16 matched only
  /// 4 of 18 on Adreno, 5 of 18 on Xclipse, 4 of 18 on Apple Metal, and 1 of 12
  /// on Mali. Google's own LiteRT Python API reproduces those Apple figures
  /// through the same underlying switch, so this is an upstream numerical
  /// property rather than a binding artefact: fp16 carries roughly three
  /// decimal digits of mantissa, and these graphs emit pixel-space coordinates
  /// and landmark positions. Pass [Precision.fp16] explicitly when a specific
  /// model has been validated on the target GPU.
  static CompiledModel fromFile(
    String path, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision precision = Precision.fp32,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) {
    return _fromSource(
      accelerators: accelerators,
      requestedAccelerators: accelerators,
      precision: precision,
      tensorBufferMode: tensorBufferMode,
      createModel: (rt, environment) =>
          _createModelFromFile(rt, environment, path),
    );
  }

  /// Creates a compiled model from a file using an ordered accelerator policy.
  ///
  /// The default [CompiledModelConfig.auto] policy prefers GPU at fp32 and
  /// retries the whole model on CPU if GPU compilation fails. NPU is never
  /// selected by Auto. [onFallback] receives the failed preferred-compilation
  /// error before the CPU retry.
  static CompiledModel fromFileWithConfig(
    String path, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) {
    return _fromConfig(
      config: config,
      onFallback: onFallback,
      compile: (accelerators, didFallback) => _fromSource(
        accelerators: accelerators,
        requestedAccelerators: config.primaryAccelerators,
        requestedConfig: config,
        didFallback: didFallback,
        precision: config.precision,
        tensorBufferMode: config.tensorBufferMode,
        gpuCache: config.gpuCache,
        gpuStorageType: config.gpuStorageType,
        gpuBackend: config.gpuBackend,
        cpuOptions: config.cpuOptions,
        gpuOptions: config.gpuOptions,
        createModel: (rt, environment) =>
            _createModelFromFile(rt, environment, path),
      ),
    );
  }

  /// Creates a compiled model from model bytes.
  ///
  /// The bytes are copied into a native buffer owned by this [CompiledModel] so
  /// the model source remains alive until [close] releases the LiteRT model.
  ///
  /// [precision] defaults to [Precision.fp32]; see [fromFile] for the
  /// measurements behind that choice.
  static CompiledModel fromBuffer(
    Uint8List bytes, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision precision = Precision.fp32,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) {
    return _fromSource(
      accelerators: accelerators,
      requestedAccelerators: accelerators,
      precision: precision,
      tensorBufferMode: tensorBufferMode,
      createModel: (rt, environment) =>
          _createModelFromBuffer(rt, environment, bytes),
    );
  }

  /// Creates a compiled model from bytes using an ordered accelerator policy.
  ///
  /// The default [CompiledModelConfig.auto] policy prefers GPU at fp32 and
  /// retries the whole model on CPU if GPU compilation fails. NPU is never
  /// selected by Auto. [onFallback] receives the failed preferred-compilation
  /// error before the CPU retry.
  static CompiledModel fromBufferWithConfig(
    Uint8List bytes, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) {
    _validateModelBytes(bytes);
    return _fromBufferUsingConfig(
      bytes,
      config: config,
      onFallback: onFallback,
    );
  }

  static CompiledModel _fromBufferUsingConfig(
    Uint8List bytes, {
    required CompiledModelConfig config,
    required void Function(Object error)? onFallback,
  }) {
    return _fromConfig(
      config: config,
      onFallback: onFallback,
      compile: (accelerators, didFallback) => _fromSource(
        accelerators: accelerators,
        requestedAccelerators: config.primaryAccelerators,
        requestedConfig: config,
        didFallback: didFallback,
        precision: config.precision,
        tensorBufferMode: config.tensorBufferMode,
        gpuCache: config.gpuCache,
        gpuStorageType: config.gpuStorageType,
        gpuBackend: config.gpuBackend,
        cpuOptions: config.cpuOptions,
        gpuOptions: config.gpuOptions,
        createModel: (rt, environment) =>
            _createModelFromBuffer(rt, environment, bytes),
      ),
    );
  }

  /// Creates a compiled model from model bytes without requiring synchronous
  /// compilation.
  ///
  /// Portable alternative to [fromBuffer]: on the web, LiteRT.js compilation
  /// is Promise-based and only this variant is available, so code that must
  /// also run on the web should prefer it. On native platforms compilation
  /// still runs synchronously inside this call.
  ///
  /// A null [precision] (the default) means [Precision.fp32] on native
  /// platforms. On the web it leaves the choice to LiteRT.js.
  static Future<CompiledModel> fromBufferAsync(
    Uint8List bytes, {
    Set<Accelerator> accelerators = const {Accelerator.cpu},
    Precision? precision,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
  }) async {
    return fromBuffer(
      bytes,
      accelerators: accelerators,
      precision: precision ?? Precision.fp32,
      tensorBufferMode: tensorBufferMode,
    );
  }

  /// Creates a policy-configured model without requiring synchronous
  /// compilation.
  ///
  /// On native platforms compilation still completes synchronously inside this
  /// call. This method has the same API on the web, where compilation is
  /// Promise-based.
  static Future<CompiledModel> fromBufferWithConfigAsync(
    Uint8List bytes, {
    CompiledModelConfig config = const CompiledModelConfig.auto(),
    void Function(Object error)? onFallback,
  }) async {
    return fromBufferWithConfig(bytes, config: config, onFallback: onFallback);
  }

  /// Creates a compiled model from [bytes], preferring GPU with a CPU fallback.
  ///
  /// Requests `{gpu, cpu}` at [precision] (null, the default, means
  /// [Precision.fp32] on native platforms, since
  /// pixel-space landmark/box coordinates lose accuracy in fp16 and weak desktop
  /// GPU drivers have produced wrong fp16 results); if GPU compilation throws
  /// (unsupported op, no GPU, driver bug) it retries CPU-only so callers always
  /// get a working model. Pass [forceCpu] to skip the GPU attempt entirely (e.g.
  /// for a detector whose detection counts are sensitive to GPU floating-point
  /// variance).
  ///
  /// [precision] applies to every path, including the [forceCpu] shortcut and
  /// the CPU retry, so a model never silently drops to a precision the caller
  /// did not ask for. A null [precision] stays unset in [requestedConfig]
  /// (see [CompiledModelConfig.requestedPrecision]); the web async variant
  /// leaves an unset precision to LiteRT.js.
  ///
  /// [onFallback] is invoked with the GPU error when the CPU retry happens, so
  /// callers can log it; the library itself stays free of a logging dependency.
  /// Use [accelerators] (via [fromBuffer]) directly if you need a custom set.
  static CompiledModel fromBufferWithGpuFallback(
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
    // Route through the policy executor without the new factory's eager input
    // validation so this legacy method retains its original callback behavior
    // for malformed bytes.
    return _fromBufferUsingConfig(
      bytes,
      config: config,
      onFallback: onFallback,
    );
  }

  /// Creates a compiled model from [bytes], preferring GPU with a CPU
  /// fallback, without requiring synchronous compilation.
  ///
  /// Portable alternative to [fromBufferWithGpuFallback]: on the web only
  /// this variant is available. On native platforms compilation still runs
  /// synchronously inside this call.
  static Future<CompiledModel> fromBufferWithGpuFallbackAsync(
    Uint8List bytes, {
    bool forceCpu = false,
    Precision? precision,
    TensorBufferMode tensorBufferMode = TensorBufferMode.managed,
    void Function(Object error)? onFallback,
  }) async {
    return fromBufferWithGpuFallback(
      bytes,
      forceCpu: forceCpu,
      precision: precision,
      tensorBufferMode: tensorBufferMode,
      onFallback: onFallback,
    );
  }

  static CompiledModel _fromConfig({
    required CompiledModelConfig config,
    required void Function(Object error)? onFallback,
    required CompiledModel Function(
      Set<Accelerator> accelerators,
      bool didFallback,
    )
    compile,
  }) {
    final primary = config.primaryAccelerators;
    if (primary.contains(Accelerator.gpu)) {
      // Invalid GPU settings are a caller bug, not a GPU failure: throw
      // before the CPU fallback could hide them.
      checkGpuBackendSupported(
        config.gpuBackend,
        isAndroid: Platform.isAndroid,
      );
      final gpuCache = config.gpuCache;
      if (gpuCache != null) prepareGpuCompilationCache(gpuCache);
      final gpuOptions = config.gpuOptions;
      if (gpuOptions != null) {
        buildGpuOptionsPayload(
          precision: config.precision,
          options: gpuOptions,
        );
      }
    }
    // CPU options also apply to the CPU fallback, so check them whatever the
    // primary set.
    final cpuOptions = config.cpuOptions;
    if (cpuOptions != null) buildCpuOptionsPayload(cpuOptions);
    final fallback = config.fallbackAccelerators;
    if (fallback != null &&
        primary.contains(Accelerator.gpu) &&
        windowsHasOnlySoftwareGpu) {
      onFallback?.call(StateError('This PC has no GPU, only a software one.'));
      return compile(fallback, true);
    }
    try {
      return compile(primary, false);
    } catch (error) {
      if (fallback == null) rethrow;
      onFallback?.call(error);
      return compile(fallback, true);
    }
  }

  /// Process-wide (per-isolate) shared LiteRT environments.
  ///
  /// Creating a LiteRT environment spins up the full GPU/WebGPU stack (adapter
  /// enumeration, device + context creation, kernel cache), a cost of hundreds
  /// of milliseconds. Previously every [CompiledModel] created its own, so an
  /// app loading N models paid that cost N times. LiteRT environments are
  /// designed to be shared across many compiled models, so we create them
  /// lazily per isolate and reuse them. The normal environment uses LiteRT's
  /// default registrations; the Android OpenGL environment keeps OpenGL ES
  /// separate from OpenCL on Android (see
  /// [usesDedicatedAndroidOpenGlEnvironment]); the Android NPU environment
  /// supplies the vendor compiler/dispatch paths; and the Apple NPU environment
  /// has deterministic Core ML-before-XNNPACK ordering. They live for the
  /// isolate's lifetime: [_EnvironmentUse] destroys them when it ends.
  static Pointer<Void>? _sharedEnvironment;
  static Pointer<Void>? _sharedAndroidOpenGlEnvironment;
  static Pointer<Void>? _sharedAndroidNpuEnvironment;
  static Pointer<Void>? _sharedAppleNpuEnvironment;
  static bool _appleCoreMlNpuRegistered = false;
  static bool _appleCoreMlNpuUnsupported = false;

  /// Resolves the environment plus the accelerator set it can honour.
  ///
  /// The returned set can be narrower than the request. Core ML NPU
  /// registration is only detectable by attempting it, so unlike Android's
  /// missing-runtime check this cannot be decided in [_effectiveAccelerators]
  /// before an environment exists.
  static ({Pointer<Void> environment, Set<Accelerator> accelerators})
  _sharedEnvironmentOf(
    LiteRtBindings rt, {
    required Set<Accelerator> accelerators,
    GpuBackend gpuBackend = GpuBackend.auto,
  }) {
    final requestsNpu = accelerators.contains(Accelerator.npu);
    if (Platform.isAndroid && requestsNpu) {
      if (usesPlayServicesRuntime) {
        throw playServicesUnsupported(
          'Accelerator.npu',
          'Use Accelerator.gpu or Accelerator.cpu, or the default bundled '
              'runtime with a packaged vendor NPU module.',
        );
      }
      final nativeLibraryDir = androidNativeLibraryDir;
      if (nativeLibraryDir == null) {
        throw UnsupportedError(
          'Android NPU libraries are not available as extracted files. '
          'Package the matching LiteRT vendor runtime, restrict the app to '
          'arm64-v8a/API 31 or newer, and set '
          'android.packaging.jniLibs.useLegacyPackaging = true.',
        );
      }
      if (!_containsAndroidNpuDispatchLibrary(nativeLibraryDir)) {
        throw UnsupportedError(
          'No LiteRT NPU dispatch library was found in '
          '$nativeLibraryDir. Package exactly one device-compatible '
          'libLiteRtDispatch_*.so runtime module before requesting '
          'Accelerator.npu.',
        );
      }
      return (
        environment: _sharedAndroidNpuEnvironment ??= _createEnvironment(
          rt,
          compilerPluginLibraryDir: nativeLibraryDir,
          dispatchLibraryDir: nativeLibraryDir,
          compilerCacheDir: _androidNpuCompilerCacheDir(),
        ),
        accelerators: accelerators,
      );
    }

    final isAppleNpu = (Platform.isIOS || Platform.isMacOS) && requestsNpu;
    if (!isAppleNpu) {
      if (usesDedicatedAndroidOpenGlEnvironment(
        accelerators: accelerators,
        gpuBackend: gpuBackend,
        isAndroid: Platform.isAndroid,
      )) {
        return (
          environment: _sharedAndroidOpenGlEnvironment ??= _createEnvironment(
            rt,
          ),
          accelerators: accelerators,
        );
      }
      return (
        environment: _sharedEnvironment ??= _createEnvironment(rt),
        accelerators: accelerators,
      );
    }
    if (accelerators.contains(Accelerator.gpu)) {
      throw UnsupportedError(
        'On Apple platforms, Accelerator.npu cannot be combined with '
        'Accelerator.gpu. '
        'Use {Accelerator.npu} for strict Neural Engine placement or '
        '{Accelerator.npu, Accelerator.cpu} to allow CPU fallback.',
      );
    }

    // LiteRT applies delegates in registration order. Its default environment
    // auto-registers XNNPACK before an accelerator added after creation, so a
    // mixed {npu, cpu} request would let XNNPACK consume the graph before
    // Core ML sees it. This dedicated environment disables auto-registration,
    // registers Core ML first, then registers XNNPACK as the CPU fallback.
    // A build whose Core ML framework lacks the NPU entry points cannot
    // register the accelerator at all. Strict {npu} must still fail loudly,
    // but {npu, cpu} already asked for a fallback, so honour it rather than
    // failing compilation outright. This mirrors the Android missing-runtime
    // behaviour, which was previously Android-only.
    if (_appleCoreMlNpuUnsupported && accelerators.length > 1) {
      return (
        environment: _sharedEnvironment ??= _createEnvironment(rt),
        accelerators: Set<Accelerator>.of(accelerators)
          ..remove(Accelerator.npu),
      );
    }

    final environment = _sharedAppleNpuEnvironment ??= _createEnvironment(
      rt,
      autoRegisterAccelerators: 0,
    );
    if (!_appleCoreMlNpuRegistered) {
      final status = registerAppleCoreMlNpuAccelerator(environment);
      if (status != _kLiteRtStatusOk) {
        _appleCoreMlNpuUnsupported = true;
        // Strict placement has no fallback to fall back to.
        if (accelerators.length == 1) {
          if (status == _kLiteRtStatusErrorUnsupportedRuntimeVersion) {
            throw UnsupportedError(
              'Accelerator.npu on iOS needs iOS 16.0 or newer: the Core ML '
              'NPU path uses MLComputeUnitsCPUAndNeuralEngine, which Apple '
              'added in iOS 16. Request {Accelerator.npu, Accelerator.cpu} '
              'to fall back to CPU on older devices, or use Accelerator.gpu '
              'or Accelerator.cpu.',
            );
          }
          _check('FlutterLiteRtRegisterCoreMlNpuAccelerator', status);
        }
        // This environment disabled auto-registration so Core ML could go
        // first, so it carries no CPU delegate and cannot serve the degraded
        // request. The default environment can.
        return (
          environment: _sharedEnvironment ??= _createEnvironment(rt),
          accelerators: Set<Accelerator>.of(accelerators)
            ..remove(Accelerator.npu),
        );
      }
      _appleCoreMlNpuRegistered = true;
    }
    return (environment: environment, accelerators: accelerators);
  }

  static CompiledModel _fromSource({
    required Set<Accelerator> accelerators,
    required Set<Accelerator> requestedAccelerators,
    required Precision precision,
    required TensorBufferMode tensorBufferMode,
    CompiledModelConfig? requestedConfig,
    GpuCompilationCache? gpuCache,
    GpuStorageType gpuStorageType = GpuStorageType.auto,
    GpuBackend gpuBackend = GpuBackend.auto,
    CpuOptions? cpuOptions,
    GpuOptions? gpuOptions,
    bool didFallback = false,
    required _ModelSource Function(LiteRtBindings rt, Pointer<Void> environment)
    createModel,
  }) {
    _checkStructLayouts();
    // Android can decide this up front from the packaged runtime. Apple cannot,
    // so the environment may narrow it further and the mask has to follow.
    var effectiveAccelerators = _effectiveAccelerators(accelerators);
    var acceleratorMask = _acceleratorMask(effectiveAccelerators);

    final rt = litert;
    Pointer<Void> environment = nullptr;
    Pointer<Void> options = nullptr;
    Pointer<Void> model = nullptr;
    Pointer<Uint8>? modelBuffer;
    Pointer<Void> compiledModel = nullptr;
    Pointer<Pointer<Void>>? inputBuffers;
    Pointer<Pointer<Void>>? outputBuffers;
    Pointer<Utf8>? gpuOptionsIdentifier;
    Pointer<Utf8>? cpuOptionsIdentifier;
    var createdInputBuffers = 0;
    var createdOutputBuffers = 0;
    final inputHostMemory = <_HostMemoryAllocation?>[];
    final outputHostMemory = <_HostMemoryAllocation?>[];
    final hostMemoryAllocations = <_HostMemoryAllocation>[];

    try {
      final resolved = _sharedEnvironmentOf(
        rt,
        accelerators: effectiveAccelerators,
        gpuBackend: gpuBackend,
      );
      environment = resolved.environment;
      _EnvironmentUse.retain(rt, environment);
      if (resolved.accelerators.length != effectiveAccelerators.length) {
        effectiveAccelerators = resolved.accelerators;
        acceleratorMask = _acceleratorMask(effectiveAccelerators);
      }
      options = _createOptions(rt, acceleratorMask);
      if (effectiveAccelerators.contains(Accelerator.gpu)) {
        gpuOptionsIdentifier = _addGpuOptions(
          rt,
          options,
          precision: precision,
          cache: gpuCache,
          storageType: gpuStorageType,
          backend: gpuBackend,
          options: gpuOptions,
        );
      }
      if (cpuOptions != null) {
        // Like Kotlin, CPU options are sent whatever the accelerator set: the
        // CPU accelerator also runs the ops a GPU or NPU leaves behind.
        cpuOptionsIdentifier = _addCpuOptions(rt, options, cpuOptions);
      }
      final source = createModel(rt, environment);
      model = source.model;
      modelBuffer = source.modelBuffer;
      compiledModel = _createCompiledModel(rt, environment, model, options);
      if ((Platform.isIOS || Platform.isMacOS) &&
          effectiveAccelerators.contains(Accelerator.npu)) {
        final delegatedNodeCount = appleCoreMlNpuLastDelegatedNodeCount();
        if (delegatedNodeCount < 0) {
          throw StateError(
            'The Apple Core ML NPU delegate did not provide delegation '
            'diagnostics.',
          );
        }
        if (delegatedNodeCount == 0) {
          throw StateError(
            'The Apple Core ML NPU accelerator delegated zero model nodes. '
            'The CPU-only result was rejected instead of silently falling '
            'back; retry without Accelerator.npu.',
          );
        }
      }

      final signature = _getModelSignature(rt, model);
      final inputCount = _getSignatureInputCount(rt, signature);
      final outputCount = _getSignatureOutputCount(rt, signature);

      inputBuffers = calloc<Pointer<Void>>(inputCount);
      final inputByteSizes = <int>[];
      final inputInfos = <_TensorInfo>[];
      for (var i = 0; i < inputCount; i++) {
        final buffer = _createInputBuffer(
          rt,
          environment,
          compiledModel,
          signature,
          i,
          inputByteSizes,
          inputInfos,
          tensorBufferMode,
          inputHostMemory,
          hostMemoryAllocations,
        );
        inputBuffers[i] = buffer;
        createdInputBuffers++;
      }

      outputBuffers = calloc<Pointer<Void>>(outputCount);
      final outputByteSizes = <int>[];
      final outputInfos = <_TensorInfo>[];
      final outputLayouts = calloc<Uint8>(
        outputCount * kLiteRtLayoutByteSize,
      ).cast<LiteRtLayout>();
      try {
        _check(
          'LiteRtGetCompiledModelOutputTensorLayouts',
          rt.getCompiledModelOutputTensorLayouts(
            compiledModel,
            0,
            outputCount,
            outputLayouts,
            1,
          ),
        );
        for (var i = 0; i < outputCount; i++) {
          final buffer = _createOutputBuffer(
            rt,
            environment,
            compiledModel,
            signature,
            i,
            (outputLayouts.cast<Uint8>() + i * kLiteRtLayoutByteSize)
                .cast<LiteRtLayout>(),
            outputByteSizes,
            outputInfos,
            tensorBufferMode,
            outputHostMemory,
            hostMemoryAllocations,
          );
          outputBuffers[i] = buffer;
          createdOutputBuffers++;
        }
      } finally {
        calloc.free(outputLayouts);
      }

      return CompiledModel._(
        rt,
        environment,
        options,
        model,
        modelBuffer,
        compiledModel,
        inputBuffers,
        outputBuffers,
        inputHostMemory,
        outputHostMemory,
        hostMemoryAllocations,
        inputByteSizes,
        outputByteSizes,
        tensorBufferMode,
        Set.of(effectiveAccelerators),
        Set.of(requestedAccelerators),
        requestedConfig,
        didFallback ||
            !_sameAcceleratorSet(requestedAccelerators, effectiveAccelerators),
        gpuOptionsIdentifier,
        cpuOptionsIdentifier,
        List.unmodifiable(inputInfos.map((info) => info.type)),
        List.unmodifiable(outputInfos.map((info) => info.type)),
        List.unmodifiable(inputInfos.map((info) => info.shape)),
        List.unmodifiable(outputInfos.map((info) => info.shape)),
      );
    } catch (_) {
      _releaseNative(
        rt,
        inputBuffers: inputBuffers,
        inputCount: createdInputBuffers,
        outputBuffers: outputBuffers,
        outputCount: createdOutputBuffers,
        compiledModel: compiledModel,
        model: model,
        modelBuffer: modelBuffer,
        options: options,
        environment: environment,
        gpuOptionsIdentifier: gpuOptionsIdentifier,
        cpuOptionsIdentifier: cpuOptionsIdentifier,
        hostMemoryAllocations: hostMemoryAllocations,
      );
      rethrow;
    }
  }

  /// Runs inference with Float32 input tensors and returns Float32 outputs.
  ///
  /// Throws [StateError] while an async dispatch is in flight: the helper
  /// isolate is running the model against the same native I/O buffers.
  List<Float32List> run(List<Float32List> inputs) {
    _ensureOpen();
    _ensureAllFloat32('run');
    _ensureNoAsyncDispatch('run');
    if (inputs.length != _inputCount) {
      throw ArgumentError.value(
        inputs.length,
        'inputs.length',
        'Expected $_inputCount input tensors.',
      );
    }

    for (var i = 0; i < _inputCount; i++) {
      _writeInput(i, inputs[i]);
    }

    _dispatch();

    return List<Float32List>.generate(_outputCount, _readOutput);
  }

  void _dispatch() {
    _ensureOpen();
    _check(
      'LiteRtRunCompiledModel',
      _rt.runCompiledModel(
        _compiledModel,
        0,
        _inputCount,
        _inputBuffers,
        _outputCount,
        _outputBuffers,
      ),
    );
  }

  /// Runs inference without blocking the calling isolate.
  ///
  /// The blocking native call executes on a lazily-spawned, per-model helper
  /// isolate, so the calling isolate's event loop keeps servicing timers,
  /// microtasks, and UI work while the model runs. Concurrent calls are
  /// serialized in FIFO order because they share this model's native I/O
  /// buffers. Each call pays an isolate message round trip on top of the
  /// inference itself; prefer [run] when blocking is acceptable and the
  /// model is very fast, or when you are already calling from a background
  /// isolate you own (there the helper isolate only adds a hop).
  ///
  /// [inputs] are copied into the model's buffers when this call's turn in
  /// the queue arrives, not at call time; do not mutate them until the
  /// returned future completes.
  ///
  /// The helper isolate runs the model on a different thread than the one
  /// that compiled it. CPU and Apple Metal accelerators are safe; runAsync
  /// with thread-affine mobile GPU stacks (some Android GL/CL drivers) is
  /// unvalidated, prefer [run] there until it is.
  Future<List<Float32List>> runAsync(List<Float32List> inputs) async {
    _ensureOpen();
    _ensureAllFloat32('runAsync');
    if (inputs.length != _inputCount) {
      throw ArgumentError.value(
        inputs.length,
        'inputs.length',
        'Expected $_inputCount input tensors.',
      );
    }

    return _runAsyncLock.run(() async {
      _ensureOpen();
      // A bare dispatchAsync does not go through this lock; refuse to write
      // over the buffers it is still running against.
      _ensureNoAsyncDispatch('runAsync');
      for (var i = 0; i < _inputCount; i++) {
        _writeInput(i, inputs[i]);
      }

      await _dispatchAsync();

      return List<Float32List>.generate(_outputCount, _readOutput);
    });
  }

  /// Runs inference with inputs and outputs of any fixed-size element type.
  ///
  /// Each input is the typed list for its [inputTensorTypes] entry, and each
  /// output comes back the same way, as a new copy:
  ///
  /// | Element type | Dart list |
  /// | --- | --- |
  /// | float32 | [Float32List] |
  /// | float64 | [Float64List] |
  /// | int8 | [Int8List] |
  /// | uint8, bool (0 or 1) | [Uint8List] |
  /// | int16 | [Int16List] |
  /// | uint16 | [Uint16List] |
  /// | float16, bfloat16 | [Uint16List] of the raw bits |
  /// | int32 | [Int32List] |
  /// | uint32 | [Uint32List] |
  /// | int64 | [Int64List] |
  /// | uint64 | [Uint64List] |
  /// | complex64 | [Float32List], real and imaginary parts interleaved |
  /// | complex128 | [Float64List], interleaved the same way |
  /// | int4, uint4, int2, float8e4m3fn, float8e5m2 | [Uint8List] of the packed bytes |
  ///
  /// This mirrors LiteRT's typed `TensorBuffer` reads and writes (C++
  /// `TensorBuffer::Write<T>` / `Read<T>`, Kotlin `TensorBuffer.writeFloat`,
  /// `writeInt`, `writeInt8`, `writeInt16`, `writeLong`, `writeBoolean` and
  /// their `read` forms, LiteRT 2.4.1): the bytes are copied as they are,
  /// with no conversion. Each list must hold exactly the tensor's byte size
  /// ([inputByteSizes]); the wrong list type or length throws
  /// [ArgumentError]. A model with only float32 tensors can use [run] too.
  ///
  /// Throws [StateError] while an async dispatch is in flight.
  List<TypedData> runTyped(List<TypedData> inputs) {
    _ensureOpen();
    _ensureNoAsyncDispatch('runTyped');
    _checkTypedInputs(inputs);
    for (var i = 0; i < _inputCount; i++) {
      _writeInputBytes(i, typedDataBytes(inputs[i]));
    }
    _dispatch();
    return List<TypedData>.generate(_outputCount, _readOutputTyped);
  }

  /// [runTyped] without blocking the calling isolate, queued like [runAsync].
  ///
  /// [inputs] are copied into the model's buffers when this call's turn in
  /// the queue arrives; do not mutate them until the returned future
  /// completes.
  Future<List<TypedData>> runTypedAsync(List<TypedData> inputs) async {
    _ensureOpen();
    _checkTypedInputs(inputs);
    return _runAsyncLock.run(() async {
      _ensureOpen();
      _ensureNoAsyncDispatch('runTypedAsync');
      for (var i = 0; i < _inputCount; i++) {
        _writeInputBytes(i, typedDataBytes(inputs[i]));
      }
      await _dispatchAsync();
      return List<TypedData>.generate(_outputCount, _readOutputTyped);
    });
  }

  void _checkTypedInputs(List<TypedData> inputs) {
    if (inputs.length != _inputCount) {
      throw ArgumentError.value(
        inputs.length,
        'inputs.length',
        'Expected $_inputCount input tensors.',
      );
    }
    for (var i = 0; i < _inputCount; i++) {
      checkTypedInput(
        _inputTensorTypes[i],
        _inputByteSizes[i],
        inputs[i],
        'inputs[$i]',
      );
    }
  }

  void _writeInputBytes(int index, Uint8List input) {
    final hostMemory = _inputHostMemory[index];
    if (hostMemory != null) {
      hostMemory.asBytes(_inputByteSizes[index]).setAll(0, input);
      return;
    }
    _withLockedBytes(
      _inputBuffers[index],
      _inputByteSizes[index],
      _kLiteRtTensorBufferLockModeWrite,
      'input',
      index,
      (bytes) => bytes.setAll(0, input),
    );
  }

  TypedData _readOutputTyped(int index) {
    final type = _outputTensorTypes[index];
    final hostMemory = _outputHostMemory[index];
    if (hostMemory != null) {
      return typedDataFromBytes(
        type,
        hostMemory.asBytes(_outputByteSizes[index]),
      );
    }
    return _withLockedBytes(
      _outputBuffers[index],
      _outputByteSizes[index],
      _kLiteRtTensorBufferLockModeRead,
      'output',
      index,
      (bytes) => typedDataFromBytes(type, bytes),
    );
  }

  /// Writes input [index] directly into this model's host-memory tensor buffer.
  ///
  /// This is available only when [tensorBufferMode] is
  /// [TensorBufferMode.hostMemory]. [write] receives a [Float32List] view backed
  /// by the model-owned 64-byte-aligned host memory passed to
  /// `LiteRtCreateTensorBufferFromHostMemory`.
  ///
  /// Throws [StateError] while an async dispatch is in flight; the
  /// [dispatchAsync] future completes only after the run finishes, so
  /// sequential awaited `writeInput` → `dispatchAsync` → `readOutput`
  /// usage is safe.
  void writeInput(int index, void Function(Float32List input) write) {
    _ensureOpen();
    _ensureNoAsyncDispatch('writeInput');
    _ensureHostMemoryMode('writeInput');
    RangeError.checkValidIndex(index, this, 'index', _inputCount);
    _ensureFloat32('writeInput', 'input', index, _inputTensorTypes[index]);
    final hostMemory = _inputHostMemory[index]!;
    write(hostMemory.asFloat32List(_inputByteSizes[index]));
  }

  /// Runs inference using inputs previously written with [writeInput].
  ///
  /// This is available only when [tensorBufferMode] is
  /// [TensorBufferMode.hostMemory].
  void dispatch() {
    _ensureOpen();
    _ensureNoAsyncDispatch('dispatch');
    _ensureHostMemoryMode('dispatch');
    _dispatch();
  }

  /// Runs inference asynchronously using inputs previously written with
  /// [writeInput].
  ///
  /// This is available only when [tensorBufferMode] is
  /// [TensorBufferMode.hostMemory]. The blocking native call runs on a
  /// helper isolate and the returned future completes after it finishes, so
  /// the calling isolate stays responsive meanwhile. Do not overlap calls:
  /// a dispatch while another is in flight throws [StateError].
  Future<void> dispatchAsync() async {
    _ensureOpen();
    _ensureHostMemoryMode('dispatchAsync');
    await _dispatchAsync();
  }

  /// Reads output [index] directly from this model's host-memory tensor buffer.
  ///
  /// This is available only when [tensorBufferMode] is
  /// [TensorBufferMode.hostMemory]. [read] receives a [Float32List] view backed
  /// by the model-owned host memory; use the callback to avoid allocating output
  /// copies in hot paths.
  R readOutput<R>(int index, R Function(Float32List output) read) {
    _ensureOpen();
    _ensureNoAsyncDispatch('readOutput');
    _ensureHostMemoryMode('readOutput');
    RangeError.checkValidIndex(index, this, 'index', _outputCount);
    _ensureFloat32('readOutput', 'output', index, _outputTensorTypes[index]);
    final hostMemory = _outputHostMemory[index]!;
    return read(hostMemory.asFloat32List(_outputByteSizes[index]));
  }

  Future<void> _dispatchAsync() async {
    _ensureOpen();
    if (_dispatchInFlight) {
      throw StateError(
        'CompiledModel dispatch already in flight; await the previous '
        'runAsync/dispatchAsync call first.',
      );
    }
    _dispatchInFlight = true;
    try {
      final dispatcher = _asyncDispatcher ??= await _AsyncDispatcher.spawn();
      final error = await dispatcher.dispatch(
        compiledModelAddress: _compiledModel.address,
        inputCount: _inputCount,
        inputBuffersAddress: _inputBuffers.address,
        outputCount: _outputCount,
        outputBuffersAddress: _outputBuffers.address,
      );
      if (error != null) {
        throw StateError(error);
      }
    } finally {
      _dispatchInFlight = false;
    }
  }

  R _withLockedFloats<R>(
    Pointer<Void> buffer,
    int byteSize,
    int lockMode,
    String kind,
    int index,
    R Function(Float32List) fn,
  ) => _withLockedBytes(
    buffer,
    byteSize,
    lockMode,
    kind,
    index,
    (bytes) => fn(
      Float32List.view(
        bytes.buffer,
        bytes.offsetInBytes,
        byteSize ~/ sizeOf<Float>(),
      ),
    ),
  );

  R _withLockedBytes<R>(
    Pointer<Void> buffer,
    int byteSize,
    int lockMode,
    String kind,
    int index,
    R Function(Uint8List) fn,
  ) {
    final hostAddress = _lockScratch..value = nullptr;
    var locked = false;
    try {
      final lockStatus = _rt.lockTensorBuffer(buffer, hostAddress, lockMode);
      if (lockStatus != _kLiteRtStatusOk) {
        // A bare status code is not diagnosable: this failure has been seen
        // intermittently on Windows for a large output buffer, and the code
        // alone says nothing about which buffer, how big, or under which
        // accelerator. Build the context only on the failure path so the
        // happy path stays allocation-free.
        throw StateError(
          'LiteRtLockTensorBuffer $kind[$index] failed with '
          'LiteRtStatus=${describeLiteRtStatus(lockStatus)} '
          '(byteSize=$byteSize, lockMode=$lockMode, '
          'tensorBufferMode=${_tensorBufferMode.name}, '
          'accelerators={${_accelerators.map((a) => a.name).join(', ')}}).',
        );
      }
      locked = true;
      return fn(hostAddress.value.cast<Uint8>().asTypedList(byteSize));
    } finally {
      if (locked) {
        _checkAt(
          _rt.unlockTensorBuffer(buffer),
          'LiteRtUnlockTensorBuffer',
          kind,
          index,
        );
      }
    }
  }

  /// Releases native CompiledModel resources.
  ///
  /// Throws [StateError] when an async dispatch is still in flight: the
  /// helper isolate would be running the model against buffers this method
  /// frees. Await pending [runAsync]/[dispatchAsync] futures first.
  void close() {
    if (_closed) return;
    if (_dispatchInFlight) {
      throw StateError(
        'CompiledModel.close() called while an async dispatch is in flight.',
      );
    }
    _asyncDispatcher?.shutdown();
    _asyncDispatcher = null;
    calloc.free(_lockScratch);
    _releaseNative(
      _rt,
      inputBuffers: _inputBuffers,
      inputCount: _inputCount,
      outputBuffers: _outputBuffers,
      outputCount: _outputCount,
      compiledModel: _compiledModel,
      model: _model,
      modelBuffer: _modelBuffer,
      options: _options,
      environment: _environment,
      gpuOptionsIdentifier: _gpuOptionsIdentifier,
      cpuOptionsIdentifier: _cpuOptionsIdentifier,
      hostMemoryAllocations: _hostMemoryAllocations,
    );
    _closed = true;
  }

  void _writeInput(int index, Float32List input) {
    final expectedFloats = _inputByteSizes[index] ~/ sizeOf<Float>();
    if (input.length != expectedFloats) {
      throw ArgumentError.value(
        input.length,
        'inputs[$index].length',
        'Expected $expectedFloats float32 values.',
      );
    }

    final hostMemory = _inputHostMemory[index];
    if (hostMemory != null) {
      hostMemory.asFloat32List(_inputByteSizes[index]).setAll(0, input);
      return;
    }

    _withLockedFloats(
      _inputBuffers[index],
      _inputByteSizes[index],
      _kLiteRtTensorBufferLockModeWrite,
      'input',
      index,
      (floats) => floats.setAll(0, input),
    );
  }

  Float32List _readOutput(int index) {
    final hostMemory = _outputHostMemory[index];
    if (hostMemory != null) {
      return Float32List.fromList(
        hostMemory.asFloat32List(_outputByteSizes[index]),
      );
    }

    return _withLockedFloats(
      _outputBuffers[index],
      _outputByteSizes[index],
      _kLiteRtTensorBufferLockModeRead,
      'output',
      index,
      Float32List.fromList,
    );
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('CompiledModel is already closed.');
    }
  }

  void _ensureNoAsyncDispatch(String method) {
    if (_dispatchInFlight) {
      throw StateError(
        'CompiledModel.$method called while an async dispatch is in flight; '
        'await the pending runAsync/dispatchAsync future first.',
      );
    }
  }

  void _ensureAllFloat32(String method) {
    for (var i = 0; i < _inputCount; i++) {
      _ensureFloat32(method, 'input', i, _inputTensorTypes[i]);
    }
    for (var i = 0; i < _outputCount; i++) {
      _ensureFloat32(method, 'output', i, _outputTensorTypes[i]);
    }
  }

  void _ensureFloat32(String method, String kind, int index, TensorType type) {
    if (type == TensorType.float32) return;
    throw UnsupportedError(
      'CompiledModel.$method supports Float32 tensors only; $kind[$index] is '
      '${type.name}. Use runTyped or runTypedAsync for other element types.',
    );
  }

  void _ensureHostMemoryMode(String method) {
    if (_tensorBufferMode != TensorBufferMode.hostMemory) {
      throw StateError(
        'CompiledModel.$method requires '
        'TensorBufferMode.${TensorBufferMode.hostMemory.name}.',
      );
    }
  }
}

/// Runs blocking `LiteRtRunCompiledModel` calls on a dedicated helper
/// isolate so awaited dispatches leave the calling isolate's event loop
/// free.
///
/// The native handles are process-wide, so the helper drives the same
/// compiled model through raw addresses; its own isolate lazily reopens the
/// runtime library on first use. The owning [CompiledModel] serializes
/// dispatches, so the helper never runs the model concurrently.
final class _AsyncDispatcher {
  _AsyncDispatcher._(this._isolate, this._commands);

  final Isolate _isolate;
  final SendPort _commands;

  static Future<_AsyncDispatcher> spawn() async {
    final handshake = ReceivePort();
    final isolate = await Isolate.spawn(
      _dispatchLoop,
      handshake.sendPort,
      debugName: 'CompiledModel dispatcher',
    );
    final commands = await handshake.first as SendPort;
    return _AsyncDispatcher._(isolate, commands);
  }

  /// Runs one dispatch; completes with null on success or an error message.
  Future<String?> dispatch({
    required int compiledModelAddress,
    required int inputCount,
    required int inputBuffersAddress,
    required int outputCount,
    required int outputBuffersAddress,
  }) async {
    final reply = ReceivePort();
    _commands.send([
      reply.sendPort,
      compiledModelAddress,
      inputCount,
      inputBuffersAddress,
      outputCount,
      outputBuffersAddress,
    ]);
    final result = await reply.first;
    reply.close();
    return result as String?;
  }

  void shutdown() => _isolate.kill(priority: Isolate.immediate);

  static void _dispatchLoop(SendPort handshake) {
    final commands = ReceivePort();
    handshake.send(commands.sendPort);
    commands.listen((message) {
      final args = message as List<Object?>;
      final reply = args[0] as SendPort;
      String? error;
      try {
        final status = litert.runCompiledModel(
          Pointer<Void>.fromAddress(args[1] as int),
          0,
          args[2] as int,
          Pointer<Pointer<Void>>.fromAddress(args[3] as int),
          args[4] as int,
          Pointer<Pointer<Void>>.fromAddress(args[5] as int),
        );
        if (status != _kLiteRtStatusOk) {
          error =
              'LiteRtRunCompiledModel failed with LiteRtStatus='
              '${describeLiteRtStatus(status)}.';
        }
      } catch (e) {
        error = 'CompiledModel async dispatch failed: $e';
      }
      reply.send(error);
    });
  }
}

final class _HostMemoryAllocation {
  _HostMemoryAllocation._(this.raw, this.aligned);

  factory _HostMemoryAllocation.allocate(int byteSize) {
    // calloc (zero-initialized): the official docs require delegate padding in
    // the buffer to be "included and initialized".
    final raw = calloc<Uint8>(byteSize + _kHostMemoryAlignment - 1);
    final alignedAddress =
        (raw.address + _kHostMemoryAlignment - 1) &
        ~(_kHostMemoryAlignment - 1);
    return _HostMemoryAllocation._(
      raw,
      Pointer<Uint8>.fromAddress(alignedAddress),
    );
  }

  final Pointer<Uint8> raw;
  final Pointer<Uint8> aligned;

  Float32List asFloat32List(int byteSize) =>
      aligned.cast<Float>().asTypedList(byteSize ~/ sizeOf<Float>());

  Uint8List asBytes(int byteSize) => aligned.asTypedList(byteSize);

  void free() => calloc.free(raw);
}

Pointer<Void> _createEnvironment(
  LiteRtBindings rt, {
  int? autoRegisterAccelerators,
  String? compilerPluginLibraryDir,
  String? dispatchLibraryDir,
  String? compilerCacheDir,
}) {
  final runtimeDir = litertRuntimeDir;
  final out = calloc<Pointer<Void>>();
  Pointer<LiteRtEnvOption>? envOptions;
  final allocatedStrings = <Pointer<Utf8>>[];
  try {
    final stringOptions = <MapEntry<int, String>>[
      if (compilerPluginLibraryDir != null)
        MapEntry(
          kLiteRtEnvOptionTagCompilerPluginLibraryDir,
          compilerPluginLibraryDir,
        ),
      if (dispatchLibraryDir != null)
        MapEntry(kLiteRtEnvOptionTagDispatchLibraryDir, dispatchLibraryDir),
      if (compilerCacheDir != null)
        MapEntry(kLiteRtEnvOptionTagCompilerCacheDir, compilerCacheDir),
      if (runtimeDir != null)
        MapEntry(kLiteRtEnvOptionTagRuntimeLibraryDir, runtimeDir),
    ];
    // The Play services runtime is only reachable through the handles its
    // Java initialization produced, which LiteRT takes as environment options.
    final shim = usesPlayServicesRuntime ? androidRuntimeShim : null;
    final pointerOptions = <MapEntry<int, Pointer<Void>>>[
      if (shim != null) ...[
        MapEntry(kLiteRtEnvOptionTagSystemRuntimeHandle, shim.runtimeApi),
        if (shim.gpuAccelerator != nullptr)
          MapEntry(
            kLiteRtEnvOptionTagSystemGpuAcceleratorHandle,
            shim.gpuAccelerator,
          ),
        if (shim.context != nullptr)
          MapEntry(kLiteRtEnvOptionTagContext, shim.context),
      ],
    ];
    final optionCount =
        stringOptions.length +
        pointerOptions.length +
        (autoRegisterAccelerators == null ? 0 : 1);
    if (optionCount == 0) {
      _check(
        'LiteRtCreateEnvironment',
        rt.createEnvironment(0, nullptr.cast<LiteRtEnvOption>(), out),
      );
    } else {
      envOptions = calloc<LiteRtEnvOption>(optionCount);
      var optionIndex = 0;
      for (final option in stringOptions) {
        final value = option.value.toNativeUtf8();
        allocatedStrings.add(value);
        envOptions[optionIndex]
          ..tag = option.key
          ..value.type = kLiteRtAnyTypeString
          ..value.value.strValue = value;
        optionIndex++;
      }
      for (final option in pointerOptions) {
        envOptions[optionIndex]
          ..tag = option.key
          ..value.type = kLiteRtAnyTypeVoidPtr
          ..value.value.ptrValue = option.value;
        optionIndex++;
      }
      if (autoRegisterAccelerators != null) {
        envOptions[optionIndex]
          ..tag = kLiteRtEnvOptionTagAutoRegisterAccelerators
          ..value.type = kLiteRtAnyTypeInt
          ..value.value.intValue = autoRegisterAccelerators;
      }
      _check(
        'LiteRtCreateEnvironment',
        rt.createEnvironment(optionCount, envOptions, out),
      );
    }
    return out.value;
  } finally {
    if (envOptions != null) {
      calloc.free(envOptions);
    }
    for (final value in allocatedStrings) {
      malloc.free(value);
    }
    calloc.free(out);
  }
}

bool _containsAndroidNpuDispatchLibrary(String nativeLibraryDir) {
  try {
    return Directory(nativeLibraryDir).listSync(followLinks: true).any((entry) {
      final name = entry.uri.pathSegments.last;
      return entry is File &&
          name.startsWith('libLiteRtDispatch_') &&
          name.endsWith('.so');
    });
  } catch (_) {
    return false;
  }
}

String? _androidNpuCompilerCacheDir() {
  try {
    final directory = Directory(
      '${Directory.systemTemp.path}/flutter_litert_npu_cache',
    );
    directory.createSync(recursive: true);
    return directory.path;
  } catch (_) {
    // Compilation still works without a cache. LiteRT will simply JIT the
    // model again the next time a process starts.
    return null;
  }
}

Pointer<Void> _createOptions(LiteRtBindings rt, int acceleratorMask) {
  final out = calloc<Pointer<Void>>();
  try {
    _check('LiteRtCreateOptions', rt.createOptions(out));
    final options = out.value;
    _check(
      'LiteRtSetOptionsHardwareAccelerators',
      rt.setOptionsHardwareAccelerators(options, acceleratorMask),
    );
    return options;
  } catch (_) {
    if (out.value != nullptr) {
      rt.destroyOptions(out.value);
    }
    rethrow;
  } finally {
    calloc.free(out);
  }
}

/// Builds the TOML-style `gpu_options` payload LiteRT parses, or null when no
/// option needs to be sent (fp16, no cache, and `auto` storage type and
/// backend).
///
/// The keys and values are those LiteRT's parser reads in
/// `litert/c/options/litert_gpu_options.cc` (`LrtCreateGpuOptionsFromToml`),
/// identical at the v2.3.0, v2.3.2 and v2.4.1 tags, with the enums of
/// `litert/c/litert_common.h`: `precision` is a `LiteRtDelegatePrecision`
/// (Fp32 = 2), `buffer_storage_type` a `LiteRtDelegateBufferStorageType`
/// (Buffer = 1) and `backend` a `LiteRtGpuBackend` (OpenCl = 1,
/// OpenGl = 3).
///
/// LiteRT only accepts GPU settings as this text (its GPU option setters are
/// not exported from the bundled libraries). It strips one pair of
/// surrounding quotes and does not unescape, so a line break in a [cache]
/// value would split the payload line and a double quote would need an
/// escape LiteRT does not handle: those throw [ArgumentError]. A single quote
/// is kept as is. A path separator in the key throws [ArgumentError] too:
/// LiteRT names the cache file after the key inside the directory, so it
/// would point at a subfolder that does not exist.
///
/// [options] adds the [GpuOptions] fields that are set, each under the key
/// LiteRT 2.4.1's own encoder writes (`LrtGetOpaqueGpuOptionsData`) and its
/// parser reads (`LrtCreateGpuOptionsFromToml`): booleans as `true` or
/// `false`, integers in decimal, enums as their LiteRT value, strings quoted
/// and string lists as `["a", "b"]`. A string or list element that is empty
/// or holds a double quote or line break throws [ArgumentError], as does a
/// negative count. Exposed for unit tests.
String? buildGpuOptionsPayload({
  required Precision precision,
  GpuCompilationCache? cache,
  GpuStorageType storageType = GpuStorageType.auto,
  GpuBackend backend = GpuBackend.auto,
  GpuOptions? options,
}) {
  final lines = <String>[];
  if (precision == Precision.fp32) {
    lines.add('precision = 2'); // LiteRT's fp32 delegate precision value.
  }
  switch (storageType) {
    case GpuStorageType.auto:
      break;
    case GpuStorageType.buffer:
      lines.add('buffer_storage_type = 1');
  }
  switch (backend) {
    case GpuBackend.auto:
      break;
    case GpuBackend.openCl:
      lines.add('backend = 1');
    case GpuBackend.openGl:
      lines.add('backend = 3');
  }
  if (cache != null) {
    _checkGpuCacheValue('GpuCompilationCache.directory', cache.directory);
    _checkGpuCacheKey(cache.key);
    lines
      ..add('serialization_dir = "${cache.directory}"')
      ..add('model_cache_key = "${cache.key}"')
      ..add('serialize_program_cache = ${cache.programCache}');
  }
  if (options != null) lines.addAll(_gpuOptionLines(options));
  if (lines.isEmpty) return null;
  return '${lines.join('\n')}\n';
}

List<String> _gpuOptionLines(GpuOptions o) {
  final lines = <String>[];
  void flag(String key, bool? value) {
    if (value != null) lines.add('$key = $value');
  }

  void count(String key, String name, int? value) {
    if (value == null) return;
    if (value < 0) {
      throw ArgumentError.value(
        value,
        'GpuOptions.$name',
        'must not be negative',
      );
    }
    lines.add('$key = $value');
  }

  void integer(String key, int? value) {
    if (value != null) lines.add('$key = $value');
  }

  void text(String key, String name, String? value) {
    if (value == null) return;
    _checkPayloadString('GpuOptions.$name', value);
    lines.add('$key = "$value"');
  }

  void list(String key, String name, List<String>? values) {
    if (values == null) return;
    for (var i = 0; i < values.length; i++) {
      _checkPayloadString('GpuOptions.$name[$i]', values[i]);
    }
    lines.add('$key = [${values.map((v) => '"$v"').join(', ')}]');
  }

  // In the order of LiteRT 2.4.1's encoder, LrtGetOpaqueGpuOptionsData.
  flag('enable_constant_tensors_sharing', o.constantTensorSharing);
  flag('enable_infinite_float_capping', o.infiniteFloatCapping);
  flag('benchmark_mode', o.benchmarkMode);
  flag('allow_src_quantized_fc_conv_ops', o.allowSrcQuantizedFcConvOps);
  flag('hint_waiting_for_completion', o.hintWaitingForCompletion);
  count('kernel_batch_size', 'kernelBatchSize', o.kernelBatchSize);
  flag('prefer_texture_weights', o.preferTextureWeights);
  flag('serialize_external_tensors', o.serializeExternalTensors);
  flag('external_tensors_mode', o.externalTensorsMode);
  list(
    'external_tensor_patterns',
    'externalTensorPatterns',
    o.externalTensorPatterns,
  );
  final priority = o.priority;
  if (priority != null) {
    // LiteRtGpuPriority: Low = 1, Normal = 2, High = 3.
    lines.add('priority = ${priority.index + 1}');
  }
  flag('madvise_original_shared_tensors', o.madviseOriginalSharedTensors);
  count(
    'num_steps_of_command_buffer_preparations',
    'numStepsOfCommandBufferPreparations',
    o.numStepsOfCommandBufferPreparations,
  );
  flag('use_metal_argument_buffers', o.useMetalArgumentBuffers);
  flag('enable_metal_residency_set', o.enableMetalResidencySet);
  final waitType = o.waitType;
  if (waitType != null) {
    // LiteRtGpuWaitType: Passive = 1, Active = 2, DoNotWait = 3.
    lines.add('wait_type = ${waitType.index + 1}');
  }
  text(
    'preferred_device_substr',
    'preferredDeviceSubstr',
    o.preferredDeviceSubstr,
  );
  flag(
    'hint_fully_delegated_to_single_delegate',
    o.hintFullyDelegatedToSingleDelegate,
  );
  count('num_threads_to_upload', 'numThreadsToUpload', o.numThreadsToUpload);
  count('num_threads_to_compile', 'numThreadsToCompile', o.numThreadsToCompile);
  flag('convert_weights_on_gpu', o.convertWeightsOnGpu);
  flag(
    'wait_for_weights_conversion_complete',
    o.waitForWeightsConversionComplete,
  );
  flag('disable_shader_optimization', o.disableShaderOptimization);
  flag('cache_only_compiled_programs', o.cacheCompiledProgramsOnly);
  list(
    'buffer_storage_tensor_patterns',
    'bufferStorageTensorPatterns',
    o.bufferStorageTensorPatterns,
  );
  flag('use_ir_model', o.useIrModel);
  flag('enable_fast_tuning', o.enableFastTuning);
  flag('enable_op_profiling', o.enableOpProfiling);
  flag(
    'enable_op_profiling_detailed_report',
    o.enableOpProfilingDetailedReport,
  );
  flag('debug_delegate_partition', o.debugDelegatePartition);
  integer('debug_first_delegate_node_index', o.debugFirstDelegateNodeIndex);
  integer('debug_last_delegate_node_index', o.debugLastDelegateNodeIndex);
  return lines;
}

/// Builds the TOML-style `cpu_options` payload LiteRT's CPU accelerator
/// parses, or null when [options] sets nothing.
///
/// The keys and values are those of LiteRT 2.4.1's encoder
/// (`LrtGetOpaqueCpuOptionsData`, `litert/c/options/litert_cpu_options.cc`),
/// which its parser (`ParseLiteRtCpuOptions`,
/// `litert/runtime/litert_cpu_options.cc`) reads: `kernel_mode` as
/// `"delegate"`, `"builtin"` or `"reference"`, `enable_ynnpack`,
/// `num_threads`, `flags`, `hint_fully_delegated_to_single_delegate` and
/// `weight_cache_file_path`. A negative thread count, flags outside 32 bits
/// unsigned, and an empty path or one holding a double quote or line break
/// throw [ArgumentError]. Exposed for unit tests.
String? buildCpuOptionsPayload(CpuOptions options) {
  final lines = <String>[];
  final kernelMode = options.kernelMode;
  if (kernelMode != null) {
    lines.add('kernel_mode = "${kernelMode.name}"');
  }
  final enableYnnpack = options.enableYnnpack;
  if (enableYnnpack != null) lines.add('enable_ynnpack = $enableYnnpack');
  final numThreads = options.numThreads;
  if (numThreads != null) {
    if (numThreads < 0) {
      throw ArgumentError.value(
        numThreads,
        'CpuOptions.numThreads',
        'must not be negative',
      );
    }
    lines.add('num_threads = $numThreads');
  }
  final flags = options.xnnPackFlags;
  if (flags != null) {
    if (flags < 0 || flags > 0xFFFFFFFF) {
      throw ArgumentError.value(
        flags,
        'CpuOptions.xnnPackFlags',
        'must fit in 32 bits unsigned',
      );
    }
    lines.add('flags = $flags');
  }
  final hint = options.hintFullyDelegatedToSingleDelegate;
  if (hint != null) {
    lines.add('hint_fully_delegated_to_single_delegate = $hint');
  }
  final path = options.xnnPackWeightCachePath;
  if (path != null) {
    _checkPayloadString('CpuOptions.xnnPackWeightCachePath', path);
    lines.add('weight_cache_file_path = "$path"');
  }
  if (lines.isEmpty) return null;
  return '${lines.join('\n')}\n';
}

/// Throws [UnsupportedError] when [backend] is not [GpuBackend.auto] and the
/// platform is not Android (decided by [isAndroid]).
///
/// Of the accelerators this plugin bundles, only Android's OpenCL/OpenGL one
/// reads LiteRT's `backend` option; the bundled Metal and WebGPU accelerators
/// run their one API and ignore it, so the request would have no effect. A
/// desktop app that supplies its own runtime
/// (`FLUTTER_LITERT_BUNDLE_DESKTOP_RUNTIME` OFF) is held to the same rule.
/// Called before the first compile attempt so a CPU fallback cannot hide it.
/// Exposed for unit tests.
void checkGpuBackendSupported(GpuBackend backend, {required bool isAndroid}) {
  if (backend == GpuBackend.auto || isAndroid) return;
  throw UnsupportedError(
    'GpuBackend.${backend.name} is only supported on Android, where LiteRT '
    'can run the GPU on OpenCL or OpenGL ES. The GPU accelerator on this '
    'platform has a single backend; use GpuBackend.auto.',
  );
}

/// Whether an Android GPU compile needs its own shared LiteRT environment.
///
/// LiteRT's Android OpenCL/OpenGL accelerator (`libLiteRtClGlAccelerator.so`,
/// verified at v2.3.2, v2.4.1 and head) stores incompatible
/// `DelegateEnvironment` structs from `delegate_opencl.cc` and
/// `delegate_opengl.cc` under the same
/// `kLiteRtEnvOptionTagCallbackUserDataOnGpuEnvDestroy` option on
/// `LiteRtEnvironment`, and each delegate blindly `reinterpret_cast`s it on
/// reuse. Compiling an OpenGL model and then an OpenCL/`auto` model on the
/// same environment reads an `EGLDisplay` handle as an OpenCL environment
/// pointer and crashes. Keeping [GpuBackend.openGl] on its own per-isolate
/// environment avoids mixing the two delegates. Exposed for unit tests.
bool usesDedicatedAndroidOpenGlEnvironment({
  required Set<Accelerator> accelerators,
  required GpuBackend gpuBackend,
  required bool isAndroid,
}) {
  return isAndroid &&
      accelerators.contains(Accelerator.gpu) &&
      gpuBackend == GpuBackend.openGl;
}

/// Checks [cache] and creates its directory before the first compile attempt.
///
/// Throws [ArgumentError] for a relative or otherwise invalid setting and
/// [FileSystemException] when the directory cannot be created. Run inside the
/// GPU attempt, either would be caught and retried on CPU, so a bad cache
/// folder would go unnoticed. An existing directory is left as it is. Exposed
/// for unit tests.
void prepareGpuCompilationCache(GpuCompilationCache cache) {
  _checkGpuCacheValue('GpuCompilationCache.directory', cache.directory);
  _checkGpuCacheKey(cache.key);
  final directory = Directory(cache.directory);
  if (!directory.isAbsolute) {
    throw ArgumentError.value(
      cache.directory,
      'GpuCompilationCache.directory',
      'must be an absolute path',
    );
  }
  directory.createSync(recursive: true);
}

void _checkGpuCacheValue(String name, String value) =>
    _checkPayloadString(name, value);

// LiteRT's option parser strips one pair of quotes and does not unescape, and
// reads one setting per line.
void _checkPayloadString(String name, String value) {
  if (value.isEmpty) {
    throw ArgumentError.value(value, name, 'must not be empty');
  }
  if (RegExp('["\r\n]').hasMatch(value)) {
    throw ArgumentError.value(
      value,
      name,
      'must not contain double quotes or line breaks',
    );
  }
}

void _checkGpuCacheKey(String key) {
  _checkGpuCacheValue('GpuCompilationCache.key', key);
  if (RegExp(r'[/\\]').hasMatch(key)) {
    throw ArgumentError.value(
      key,
      'GpuCompilationCache.key',
      'must not contain path separators (/ or \\)',
    );
  }
}

Pointer<Utf8>? _addGpuOptions(
  LiteRtBindings rt,
  Pointer<Void> optionsHandle, {
  required Precision precision,
  GpuCompilationCache? cache,
  required GpuStorageType storageType,
  required GpuBackend backend,
  GpuOptions? options,
}) {
  final text = buildGpuOptionsPayload(
    precision: precision,
    cache: cache,
    storageType: storageType,
    backend: backend,
    options: options,
  );
  if (text == null) return null;
  return _addOpaqueOptions(rt, optionsHandle, 'gpu_options', text);
}

/// Adds [options] as LiteRT `cpu_options` opaque options, and returns the
/// identifier string to free with the options, or null when nothing is set.
Pointer<Utf8>? _addCpuOptions(
  LiteRtBindings rt,
  Pointer<Void> optionsHandle,
  CpuOptions options,
) {
  final text = buildCpuOptionsPayload(options);
  if (text == null) return null;
  return _addOpaqueOptions(rt, optionsHandle, 'cpu_options', text);
}

Pointer<Utf8> _addOpaqueOptions(
  LiteRtBindings rt,
  Pointer<Void> options,
  String identifierText,
  String text,
) {
  final identifier = identifierText.toNativeUtf8();
  final payload = text.toNativeUtf8();
  final opaqueOut = calloc<Pointer<Void>>();
  var payloadTransferred = false;
  var optionsTransferred = false;

  try {
    _check(
      'LiteRtCreateOpaqueOptions',
      rt.createOpaqueOptions(
        identifier,
        payload.cast<Void>(),
        malloc.nativeFree
            .cast<NativeFunction<LiteRtOpaquePayloadDeleterNative>>(),
        opaqueOut,
      ),
    );
    payloadTransferred = true;
    _check(
      'LiteRtAddOpaqueOptions',
      rt.addOpaqueOptions(options, opaqueOut.value),
    );
    optionsTransferred = true;
    return identifier;
  } finally {
    if (!optionsTransferred && opaqueOut.value != nullptr) {
      rt.destroyOpaqueOptions(opaqueOut.value);
    }
    if (!payloadTransferred) {
      malloc.free(payload);
    }
    if (!optionsTransferred) {
      malloc.free(identifier);
    }
    calloc.free(opaqueOut);
  }
}

final class _ModelSource {
  const _ModelSource(this.model, [this.modelBuffer]);

  final Pointer<Void> model;
  final Pointer<Uint8>? modelBuffer;
}

_ModelSource _createModelFromFile(
  LiteRtBindings rt,
  Pointer<Void> environment,
  String path,
) {
  final pathPtr = path.toNativeUtf8();
  final out = calloc<Pointer<Void>>();
  try {
    _check(
      'LiteRtCreateModelFromFile',
      rt.createModelFromFile(environment, pathPtr, out),
    );
    return _ModelSource(out.value);
  } finally {
    malloc.free(pathPtr);
    calloc.free(out);
  }
}

_ModelSource _createModelFromBuffer(
  LiteRtBindings rt,
  Pointer<Void> environment,
  Uint8List bytes,
) {
  _validateModelBytes(bytes);

  final buffer = malloc<Uint8>(bytes.length);
  buffer.asTypedList(bytes.length).setAll(0, bytes);
  final out = calloc<Pointer<Void>>();

  try {
    _check(
      'LiteRtCreateModelFromBuffer',
      rt.createModelFromBuffer(
        environment,
        buffer.cast<Void>(),
        bytes.length,
        out,
      ),
    );
    return _ModelSource(out.value, buffer);
  } catch (_) {
    malloc.free(buffer);
    rethrow;
  } finally {
    calloc.free(out);
  }
}

void _validateModelBytes(Uint8List bytes) {
  if (bytes.isEmpty) {
    throw ArgumentError.value(
      bytes.length,
      'bytes.length',
      'Must be non-zero.',
    );
  }
}

Pointer<Void> _createCompiledModel(
  LiteRtBindings rt,
  Pointer<Void> environment,
  Pointer<Void> model,
  Pointer<Void> options,
) {
  final out = calloc<Pointer<Void>>();
  try {
    _check(
      'LiteRtCreateCompiledModel',
      rt.createCompiledModel(environment, model, options, out),
    );
    return out.value;
  } finally {
    calloc.free(out);
  }
}

Pointer<Void> _getModelSignature(LiteRtBindings rt, Pointer<Void> model) {
  final out = calloc<Pointer<Void>>();
  try {
    _check('LiteRtGetModelSignature', rt.getModelSignature(model, 0, out));
    return out.value;
  } finally {
    calloc.free(out);
  }
}

int _getSignatureInputCount(LiteRtBindings rt, Pointer<Void> signature) {
  final out = calloc<IntPtr>();
  try {
    _check(
      'LiteRtGetNumSignatureInputs',
      rt.getNumSignatureInputs(signature, out),
    );
    return out.value;
  } finally {
    calloc.free(out);
  }
}

int _getSignatureOutputCount(LiteRtBindings rt, Pointer<Void> signature) {
  final out = calloc<IntPtr>();
  try {
    _check(
      'LiteRtGetNumSignatureOutputs',
      rt.getNumSignatureOutputs(signature, out),
    );
    return out.value;
  } finally {
    calloc.free(out);
  }
}

Pointer<Void> _createInputBuffer(
  LiteRtBindings rt,
  Pointer<Void> environment,
  Pointer<Void> compiledModel,
  Pointer<Void> signature,
  int index,
  List<int> inputByteSizes,
  List<_TensorInfo> inputInfos,
  TensorBufferMode tensorBufferMode,
  List<_HostMemoryAllocation?> inputHostMemory,
  List<_HostMemoryAllocation> hostMemoryAllocations,
) {
  return _withRankedTensorType(
    rt,
    'input[$index]',
    signature,
    index,
    isInput: true,
    (tensorType) {
      final layoutPtr =
          (tensorType.cast<Uint8>() + kLiteRtRankedTensorTypeLayoutOffset)
              .cast<LiteRtLayout>();
      _check(
        'LiteRtGetCompiledModelInputTensorLayout input[$index]',
        rt.getCompiledModelInputTensorLayout(
          compiledModel,
          0,
          index,
          layoutPtr,
        ),
      );
      return _createBufferFromRequirements(
        rt,
        environment,
        compiledModel,
        index,
        tensorType,
        inputByteSizes,
        inputInfos,
        tensorBufferMode: tensorBufferMode,
        hostMemoryForTensor: inputHostMemory,
        hostMemoryAllocations: hostMemoryAllocations,
        isInput: true,
      );
    },
  );
}

Pointer<Void> _createOutputBuffer(
  LiteRtBindings rt,
  Pointer<Void> environment,
  Pointer<Void> compiledModel,
  Pointer<Void> signature,
  int index,
  Pointer<LiteRtLayout> outputLayout,
  List<int> outputByteSizes,
  List<_TensorInfo> outputInfos,
  TensorBufferMode tensorBufferMode,
  List<_HostMemoryAllocation?> outputHostMemory,
  List<_HostMemoryAllocation> hostMemoryAllocations,
) {
  return _withRankedTensorType(
    rt,
    'output[$index]',
    signature,
    index,
    isInput: false,
    (tensorType) {
      (tensorType.cast<Uint8>() + kLiteRtRankedTensorTypeLayoutOffset)
          .asTypedList(kLiteRtLayoutByteSize)
          .setAll(
            0,
            outputLayout.cast<Uint8>().asTypedList(kLiteRtLayoutByteSize),
          );
      return _createBufferFromRequirements(
        rt,
        environment,
        compiledModel,
        index,
        tensorType,
        outputByteSizes,
        outputInfos,
        tensorBufferMode: tensorBufferMode,
        hostMemoryForTensor: outputHostMemory,
        hostMemoryAllocations: hostMemoryAllocations,
        isInput: false,
      );
    },
  );
}

Pointer<Void> _withRankedTensorType(
  LiteRtBindings rt,
  String label,
  Pointer<Void> signature,
  int index,
  Pointer<Void> Function(Pointer<LiteRtRankedTensorType>) action, {
  required bool isInput,
}) {
  final tensorOut = calloc<Pointer<Void>>();
  final tensorType = calloc<Uint8>(
    kLiteRtRankedTensorTypeByteSize,
  ).cast<LiteRtRankedTensorType>();
  try {
    final tensorStatus = isInput
        ? rt.getSignatureInputTensorByIndex(signature, index, tensorOut)
        : rt.getSignatureOutputTensorByIndex(signature, index, tensorOut);
    _check('LiteRtGetSignatureTensorByIndex $label', tensorStatus);
    _check(
      'LiteRtGetRankedTensorType $label',
      rt.getRankedTensorType(tensorOut.value, tensorType),
    );
    return action(tensorType);
  } finally {
    calloc.free(tensorType);
    calloc.free(tensorOut);
  }
}

Pointer<Void> _createBufferFromRequirements(
  LiteRtBindings rt,
  Pointer<Void> environment,
  Pointer<Void> compiledModel,
  int index,
  Pointer<LiteRtRankedTensorType> tensorType,
  List<int> byteSizes,
  List<_TensorInfo> tensorInfos, {
  required TensorBufferMode tensorBufferMode,
  required List<_HostMemoryAllocation?> hostMemoryForTensor,
  required List<_HostMemoryAllocation> hostMemoryAllocations,
  required bool isInput,
}) {
  final requirementsOut = calloc<Pointer<Void>>();
  final sizeOut = calloc<IntPtr>();
  final bufferOut = calloc<Pointer<Void>>();
  final label = isInput ? 'input[$index]' : 'output[$index]';
  _HostMemoryAllocation? hostMemory;

  try {
    final requirementsStatus = isInput
        ? rt.getCompiledModelInputBufferRequirements(
            compiledModel,
            0,
            index,
            requirementsOut,
          )
        : rt.getCompiledModelOutputBufferRequirements(
            compiledModel,
            0,
            index,
            requirementsOut,
          );
    _check(
      'LiteRtGetCompiledModelBufferRequirements $label',
      requirementsStatus,
    );
    _check(
      'LiteRtGetTensorBufferRequirementsBufferSize $label',
      rt.getTensorBufferRequirementsBufferSize(requirementsOut.value, sizeOut),
    );
    final info = _tensorInfoOf(label, tensorType, sizeOut.value);
    switch (tensorBufferMode) {
      case TensorBufferMode.managed:
        _check(
          'LiteRtCreateManagedTensorBufferFromRequirements $label',
          rt.createManagedTensorBufferFromRequirements(
            environment,
            tensorType,
            requirementsOut.value,
            bufferOut,
          ),
        );
        hostMemoryForTensor.add(null);
      case TensorBufferMode.hostMemory:
        hostMemory = _HostMemoryAllocation.allocate(sizeOut.value);
        _check(
          'LiteRtCreateTensorBufferFromHostMemory $label',
          rt.createTensorBufferFromHostMemory(
            tensorType,
            hostMemory.aligned.cast<Void>(),
            sizeOut.value,
            nullptr,
            bufferOut,
          ),
        );
        hostMemoryForTensor.add(hostMemory);
        hostMemoryAllocations.add(hostMemory);
        hostMemory = null;
    }
    byteSizes.add(sizeOut.value);
    tensorInfos.add(info);
    return bufferOut.value;
  } catch (_) {
    hostMemory?.free();
    rethrow;
  } finally {
    // The requirements handle is borrowed from LiteRtCompiledModel; only the
    // holder pointer is owned here.
    calloc.free(bufferOut);
    calloc.free(sizeOut);
    calloc.free(requirementsOut);
  }
}

/// Destroys an isolate's shared environment when that isolate ends.
///
/// An environment owns the GPU device and its memory (hundreds of megabytes on
/// Windows). Nothing else can free it once its isolate is gone, so an app that
/// runs models in short-lived isolates would lose that memory every time.
///
/// Models must be destroyed before their environment. The finalizer is
/// therefore armed only while no model of the isolate uses the environment: an
/// isolate that ends with a model still open leaks it, as it leaks the model.
final class _EnvironmentUse implements Finalizable {
  _EnvironmentUse._(this._finalizer);

  // Keyed by environment address. Static, so the entries stay reachable and
  // their finalizers run only at isolate shutdown.
  static final Map<int, _EnvironmentUse> _uses = {};

  final NativeFinalizer _finalizer;
  int _models = 0;

  static void retain(LiteRtBindings rt, Pointer<Void> environment) {
    final use = _uses[environment.address] ??= _EnvironmentUse._(
      NativeFinalizer(rt.destroyEnvironmentPointer),
    );
    if (use._models++ == 0) use._finalizer.detach(use);
  }

  static void release(Pointer<Void> environment) {
    final use = _uses[environment.address]!;
    if (--use._models == 0) {
      use._finalizer.attach(use, environment, detach: use);
    }
  }
}

void _releaseNative(
  LiteRtBindings rt, {
  Pointer<Pointer<Void>>? inputBuffers,
  int inputCount = 0,
  Pointer<Pointer<Void>>? outputBuffers,
  int outputCount = 0,
  Pointer<Void>? compiledModel,
  Pointer<Void>? model,
  Pointer<Uint8>? modelBuffer,
  Pointer<Void>? options,
  Pointer<Void>? environment,
  Pointer<Utf8>? gpuOptionsIdentifier,
  Pointer<Utf8>? cpuOptionsIdentifier,
  List<_HostMemoryAllocation>? hostMemoryAllocations,
}) {
  if (outputBuffers != null) {
    for (var i = 0; i < outputCount; i++) {
      if (outputBuffers[i] != nullptr) {
        rt.destroyTensorBuffer(outputBuffers[i]);
      }
    }
    calloc.free(outputBuffers);
  }
  if (inputBuffers != null) {
    for (var i = 0; i < inputCount; i++) {
      if (inputBuffers[i] != nullptr) {
        rt.destroyTensorBuffer(inputBuffers[i]);
      }
    }
    calloc.free(inputBuffers);
  }
  if (hostMemoryAllocations != null) {
    for (final allocation in hostMemoryAllocations) {
      allocation.free();
    }
  }
  if (compiledModel != null && compiledModel != nullptr) {
    rt.destroyCompiledModel(compiledModel);
  }
  if (model != null && model != nullptr) {
    rt.destroyModel(model);
  }
  if (modelBuffer != null && modelBuffer != nullptr) {
    malloc.free(modelBuffer);
  }
  if (options != null && options != nullptr) {
    rt.destroyOptions(options);
  }
  // Environments are per-isolate shared singletons reused across CompiledModels,
  // so closing a model only gives up its use of one.
  if (environment != null && environment != nullptr) {
    _EnvironmentUse.release(environment);
  }
  if (gpuOptionsIdentifier != null && gpuOptionsIdentifier != nullptr) {
    malloc.free(gpuOptionsIdentifier);
  }
  if (cpuOptionsIdentifier != null && cpuOptionsIdentifier != nullptr) {
    malloc.free(cpuOptionsIdentifier);
  }
}

Set<Accelerator> _effectiveAccelerators(Set<Accelerator> requested) {
  // Without a real GPU a mixed request runs on its CPU half. Strict {gpu}
  // stays as asked.
  if (requested.contains(Accelerator.gpu) &&
      requested.contains(Accelerator.cpu) &&
      windowsHasOnlySoftwareGpu) {
    return {...requested}..remove(Accelerator.gpu);
  }
  if (!Platform.isAndroid ||
      !requested.contains(Accelerator.npu) ||
      requested.length == 1) {
    return requested;
  }

  final nativeLibraryDir = androidNativeLibraryDir;
  final hasNpuRuntime =
      nativeLibraryDir != null &&
      _containsAndroidNpuDispatchLibrary(nativeLibraryDir);
  if (hasNpuRuntime) {
    return requested;
  }

  // Device-targeted Play delivery intentionally installs no vendor module on
  // unsupported Android SoCs. A mixed request must therefore continue with
  // its explicitly requested GPU/CPU fallback instead of failing before
  // LiteRT can compile the model. Strict {npu} remains unchanged and produces
  // the actionable missing-runtime error in _sharedEnvironmentOf.
  return Set<Accelerator>.of(requested)..remove(Accelerator.npu);
}

bool _sameAcceleratorSet(Set<Accelerator> first, Set<Accelerator> second) {
  return first.length == second.length && first.containsAll(second);
}

int _acceleratorMask(Set<Accelerator> accelerators) {
  if (accelerators.isEmpty) {
    throw ArgumentError.value(
      accelerators,
      'accelerators',
      'Must contain at least one accelerator.',
    );
  }

  return accelerators.fold(0, (mask, accelerator) {
    final value = switch (accelerator) {
      Accelerator.cpu => _kLiteRtHwAcceleratorCpu,
      Accelerator.gpu => _kLiteRtHwAcceleratorGpu,
      Accelerator.npu => _kLiteRtHwAcceleratorNpu,
    };
    return mask | value;
  });
}

/// Element type and shape of one CompiledModel input or output.
final class _TensorInfo {
  const _TensorInfo(this.type, this.shape);

  final TensorType type;
  final List<int> shape;
}

// LiteRtLayout: a uint32 whose bits 0-6 hold the rank, then int32
// dimensions[8] (litert/c/litert_layout.h, pinned by static_asserts).
const int _kLiteRtLayoutDimensionsOffset = 4;
const int _kLiteRtLayoutMaxRank = 8;

_TensorInfo _tensorInfoOf(
  String label,
  Pointer<LiteRtRankedTensorType> tensorType,
  int byteSize,
) {
  // element_type is an int32 at offset 0 on every supported ABI.
  final elementType = tensorType.cast<Int32>().value;
  // fromValue maps an element type newer than TensorType to noType.
  final type = TensorType.fromValue(elementType);
  final elementSize = typedDataElementSizeFor(type);
  if (elementSize == null) {
    throw UnsupportedError(
      'CompiledModel cannot read or write $label: LiteRT element type '
      '$elementType (${type.name}) holds no fixed-size data.',
    );
  }
  if (byteSize % elementSize != 0) {
    throw StateError(
      '$label byte size $byteSize is not a whole number of ${type.name} '
      'elements.',
    );
  }
  final layout = tensorType.cast<Uint8>() + kLiteRtRankedTensorTypeLayoutOffset;
  final rank = layout.cast<Uint32>().value & 0x7f;
  final dims = (layout + _kLiteRtLayoutDimensionsOffset).cast<Int32>();
  final shape = List<int>.unmodifiable(
    List<int>.generate(
      rank < _kLiteRtLayoutMaxRank ? rank : _kLiteRtLayoutMaxRank,
      (i) => dims[i],
    ),
  );
  return _TensorInfo(type, shape);
}

Set<Accelerator> _acceleratorsFromMask(int mask) => {
  if (mask & _kLiteRtHwAcceleratorCpu != 0) Accelerator.cpu,
  if (mask & _kLiteRtHwAcceleratorGpu != 0) Accelerator.gpu,
  if (mask & _kLiteRtHwAcceleratorNpu != 0) Accelerator.npu,
};

void _checkStructLayouts() {
  // LiteRtLayout/LiteRtRankedTensorType are opaque on the Dart side because
  // they hold bitfields; their layout is pinned by static_asserts in
  // litert/c/litert_layout.h and sized via
  // kLiteRtLayoutByteSize/kLiteRtRankedTensorTypeByteSize.
  if (sizeOf<LiteRtAny>() != _kLiteRtAnySize) {
    throw StateError(
      'LiteRtAny size ${sizeOf<LiteRtAny>()} != $_kLiteRtAnySize.',
    );
  }
  if (sizeOf<LiteRtEnvOption>() != _kLiteRtEnvOptionSize) {
    throw StateError(
      'LiteRtEnvOption size ${sizeOf<LiteRtEnvOption>()} != '
      '$_kLiteRtEnvOptionSize.',
    );
  }
  _checkLiteRtAnyValueOffset();
  _checkLiteRtEnvOptionValueOffset();
}

void _checkLiteRtAnyValueOffset() {
  final any = calloc<LiteRtAny>();
  try {
    any.ref.value.intValue = 0x0102030405060708;
    final bytes = any.cast<Uint8>().asTypedList(_kLiteRtAnySize);
    final value = ByteData.sublistView(
      bytes,
    ).getInt64(_kLiteRtAnyValueOffset, Endian.host);
    if (value != 0x0102030405060708) {
      throw StateError(
        'LiteRtAny union offset does not match $_kLiteRtAnyValueOffset.',
      );
    }
  } finally {
    calloc.free(any);
  }
}

void _checkLiteRtEnvOptionValueOffset() {
  final option = calloc<LiteRtEnvOption>();
  try {
    option.ref.value.type = 0x01020304;
    final bytes = option.cast<Uint8>().asTypedList(_kLiteRtEnvOptionSize);
    final value = ByteData.sublistView(
      bytes,
    ).getInt32(_kLiteRtEnvOptionValueOffset, Endian.host);
    if (value != 0x01020304) {
      throw StateError(
        'LiteRtEnvOption.value offset does not match '
        '$_kLiteRtEnvOptionValueOffset.',
      );
    }
  } finally {
    calloc.free(option);
  }
}

void _check(String operation, int status) {
  if (status != _kLiteRtStatusOk) {
    throw StateError(
      '$operation failed with LiteRtStatus=${describeLiteRtStatus(status)}.',
    );
  }
}

/// Like [_check] for per-tensor operations, taking the label pieces so the
/// happy path never builds an interpolated string. Callers pass const
/// [operation] and [kind]; the full label exists only when throwing.
void _checkAt(int status, String operation, String kind, int index) {
  if (status != _kLiteRtStatusOk) {
    throw StateError(
      '$operation $kind[$index] failed with '
      'LiteRtStatus=${describeLiteRtStatus(status)}.',
    );
  }
}
