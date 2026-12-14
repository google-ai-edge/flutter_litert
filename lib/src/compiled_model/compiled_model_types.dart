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

/// Option types shared by every [CompiledModel] platform implementation
/// (native FFI, web LiteRT.js, unsupported stub). Each implementation file
/// re-exports these so the conditional export in `compiled_model.dart`
/// resolves the same names everywhere.
library;

/// Hardware accelerator requested for LiteRT Next compilation.
///
/// On the web, [cpu] maps to the LiteRT.js WASM backend and [gpu] to WebGPU.
/// [npu] uses Core ML's CPU-and-Neural-Engine policy on iOS 16 or newer and
/// Apple Silicon Macs running macOS 14 or newer. On Android, [npu] uses a
/// packaged vendor runtime on supported API 31+ arm64 devices.
enum Accelerator { cpu, gpu, npu }

/// GPU precision mode for LiteRT Next compilation.
enum Precision { fp16, fp32 }

/// Tensor buffer allocation mode for CompiledModel I/O.
///
/// [managed] uses LiteRT-managed buffers and copies host data through the
/// documented lock/write/unlock and lock/read/unlock path. [hostMemory] wraps
/// package-owned, 64-byte-aligned host memory with
/// `LiteRtCreateTensorBufferFromHostMemory`.
///
/// Host-memory buffers are opt-in because performance is model- and
/// accelerator-dependent: they can reduce lock/copy overhead for some strict
/// GPU models, but are slower for others. [hostMemory] is native-only; the web
/// implementation supports [managed] buffers exclusively.
enum TensorBufferMode { managed, hostMemory }

/// Ordered accelerator policy for building a [CompiledModel].
///
/// This is deliberately separate from [Accelerator]. An accelerator is a
/// hardware target, while a policy describes preference and fallback order;
/// an unordered `Set<Accelerator>` cannot distinguish an automatic choice
/// from an exact request.
enum CompiledModelPolicy {
  /// Package-recommended selection.
  ///
  /// In flutter_litert 3.9 this means a strict GPU request at
  /// [Precision.fp32] (on the web, at LiteRT.js's default precision unless
  /// one is set), with a complete CPU-only retry when GPU construction
  /// fails. It does not first request a mixed `{gpu, cpu}` graph. NPU is
  /// intentionally excluded because availability and correctness remain
  /// device- and model-specific.
  ///
  /// Auto is a construction policy, not a correctness test or benchmark. A
  /// model that compiles can still be numerically unsuitable for a backend;
  /// validate production models separately with `verifyCompiledModel`.
  auto,

  /// CPU only.
  cpu,

  /// GPU compilation with no complete CPU retry.
  ///
  /// "Strict" here describes the requested accelerator set and fallback
  /// policy. Use `CompiledModel.isFullyAccelerated` to inspect whether the
  /// runtime placed the whole graph on an accelerator.
  gpu,

  /// Request a mixed `{gpu, cpu}` graph, then retry the whole model CPU-only
  /// if construction fails.
  gpuWithCpuFallback,

  /// NPU compilation with no complete CPU retry.
  npu,

  /// Request a mixed `{npu, cpu}` graph, then retry the whole model CPU-only
  /// if construction fails.
  ///
  /// NPU is experimental and must be validated per model and target device.
  npuWithCpuFallback,
}

/// Tensor storage for LiteRT's GPU accelerator, sent as its
/// `buffer_storage_type` GPU option.
///
/// LiteRT 2.3 and 2.4.1 (`litert/c/litert_common.h`,
/// `LiteRtDelegateBufferStorageType`, unchanged between them) define
/// Default = 0, Buffer = 1 and Texture2D = 2, but its GPU delegate
/// (`litert/runtime/accelerators/gpu/ml_drift_delegate_create.cc`) only checks
/// for Buffer: Texture2D behaves like Default, so it is not offered here.
///
/// The GPU accelerators this plugin bundles pass it to the GPU delegate; its
/// effect was checked on Android only. Buffer storage works around some GPU
/// driver bugs and causes others, so choose it per device and verify the
/// outputs there; see the README's "GPU storage type and backend" section.
enum GpuStorageType {
  /// The GPU delegate picks the storage for the device. Sends nothing.
  auto,

  /// Buffer storage for every tensor: `buffer_storage_type = 1`.
  buffer,
}

/// GPU API used by Android's OpenCL/OpenGL accelerator, sent as its `backend`
/// GPU option.
///
/// LiteRT 2.3 (`litert/c/litert_common.h`, `LiteRtGpuBackend`, identical at
/// tags v2.3.0, v2.3.2 and v2.4.1) defines Automatic = 0, OpenCl = 1, WebGpu = 2 and
/// OpenGl = 3. Of the accelerators this plugin bundles, only Android's
/// (`libLiteRtClGlAccelerator.so`,
/// `litert/runtime/accelerators/gpu/ml_drift_cl_gl_accelerator.cc`) reads it,
/// and it treats every value other than OpenGl as OpenCL, so WebGpu is not
/// offered. The bundled Metal (iOS, macOS) and WebGPU (Windows, Linux)
/// accelerators have one API each and ignore the option, so when the policy
/// uses the GPU, a value other than [auto] throws [UnsupportedError] there
/// and on the web.
enum GpuBackend {
  /// OpenCL, or OpenGL ES when the device has no OpenCL. Sends nothing.
  auto,

