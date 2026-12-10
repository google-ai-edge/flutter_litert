/// What a package's model files are (names, sizes, SHA-256 checksums, hosts),
/// which uses of its API need which file, and the error and progress types a
/// model loader reports.
///
/// This library is for packages built on flutter_litert that ship their
/// models separately from their code. A package's manifest file imports it.
/// It is pure Dart and imports neither Flutter nor `dart:io`, so the same
/// manifest serves the package's run-time loader (on every platform,
/// including the web) and its `download_models` command (under `dart run`).
///
/// It holds the types and the usage scanner only. Loading, downloading and
/// caching the files stay in the package, with the dependencies they need.
///
/// It is not exported by `package:flutter_litert/flutter_litert.dart`.
library;

export 'src/model_loading/model_errors.dart';
export 'src/model_loading/model_manifest.dart';
export 'src/model_loading/model_progress.dart';
export 'src/model_loading/model_usage_scanner.dart';
