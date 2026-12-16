import 'dart:async';
import 'dart:io';

import 'package:flutter_litert/model_loading_cli.dart';

/// The manifest of model_cli_interrupt_test.dart: one file, `a.bin`.
final ModelManifest interruptManifest = ModelManifest(
  package: 'pkg_cut',
  modelsClass: 'CutModels',
  bundledDirectory: 'assets/pkg_cut/models',
  files: [
    ModelFile(
      name: 'a.bin',
      sizeBytes: 1000,
      sha256: sha256Hex(List.filled(1000, 1)),
      description: 'A test file.',
      package: 'pkg_cut',
      version: 'models-test',
      nativeHosts: const [
        ModelHost(id: 'github', label: 'GitHub', base: 'https://x.example'),
      ],
      webHosts: const [],
    ),
  ],
  usage: const ModelUsage(triggers: ['CutDetector'], baseFiles: ['a.bin']),
);

/// Runs `download_models --models a.bin` in the app folder `arguments[0]`
/// against a host that sends 100 bytes and then nothing: prints
/// `stalled <its process id>` and waits to be interrupted. Run by
/// model_cli_interrupt_test.dart with the Dart SDK's `dart`.
Future<void> main(List<String> arguments) async {
  exitCode = await runModelCli(
    ['--models', 'a.bin', '--no-pubspec'],
    interruptManifest,
    fetcher: _Stalling(),
    workingDirectory: arguments[0],
  );
}

class _Stalling extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) async =>
      ModelFetchResponse(statusCode: 200, contentLength: 1000, body: _body());

  Stream<List<int>> _body() async* {
    yield List.filled(100, 1);
    // Asked for more: the first bytes are in the .part file.
    stdout.writeln('stalled $pid');
    await Completer<void>().future;
  }
}
