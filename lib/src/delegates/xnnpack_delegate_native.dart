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
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:quiver/check.dart';
import '../bindings/bindings.dart';
import '../bindings/tensorflow_lite_bindings_generated.dart';

import '../native/delegate.dart';
import 'xnnpack_delegate_flags.dart';

/// XNNPack Delegate
class XNNPackDelegate implements Delegate {
  Pointer<TfLiteDelegate> _delegate;
  bool _deleted = false;

  @override
  Pointer<TfLiteDelegate> get base => _delegate;

  XNNPackDelegate._(this._delegate);

  /// Creates an XNNPACK delegate with optional [options].
  factory XNNPackDelegate({XNNPackDelegateOptions? options}) {
    if (options == null) {
      return XNNPackDelegate._(
        tfliteBinding.TfLiteXNNPackDelegateCreate(nullptr),
      );
    }
    return XNNPackDelegate._(
      tfliteBinding.TfLiteXNNPackDelegateCreate(options.base),
    );
  }

  /// The [XNNPackDelegateFlags] bitfield this delegate was created with.
  ///
  /// Mirrors `TfLiteXNNPackDelegateGetFlags` in the official
  /// `xnnpack_delegate.h` (TF v2.22.0): "Returns the flags used for an XNNPack
  /// delegate. See documentation for TfLiteXNNPackDelegateOptions.flags."
  /// The header marks it "experimental and subject to change".
  int get flags {
    checkState(!_deleted, message: 'XNNPackDelegate already deleted.');
    _requireSymbol('TfLiteXNNPackDelegateGetFlags', 'XNNPackDelegate.flags');
    return tfliteBinding.TfLiteXNNPackDelegateGetFlags(_delegate);
  }

  /// Whether this system can run the in-memory XNNPack weight cache, that is
  /// whether [inMemoryFilePath] works as a weight cache file path.
  ///
  /// Mirrors `TfLiteXNNPackDelegateCanUseInMemoryWeightCacheProvider` in the
  /// official `xnnpack_delegate.h` (TF v2.22.0): "Returns true on systems that
  /// support running the in-memory weight cache provider." The XNNPack README
  /// notes this needs the `memfd_create` system call.
  static bool get canUseInMemoryWeightCacheProvider {
    _requireSymbol(
      'TfLiteXNNPackDelegateCanUseInMemoryWeightCacheProvider',
      'XNNPackDelegate.canUseInMemoryWeightCacheProvider',
    );
    return tfliteBinding.TfLiteXNNPackDelegateCanUseInMemoryWeightCacheProvider();
  }

  /// A file path that, passed as
  /// `XNNPackDelegateOptions(weightCacheFilePath: ...)`, activates the
  /// in-memory weight cache instead of a file on disk.
  ///
  /// Mirrors `TfLiteXNNPackDelegateInMemoryFilePath` in the official
  /// `xnnpack_delegate.h` (TF v2.22.0): "Returns a file path that will
  /// activate the in-memory weight cache that enables weight deduplication."
  /// Check [canUseInMemoryWeightCacheProvider] first.
  static String get inMemoryFilePath {
    _requireSymbol(
      'TfLiteXNNPackDelegateInMemoryFilePath',
      'XNNPackDelegate.inMemoryFilePath',
    );
    return tfliteBinding.TfLiteXNNPackDelegateInMemoryFilePath()
        .cast<Utf8>()
        .toDartString();
  }

  /// Releases native XNNPACK delegate resources.
  @override
  void delete() {
    checkState(!_deleted, message: 'XNNPackDelegate already deleted.');
    tfliteBinding.TfLiteXNNPackDelegateDelete(_delegate);
    _deleted = true;
  }
}

/// XNNPackDelegate Options
class XNNPackDelegateOptions {
  Pointer<TfLiteXNNPackDelegateOptions> _options;
  bool _deleted = false;
  Pointer<Utf8>? _nativeWeightCacheFilePath;

  /// Pointer to the underlying native options struct.
  Pointer<TfLiteXNNPackDelegateOptions> get base => _options;

  XNNPackDelegateOptions._(this._options, this._nativeWeightCacheFilePath);

