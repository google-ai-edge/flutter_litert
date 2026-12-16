/// `DemoModels`: this package's wrapper around flutter_litert's model loading
/// core, written by hand the way a package would (packages with many files
/// generate it).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_litert/model_loading.dart';

import 'demo_model_manifest.dart';

/// A demo model file could not be loaded.
class DemoModelException extends ModelException {
  /// Creates an exception.
  const DemoModelException({
    required super.reason,
    required super.file,
    required super.message,
    super.attempts,
  });

  @override
  String toString() => 'DemoModelException: $message';
}

/// Where the demo detector gets its model files.
class DemoModels extends ModelProvider {
  /// The app's assets only; never uses the network.
  DemoModels.bundled({super.directory, super.bundle})
    : assert(
        _coreIsCompatible(),
        'model loading core $modelLoadingCoreVersion',
      ),
      super.bundled(demoModelManifest);

  /// Downloads each file on first use, checks its SHA-256 and caches it.
  DemoModels.download({
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.attemptsPerHost,
    super.timeout,
    super.fetcher,
    super.headerTimeout,
    super.onCacheWriteFailed,
  }) : assert(
         _coreIsCompatible(),
         'model loading core $modelLoadingCoreVersion',
       ),
       super.download(demoModelManifest);

  /// Bundled files when present, the others downloaded.
  DemoModels.bundledThenDownload({
    super.directory,
    super.bundle,
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.attemptsPerHost,
    super.timeout,
    super.fetcher,
    super.headerTimeout,
    super.onCacheWriteFailed,
  }) : assert(
         _coreIsCompatible(),
         'model loading core $modelLoadingCoreVersion',
       ),
       super.bundledThenDownload(demoModelManifest);

  /// Every file from [load], used as returned.
  DemoModels.custom(Future<Uint8List> Function(String file) load)
    : assert(
        _coreIsCompatible(),
        'model loading core $modelLoadingCoreVersion',
      ),
      super.custom(demoModelManifest, load);

  /// Every demo model file.
  static List<ModelFile> get files => demoModelManifest.files;

  /// The default hosts on this platform, in order.
  static List<String> get defaultHosts =>
      demoModelManifest.defaultHosts(web: kIsWeb);

  // This wrapper was written for model loading core 3.3.
  static bool _coreIsCompatible() =>
      isModelLoadingCoreCompatible(major: 3, minor: 3);

  @override
  @protected
  DemoModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  }) => DemoModelException(
    reason: reason,
    file: file,
    attempts: attempts,
    message: message,
  );
}