  /// OpenCL only: `backend = 1`. Compilation fails on a device without
  /// OpenCL instead of switching to OpenGL ES.
  openCl,

  /// OpenGL ES: `backend = 3`. LiteRT's own comment on the value
  /// (`litert/c/litert_common.h`, tags v2.3.2 and v2.4.1) reads:
  ///
  /// ```c
  /// kLiteRtGpuBackendOpenGl = 3,  // Experimental, do not use.
  /// ```
  openGl,
}

/// On-disk cache for GPU kernels compiled by LiteRT.
///
/// Without it, every [CompiledModel] load recompiles the GPU kernels, which
/// can take over a second for a small model. With it, later loads of the same
/// model reuse the serialized programs.
///
/// Only native GPU compilation uses this; it is ignored on CPU and NPU, on the
/// web, and by runtimes that do not forward GPU options (for example the
/// Play services GPU runtime may not honour it).
///
/// [directory] must be absolute, neither [directory] nor [key] may be empty
/// or contain double quotes or line breaks, and [key] may not contain `/` or
/// `\`. These are checked, and [directory] is created, before the first
/// compile attempt, so a bad setting throws ([ArgumentError], or a
/// `FileSystemException` when the directory cannot be created) even under a
/// policy with a CPU fallback.
class GpuCompilationCache {
  /// Creates a GPU compilation cache setting.
  const GpuCompilationCache({
    required this.directory,
    required this.key,
    this.programCache = true,
  });

  /// Absolute directory that holds the cache files. Created if missing.
  ///
  /// Use a directory inside the app's cache directory.
  final String directory;

  /// Identifies the model in the cache. Change it whenever the model changes,
  /// for example by including a model version or content hash.
  ///
  /// LiteRT names the cache file after it, so it must not contain `/` or `\`.
  final String key;

  /// Whether compiled programs are serialized to [directory]. When false,
  /// nothing is written to or read from [directory]; it is still created.
  final bool programCache;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GpuCompilationCache &&
          directory == other.directory &&
          key == other.key &&
          programCache == other.programCache;

  @override
  int get hashCode => Object.hash(directory, key, programCache);

  @override
  String toString() =>
      'GpuCompilationCache(directory: $directory, key: $key, '
      'programCache: $programCache)';
}

/// How LiteRT's CPU accelerator executes CPU ops, sent as the `kernel_mode`
/// CPU option.
///
/// Mirrors `LiteRtCpuKernelMode` in LiteRT 2.4.1
/// (`litert/c/options/litert_cpu_options.h`) and C++
/// `CpuOptions::SetKernelMode` (`litert/cc/options/litert_cpu_options.h`).
/// `kLiteRtCpuKernelModeXnnpack`, a "legacy source-compatible alias for the
/// delegate mode", is not repeated here.
enum CpuKernelMode {
  /// `kLiteRtCpuKernelModeDelegate` (0): "Use the CPU delegate pipeline. This
  /// is the default CPU mode. XNNPACK delegates CPU ops, and an enabled
  /// YNNPACK delegate runs first when it was compiled into the runtime."
  delegate,

  /// `kLiteRtCpuKernelModeReference` (1): "Use LiteRT's built-in reference
  /// kernels instead of CPU delegates."
  reference,

  /// `kLiteRtCpuKernelModeBuiltin` (2): "Use LiteRT's built-in optimized
  /// kernels instead of CPU delegates."
  builtin,
}

/// Options for LiteRT's CPU accelerator, sent as the `cpu_options` opaque
/// options of the compilation.
///
/// Mirrors Kotlin `CompiledModel.CpuOptions` (`numThreads`, `xnnPackFlags`,
/// `xnnPackWeightCachePath`) and the rest of C++ `litert::CpuOptions` in
/// LiteRT 2.4.1 (`SetKernelMode`, `SetEnableYNNPack`,
/// `SetHintFullyDelegatedToSingleDelegate`). Every field defaults to null,
/// which sends nothing and leaves LiteRT's own default in place. With every
/// field null nothing is sent at all, as before this class existed.
///
/// Like Kotlin, the options are sent whatever the accelerator set; LiteRT's
/// CPU accelerator reads them when it runs (CPU policies, CPU fallbacks and
/// mixed `{gpu, cpu}` or `{npu, cpu}` graphs).
///
/// On the web only [numThreads] is supported (LiteRT.js 2.6.0
/// `cpuOptions.numThreads`); any other field throws [UnsupportedError].
/// `SetXNNPackWeightCacheFileDescriptor` is not offered: Dart has no portable
/// way to hand a raw file descriptor to native code.
class CpuOptions {
  /// Creates CPU accelerator options. Null fields send nothing.
  const CpuOptions({
    this.numThreads,
    this.xnnPackFlags,
    this.xnnPackWeightCachePath,
    this.kernelMode,
    this.enableYnnpack,
    this.hintFullyDelegatedToSingleDelegate,
  });

  /// Number of CPU threads (`num_threads`). C++ `CpuOptions::SetNumThreads`:
  /// "Sets the number of threads for the CPU backend." Must not be negative.
  ///
  /// On the web this is LiteRT.js `cpuOptions.numThreads`, which LiteRT.js
  /// otherwise sets to its own default thread count.
  final int? numThreads;

  /// XNNPack flags (`flags`), a `uint32_t` of `TFLITE_XNNPACK_DELEGATE_FLAG_*`
  /// bits. `LrtSetCpuOptionsXNNPackFlags`: "Sets the XNNPack flags used by
  /// XNNPACK in delegate mode." Must fit in 32 bits unsigned.
  final int? xnnPackFlags;

