@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_litert/model_loading_cli.dart';
import 'package:flutter_test/flutter_test.dart';

import 'child_process.dart';
import 'model_cli_interrupted.dart';

/// `download_models` when it is interrupted: a second process (the Dart
/// SDK's `dart` running model_cli_interrupted.dart) stalls in the middle of
/// a download and gets a signal.
void main() {
  final sep = Platform.pathSeparator;

  late Directory app;
  late Directory models;

  setUp(() async {
    app = await Directory.systemTemp.createTemp('download_models_cut_');
    models = Directory('${app.path}${sep}assets${sep}pkg_cut${sep}models');
  });

  tearDown(() => app.delete(recursive: true));

  List<String> parts() => [
    for (final entity in models.listSync())
      if (entity.path.endsWith('.part')) entity.path.split(sep).last,
  ];

  /// Starts the command and waits until its download has stalled.
  Future<ChildProcess?> startStalled() async {
    final child = await ChildProcess.start('model_cli_interrupted.dart', [
      app.path,
    ]);
    if (child == null) return null;
    final said = await child.firstLine('stalled ');
    expect(said, startsWith('stalled '), reason: child.errors);
    expect(child.pid, isNotNull, reason: said);
    expect(parts(), [
      matches(RegExp('^a\\.bin\\.${child.pid}\\.[0-9a-f]{1,8}\\.part\$')),
    ]);
    return child;
  }

  for (final (signal, code) in [
    (ProcessSignal.sigint, 130),
    (ProcessSignal.sigterm, 143),
  ]) {
    test(
      '$signal deletes the .part file being written and exits with $code',
      () async {
        if (Platform.isWindows) {
          markTestSkipped('A test cannot send $signal to a process there.');
          return;
        }
        final child = await startStalled();
        if (child == null) return;
        child.kill(signal);
        expect(await child.exitCode, code);
        expect(models.listSync(), isEmpty);
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test('a .part file another running command is writing is not swept; one a '
      'killed command left is', () async {
    final child = await startStalled();
    if (child == null) return;
    final live = parts().single;
    final out = StringBuffer();
    Future<int> run() => runModelCli(
      ['--models', 'a.bin', '--no-pubspec'],
      interruptManifest,
      fetcher: _Serving(),
      out: out,
      err: out,
      workingDirectory: app.path,
      retryDelay: const Duration(milliseconds: 1),
    );
    expect(await run(), cliExitOk, reason: '$out');
    expect(parts(), [live]);
    expect(
      File('${models.path}${sep}a.bin').readAsBytesSync(),
      List.filled(1000, 1),
    );

    // Killed outright: nothing cleans up, and the next run sweeps.
    child.kill();
    await child.exitCode;
    expect(parts(), [live]);
    expect(await run(), cliExitOk, reason: '$out');
    expect(parts(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));
}

class _Serving extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) async => ModelFetchResponse(
    statusCode: 200,
    contentLength: 1000,
    body: Stream.value(List.filled(1000, 1)),
  );
}
