/// Bit flags for `XNNPackDelegateOptions.flags`.
///
/// Each constant mirrors a `TFLITE_XNNPACK_DELEGATE_FLAG_*` macro in the
/// official `tensorflow/lite/delegates/xnnpack/xnnpack_delegate.h`
/// (TF v2.22.0), with the same value. Combine them with `|`:
///
/// ```dart
/// final options = XNNPackDelegateOptions(
///   flags: XNNPackDelegateFlags.qs8 | XNNPackDelegateFlags.qu8 |
///       XNNPackDelegateFlags.forceFp16,
/// );
/// ```
///
/// These are plain integers, so they are available on every platform; the web
/// `XNNPackDelegateOptions` accepts and ignores them.
abstract final class XNNPackDelegateFlags {
  /// `TFLITE_XNNPACK_DELEGATE_FLAG_QS8`: "Enable XNNPACK acceleration for
  /// signed quantized 8-bit inference. This includes operators with
  /// channel-wise quantized weights."
  static const int qs8 = 0x00000001;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_QU8`: "Enable XNNPACK acceleration for
  /// unsigned quantized 8-bit inference."
  static const int qu8 = 0x00000002;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_FORCE_FP16`: "Force FP16 inference for FP32
  /// operators."
  static const int forceFp16 = 0x00000004;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_DYNAMIC_FULLY_CONNECTED`: "Enable XNNPACK
  /// acceleration for FULLY_CONNECTED operator with dynamic weights."
  static const int dynamicFullyConnected = 0x00000008;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_VARIABLE_OPERATORS`: "Enable XNNPACK
  /// acceleration for VAR_HANDLE, READ_VARIABLE, and ASSIGN_VARIABLE
  /// operators."
  static const int variableOperators = 0x00000010;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_TRANSIENT_INDIRECTION_BUFFER`: "Enable
  /// transient indirection buffer to reduce memory usage in selected
  /// operators. Indirection buffer initialization will take place on every
  /// inference run, instead of only once during initialization of the
  /// operators."
  static const int transientIndirectionBuffer = 0x00000020;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_ENABLE_LATEST_OPERATORS`: "Enable the latest
  /// XNNPACK operators and features in the delegate which have not yet been
  /// enabled by default."
  static const int enableLatestOperators = 0x00000040;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_ENABLE_SUBGRAPH_RESHAPING`: "Enable XNNPack
  /// subgraph reshaping. This means that models with dynamic tensors are
  /// supported and that inputs may be efficiently resized."
  static const int enableSubgraphReshaping = 0x00000080;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_SLOW_CONSISTENT_ARITHMETIC`: "This flag
  /// indicates that XNNPACK should attempt to produce numerically consistent
  /// results from a specific build of XNNPACK. This causes XNNPACK to avoid
  /// using faster codepaths that are numerically inconsistent with any other
  /// codepath that could be used in the same compiled delegate."
  static const int slowConsistentArithmetic = 0x00000200;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_DISABLE_SUBGRAPH_RESHAPING`: "Disable
  /// XNNPack subgraph reshaping. This means that models with dynamic tensors
  /// are not supported."
  static const int disableSubgraphReshaping = 0x00000400;

  /// `TFLITE_XNNPACK_DELEGATE_FLAG_DISABLE_DYNAMICALLY_QUANTIZED_OPS` (new in
  /// TF 2.22.0): "Disable delegation of dynamically quantized ops."
  static const int disableDynamicallyQuantizedOps = 0x00000800;
}