  /// XNNPack weight cache file (`weight_cache_file_path`).
  /// `LrtSetCpuOptionsXnnPackWeightCachePath`: "Sets the XNNPack weight cache
  /// file path used by XNNPACK in delegate mode." Must not be empty or
  /// contain double quotes or line breaks.
  final String? xnnPackWeightCachePath;

  /// CPU kernel mode (`kernel_mode`). See [CpuKernelMode].
  final CpuKernelMode? kernelMode;

  /// `enable_ynnpack`. C++ `CpuOptions::SetEnableYNNPack`: "Enables YNNPACK
  /// to delegate supported ops before XNNPACK. Requires a build with
  /// `--define litert_enable_ynnpack=true`; otherwise XNNPACK is used."
  final bool? enableYnnpack;

  /// `hint_fully_delegated_to_single_delegate`.
  /// `LrtSetCpuOptionsHintFullyDelegatedToSingleDelegate`: "Sets whether to
  /// hint at fully delegating to a single delegate."
  final bool? hintFullyDelegatedToSingleDelegate;

  /// Whether every field is null, so nothing would be sent.
  bool get isEmpty =>
      numThreads == null &&
      xnnPackFlags == null &&
      xnnPackWeightCachePath == null &&
      kernelMode == null &&
      enableYnnpack == null &&
      hintFullyDelegatedToSingleDelegate == null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CpuOptions &&
          numThreads == other.numThreads &&
          xnnPackFlags == other.xnnPackFlags &&
          xnnPackWeightCachePath == other.xnnPackWeightCachePath &&
          kernelMode == other.kernelMode &&
          enableYnnpack == other.enableYnnpack &&
          hintFullyDelegatedToSingleDelegate ==
              other.hintFullyDelegatedToSingleDelegate;

  @override
  int get hashCode => Object.hash(
    numThreads,
    xnnPackFlags,
    xnnPackWeightCachePath,
    kernelMode,
    enableYnnpack,
    hintFullyDelegatedToSingleDelegate,
  );

  @override
  String toString() =>
      'CpuOptions(numThreads: $numThreads, xnnPackFlags: $xnnPackFlags, '
      'xnnPackWeightCachePath: $xnnPackWeightCachePath, '
      'kernelMode: $kernelMode, enableYnnpack: $enableYnnpack, '
      'hintFullyDelegatedToSingleDelegate: '
      '$hintFullyDelegatedToSingleDelegate)';
}

/// GPU priority, sent as the `priority` GPU option.
///
/// Mirrors `LiteRtGpuPriority` (`litert/c/litert_common.h`, LiteRT 2.4.1) and
/// Kotlin `GpuOptions.Priority`. `kLiteRtGpuPriorityDefault` (0) is
/// [GpuOptions.priority] left null. `LrtSetGpuOptionsGpuPriority`: "Low
/// priority helps to unblock UI workloads. WARNING: This is an experimental
/// feature and subject to change."
enum GpuPriority {
  /// `kLiteRtGpuPriorityLow` (1).
  low,

  /// `kLiteRtGpuPriorityNormal` (2).
  normal,

  /// `kLiteRtGpuPriorityHigh` (3).
  high,
}

/// How a synchronous GPU run waits for the GPU, sent as the `wait_type` GPU
/// option.
///
/// Mirrors `LiteRtGpuWaitType` (`litert/c/litert_common.h`, LiteRT 2.4.1).
/// `kLiteRtGpuWaitTypeDefault` (0, "Wait type will be automatically
/// determined by the delegate") is [GpuOptions.waitType] left null.
enum GpuWaitType {
  /// `kLiteRtGpuWaitTypePassive` (1): "Blocked waiting for GPU to finish."
  passive,

  /// `kLiteRtGpuWaitTypeActive` (2): "Active busy-waiting for GPU to finish."
  active,

  /// `kLiteRtGpuWaitTypeDoNotWait` (3): "Do not wait for GPU to finish.
  /// Relies on other synchronization ways like barriers or in-order queue. As
  /// it's for backward compatibility, not recommended for new use cases. Use
  /// asynchronous execution mode instead."
  doNotWait,
}

