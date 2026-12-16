/// A stand-in for a package built on flutter_litert's model loading core.
///
/// Like such a package, it exports its detector, its models class and the
/// core types an app needs to handle errors and progress.
library;

export 'package:flutter_litert/model_loading.dart'
    show
        ModelAttempt,
        ModelDownloadProgress,
        ModelDownloadProgressCallback,
        ModelErrorReason,
        ModelException,
        ModelFile,
        ModelHost;

export 'src/demo_detector.dart';
export 'src/demo_models.dart';
