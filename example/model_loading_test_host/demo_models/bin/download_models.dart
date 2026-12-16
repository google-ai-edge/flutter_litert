/// Bundles the demo model files into an app's assets:
/// `dart run demo_models:download_models --help`.
///
/// The files come from the local server, so start it first:
/// `dart run tool/serve_models.dart`.
library;

import 'dart:io';

import 'package:flutter_litert/model_loading_cli.dart';
import 'package:demo_models/src/demo_model_manifest.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runModelCli(arguments, demoModelManifest);
}