/// Further options for LiteRT's GPU accelerator, added to the `gpu_options`
/// opaque options next to [CompiledModelConfig.precision],
/// [CompiledModelConfig.gpuStorageType], [CompiledModelConfig.gpuBackend]
/// and [CompiledModelConfig.gpuCache].
///
/// Every field mirrors a setter of `litert/c/options/litert_gpu_options.h`
/// in LiteRT 2.4.1 (quoted on each field) and is written under the key that
/// LiteRT's own encoder (`LrtGetOpaqueGpuOptionsData`) uses. The fields
/// Kotlin `CompiledModel.GpuOptions` has keep its names. Null fields send
/// nothing, so LiteRT's default applies; with every field null nothing is
/// added, as before this class existed.
///
/// Which options take effect depends on the GPU accelerator: Android uses
/// OpenCL or OpenGL ES, Windows and Linux WebGPU, iOS and macOS Metal. For
/// example [useMetalArgumentBuffers] and [enableMetalResidencySet] are read by
/// Metal only, [numThreadsToUpload] and [numThreadsToCompile] by WebGPU only.
/// An option the accelerator does not read is ignored, as in LiteRT.
///
/// Like the other GPU settings these are used only when the policy uses the
/// GPU. On the web, where LiteRT.js 2.6.0 takes only a GPU precision, a
/// non-empty [GpuOptions] throws [UnsupportedError] when the policy uses the
/// GPU.
///
/// Not offered: `LrtSetGpuAcceleratorCompilationOptionsProgramCacheFd` and
/// `WeightCacheFd` (Dart has no portable way to hand a raw file descriptor to
/// native code; [GpuCompilationCache] covers the directory form) and
/// `LrtSetGpuAcceleratorCompilationOptionsSharedTensorMaps` ("This API is not
/// ABI-stable and only for internal usage").
class GpuOptions {
  /// Creates further GPU accelerator options. Null fields send nothing.
  const GpuOptions({
    this.constantTensorSharing,
    this.infiniteFloatCapping,
    this.benchmarkMode,
    this.allowSrcQuantizedFcConvOps,
    this.hintWaitingForCompletion,
    this.kernelBatchSize,
    this.preferTextureWeights,
    this.serializeExternalTensors,
    this.externalTensorsMode,
    this.externalTensorPatterns,
    this.priority,
    this.madviseOriginalSharedTensors,
    this.numStepsOfCommandBufferPreparations,
    this.useMetalArgumentBuffers,
    this.enableMetalResidencySet,
    this.waitType,
    this.preferredDeviceSubstr,
    this.hintFullyDelegatedToSingleDelegate,
    this.numThreadsToUpload,
    this.numThreadsToCompile,
    this.convertWeightsOnGpu,
    this.waitForWeightsConversionComplete,
    this.disableShaderOptimization,
    this.cacheCompiledProgramsOnly,
    this.bufferStorageTensorPatterns,
    this.useIrModel,
    this.enableFastTuning,
    this.enableOpProfiling,
    this.enableOpProfilingDetailedReport,
    this.debugDelegatePartition,
    this.debugFirstDelegateNodeIndex,
    this.debugLastDelegateNodeIndex,
  });

  /// `enable_constant_tensors_sharing`. `LrtSetGpuOptionsConstantTensorsSharing`:
  /// "Enables the GPU accelerator constant tensor sharing to enable sharing
  /// of constant tensors between different subgraphs."
  final bool? constantTensorSharing;

  /// `enable_infinite_float_capping`. `LrtSetGpuOptionsInfiniteFloatCapping`:
  /// "Enables the GPU accelerator infinite float capping to enforce capping
  /// inf/-inf to max float values for the softmax input and padding".
  final bool? infiniteFloatCapping;

  /// `benchmark_mode`. `LrtSetGpuOptionsBenchmarkMode`: "Enables the GPU
  /// accelerator benchmark mode. This will disable some optimizations that
  /// are not needed for benchmarking."
  final bool? benchmarkMode;

  /// `allow_src_quantized_fc_conv_ops`.
  /// `LrtSetGpuAcceleratorCompilationOptionsAllowSrcQuantizedFcConvOps`:
  /// "This enables dynamic range quantization of the input tensor for large
  /// sized fully connected and convolution operations, if the device supports
  /// it. This will result in accuracy loss, since the input tensor will be
  /// quantized to 8-bit. Turning this on will also increase the
  /// initialization time to calculate some extra constant tensor.
  /// `enable_constant_tensors_sharing` must be true to use this."
  final bool? allowSrcQuantizedFcConvOps;

  /// `hint_waiting_for_completion`.
  /// `LrtSetGpuAcceleratorRuntimeOptionsHintWaitingForCompletion`: "If true,
  /// the delegate hints waiting for completion. This is for some backends,
  /// for example OpenCL on Mali, to wait for the enqueued commands to be
  /// completed after each invoke."
  final bool? hintWaitingForCompletion;

  /// `kernel_batch_size`. `LrtSetGpuAcceleratorRuntimeOptionsKernelBatchSize`:
  /// "Sets the GPU kernel batch size for one flush."
  final int? kernelBatchSize;

  /// `prefer_texture_weights`.
  /// `LrtSetGpuAcceleratorCompilationOptionsPreferTextureWeights`: "If true,
  /// the delegate will prefer to use textures rather than buffers for
  /// weights. Use option when weights in texture has better performance."
  final bool? preferTextureWeights;

  /// `serialize_external_tensors`.
  /// `LrtSetGpuAcceleratorCompilationOptionsSerializeExternalTensors`: "Set to
  /// true to serialize immutable external tensors. By default only the
  /// non-external tensors are serialized."
  final bool? serializeExternalTensors;

  /// `external_tensors_mode`. `LrtSetGpuOptionsExternalTensorsMode`: "Set to
  /// true to run in external tensors mode. This allows GPU Accelerator to
  /// always use external tensors (PHWC4 format) as inputs and outputs. This
  /// mode mostly gives a slightly lower performance but it reduces additional
  /// GPU-GPU copies for input and output tensors. WARNING: This is an
  /// experimental feature and subject to change."
  final bool? externalTensorsMode;

  /// `external_tensor_patterns`. `LrtAddGpuOptionsExternalTensorPattern`
  /// (called once per pattern): "Add a prefix pattern to match external
  /// tensors. When ExternalTensorsMode is not used (default behavior), all
  /// input and output tensors requires PHWC4 layout conversion. This pattern
  /// is useful for state tensors to reduce the layout conversion. For
  /// example, if the prefix pattern is "kv_cache_", then all tensors whose
  /// names begin with "kv_cache_" will be exempted."
  ///
  /// Kotlin's `externalTensorPattern` takes one pattern; this takes a list,
  /// like the C API. Patterns must not be empty or contain double quotes or
  /// line breaks.
  final List<String>? externalTensorPatterns;

