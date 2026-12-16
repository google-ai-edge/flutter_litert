/// Loads the model files of a package at run time: from the app's bundled
/// assets, by download, both, or through the app's own loader.
///
/// This library is for packages built on flutter_litert that ship models
/// separately from their code. A package subclasses [ModelProvider] with its
/// [ModelManifest] (file names, sizes, SHA-256 checksums and hosts) and its
/// own exception type; its apps then choose one of four modes:
///
/// - [ModelProvider.bundled]: the app's assets only, never the network.
/// - [ModelProvider.download]: downloaded on first use, checked against the
///   SHA-256 of the manifest and cached.
/// - [ModelProvider.bundledThenDownload]: bundled files when present, the
///   others downloaded.
/// - [ModelProvider.custom]: the app's own loader.
///
/// It needs no dependency beyond Flutter and `package:web`: SHA-256
/// ([ModelSha256]), HTTP ([ModelFetcher]) and the app's data folder are
/// built in.
///
/// It is not exported by `package:flutter_litert/flutter_litert.dart`: import
/// it only where models are loaded. The `download_models` command of a
/// package lives in `package:flutter_litert/model_loading_cli.dart`, and a
/// manifest file imports `package:flutter_litert/model_loading_manifest.dart`.
library;

export 'model_loading_manifest.dart';
export 'src/model_loading/model_http.dart'
    show
        ModelFetchResponse,
        ModelFetcher,
        ModelNetworkException,
        ModelRangeFetcher,
        ModelRedirectException,
        parseContentRangeStart;
export 'src/model_loading/model_provider.dart';
export 'src/model_loading/model_sha256.dart' show ModelSha256, sha256Hex;
