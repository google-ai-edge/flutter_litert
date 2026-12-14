import 'dart:typed_data';

/// Memory an `Interpreter` uses as a tensor's buffer, set with
/// `Interpreter.setCustomAllocationForTensor`, mirroring
/// `TfLiteCustomAllocation` in the TensorFlow Lite C API (`common.h`,
/// TF v2.22.0).
///
/// Custom allocations need native memory, so every member throws an
/// [UnsupportedError] on web.
class CustomAllocation {
  /// `kDefaultTensorAlignment` in `tensorflow/lite/util.h` (TF v2.22.0).
  static const int defaultTensorAlignment = 64;

  /// Throws an [UnsupportedError] on web.
  CustomAllocation(int bytes) {
    throw UnsupportedError('CustomAllocation is not supported on web');
  }

  /// Size of the memory, in bytes. Throws an [UnsupportedError] on web.
  int get bytes =>
      throw UnsupportedError('CustomAllocation is not supported on web');

  /// Always false on web.
  bool get ownsMemory => false;

  /// Always true on web.
  bool get isFreed => true;

  /// Throws an [UnsupportedError] on web.
  Uint8List asUint8List() =>
      throw UnsupportedError('CustomAllocation is not supported on web');

  /// Throws an [UnsupportedError] on web.
  void free() =>
      throw UnsupportedError('CustomAllocation is not supported on web');
}