  /// `priority`. See [GpuPriority].
  final GpuPriority? priority;

  /// `madvise_original_shared_tensors`.
  /// `LrtSetGpuAcceleratorCompilationOptionsMadviseOriginalSharedTensors`:
  /// "Sets whether to madvise the original shared tensors after use. Note
  /// that this boolean flag is to disable madvise which is enabled by
  /// default."
  final bool? madviseOriginalSharedTensors;

  /// `num_steps_of_command_buffer_preparations`.
  /// `LrtSetGpuAcceleratorRuntimeOptionsNumStepsOfCommandBufferPreparations`:
  /// "Sets the number of steps of command buffer preparations."
  final int? numStepsOfCommandBufferPreparations;

  /// `use_metal_argument_buffers` (Metal: iOS and macOS).
  /// `LrtSetGpuOptionsUseMetalArgumentBuffers`: "Sets whether to use Metal
  /// argument buffers."
  final bool? useMetalArgumentBuffers;

  /// `enable_metal_residency_set` (Metal: iOS and macOS).
  /// `LrtSetGpuOptionsMetalResidencySet`: "Sets whether to use
  /// MTLResidencySet to prevent memory swapping on Metal backend. Requires
  /// macOS 15.0+ or iOS 18.0+. Residency can be toggled via run options. If
  /// not specified, residency is unchanged."
  final bool? enableMetalResidencySet;

  /// `wait_type`. See [GpuWaitType].
  final GpuWaitType? waitType;

  /// `preferred_device_substr`.
  /// `LrtSetGpuAcceleratorRuntimeOptionsPreferredDeviceSubstr`: "Sets the
  /// preferred device substring." Must not be empty or contain double quotes
  /// or line breaks.
  final String? preferredDeviceSubstr;

  /// `hint_fully_delegated_to_single_delegate`.
  /// `LrtSetGpuOptionsHintFullyDelegatedToSingleDelegate`: "This is an
  /// ADVANCED option and should only be set if every subgraph is known to be
  /// fully delegated to a single delegate. This flag can be used to skip
  /// unnecessary memory allocations."
  final bool? hintFullyDelegatedToSingleDelegate;

  /// `num_threads_to_upload` (WebGPU: Windows and Linux).
  /// `LrtSetGpuAcceleratorRuntimeOptionsNumThreadsToUpload`: "Sets the number
  /// of threads for webgpu upload."
  final int? numThreadsToUpload;

  /// `num_threads_to_compile` (WebGPU: Windows and Linux).
  /// `LrtSetGpuAcceleratorRuntimeOptionsNumThreadsToCompile`: "Sets the
  /// number of threads for webgpu kernel shader compilation."
  final int? numThreadsToCompile;

  /// `convert_weights_on_gpu`.
  /// `LrtSetGpuAcceleratorRuntimeOptionsConvertWeightsOnGpu`: "Sets whether
  /// to convert weights on GPU. It's an experimental feature."
  final bool? convertWeightsOnGpu;

  /// `wait_for_weights_conversion_complete`.
  /// `LrtSetGpuAcceleratorRuntimeOptionsWaitForWeightsConversionComplete`:
  /// "Sets whether to wait for weights conversion on GPU complete. It's an
  /// experimental feature and should only be used when converting weights on
  /// GPU."
  final bool? waitForWeightsConversionComplete;

  /// `disable_shader_optimization`.
  /// `LrtSetGpuAcceleratorCompilationOptionsDisableShaderOptimization`: "Sets
  /// whether to disable Vulkan kernel shader optimization."
  final bool? disableShaderOptimization;

  /// `cache_only_compiled_programs`.
  /// `LrtSetGpuAcceleratorCompilationOptionsCacheCompiledProgramsOnly`: "If
  /// true, only the compiled programs will be cached. If false, gpu graph
  /// info including work group sizes (and all compiled programs depending on
  /// backend) will be cached." Used with [CompiledModelConfig.gpuCache].
  final bool? cacheCompiledProgramsOnly;

  /// `buffer_storage_tensor_patterns`.
  /// `LrtAddGpuOptionsBufferStorageTensorPattern` (called once per pattern):
  /// "Add a prefix pattern to match buffer storage tensors. When this pattern
  /// is matched, the tensor will use buffer storage type. WARNING: This is an
  /// experimental feature and subject to change." Patterns must not be empty
  /// or contain double quotes or line breaks.
  final List<String>? bufferStorageTensorPatterns;

  /// `use_ir_model`. `LrtSetGpuOptionsUseIrModel`: "If true, the accelerator
  /// initializes via the IrModel pipeline instead of the legacy GraphFloat32
  /// pipeline. Both pipelines are always compiled and linked, the selection
  /// happens at runtime."
  final bool? useIrModel;

  /// `enable_fast_tuning`. `LrtSetGpuOptionsEnableFastTuning`: "If true,
  /// tuning is faster but the resulting inference can be slower. This trades
  /// steady-state performance for initialization time."
  final bool? enableFastTuning;

  /// `enable_op_profiling`. `LrtSetGpuOptionsEnableOpProfiling`: "Enables
  /// per-op profiling."
  final bool? enableOpProfiling;

