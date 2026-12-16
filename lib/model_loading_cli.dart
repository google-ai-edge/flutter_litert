/// The `download_models` command of a package built on the model loading
/// core: bundles model files into an app's assets at build time.
///
/// A package's `bin/download_models.dart` calls [runModelCli] with its
/// manifest:
///
/// ```dart
/// import 'dart:io';
///
/// import 'package:flutter_litert/model_loading_cli.dart';
/// import 'package:my_detection/src/model_loading/my_detection_model_manifest.dart';
///
/// Future<void> main(List<String> arguments) async {
///   exitCode = await runModelCli(arguments, myDetectionModelManifest);
/// }
/// ```
///
/// Pure Dart with `dart:io`: it imports no Flutter library, directly or
/// transitively, so `dart run my_detection:download_models` can load it. Do
/// not import it from code that runs in an app or on the web.
library;

export 'model_loading_manifest.dart';
export 'src/model_loading/model_cli.dart';
export 'src/model_loading/model_http.dart'
    show
        ModelFetchResponse,
        ModelFetcher,
        ModelNetworkException,
        ModelRangeFetcher,
        ModelRedirectException,
        parseContentRangeStart;
export 'src/model_loading/model_sha256.dart' show ModelSha256, sha256Hex;