  /// Creates XNNPACK delegate options.
  ///
  /// [flags] is a bitfield of [XNNPackDelegateFlags]. When it is 0 the
  /// delegate gets `qs8 | qu8`, what `TfLiteXNNPackDelegateOptionsDefault()`
  /// sets in the shipped builds.
  ///
  /// [weightsCache] mirrors the `weights_cache` field of the official
  /// `TfLiteXNNPackDelegateOptions` (TF v2.22.0): a "Cache for packed weights,
  /// can be shared between multiple instances of delegates." The cache is not
  /// owned by these options: keep it alive, and delete it only after every
  /// interpreter that uses it is closed. While it is set, the header says
  /// [weightCacheFilePath] is not used ("the weight cache will only be loaded
  /// from this if `weights_cache` is undefined").
  factory XNNPackDelegateOptions({
    int numThreads = 1,
    int flags = 0,
    String? weightCacheFilePath,
    XNNPackWeightsCache? weightsCache,
  }) {
    // Checked before anything is allocated, so a throw leaks nothing.
    if (weightsCache != null) {
      checkState(
        !weightsCache._deleted,
        message: 'XNNPackWeightsCache already deleted.',
      );
    }
    final options = calloc<TfLiteXNNPackDelegateOptions>();
    // Build the options struct in Dart rather than calling the native
    // TfLiteXNNPackDelegateOptionsDefault(), which returns the struct by value.
    // That by-value FFI return (a >16-byte struct goes through the AArch64 x8
    // hidden-pointer trampoline) crashes the Dart VM on the arm64 Android
    // emulator; upstream tflite_flutter avoids it the same way. calloc already
    // zero-initialized every field, so we only set what differs from zero and
    // replicate the QS8 + QU8 quantization flags that Default() would have set.
    options.ref.num_threads = numThreads;
    options.ref.flags = flags != 0
        ? flags
        : TFLITE_XNNPACK_DELEGATE_FLAG_QS8 | TFLITE_XNNPACK_DELEGATE_FLAG_QU8;
    // LiteRT 2.3.2 appended this field, growing the struct from 56 to 64
    // bytes on 64-bit hosts, and its delegate copies the whole struct. The
    // Android runtime (LiteRT 2.4.1) and TensorFlow Lite 2.22.0 (iOS, macOS,
    // Linux, Windows) have it too.
    options.ref.weight_cache_lock_memory = false;

    if (weightsCache != null) {
      options.ref.weights_cache = weightsCache._cache;
    }

    Pointer<Utf8>? nativePath;
    if (weightCacheFilePath != null) {
      nativePath = weightCacheFilePath.toNativeUtf8();
      options.ref.weight_cache_file_path = nativePath.cast<Char>();
    }

    return XNNPackDelegateOptions._(options, nativePath);
  }

  /// Releases native resources for these options.
  void delete() {
    checkState(!_deleted, message: 'XNNPackDelegate already deleted.');
    if (_nativeWeightCacheFilePath != null) {
      malloc.free(_nativeWeightCacheFilePath!);
    }
    calloc.free(_options);
    _deleted = true;
  }
}

void _requireSymbol(String symbol, String feature) {
  if (!tfliteProvidesSymbol(symbol)) {
    throw tfliteSymbolUnsupported(symbol, feature);
  }
}

/// A cache for XNNPack's packed weights that several XNNPack delegates can
/// share, so interpreters built from the same model pack each weight once.
///
/// Mirrors the `TfLiteXNNPackDelegateWeightsCache` C API in the official
/// `xnnpack_delegate.h` (TF v2.22.0). Pass it as
/// `XNNPackDelegateOptions(weightsCache: ...)`. The official flow, from
/// `weights_cache_test.cc` at v2.22.0:
///
/// 1. create the cache;
/// 2. create the interpreters whose delegates use it (the delegate packs and
///    inserts weights when the interpreter is created);
/// 3. call [finalizeHard] (no more interpreters) or [finalizeSoft] (more may
///    follow, but they can only reuse cached weights);
/// 4. run inference. Invoking before the cache is finalized fails.
///
/// Delete the cache with [delete] only after every interpreter and delegate
/// using it is closed.
///
/// Throws an [UnsupportedError] on runtimes without the XNNPack weights cache
/// C API (the Google Play services runtime, and iOS, whose TensorFlow Lite C
/// library has no XNNPack C API).
class XNNPackWeightsCache {
  final Pointer<TfLiteXNNPackDelegateWeightsCache> _cache;
  bool _deleted = false;

