// Serves the demo model files on http://127.0.0.1:47123 until stopped:
//
//     dart run tool/serve_models.dart [--real <file>] [--real-rate <MB/s>]
//
// `download_models` and the web integration test read them from here (see
// lib/src/demo_model_server.dart for the paths). With --real (or the
// DEMO_REAL_MODEL environment variable), every host also serves that file
// under its own name, for the real model check, at most --real-rate (or
// DEMO_REAL_RATE) megabytes per second per request when given. It exits at
// once when a server already answers on the port.
import 'dart:io';

import 'package:demo_models/src/demo_model_manifest.dart';
import 'package:demo_models/src/demo_model_server.dart';

Future<void> main(List<String> arguments) async {
  String? option(String name, String variable) {
    final at = arguments.indexOf(name);
    return at >= 0 && at + 1 < arguments.length
        ? arguments[at + 1]
        : Platform.environment[variable];
  }

  final realPath = option('--real', 'DEMO_REAL_MODEL');
  final rateText = option('--real-rate', 'DEMO_REAL_RATE');
  final rate = rateText == null || rateText.isEmpty
      ? null
      : double.tryParse(rateText);
  if (rateText != null && rateText.isNotEmpty && (rate == null || rate <= 0)) {
    stderr.writeln('--real-rate is a number of megabytes per second');
    exitCode = 64;
    return;
  }
  final real = realPath == null || realPath.isEmpty ? null : File(realPath);
  if (real != null && !real.existsSync()) {
    stderr.writeln('No such file: $realPath');
    exitCode = 64;
    return;
  }
  try {
    final server = await DemoModelServer.start(
      realModel: real,
      realBytesPerSecond: rate == null ? null : (rate * 1000000).round(),
    );
    stdout.writeln(
      'Serving demo model files on $demoModelServer '
      '(port ${server.port})'
      '${real == null ? '' : ', and ${real.path}'}'
      '${rate == null ? '' : ' at $rate MB/s'}. Ctrl+C stops it.',
    );
  } on SocketException catch (e) {
    stderr.writeln('Cannot listen on $demoModelServer: ${e.message}');
    exitCode = 1;
  }
}
