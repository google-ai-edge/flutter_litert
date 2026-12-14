/// Bit flags for `Interpreter.setCustomAllocationForTensor`.
///
/// Each constant mirrors a value of `TfLiteCustomAllocationFlags` in the
/// official `tensorflow/lite/core/c/common.h` (TF v2.22.0), with the same
/// value: "The flags used in `Interpreter::SetCustomAllocationForTensor`.
/// Note that this is a bitmask, so the values should be 1, 2, 4, 8, ...etc."
///
/// These are plain integers, so they are available on every platform.
abstract final class CustomAllocationFlags {
  /// `kTfLiteCustomAllocationFlagsNone`: no flags.
  static const int none = 0;

  /// `kTfLiteCustomAllocationFlagsSkipAlignCheck`: "Skips checking whether
  /// allocation.data points to an aligned buffer as expected by the TFLite
  /// runtime. NOTE: Setting this flag can cause crashes when calling Invoke().
  /// Use with caution."
  static const int skipAlignCheck = 1;
}
