/*
 * Copyright 2023 The TensorFlow Authors. All Rights Reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *             http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
import '../web/delegate.dart';
import 'xnnpack_delegate_flags.dart';

/// XNNPack Delegate (no-op on web)
class XNNPackDelegate extends Delegate {
  final int _flags;

  XNNPackDelegate({XNNPackDelegateOptions? options})
    : _flags = switch (options?.flags ?? 0) {
        0 => XNNPackDelegateFlags.qs8 | XNNPackDelegateFlags.qu8,
        final flags => flags,
      };

  /// The flags this delegate was created with, `qs8 | qu8` when none were
  /// given, as on native. On web the delegate is a no-op, so this only
  /// echoes the options.
  int get flags => _flags;

  /// Always false on web: the JS runtimes have no XNNPack weight cache.
  static bool get canUseInMemoryWeightCacheProvider => false;

  /// Not available on web: throws an [UnsupportedError].
  static String get inMemoryFilePath => throw UnsupportedError(
    'XNNPackDelegate.inMemoryFilePath is not supported on web',
  );

  @override
  void delete() {}
}

/// XNNPackDelegate Options (no-op on web)
class XNNPackDelegateOptions {
  /// The flags passed in, recorded but ignored on web.
  final int flags;

  XNNPackDelegateOptions({
    int numThreads = 1,
    this.flags = 0,
    String? weightCacheFilePath,
    XNNPackWeightsCache? weightsCache,
  });

  void delete() {}
}

/// XNNPack weights cache (not available on web).
///
/// Neither TFLite.js nor LiteRT.js 2.6.0 exposes XNNPack's weights cache, so
/// creating one throws an [UnsupportedError].
class XNNPackWeightsCache {
  XNNPackWeightsCache({int? size}) {
    throw UnsupportedError('XNNPackWeightsCache is not supported on web');
  }

  bool get isDeleted => true;

  bool finalizeSoft() =>
      throw UnsupportedError('XNNPackWeightsCache is not supported on web');

  bool finalizeHard() =>
      throw UnsupportedError('XNNPackWeightsCache is not supported on web');

  void delete() =>
      throw UnsupportedError('XNNPackWeightsCache is not supported on web');
}