  XNNPackWeightsCache._(this._cache);

  /// Pointer to the underlying native cache.
  Pointer<TfLiteXNNPackDelegateWeightsCache> get base => _cache;

  /// Whether [delete] has been called.
  bool get isDeleted => _deleted;

  /// Creates an empty weights cache.
  ///
  /// With [size], mirrors `TfLiteXNNPackDelegateWeightsCacheCreateWithSize`:
  /// "Creates a new weights cache with a specified initial size that can be
  /// shared with multiple delegate instances. The weights cache can hold up to
  /// size bytes without growing." Without it, mirrors
  /// `TfLiteXNNPackDelegateWeightsCacheCreate`; the header says to "Prefer
  /// TfLiteXNNPackDelegateWeightsCacheCreateWithSize which can reduce memory
  /// bandwidth."
  ///
  /// Throws a [StateError] if XNNPack cannot create the cache (the C function
  /// returns null) and an [ArgumentError] if [size] is negative.
  factory XNNPackWeightsCache({int? size}) {
    final symbol = size == null
        ? 'TfLiteXNNPackDelegateWeightsCacheCreate'
        : 'TfLiteXNNPackDelegateWeightsCacheCreateWithSize';
    _requireSymbol(symbol, 'XNNPackWeightsCache');
    if (size != null) {
      checkArgument(size >= 0, message: 'size must not be negative: $size');
    }
    final cache = size == null
        ? tfliteBinding.TfLiteXNNPackDelegateWeightsCacheCreate()
        : tfliteBinding.TfLiteXNNPackDelegateWeightsCacheCreateWithSize(size);
    checkState(
      cache != nullptr,
      message: '$symbol failed to create an XNNPack weights cache.',
    );
    return XNNPackWeightsCache._(cache);
  }

  /// Soft-finalizes the cache and returns whether it succeeded.
  ///
  /// Mirrors `TfLiteXNNPackDelegateWeightsCacheFinalizeSoft`: "Extra space
  /// will be left in the weights cache to allow for cache "insertion" only if
  /// it is a cache hit. This has memory overhead compared to
  /// TfLiteXNNPackDelegateWeightsCacheFinalizeHard. Use this if the number of
  /// interpreter instances using XNNPACK delegate is not fixed (e.g. created
  /// based on workload in a server daemon). Returns true on success, false on
  /// error."
  bool finalizeSoft() {
    checkState(!_deleted, message: 'XNNPackWeightsCache already deleted.');
    _requireSymbol(
      'TfLiteXNNPackDelegateWeightsCacheFinalizeSoft',
      'XNNPackWeightsCache.finalizeSoft',
    );
    return tfliteBinding.TfLiteXNNPackDelegateWeightsCacheFinalizeSoft(_cache);
  }

  /// Hard-finalizes the cache and returns whether it succeeded.
  ///
  /// Mirrors `TfLiteXNNPackDelegateWeightsCacheFinalizeHard`: "cache is
  /// effectively frozen and no more cache operations are allowed. Memory is
  /// resized to smallest possible. Use this if the number of interpreter
  /// instances using XNNPACK delegate can be fixed and all creation of
  /// instances can happen up front. This has the lowest memory usage. Returns
  /// true on success, false on error."
  bool finalizeHard() {
    checkState(!_deleted, message: 'XNNPackWeightsCache already deleted.');
    _requireSymbol(
      'TfLiteXNNPackDelegateWeightsCacheFinalizeHard',
      'XNNPackWeightsCache.finalizeHard',
    );
    return tfliteBinding.TfLiteXNNPackDelegateWeightsCacheFinalizeHard(_cache);
  }

  /// Destroys the cache.
  ///
  /// Mirrors `TfLiteXNNPackDelegateWeightsCacheDelete`. Call it only after
  /// every interpreter and delegate that uses the cache has been closed.
  void delete() {
    checkState(!_deleted, message: 'XNNPackWeightsCache already deleted.');
    tfliteBinding.TfLiteXNNPackDelegateWeightsCacheDelete(_cache);
    _deleted = true;
  }
}
