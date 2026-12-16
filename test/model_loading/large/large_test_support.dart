import 'package:flutter/services.dart';
import 'package:flutter_litert/model_loading.dart';

import 'fault_server.dart';

/// The name of the synthetic test file.
const bigName = 'big.bin';

/// The SHA-256 of the synthetic file of [size] bytes.
String syntheticSha256(int size) {
  final hash = ModelSha256();
  const chunk = 1 << 20;
  for (var at = 0; at < size; at += chunk) {
    hash.add(syntheticBytes(at, at + chunk < size ? at + chunk : size));
  }
  return hash.closeHex();
}

final Map<int, String> _shaCache = {};

/// A manifest of package `pkg_big` with one synthetic file of [size] bytes
/// whose default host is unreachable (tests pass `hosts:`).
ModelManifest bigManifest(int size) => ModelManifest(
  package: 'pkg_big',
  modelsClass: 'BigModels',
  bundledDirectory: 'assets/pkg_big/models',
  files: [
    ModelFile(
      name: bigName,
      sizeBytes: size,
      sha256: _shaCache[size] ??= syntheticSha256(size),
      description: 'A synthetic file of $size bytes.',
      package: 'pkg_big',
      version: 'models-test',
      nativeHosts: const [
        ModelHost(id: 'github', label: 'GitHub', base: 'http://127.0.0.1:9'),
      ],
      webHosts: const [
        ModelHost(id: 'github', label: 'GitHub', base: 'http://127.0.0.1:9'),
      ],
    ),
  ],
  usage: const ModelUsage(triggers: ['BigDetector'], baseFiles: [bigName]),
);

/// The test package's exception type.
class BigModelException extends ModelException {
  const BigModelException({
    required super.reason,
    required super.file,
    required super.message,
    super.attempts,
  });
}

/// A models class over [bigManifest].
class BigModels extends ModelProvider {
  BigModels.download(
    int size, {
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.attemptsPerHost,
    super.timeout,
    super.fetcher,
    super.headerTimeout,
    super.onCacheWriteFailed,
  }) : super.download(bigManifest(size));

  BigModels.bundled(int size, {super.bundle})
    : super.bundled(bigManifest(size));

  BigModels.bundledThenDownload(
    int size, {
    super.bundle,
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.fetcher,
  }) : super.bundledThenDownload(bigManifest(size));

  BigModels.custom(int size, Future<Uint8List> Function(String file) load)
    : super.custom(bigManifest(size), load);

  @override
  BigModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  }) => BigModelException(
    reason: reason,
    file: file,
    attempts: attempts,
    message: message,
  );
}
