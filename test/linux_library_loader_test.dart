@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:flutter_litert/src/delegates/delegate_library_loader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('linuxBundledLibraryDir', () {
    test('maps supported Linux ABIs to their package subdirectories', () {
      expect(linuxBundledLibraryDir(Abi.linuxX64), 'linux/lib');
      expect(linuxBundledLibraryDir(Abi.linuxArm64), 'linux/lib/arm64');
    });

    test('returns null for unsupported Linux and non-Linux ABIs', () {
      expect(linuxBundledLibraryDir(Abi.linuxRiscv64), isNull);
      expect(linuxBundledLibraryDir(Abi.linuxArm), isNull);
      expect(linuxBundledLibraryDir(Abi.linuxIA32), isNull);
      expect(linuxBundledLibraryDir(Abi.macosArm64), isNull);
      expect(linuxBundledLibraryDir(Abi.windowsX64), isNull);
    });
  });

  group('formatLibraryLoadFailure', () {
    test('strips redundant ArgumentError and path prefixes', () {
      const path = '/app/lib/libtensorflowlite_c-linux.so';
      final error = ArgumentError(
        "Failed to load dynamic library '$path': "
        '$path: cannot open shared object file: No such file or directory',
      );
      expect(
        formatLibraryLoadFailure(path, path, error),
        '$path (cannot open shared object file: No such file or directory)',
      );
    });

    test('preserves loader details such as ELF architecture mismatches', () {
      const path = '/cache/linux/lib/libtensorflowlite_c-linux.so';
      final error = ArgumentError(
        "Failed to load dynamic library '$path': "
        '$path: wrong ELF class: ELFCLASS64',
      );
      expect(
        formatLibraryLoadFailure('TFLITE_LIB_PATH: $path', path, error),
        'TFLITE_LIB_PATH: $path (wrong ELF class: ELFCLASS64)',
      );
    });

    test('falls back to the plain label when error text is empty', () {
      expect(formatLibraryLoadFailure('/a/b.so', '/a/b.so', '   '), '/a/b.so');
    });
  });

  group('probeLibraryPaths', () {
    test('records failure details when every candidate fails to open', () {
      final tempDir = Directory.systemTemp.createTempSync(
        'flutter_litert_loader_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final missingPath = '${tempDir.path}/missing.so';
      final invalidLib = File('${tempDir.path}/not_a_library.so')
        ..writeAsStringSync('not an ELF binary');

      final attempted = <String>[];
      final result = probeLibraryPaths(
        paths: [missingPath, invalidLib.path],
        attemptedPaths: attempted,
      );

      expect(result, isNull);
      expect(attempted, hasLength(2));
      expect(attempted[0], startsWith('$missingPath ('));
      expect(attempted[1], startsWith('${invalidLib.path} ('));
    });
  });
}