  /// `enable_op_profiling_detailed_report`.
  /// `LrtSetGpuOptionsEnableOpProfilingDetailedReport`: "Enables the detailed
  /// report of the per-op profiling."
  final bool? enableOpProfilingDetailedReport;

  /// `debug_delegate_partition`. `LrtSetGpuOptionsDebugDelegatePartition`:
  /// "If true, only the node range of `debug_first_delegate_node_index` and
  /// `debug_last_delegate_node_index` is delegated. NOTE: This is for
  /// debugging purposes, e.g. to bisect which node breaks delegation."
  final bool? debugDelegatePartition;

  /// `debug_first_delegate_node_index`.
  /// `LrtSetGpuOptionsDebugFirstDelegateNodeIndex`: "Sets the index of the
  /// first node that could be delegated. Only used when
  /// `debug_delegate_partition` is true."
  final int? debugFirstDelegateNodeIndex;

  /// `debug_last_delegate_node_index`.
  /// `LrtSetGpuOptionsDebugLastDelegateNodeIndex`: "Sets the index of the
  /// last node that could be delegated. Only used when
  /// `debug_delegate_partition` is true."
  final int? debugLastDelegateNodeIndex;

  List<Object?> get _fields => [
    constantTensorSharing,
    infiniteFloatCapping,
    benchmarkMode,
    allowSrcQuantizedFcConvOps,
    hintWaitingForCompletion,
    kernelBatchSize,
    preferTextureWeights,
    serializeExternalTensors,
    externalTensorsMode,
    externalTensorPatterns,
    priority,
    madviseOriginalSharedTensors,
    numStepsOfCommandBufferPreparations,
    useMetalArgumentBuffers,
    enableMetalResidencySet,
    waitType,
    preferredDeviceSubstr,
    hintFullyDelegatedToSingleDelegate,
    numThreadsToUpload,
    numThreadsToCompile,
    convertWeightsOnGpu,
    waitForWeightsConversionComplete,
    disableShaderOptimization,
    cacheCompiledProgramsOnly,
    bufferStorageTensorPatterns,
    useIrModel,
    enableFastTuning,
    enableOpProfiling,
    enableOpProfilingDetailedReport,
    debugDelegatePartition,
    debugFirstDelegateNodeIndex,
    debugLastDelegateNodeIndex,
  ];

  /// Whether every field is null, so nothing would be sent.
  bool get isEmpty => _fields.every((field) => field == null);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! GpuOptions) return false;
    final a = _fields;
    final b = other._fields;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x is List<String> && y is List<String>) {
        if (x.length != y.length) return false;
        for (var j = 0; j < x.length; j++) {
          if (x[j] != y[j]) return false;
        }
      } else if (x != y) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
    _fields.map(
      (field) => field is List<String> ? Object.hashAll(field) : field,
    ),
  );

  @override
  String toString() {
    const names = [
      'constantTensorSharing',
      'infiniteFloatCapping',
      'benchmarkMode',
      'allowSrcQuantizedFcConvOps',
      'hintWaitingForCompletion',
      'kernelBatchSize',
      'preferTextureWeights',
      'serializeExternalTensors',
      'externalTensorsMode',
      'externalTensorPatterns',
      'priority',
      'madviseOriginalSharedTensors',
      'numStepsOfCommandBufferPreparations',
      'useMetalArgumentBuffers',
      'enableMetalResidencySet',
      'waitType',
      'preferredDeviceSubstr',
      'hintFullyDelegatedToSingleDelegate',
      'numThreadsToUpload',
      'numThreadsToCompile',
      'convertWeightsOnGpu',
      'waitForWeightsConversionComplete',
      'disableShaderOptimization',
      'cacheCompiledProgramsOnly',
      'bufferStorageTensorPatterns',
      'useIrModel',
      'enableFastTuning',
      'enableOpProfiling',
      'enableOpProfilingDetailedReport',
      'debugDelegatePartition',
      'debugFirstDelegateNodeIndex',
      'debugLastDelegateNodeIndex',
    ];
    final fields = _fields;
    final set = <String>[
      for (var i = 0; i < names.length; i++)
        if (fields[i] != null) '${names[i]}: ${fields[i]}',
    ];
    return 'GpuOptions(${set.join(', ')})';
  }
}

/// Per-accelerator delegation metrics of a compiled model.
///
/// Mirrors C++ `litert::CompiledModel::AcceleratorDelegationMetrics` and the
/// `LiteRtGetAcceleratorDelegationMetrics*` getters of LiteRT 2.4.1
/// (`litert/c/litert_compiled_model.h`).
class AcceleratorDelegationMetrics {
  /// Creates per-accelerator delegation metrics.
  const AcceleratorDelegationMetrics({
    required this.acceleratorName,
    required this.hardwareType,
    required this.delegatedNodeCount,
    required this.partitionCount,
  });

  /// "the name of the registered hardware accelerator (e.g.
  /// "NpuAccelerator", "LiteRT GPU", "CpuAccelerator")."
  final String acceleratorName;

  /// "the bitfield of hardware accelerator types supported by this
  /// accelerator" (`LiteRtHwAcceleratorSet`), as a set. Bits this package
  /// has no [Accelerator] for are left out.
  final Set<Accelerator> hardwareType;

  /// "the number of original model operations absorbed/delegated to this
  /// accelerator."
  final int delegatedNodeCount;

