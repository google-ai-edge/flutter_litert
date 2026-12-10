import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/compiled_model/compiled_model_native.dart'
    show
        buildGpuOptionsPayload,
        checkGpuBackendSupported,
        prepareGpuCompilationCache,
        usesDedicatedAndroidOpenGlEnvironment;
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cache = GpuCompilationCache(directory: '/data/cache/gpu', key: 'm_v1');

  group('buildGpuOptionsPayload', () {
    test('fp16 without cache sends nothing', () {
      expect(buildGpuOptionsPayload(precision: Precision.fp16), isNull);
    });

    test('fp32 without cache sends precision only', () {
      expect(
        buildGpuOptionsPayload(precision: Precision.fp32),
        'precision = 2\n',
      );
    });

    test('fp16 with cache sends the three cache lines', () {
      expect(
        buildGpuOptionsPayload(precision: Precision.fp16, cache: cache),
        'serialization_dir = "/data/cache/gpu"\n'
        'model_cache_key = "m_v1"\n'
        'serialize_program_cache = true\n',
      );
    });

    test('fp32 with cache prepends precision; programCache false', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp32,
          cache: const GpuCompilationCache(
            directory: '/d',
            key: 'k',
            programCache: false,
          ),
        ),
        'precision = 2\n'
        'serialization_dir = "/d"\n'
        'model_cache_key = "k"\n'
        'serialize_program_cache = false\n',
      );
    });

    test('keeps single quotes', () {
      // LiteRT strips only the outer pair of quotes, so an apostrophe inside
      // the double-quoted value reaches the GPU options unchanged.
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          cache: const GpuCompilationCache(directory: "/d/it's", key: "m's"),
        ),
        'serialization_dir = "/d/it\'s"\n'
        'model_cache_key = "m\'s"\n'
        'serialize_program_cache = true\n',
      );
    });

    test('rejects double quotes, line breaks and empty values', () {
      for (final bad in ['a"b', 'a\nb', 'a\rb', '']) {
        expect(
          () => buildGpuOptionsPayload(
            precision: Precision.fp32,
            cache: GpuCompilationCache(directory: bad, key: 'k'),
          ),
          throwsArgumentError,
          reason: 'directory ${bad.codeUnits}',
        );
        expect(
          () => buildGpuOptionsPayload(
            precision: Precision.fp32,
            cache: GpuCompilationCache(directory: '/d', key: bad),
          ),
          throwsArgumentError,
          reason: 'key ${bad.codeUnits}',
        );
      }
    });

    test('rejects path separators in the key, not in the directory', () {
      // LiteRT names the cache file after the key inside the directory, so a
      // separator would point at a subfolder that does not exist.
      for (final bad in ['models/m_v1', r'models\m_v1']) {
        expect(
          () => buildGpuOptionsPayload(
            precision: Precision.fp16,
            cache: GpuCompilationCache(directory: '/d', key: bad),
          ),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          cache: const GpuCompilationCache(directory: r'C:\d\gpu', key: 'k'),
        ),
        'serialization_dir = "C:\\d\\gpu"\n'
        'model_cache_key = "k"\n'
        'serialize_program_cache = true\n',
      );
    });
  });

  group('prepareGpuCompilationCache', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('flutter_litert_gpu_cache_');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('creates the directory and leaves an existing one as it is', () {
      final directory = Directory('${root.path}/a/b');
      final cache = GpuCompilationCache(directory: directory.path, key: 'k');
      prepareGpuCompilationCache(cache);
      expect(directory.existsSync(), isTrue);

      final entry = File('${directory.path}/entry.bin')..writeAsStringSync('x');
      prepareGpuCompilationCache(cache);
      expect(entry.readAsStringSync(), 'x');
    });

    test('accepts single quotes', () {
      final directory = Directory("${root.path}/it's");
      prepareGpuCompilationCache(
        GpuCompilationCache(directory: directory.path, key: "m's"),
      );
      expect(directory.existsSync(), isTrue);
    });

    test('rejects a relative directory without creating it', () {
      const relative = 'flutter_litert_relative_gpu_cache';
      expect(
        () => prepareGpuCompilationCache(
          const GpuCompilationCache(directory: relative, key: 'k'),
        ),
        throwsArgumentError,
      );
      expect(Directory(relative).existsSync(), isFalse);
    });

    test('rejects invalid values', () {
      expect(
        () => prepareGpuCompilationCache(
          GpuCompilationCache(directory: '${root.path}/a"b', key: 'k'),
        ),
        throwsArgumentError,
      );
      expect(
        () => prepareGpuCompilationCache(
          GpuCompilationCache(directory: root.path, key: ''),
        ),
        throwsArgumentError,
      );
    });

    test('rejects separators in the key and creates nothing', () {
      final directory = Directory('${root.path}/gpu');
      for (final bad in ['models/m_v1', r'models\m_v1']) {
        expect(
          () => prepareGpuCompilationCache(
            GpuCompilationCache(directory: directory.path, key: bad),
          ),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(directory.existsSync(), isFalse);
    });

    test('throws when the directory cannot be created', () {
      final file = File('${root.path}/file')..writeAsStringSync('');
      expect(
        () => prepareGpuCompilationCache(
          GpuCompilationCache(directory: '${file.path}/gpu', key: 'k'),
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a bad cache throws before the GPU attempt and the CPU fallback', () {
      final file = File('${root.path}/file')..writeAsStringSync('');
      final cases = <(GpuCompilationCache, Matcher)>[
        (
          const GpuCompilationCache(directory: 'relative/gpu', key: 'k'),
          throwsArgumentError,
        ),
        (
          GpuCompilationCache(directory: '${file.path}/gpu', key: 'k'),
          throwsA(isA<FileSystemException>()),
        ),
        (
          GpuCompilationCache(directory: root.path, key: 'models/m_v1'),
          throwsArgumentError,
        ),
        (
          GpuCompilationCache(directory: root.path, key: r'models\m_v1'),
          throwsArgumentError,
        ),
      ];
      for (final (cache, matcher) in cases) {
        for (final config in [
          CompiledModelConfig.auto(gpuCache: cache),
          CompiledModelConfig.gpuWithCpuFallback(gpuCache: cache),
        ]) {
          final fallbacks = <Object>[];
          expect(
            () => CompiledModel.fromFileWithConfig(
              '${root.path}/missing.tflite',
              config: config,
              onFallback: fallbacks.add,
            ),
            matcher,
            reason: '$config',
          );
          expect(
            () => CompiledModel.fromBufferWithConfig(
              Uint8List(8),
              config: config,
              onFallback: fallbacks.add,
            ),
            matcher,
            reason: '$config',
          );
          expect(fallbacks, isEmpty, reason: '$config');
        }
      }
    });
  });

  group('CompiledModelConfig.gpuCache', () {
    test('is carried by GPU-capable constructors and copyWith', () {
      for (final c in [
        const CompiledModelConfig(gpuCache: cache),
        const CompiledModelConfig.auto(gpuCache: cache),
        const CompiledModelConfig.gpu(gpuCache: cache),
        const CompiledModelConfig.gpuWithCpuFallback(gpuCache: cache),
      ]) {
        expect(c.gpuCache, cache);
        expect(c.copyWith(policy: CompiledModelPolicy.cpu).gpuCache, cache);
        expect(c.copyWith(clearGpuCache: true).gpuCache, isNull);
        expect(c, isNot(const CompiledModelConfig()));
        expect(c.toString(), contains('m_v1'));
      }
      expect(const CompiledModelConfig.cpu().gpuCache, isNull);
    });

    test('equality and hashCode include the cache', () {
      const other = GpuCompilationCache(
        directory: '/data/cache/gpu',
        key: 'm_v1',
      );
      expect(
        const CompiledModelConfig.gpu(gpuCache: cache),
        const CompiledModelConfig.gpu(gpuCache: other),
      );
      expect(
        const CompiledModelConfig.gpu(gpuCache: cache).hashCode,
        const CompiledModelConfig.gpu(gpuCache: other).hashCode,
      );
    });
  });

  group('GPU storage type and backend', () {
    test('auto sends nothing, so the default payload is unchanged', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          storageType: GpuStorageType.auto,
          backend: GpuBackend.auto,
        ),
        isNull,
      );
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp32,
          storageType: GpuStorageType.auto,
          backend: GpuBackend.auto,
        ),
        'precision = 2\n',
      );
    });

    test('each value sends its LiteRT key and integer', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          storageType: GpuStorageType.buffer,
        ),
        'buffer_storage_type = 1\n',
      );
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          backend: GpuBackend.openCl,
        ),
        'backend = 1\n',
      );
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp16,
          backend: GpuBackend.openGl,
        ),
        'backend = 3\n',
      );
    });

    test('combines with precision and the cache', () {
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp32,
          cache: cache,
          storageType: GpuStorageType.buffer,
          backend: GpuBackend.openGl,
        ),
        'precision = 2\n'
        'buffer_storage_type = 1\n'
        'backend = 3\n'
        'serialization_dir = "/data/cache/gpu"\n'
        'model_cache_key = "m_v1"\n'
        'serialize_program_cache = true\n',
      );
      expect(
        buildGpuOptionsPayload(
          precision: Precision.fp32,
          storageType: GpuStorageType.buffer,
          backend: GpuBackend.openCl,
        ),
        'precision = 2\n'
        'buffer_storage_type = 1\n'
        'backend = 1\n',
      );
    });

    test('a backend other than auto is Android only', () {
      for (final backend in GpuBackend.values) {
        checkGpuBackendSupported(backend, isAndroid: true);
      }
      checkGpuBackendSupported(GpuBackend.auto, isAndroid: false);
      for (final backend in [GpuBackend.openCl, GpuBackend.openGl]) {
        expect(
          () => checkGpuBackendSupported(backend, isAndroid: false),
          throwsUnsupportedError,
          reason: backend.name,
        );
      }
    });

    test('a backend off Android throws before the GPU attempt and the CPU '
        'fallback', () {
      // Unit tests run on desktop hosts, never on Android.
      for (final config in const [
        CompiledModelConfig.auto(gpuBackend: GpuBackend.openGl),
        CompiledModelConfig.gpuWithCpuFallback(gpuBackend: GpuBackend.openCl),
      ]) {
        final fallbacks = <Object>[];
        expect(
          () => CompiledModel.fromFileWithConfig(
            '/missing.tflite',
            config: config,
            onFallback: fallbacks.add,
          ),
          throwsUnsupportedError,
          reason: '$config',
        );
        expect(
          () => CompiledModel.fromBufferWithConfig(
            Uint8List(8),
            config: config,
            onFallback: fallbacks.add,
          ),
          throwsUnsupportedError,
          reason: '$config',
        );
        expect(fallbacks, isEmpty, reason: '$config');
      }
    });

    test('a policy without the GPU ignores the backend', () {
      // Only checked when the GPU is attempted, as with the cache: the CPU
      // policy goes on to fail on the missing file, not on the backend.
      expect(
        () => CompiledModel.fromFileWithConfig(
          '/missing.tflite',
          config: const CompiledModelConfig(
            policy: CompiledModelPolicy.cpu,
            gpuBackend: GpuBackend.openGl,
          ),
        ),
        throwsA(
          isNot(
            predicate<Object>(
              (e) => e is UnsupportedError && '$e'.contains('GpuBackend'),
            ),
          ),
        ),
      );
    });

    test('Android OpenGL GPU compiles use a dedicated shared environment', () {
      for (final accelerators in const [
        {Accelerator.gpu},
        {Accelerator.gpu, Accelerator.cpu},
      ]) {
        expect(
          usesDedicatedAndroidOpenGlEnvironment(
            accelerators: accelerators,
            gpuBackend: GpuBackend.openGl,
            isAndroid: true,
          ),
          isTrue,
          reason: '$accelerators on Android with OpenGL',
        );
        for (final backend in const [GpuBackend.auto, GpuBackend.openCl]) {
          expect(
            usesDedicatedAndroidOpenGlEnvironment(
              accelerators: accelerators,
              gpuBackend: backend,
              isAndroid: true,
            ),
            isFalse,
            reason: '$accelerators on Android with $backend',
          );
        }
        expect(
          usesDedicatedAndroidOpenGlEnvironment(
            accelerators: accelerators,
            gpuBackend: GpuBackend.openGl,
            isAndroid: false,
          ),
          isFalse,
          reason: '$accelerators off Android with OpenGL',
        );
      }

      // CPU fallbacks and non-GPU policies stay on the default environment.
      for (final accelerators in const [
        {Accelerator.cpu},
        {Accelerator.npu},
        {Accelerator.npu, Accelerator.cpu},
      ]) {
        expect(
          usesDedicatedAndroidOpenGlEnvironment(
            accelerators: accelerators,
            gpuBackend: GpuBackend.openGl,
            isAndroid: true,
          ),
          isFalse,
          reason: '$accelerators without GPU',
        );
      }
    });
  });

  group('CompiledModelConfig GPU storage type and backend', () {
    test('default to auto', () {
      for (final c in const [
        CompiledModelConfig(),
        CompiledModelConfig.auto(),
        CompiledModelConfig.cpu(),
        CompiledModelConfig.gpu(),
        CompiledModelConfig.gpuWithCpuFallback(),
        CompiledModelConfig.npu(),
        CompiledModelConfig.npuWithCpuFallback(),
      ]) {
        expect(c.gpuStorageType, GpuStorageType.auto, reason: '$c');
        expect(c.gpuBackend, GpuBackend.auto, reason: '$c');
      }
    });

    test('are carried by GPU-capable constructors and copyWith', () {
      for (final c in const [
        CompiledModelConfig(
          gpuStorageType: GpuStorageType.buffer,
          gpuBackend: GpuBackend.openGl,
        ),
        CompiledModelConfig.auto(
          gpuStorageType: GpuStorageType.buffer,
          gpuBackend: GpuBackend.openGl,
        ),
        CompiledModelConfig.gpu(
          gpuStorageType: GpuStorageType.buffer,
          gpuBackend: GpuBackend.openGl,
        ),
        CompiledModelConfig.gpuWithCpuFallback(
          gpuStorageType: GpuStorageType.buffer,
          gpuBackend: GpuBackend.openGl,
        ),
      ]) {
        final cpu = c.copyWith(policy: CompiledModelPolicy.cpu);
        expect(cpu.gpuStorageType, GpuStorageType.buffer);
        expect(cpu.gpuBackend, GpuBackend.openGl);
        final reset = c.copyWith(
          gpuStorageType: GpuStorageType.auto,
          gpuBackend: GpuBackend.auto,
        );
        expect(reset.gpuStorageType, GpuStorageType.auto);
        expect(reset.gpuBackend, GpuBackend.auto);
        expect(c, isNot(const CompiledModelConfig()));
        expect(c.toString(), contains('GpuStorageType.buffer'));
        expect(c.toString(), contains('GpuBackend.openGl'));
      }
    });

    test('equality and hashCode include them', () {
      const a = CompiledModelConfig.gpu(gpuStorageType: GpuStorageType.buffer);
      const b = CompiledModelConfig.gpu(gpuStorageType: GpuStorageType.buffer);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const CompiledModelConfig.gpu()));
      expect(
        const CompiledModelConfig.gpu(gpuBackend: GpuBackend.openCl),
        isNot(const CompiledModelConfig.gpu(gpuBackend: GpuBackend.openGl)),
      );
    });
  });
}
