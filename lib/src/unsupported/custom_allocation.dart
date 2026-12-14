import 'dart:typed_data';

/// Memory an `Interpreter` uses as a tensor's buffer, set with
/// `Interpreter.setCustomAllocationForTensor`, mirroring
/// `TfLiteCustomAllocation` in the TensorFlow Lite C API (`common.h`,
/// TF v2.22.0).
///
/// Custom allocations need native memory, so every member throws an
/// [UnsupportedError] on this platform.
class CustomAllocation {
  /// `kDefaultTensorAlignment` in `tensorflow/lite/util.h` (TF v2.22.0).
  static const int defaultTensorAlignment = 64;

  /// Throws an [UnsupportedError] on this platform.
  CustomAllocation(int bytes) {
    throw UnsupportedError(
      'CustomAllocation is not supported on this platform',
    );
  }

  /// Size of the memory, in bytes. Throws an [UnsupportedError] on this platform.
  int get bytes => throw UnsupportedError(
    'CustomAllocation is not supported on this platform',
  );

  /// Always false on this platform.
  bool get ownsMemory => false;

  /// Always true on this platform.
  bool get isFreed => true;

  /// Throws an [UnsupportedError] on this platform.
  Uint8List asUint8List() => throw UnsupportedError(
    'CustomAllocation is not supported on this platform',
  );

  /// Throws an [UnsupportedError] on this platform.
  void free() => throw UnsupportedError(
    'CustomAllocation is not supported on this platform',
  );
}
