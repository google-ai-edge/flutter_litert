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
/// LiteRT 2.3 (`litert/c/litert_common.h`, `LiteRtDelegateBufferStorageType`)
/// defines Default = 0, Buffer = 1 and Texture2D = 2, but its GPU delegate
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
/// tags v2.3.0 and v2.3.2) defines Automatic = 0, OpenCl = 1, WebGpu = 2 and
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
  /// (`litert/c/litert_common.h`, tag v2.3.2) reads:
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

  /// Creates a policy-based CompiledModel configuration.
  const CompiledModelConfig({
    this.policy = CompiledModelPolicy.auto,
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
  }) : _precision = precision;

  /// Package-recommended accelerator selection.
  const CompiledModelConfig.auto({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
  }) : policy = CompiledModelPolicy.auto,
       _precision = precision;

  /// CPU-only compilation.
  const CompiledModelConfig.cpu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
  }) : policy = CompiledModelPolicy.cpu,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto;

  /// Strict GPU compilation.
  const CompiledModelConfig.gpu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
  }) : policy = CompiledModelPolicy.gpu,
       _precision = precision;

  /// GPU-preferred compilation with a complete CPU retry.
  const CompiledModelConfig.gpuWithCpuFallback({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
    this.gpuCache,
    this.gpuStorageType = GpuStorageType.auto,
    this.gpuBackend = GpuBackend.auto,
  }) : policy = CompiledModelPolicy.gpuWithCpuFallback,
       _precision = precision;

  /// Strict NPU compilation.
  const CompiledModelConfig.npu({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
  }) : policy = CompiledModelPolicy.npu,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto;

  /// NPU-preferred compilation with a complete CPU retry.
  const CompiledModelConfig.npuWithCpuFallback({
    Precision? precision,
    this.tensorBufferMode = TensorBufferMode.managed,
  }) : policy = CompiledModelPolicy.npuWithCpuFallback,
       _precision = precision,
       gpuCache = null,
       gpuStorageType = GpuStorageType.auto,
       gpuBackend = GpuBackend.auto;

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
  /// the same way; pass their `auto` value to reset them.
  CompiledModelConfig copyWith({
    CompiledModelPolicy? policy,
    Precision? precision,
    TensorBufferMode? tensorBufferMode,
    GpuCompilationCache? gpuCache,
    bool clearGpuCache = false,
    GpuStorageType? gpuStorageType,
    GpuBackend? gpuBackend,
  }) {
    return CompiledModelConfig(
      policy: policy ?? this.policy,
      precision: precision ?? _precision,
      tensorBufferMode: tensorBufferMode ?? this.tensorBufferMode,
      gpuCache: clearGpuCache ? null : (gpuCache ?? this.gpuCache),
      gpuStorageType: gpuStorageType ?? this.gpuStorageType,
      gpuBackend: gpuBackend ?? this.gpuBackend,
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
            gpuBackend == other.gpuBackend;
  }

  @override
  int get hashCode => Object.hash(
    policy,
    _precision,
    tensorBufferMode,
    gpuCache,
    gpuStorageType,
    gpuBackend,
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
        'gpuBackend: GpuBackend.${gpuBackend.name})';
  }
}