  /// "the number of contiguous delegated subgraphs (delegate kernel nodes in
  /// the execution plan) created for this accelerator. Multiple original
  /// model operations may be fused into a single partition."
  final int partitionCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AcceleratorDelegationMetrics &&
          acceleratorName == other.acceleratorName &&
          hardwareType.length == other.hardwareType.length &&
          hardwareType.containsAll(other.hardwareType) &&
          delegatedNodeCount == other.delegatedNodeCount &&
          partitionCount == other.partitionCount;

  @override
  int get hashCode => Object.hash(
    acceleratorName,
    Object.hashAllUnordered(hardwareType),
    delegatedNodeCount,
    partitionCount,
  );

  @override
  String toString() =>
      'AcceleratorDelegationMetrics(acceleratorName: $acceleratorName, '
      'hardwareType: $hardwareType, delegatedNodeCount: $delegatedNodeCount, '
      'partitionCount: $partitionCount)';
}

/// Delegation metrics of a compiled model: how much of the graph each
/// accelerator took.
///
/// Mirrors C++ `litert::CompiledModel::DelegationMetrics` and
/// `LiteRtCompiledModelGetDelegationMetrics` of LiteRT 2.4.1
/// (`litert/c/litert_compiled_model.h`).
class DelegationMetrics {
  /// Creates delegation metrics.
  const DelegationMetrics({
    required this.totalNodeCount,
    required this.accelerators,
  });

  /// "the total number of operations in the graph across active subgraphs
  /// before delegation."
  final int totalNodeCount;

