import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/compiled_model/compiled_model_native.dart'
    show buildCpuOptionsPayload;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('buildCpuOptionsPayload', () {
    test('empty options send nothing', () {
      expect(buildCpuOptionsPayload(const CpuOptions()), isNull);
    });

    test('numThreads alone sends num_threads', () {
      expect(
        buildCpuOptionsPayload(const CpuOptions(numThreads: 4)),
        'num_threads = 4\n',
      );
    });

    test('every field, in the order of LiteRT 2.4.1 encoder', () {
      expect(
        buildCpuOptionsPayload(
          const CpuOptions(
            numThreads: 2,
            xnnPackFlags: 0x800,
            xnnPackWeightCachePath: "/data/it's/w.bin",
            kernelMode: CpuKernelMode.reference,
            enableYnnpack: false,
            hintFullyDelegatedToSingleDelegate: true,
          ),
        ),
        'kernel_mode = "reference"\n'
        'enable_ynnpack = false\n'
        'num_threads = 2\n'
        'flags = 2048\n'
        'hint_fully_delegated_to_single_delegate = true\n'
        'weight_cache_file_path = "/data/it\'s/w.bin"\n',
      );
    });

    test('kernel modes use the parser names', () {
      // ParseLiteRtCpuOptions reads "delegate", "builtin" and "reference".
      expect(
        [
          for (final mode in CpuKernelMode.values)
            buildCpuOptionsPayload(CpuOptions(kernelMode: mode)),
        ],
        [
          'kernel_mode = "delegate"\n',
          'kernel_mode = "reference"\n',
          'kernel_mode = "builtin"\n',
        ],
      );
    });

    test('zero threads and the 32-bit flag limits are accepted', () {
      expect(
        buildCpuOptionsPayload(
          const CpuOptions(numThreads: 0, xnnPackFlags: 0xFFFFFFFF),
        ),
        'num_threads = 0\nflags = 4294967295\n',
      );
    });

    test('rejects a negative thread count', () {
      expect(
        () => buildCpuOptionsPayload(const CpuOptions(numThreads: -1)),
        throwsArgumentError,
      );
    });

    test('rejects flags outside 32 bits unsigned', () {
      expect(
        () => buildCpuOptionsPayload(const CpuOptions(xnnPackFlags: -1)),
        throwsArgumentError,
      );
      expect(
        () =>
            buildCpuOptionsPayload(const CpuOptions(xnnPackFlags: 0x100000000)),
        throwsArgumentError,
      );
    });

    test('rejects a cache path the TOML parser would misread', () {
      for (final path in ['', 'a"b', 'a\nb', 'a\rb']) {
        expect(
          () =>
              buildCpuOptionsPayload(CpuOptions(xnnPackWeightCachePath: path)),
          throwsArgumentError,
          reason: path,
        );
      }
    });
  });

  group('CpuOptions', () {
    test('isEmpty only when every field is null', () {
      expect(const CpuOptions().isEmpty, isTrue);
      expect(const CpuOptions(numThreads: 1).isEmpty, isFalse);
      expect(const CpuOptions(enableYnnpack: false).isEmpty, isFalse);
    });

    test('has value equality, hash code and diagnostic text', () {
      const a = CpuOptions(numThreads: 2, kernelMode: CpuKernelMode.builtin);
      const b = CpuOptions(numThreads: 2, kernelMode: CpuKernelMode.builtin);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const CpuOptions(numThreads: 3)));
      expect(a.toString(), contains('numThreads: 2'));
    });

    test('CompiledModelConfig keeps and clears cpu and gpu options', () {
      const cpu = CpuOptions(numThreads: 2);
      const gpu = GpuOptions(priority: GpuPriority.high);
      const config = CompiledModelConfig.gpuWithCpuFallback(
        cpuOptions: cpu,
        gpuOptions: gpu,
      );
      expect(config.cpuOptions, cpu);
      expect(config.gpuOptions, gpu);
      expect(
        config,
        const CompiledModelConfig.gpuWithCpuFallback(
          cpuOptions: cpu,
          gpuOptions: gpu,
        ),
      );
      expect(config, isNot(const CompiledModelConfig.gpuWithCpuFallback()));
      final copy = config.copyWith(precision: Precision.fp16);
      expect(copy.cpuOptions, cpu);
      expect(copy.gpuOptions, gpu);
      final cleared = config.copyWith(
        clearCpuOptions: true,
        clearGpuOptions: true,
      );
      expect(cleared.cpuOptions, isNull);
      expect(cleared.gpuOptions, isNull);
      expect(const CompiledModelConfig.cpu(cpuOptions: cpu).gpuOptions, isNull);
    });
  });
}
