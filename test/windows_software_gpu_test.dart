@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:flutter_litert/native.dart';
import 'package:flutter_litert/src/compiled_model/windows_software_gpu.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const model = 'example/assets/simple_model.tflite';

  test('is false everywhere except on Windows', () {
    expect(windowsHasOnlySoftwareGpu, isFalse);
  }, skip: Platform.isWindows ? 'depends on the PC' : null);

  group('a Windows PC without a real GPU', () {
    test('runs a mixed request on the CPU', () {
      final cm = CompiledModel.fromFile(
        model,
        accelerators: {Accelerator.gpu, Accelerator.cpu},
      );
      addTearDown(cm.close);

      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isTrue);
    });

    test('runs the auto policy on the CPU and says why', () {
      Object? reason;
      final cm = CompiledModel.fromBufferWithConfig(
        File(model).readAsBytesSync(),
        onFallback: (error) => reason = error,
      );
      addTearDown(cm.close);

      expect(cm.accelerators, {Accelerator.cpu});
      expect(cm.didFallback, isTrue);
      expect('$reason', contains('no GPU'));
    });
  }, skip: windowsHasOnlySoftwareGpu ? null : 'needs a PC without a GPU');
}