  /// One entry per accelerator that took part.
  final List<AcceleratorDelegationMetrics> accelerators;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DelegationMetrics ||
        totalNodeCount != other.totalNodeCount ||
        accelerators.length != other.accelerators.length) {
      return false;
    }
    for (var i = 0; i < accelerators.length; i++) {
      if (accelerators[i] != other.accelerators[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(totalNodeCount, Object.hashAll(accelerators));

  @override
  String toString() =>
      'DelegationMetrics(totalNodeCount: $totalNodeCount, '
      'accelerators: $accelerators)';
}

/// Value configuration for policy-based [CompiledModel] construction.
///
/// Use this with `CompiledModel.fromFileWithConfig`,
/// `CompiledModel.fromBufferWithConfig`, or
/// `CompiledModel.fromBufferWithConfigAsync`. The existing low-level
/// constructors that accept an exact `Set<Accelerator>` remain available for
/// advanced combinations and retain their original semantics.
class CompiledModelConfig {
  /// Ordered accelerator selection and fallback policy.
  final CompiledModelPolicy policy;

  /// GPU precision: [requestedPrecision], or [Precision.fp32] when the
  /// caller left it unset.
  ///
  /// This is retained for CPU and NPU policies so a single immutable config
  /// can move between policies without losing the user's precision choice.
  /// Those backends do not currently expose a configurable precision.
  Precision get precision => _precision ?? Precision.fp32;

  /// The precision the caller passed, or null when it was left unset.
  ///
  /// Native platforms compile an unset precision as [Precision.fp32]. On the
  /// web, an unset precision leaves WebGPU at LiteRT.js's own default, which
  /// is fp16 when the GPU supports `shader-f16` and fp32 otherwise.
  Precision? get requestedPrecision => _precision;

  final Precision? _precision;

  /// Tensor buffer allocation mode.
  final TensorBufferMode tensorBufferMode;

  /// Optional on-disk GPU kernel cache. Ignored when the policy does not use
  /// the GPU (cpu, npu, npuWithCpuFallback) and on the web.
  ///
  /// The [CompiledModelConfig.cpu], [CompiledModelConfig.npu] and
  /// [CompiledModelConfig.npuWithCpuFallback] constructors leave it null,
  /// while the unnamed constructor and [copyWith] keep it for any policy.
  final GpuCompilationCache? gpuCache;

  /// Tensor storage for the GPU accelerator. Ignored, like [gpuCache], when
  /// the policy does not use the GPU; a value other than
  /// [GpuStorageType.auto] throws [UnsupportedError] on the web.
  final GpuStorageType gpuStorageType;

  /// GPU API for Android's GPU accelerator. Ignored, like [gpuCache], when
  /// the policy does not use the GPU; when it does, a value other than
  /// [GpuBackend.auto] throws [UnsupportedError] on other platforms. See
  /// [GpuBackend].
  final GpuBackend gpuBackend;

  /// Options for LiteRT's CPU accelerator, or null to send none. See
  /// [CpuOptions]. Kept by every constructor, since the CPU accelerator also
  /// runs CPU fallbacks and the CPU part of mixed graphs.
  final CpuOptions? cpuOptions;

  /// Further options for LiteRT's GPU accelerator, or null to send none.
  /// Ignored, like [gpuCache], when the policy does not use the GPU. See
  /// [GpuOptions].
  ///
  /// The [CompiledModelConfig.cpu], [CompiledModelConfig.npu] and
  /// [CompiledModelConfig.npuWithCpuFallback] constructors leave it null.
  final GpuOptions? gpuOptions;

  /// Creates a policy-based CompiledModel configuration.
  const CompiledModelConfig({
    this.policy = CompiledModelPolicy.auto,
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
    this.cpuOptions,
    this.gpuOptions,
  }) : _precision = precision;

  /// Package-recommended accelerator selection.
  const CompiledModelConfig.auto({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
    this.cpuOptions,
    this.gpuOptions,
  }) : policy = CompiledModelPolicy.auto,
       _precision = precision;

  /// CPU-only compilation.
  const CompiledModelConfig.cpu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.cpuOptions,
  }) : policy = CompiledModelPolicy.cpu,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto,
       gpuOptions = null;

  /// Strict GPU compilation.
  const CompiledModelConfig.gpu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
    this.cpuOptions,
    this.gpuOptions,
  }) : policy = CompiledModelPolicy.gpu,
       _precision = precision;

  /// GPU-preferred compilation with a complete CPU retry.
  const CompiledModelConfig.gpuWithCpuFallback({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
    this.cpuOptions,
    this.gpuOptions,
  }) : policy = CompiledModelPolicy.gpuWithCpuFallback,
       _precision = precision;

  /// Strict NPU compilation.
  const CompiledModelConfig.npu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.cpuOptions,
  }) : policy = CompiledModelPolicy.npu,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto,
       gpuOptions = null;

  /// NPU-preferred compilation with a complete CPU retry.
  const CompiledModelConfig.npuWithCpuFallback({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.cpuOptions,
  }) : policy = CompiledModelPolicy.npuWithCpuFallback,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto,
       gpuOptions = null;

  /// Exact accelerator set used for the policy's first construction attempt.
  Set<Accelerator> get primaryAccelerators => switch (policy) {
    CompiledModelPolicy.auto ||
    CompiledModelPolicy.gpu => const {Accelerator.gpu},
    CompiledModelPolicy.cpu => const {Accelerator.cpu},
    CompiledModelPolicy.gpuWithCpuFallback => const {
      Accelerator.gpu,
      Accelerator.cpu,
    },
    CompiledModelPolicy.npu => const {Accelerator.npu},
    CompiledModelPolicy.npuWithCpuFallback => const {
      Accelerator.npu,
      Accelerator.cpu,
    },
  };

  /// Whether a failed preferred compilation is retried as CPU-only.
  bool get allowsCpuFallback => switch (policy) {
    CompiledModelPolicy.auto ||
    CompiledModelPolicy.gpuWithCpuFallback ||
    CompiledModelPolicy.npuWithCpuFallback => true,
    _ => false,
  };

  /// Accelerator set used for a complete retry after primary construction
  /// fails, or null when the policy has no complete fallback.
  Set<Accelerator>? get fallbackAccelerators =>
      allowsCpuFallback ? const {Accelerator.cpu} : null;

  /// Returns a copy with the supplied fields replaced.
  ///
  /// A new [policy] does not clear [gpuCache]: a policy without the GPU
  /// ignores it, and switching back to a GPU policy uses it again. Pass
  /// [clearGpuCache] to drop it. [gpuStorageType] and [gpuBackend] are kept
  /// the same way; pass their `auto` value to reset them. [cpuOptions] and
  /// [gpuOptions] are kept too; pass [clearCpuOptions] or [clearGpuOptions]
  /// to drop them.
  CompiledModelConfig copyWith({
    CompiledModelPolicy? policy,
    Precision? precision,
    TensorBufferMode? tensorBufferMode,
    GpuCompilationCache? gpuCache,
    bool clearGpuCache = false,
    GpuStorageType? gpuStorageType,
    GpuBackend? gpuBackend,
    CpuOptions? cpuOptions,
    bool clearCpuOptions = false,
    GpuOptions? gpuOptions,
    bool clearGpuOptions = false,
  }) {
    return CompiledModelConfig(
      policy: policy ?? this.policy,
      precision: precision ?? _precision,
      tensorBufferMode: tensorBufferMode ?? this.tensorBufferMode,
      gpuCache: clearGpuCache ? null : (gpuCache ?? this.gpuCache),
      gpuStorageType: gpuStorageType ?? this.gpuStorageType,
      gpuBackend: gpuBackend ?? this.gpuBackend,
      cpuOptions: clearCpuOptions ? null : (cpuOptions ?? this.cpuOptions),
      gpuOptions: clearGpuOptions ? null : (gpuOptions ?? this.gpuOptions),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CompiledModelConfig &&
            policy == other.policy &&
            _precision == other._precision &&
            tensorBufferMode == other.tensorBufferMode &&
            gpuCache == other.gpuCache &&
            gpuStorageType == other.gpuStorageType &&
            gpuBackend == other.gpuBackend &&
            cpuOptions == other.cpuOptions &&
            gpuOptions == other.gpuOptions;
  }

  @override
  int get hashCode => Object.hash(
    policy,
    _precision,
    tensorBufferMode,
    gpuCache,
    gpuStorageType,
    gpuBackend,
    cpuOptions,
    gpuOptions,
  );

  @override
  String toString() {
    final requested = _precision;
    final precisionText = requested == null
        ? 'unset'
        : 'Precision.${requested.name}';
    return 'CompiledModelConfig('
        'policy: CompiledModelPolicy.${policy.name}, '
        'precision: $precisionText, '
        'tensorBufferMode: TensorBufferMode.${tensorBufferMode.name}, '
        'gpuCache: $gpuCache, '
        'gpuStorageType: GpuStorageType.${gpuStorageType.name}, '
        'gpuBackend: GpuBackend.${gpuBackend.name}'
        '${cpuOptions == null ? '' : ', cpuOptions: $cpuOptions'}'
        '${gpuOptions == null ? '' : ', gpuOptions: $gpuOptions'})';
  }
}
