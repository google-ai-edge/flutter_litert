// ignore_for_file: avoid_print

// An isolate that ran a CompiledModel must give its memory back when it ends.
//
// Each isolate has its own LiteRT environment, which owns the GPU device:
// about 180 MB per isolate on Windows. Before 4.6.0 nothing destroyed it, so an
// app that ran models in short-lived isolates ran out of memory, and
// LiteRtLockTensorBuffer or LiteRtCreateCompiledModel then failed.
//
// Run with:
//   flutter test integration_test/environment_release_test.dart -d windows

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _warmUpIsolates = 3;
const _measuredIsolates = 12;

// Before the fix, 12 isolates on Windows kept about 2,100 MB.
const _allowedGrowthMb = 700;

CompiledModel _open(Uint8List bytes, Accelerator accelerator) =>
    CompiledModel.fromBuffer(bytes, accelerators: {accelerator});

double _run(CompiledModel model) => model
    .run([for (final size in model.inputByteSizes) Float32List(size ~/ 4)])
    .first
    .first;

double _openRunClose(Uint8List bytes, Accelerator accelerator) {
  final model = _open(bytes, accelerator);
  try {
    return _run(model);
  } finally {
    model.close();
  }
}

/// Runs the model twice in a new isolate, so that the environment is also
/// reused after the isolate's last model closed.
Future<List<double>> _runInIsolate(Uint8List bytes, Accelerator accelerator) =>
    Isolate.run(
      () => [for (var i = 0; i < 2; i++) _openRunClose(bytes, accelerator)],
    );

int _rssMb() => ProcessInfo.currentRss >> 20;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Uint8List bytes;

  setUpAll(() async {
    final data = await rootBundle.load('assets/efficientdet_lite0.tflite');
    bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  });

  for (final accelerator in [Accelerator.cpu, Accelerator.gpu]) {
    /// False, with the test marked skipped, on a device without a GPU.
    bool available() {
      if (accelerator == Accelerator.cpu) return true;
      try {
        _open(bytes, accelerator).close();
        return true;
      } catch (error) {
        markTestSkipped('No GPU on this device: $error');
        return false;
      }
    }

    testWidgets('isolates give their memory back when they end '
        '(${accelerator.name})', (_) async {
      if (!available()) return;

      final expected = (await _runInIsolate(bytes, accelerator)).first;
      final same = everyElement(closeTo(expected, 1e-3));
      for (var i = 1; i < _warmUpIsolates; i++) {
        expect(await _runInIsolate(bytes, accelerator), same);
      }

      final before = _rssMb();
      for (var i = 0; i < _measuredIsolates; i++) {
        expect(await _runInIsolate(bytes, accelerator), same);
      }
      final after = _rssMb();
      print(
        '${accelerator.name}: $before MB before and $after MB after '
        '$_measuredIsolates isolates',
      );
      expect(after - before, lessThan(_allowedGrowthMb));
    }, timeout: const Timeout(Duration(minutes: 10)));

    testWidgets('an isolate that ends leaves the others working '
        '(${accelerator.name})', (_) async {
      if (!available()) return;

      final model = _open(bytes, accelerator);
      try {
        final same = closeTo(_run(model), 1e-3);
        await _runInIsolate(bytes, accelerator);
        expect(_run(model), same);
        // Never closed: the isolate leaks its model, and must not crash.
        final leftOpen = await Isolate.run(
          () => _run(_open(bytes, accelerator)),
        );
        expect(leftOpen, same);
        expect(_run(model), same);
      } finally {
        model.close();
      }
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
