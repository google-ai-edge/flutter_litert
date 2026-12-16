import 'dart:typed_data';

import 'model_fetch.dart' show ModelPartSink, ModelResumablePartSink;

/// Model cache for platforms that have neither `dart:io` nor
/// `dart:js_interop`. No Flutter platform selects it; it exists so the
/// conditional export in `model_cache.dart` has a default.
class ModelCache {
  /// Always throws [UnsupportedError].
  ModelCache({
    required String packageName,
    required String releaseTag,
    String? directory,
    void Function(String fileName, Object error)? onWriteFailed,
  }) {
    _unsupported();
  }

  /// False: no files here.
  static const bool supportsFiles = false;

  /// Returns the cached bytes of [fileName], or null when not cached.
  Future<Uint8List?> read(String fileName) => _unsupported();

  /// Stores [bytes] as [fileName].
  Future<void> write(String fileName, Uint8List bytes) => _unsupported();

  /// Removes [fileName] from the cache, if present.
  Future<void> delete(String fileName) => _unsupported();

  /// The folder the files are stored in.
  Future<String?> directoryPath() => _unsupported();

  /// Removes the files named [fileNames]; every other file stays.
  Future<void> clear(Iterable<String> fileNames) => _unsupported();

  /// See the native cache.
  Future<void> clearLegacy(Iterable<String> fileNames) async {}

  /// Unsupported.
  Future<String> pathOf(String fileName) => _unsupported();

  /// Unsupported.
  Future<ModelPartSink> openPart(String fileName) => _unsupported();

  /// Unsupported.
  Future<String> commit(
    String fileName,
    String path, {
    required String sha256,
    bool keepSource = false,
  }) => _unsupported();

  /// Unsupported.
  Future<void> stamp(String fileName, String sha256) => _unsupported();

  /// Unsupported.
  Future<bool> isStamped(String fileName, String sha256, int size) =>
      _unsupported();

  /// Unsupported.
  Future<(int, String)?> hashOf(String path) => _unsupported();

  /// Unsupported.
  Future<int> removeStaleParts(
    String fileName,
    Duration age, {
    String? sha256,
    Duration? resumableAge,
  }) => _unsupported();

  /// Unsupported.
  Future<ModelResumablePartSink?> openResumablePart(
    String fileName, {
    required String sha256,
    required int size,
  }) => _unsupported();
}

Never _unsupported() =>
    throw UnsupportedError('No model cache is available on this platform.');
