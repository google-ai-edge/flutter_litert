import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/compiled_model/compiled_model_native.dart'
    show buildGpuOptionsPayload;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GpuOptions payload', () {
    test('empty options add nothing', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          options: const GpuOptions(),
        ),
        isNull,
      );
      expect(const GpuOptions().isEmpty, isTrue);
    });

    test('every field, in the order of LiteRT 2.4.1 encoder', () {
      const options = GpuOptions(
        constantTensorSharing: true,
        infiniteFloatCapping: false,
        benchmarkMode: true,
        allowSrcQuantizedFcConvOps: true,
        hintWaitingForCompletion: false,
        kernelBatchSize: 8,
        preferTextureWeights: true,
        serializeExternalTensors: true,
        externalTensorsMode: false,
        externalTensorPatterns: ['emb.*', 'w_*'],
        priority: GpuPriority.high,
        madviseOriginalSharedTensors: true,
        numStepsOfCommandBufferPreparations: 3,
        useMetalArgumentBuffers: true,
        enableMetalResidencySet: false,
        waitType: GpuWaitType.doNotWait,
        preferredDeviceSubstr: 'Adreno',
        hintFullyDelegatedToSingleDelegate: true,
        numThreadsToUpload: 2,
        numThreadsToCompile: 4,
        convertWeightsOnGpu: true,
        waitForWeightsConversionComplete: false,
        disableShaderOptimization: true,
        cacheCompiledProgramsOnly: true,
        bufferStorageTensorPatterns: ['kv_cache'],
        useIrModel: false,
        enableFastTuning: true,
        enableOpProfiling: true,
        enableOpProfilingDetailedReport: false,
        debugDelegatePartition: true,
        debugFirstDelegateNodeIndex: -1,
        debugLastDelegateNodeIndex: 12,
      );
      expect(options.isEmpty, isFalse);
      expect(
        buildGpuOptionsPayload(precision: Precision.fp16, options: options),
        'enable_constant_tensors_sharing = true\n'
        'enable_infinite_float_capping = false\n'
        'benchmark_mode = true\n'
        'allow_src_quantized_fc_conv_ops = true\n'
        'hint_waiting_for_completion = false\n'
        'kernel_batch_size = 8\n'
        'prefer_texture_weights = true\n'
        'serialize_external_tensors = true\n'
        'external_tensors_mode = false\n'
        'external_tensor_patterns = ["emb.*", "w_*"]\n'
        'priority = 3\n'
        'madvise_original_shared_tensors = true\n'
        'num_steps_of_command_buffer_preparations = 3\n'
        'use_metal_argument_buffers = true\n'
        'enable_metal_residency_set = false\n'
        'wait_type = 3\n'
        'preferred_device_substr = "Adreno"\n'
        'hint_fully_delegated_to_single_delegate = true\n'
        'num_threads_to_upload = 2\n'
        'num_threads_to_compile = 4\n'
        'convert_weights_on_gpu = true\n'
        'wait_for_weights_conversion_complete = false\n'
        'disable_shader_optimization = true\n'
        'cache_only_compiled_programs = true\n'
        'buffer_storage_tensor_patterns = ["kv_cache"]\n'
        'use_ir_model = false\n'
        'enable_fast_tuning = true\n'
        'enable_op_profiling = true\n'
        'enable_op_profiling_detailed_report = false\n'
        'debug_delegate_partition = true\n'
        'debug_first_delegate_node_index = -1\n'
        'debug_last_delegate_node_index = 12\n',
      );
    });

    test('options follow precision, storage, backend and cache', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp32,
          storageType: GpuStorageType.buffer,
          cache: const GpuCompilationCache(directory: '/c', key: 'k'),
          options: const GpuOptions(priority: GpuPriority.low),
        ),
        'precision = 2\n'
        'buffer_storage_type = 1\n'
        'serialization_dir = "/c"\n'
        'model_cache_key = "k"\n'
        'serialize_program_cache = true\n'
        'priority = 1\n',
      );
    });

    test('priority and wait type use the LiteRT enum values', () {
      // LiteRtGpuPriority: Low = 1, Normal = 2, High = 3.
      expect(
        [
          for (final p in GpuPriority.values)
            buildGpuOptionsPayload(
              precision: Precision.fp16,
              options: GpuOptions(priority: p),
            ),
        ],
        ['priority = 1\n', 'priority = 2\n', 'priority = 3\n'],
      );
      // LiteRtGpuWaitType: Passive = 1, Active = 2, DoNotWait = 3.
      expect(
        [
          for (final w in GpuWaitType.values)
            buildGpuOptionsPayload(
              precision: Precision.fp16,
              options: GpuOptions(waitType: w),
            ),
        ],
        ['wait_type = 1\n', 'wait_type = 2\n', 'wait_type = 3\n'],
      );
    });

    test('an empty pattern list is sent as an empty array', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          options: const GpuOptions(externalTensorPatterns: []),
        ),
        'external_tensor_patterns = []\n',
      );
    });

    test('rejects negative counts', () {
      for (final options in const [
        GpuOptions(kernelBatchSize: -1),
        GpuOptions(numStepsOfCommandBufferPreparations: -1),
        GpuOptions(numThreadsToUpload: -1),
        GpuOptions(numThreadsToCompile: -1),
      ]) {
        expect(
          () => buildGpuOptionsPayload(
            precision: Precision.fp16,
            options: options,
          ),
          throwsArgumentError,
          reason: '$options',
        );
      }
    });

    test('rejects strings the TOML parser would misread', () {
      for (final options in const [
        GpuOptions(preferredDeviceSubstr: ''),
        GpuOptions(preferredDeviceSubstr: 'a"b'),
        GpuOptions(externalTensorPatterns: ['ok', 'a\nb']),
        GpuOptions(bufferStorageTensorPatterns: ['']),
      ]) {
        expect(
          () => buildGpuOptionsPayload(
            precision: Precision.fp16,
            options: options,
          ),
          throwsArgumentError,
          reason: '$options',
        );
      }
    });
  });

  group('GpuOptions', () {
    test('has value equality including lists, and diagnostic text', () {
      const a = GpuOptions(
        priority: GpuPriority.normal,
        externalTensorPatterns: ['x'],
      );
      final b = GpuOptions(
        priority: GpuPriority.normal,
        externalTensorPatterns: ['x'],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const GpuOptions(priority: GpuPriority.normal)));
      expect(
        a,
        isNot(
          const GpuOptions(
            priority: GpuPriority.normal,
            externalTensorPatterns: ['y'],
          ),
        ),
      );
      expect(a.toString(), contains('priority: GpuPriority.normal'));
    });
  });

  group('DelegationMetrics', () {
    test('has value equality and diagnostic text', () {
      const cpu = AcceleratorDelegationMetrics(
        acceleratorName: 'CpuAccelerator',
        hardwareType: {Accelerator.cpu},
        delegatedNodeCount: 3,
        partitionCount: 1,
      );
      const a = DelegationMetrics(totalNodeCount: 3, accelerators: [cpu]);
      final b = DelegationMetrics(
        totalNodeCount: 3,
        accelerators: [
          const AcceleratorDelegationMetrics(
            acceleratorName: 'CpuAccelerator',
            hardwareType: {Accelerator.cpu},
            delegatedNodeCount: 3,
            partitionCount: 1,
          ),
        ],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(const DelegationMetrics(totalNodeCount: 3, accelerators: [])),
      );
      expect(a.toString(), contains('CpuAccelerator'));
    });
  });
}
