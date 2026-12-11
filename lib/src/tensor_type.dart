/// Data type of a LiteRT tensor.
///
/// This is a platform-independent enum shared across native, web, and
/// unsupported implementations. The integer [value] matches the TfLiteType
/// constants from the C API (`tensorflow/compiler/mlir/lite/core/c/tflite_types.h`
/// in TensorFlow 2.22.0).
///
/// Sub-byte types ([int2], [int4], [uint4]) are stored packed, as in the C
/// API: four [int2] or two [int4]/[uint4] values per byte, so a tensor's
/// byte size is the element count divided by 4 or 2, rounded up.
enum TensorType {
  noType(0),
  float32(1),
  int32(2),
  uint8(3),
  int64(4),
  string(5),
  boolean(6),
  int16(7),
  complex64(8),
  int8(9),
  float16(10),
  float64(11),
  complex128(12),
  uint64(13),
  resource(14),
  variant(15),
  uint32(16),
  uint16(17),
  int4(18),

  /// Brain floating point (16 bits: 1 sign, 8 exponent, 7 mantissa).
  /// Mirrors `kTfLiteBFloat16`.
  bfloat16(19),

  /// Signed 2-bit integer, packed four values per byte. Mirrors `kTfLiteInt2`.
  int2(20),

  /// Unsigned 4-bit integer, packed two values per byte. Mirrors
  /// `kTfLiteUInt4`.
  uint4(21),

  /// 8-bit float with 4 exponent and 3 mantissa bits, finite only (no
  /// infinities). Mirrors `kTfLiteFloat8E4M3FN`.
  float8e4m3fn(22),

  /// 8-bit float with 5 exponent and 2 mantissa bits. Mirrors
  /// `kTfLiteFloat8E5M2`.
  float8e5m2(23);

  const TensorType(this.value);

  /// Looks up a [TensorType] by its integer value.
  ///
  /// Returns [TensorType.noType] if the value is not recognised.
  static TensorType fromValue(int value) {
    // Values are contiguous and equal to declaration index (pinned by
    // tensor_type_test.dart), so index directly instead of scanning. This
    // runs on every Tensor.type access, which is on the inference hot path.
    if (value < 0 || value >= TensorType.values.length) {
      return TensorType.noType;
    }
    return TensorType.values[value];
  }

  final int value;

  @override
  String toString() => name;
}
