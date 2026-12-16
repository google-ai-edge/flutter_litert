/// A stand-in for a detector: it loads the model files its options need,
/// and only those, through a [DemoModels].
library;

import 'package:crypto/crypto.dart';

import 'demo_models.dart';

/// The size of the demo detector's main model.
enum DemoVariant {
  /// The default, smaller file.
  small,

  /// The larger file.
  large,
}

/// What the demo detector does.
enum DemoMode {
  /// Everything, including the optional extra model.
  full,

  /// The base and main models only: the extra model is never loaded.
  baseOnly,
}

/// Loads demo model files lazily.
class DemoDetector {
  /// Creates a detector; nothing is loaded until [initialize].
  DemoDetector({
    this.variant = DemoVariant.small,
    this.mode = DemoMode.full,
    this.enableExtra = false,
  });

  /// The main model.
  final DemoVariant variant;

  /// What the detector does.
  final DemoMode mode;

  /// Whether the extra model is used. Only matters when [mode] is
  /// [DemoMode.full].
  final bool enableExtra;

  final Map<String, String> _digests = {};

  /// The SHA-256 of every file loaded so far, by file name.
  Map<String, String> get loadedDigests => Map.unmodifiable(_digests);

  /// The files a detector with these options loads.
  static List<String> modelFilesFor({
    DemoVariant variant = DemoVariant.small,
    DemoMode mode = DemoMode.full,
    bool enableExtra = false,
  }) => [
    'demo_base.bin',
    if (mode == DemoMode.full && enableExtra) 'demo_extra.bin',
    switch (variant) {
      DemoVariant.small => 'demo_small.bin',
      DemoVariant.large => 'demo_large.bin',
    },
  ];

  /// Loads the files this detector needs from [models] (the app's bundled
  /// files when null).
  Future<void> initialize({DemoModels? models}) async {
    final provider = models ?? DemoModels.bundled();
    final files = modelFilesFor(
      variant: variant,
      mode: mode,
      enableExtra: enableExtra,
    );
    for (final file in files) {
      _digests[file] = sha256.convert(await provider.load(file)).toString();
    }
  }
}
