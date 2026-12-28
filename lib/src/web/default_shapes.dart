import 'dart:math';
import 'dart:typed_data';

/// Gives the inputs and outputs of a .tflite model their default sizes, for a
/// runtime that cannot run a model with a dynamic dimension.
///
/// A .tflite tensor stores a default `shape` (`[1, 128]`) and, when a dimension
/// may change, a `shape_signature` (`[-1, 128]`). The native `Interpreter`
/// allocates `shape`. LiteRT.js 2.6.0 reports `shape_signature`, and its `run`
/// then refuses every input, because no real shape equals `[-1, 128]`.
///
/// Returns a copy of [model] whose signatures hold the default sizes, so
/// LiteRT.js sees the shapes the native `Interpreter` allocates. Returns
/// [model] itself, untouched, when:
///
///  * no input or output is dynamic;
///  * a size may depend on values the model computes, or is given as an int32
///    or int64 input. See [_mayComputeSizes];
///  * the model has several subgraphs, a default size below 1, or a layout this
///    function does not know.
Uint8List withDefaultShapes(Uint8List model) {
  try {
    return _withDefaultShapes(model) ?? model;
  } catch (_) {
    // Not a model this reader understands: LiteRT.js reports what is wrong.
    return model;
  }
}

// Field numbers and type codes of the TFLite schema (schema.fbs).
const int _modelOperatorCodes = 1;
const int _modelSubgraphs = 2;
const int _subgraphTensors = 0;
const int _subgraphInputs = 1;
const int _subgraphOutputs = 2;
const int _subgraphOperators = 3;
const int _tensorShape = 0;
const int _tensorType = 1;
const int _tensorShapeSignature = 7;
const int _operatorCodeIndex = 0;
const int _operatorInputs = 1;
const int _operatorOutputs = 2;
const int _operatorCodeByte = 0;
const int _operatorCodeInt = 3;
const int _typeInt32 = 2;
const int _typeInt64 = 4;
const int _range = 96;

/// Operators that may read or write computed integers, by builtin code, with
/// the number of leading operands that are only values. The operands after
/// those set a size, such as the new shape of a RESHAPE, or an axis.
///
/// The output sizes of these operators do not depend on the leading operands.
/// Each one was checked on LiteRT.js 2.6.0 with int32 values, and with int64
/// values where TFLite supports them, and returned the values TFLite computes.
const Map<int, int> _valueOperands = {
  0: 2, // ADD
  2: _all, // CONCATENATION
  18: 2, // MUL
  22: 1, // RESHAPE
  34: 1, // PAD
  36: 2, // GATHER
  39: 1, // TRANSPOSE
  40: 1, // MEAN
  41: 2, // SUB
  42: 2, // DIV
  45: 1, // STRIDED_SLICE
  48: 1, // TOPK_V2
  53: 1, // CAST
  55: 2, // MAXIMUM
  56: 1, // ARG_MAX
  57: 2, // MINIMUM
  58: 2, // LESS
  59: 1, // NEG
  61: 2, // GREATER
  62: 2, // GREATER_EQUAL
  63: 2, // LESS_EQUAL
  65: 1, // SLICE
  69: 1, // TILE
  70: 1, // EXPAND_DIMS
  71: 2, // EQUAL
  72: 2, // NOT_EQUAL
  74: 1, // SUM
  78: 2, // POW
  79: 1, // ARG_MIN
  81: 1, // REDUCE_PROD
  82: 1, // REDUCE_MAX
  83: _all, // PACK
  85: 1, // ONE_HOT
  88: 1, // UNPACK
  89: 1, // REDUCE_MIN
  90: 2, // FLOOR_DIV
  95: 2, // FLOOR_MOD
  99: 2, // SQUARED_DIFFERENCE
  101: 1, // ABS
  107: 2, // GATHER_ND
  123: 3, // SELECT_V2
};
const int _all = 0x7fffffff;

Uint8List? _withDefaultShapes(Uint8List model) {
  final reader = _FlatBuffer(ByteData.sublistView(model));
  final subgraphs = reader.offsets(reader.offset(0), _modelSubgraphs);
  if (subgraphs.length != 1) return null;
  final subgraph = subgraphs.single;
  final tensors = reader.offsets(subgraph, _subgraphTensors);

  final isDynamic = [
    ...reader.ints(subgraph, _subgraphInputs),
    ...reader.ints(subgraph, _subgraphOutputs),
  ].any((i) => reader.ints(tensors[i], _tensorShapeSignature).any(_unknown));
  if (!isDynamic) return null;

  if (_mayComputeSizes(reader, subgraph, tensors)) return null;

  final result = Uint8List.fromList(model);
  final writer = ByteData.sublistView(result);
  for (final tensor in tensors) {
    final signature = reader.ints(tensor, _tensorShapeSignature);
    if (!signature.any(_unknown)) continue;
    final shape = reader.ints(tensor, _tensorShape);
    if (shape.length != signature.length || shape.any((d) => d <= 0)) {
      return null;
    }
    final start = reader.vector(tensor, _tensorShapeSignature).start;
    for (int d = 0; d < shape.length; d++) {
      final position = start + 4 * d;
      final written = writer.getInt32(position, Endian.little);
      // Two tensors may share one signature: both must want the same size.
      if (written != signature[d] && written != shape[d]) return null;
      writer.setInt32(position, shape[d], Endian.little);
    }
  }
  return result;
}

/// Whether a tensor size may depend on values that are only known while the
/// model runs. LiteRT.js then returns wrong values without an error, even when
/// the inputs have their default sizes.
///
/// TFLite operators take sizes as int32 or int64 tensors. So every integer that
/// is not a constant of the model is followed: an operator that touches one has
/// to be in [_valueOperands] and may only use it as a value. Anything else
/// counts as a size (`SHAPE`, `WHERE`, `NON_MAX_SUPPRESSION_V4`, a computed
/// operand of `RESHAPE`, an operator this file does not know, ...): refusing a
/// model that would work gives an error, accepting one that does not gives
/// wrong results. `RANGE` also derives its size from float operands.
bool _mayComputeSizes(_FlatBuffer reader, int subgraph, List<int> tensors) {
  final operators = reader.offsets(subgraph, _subgraphOperators);
  final notConstant = {
    ...reader.ints(subgraph, _subgraphInputs),
    for (final operator in operators)
      ...reader.ints(operator, _operatorOutputs),
  };
  bool isComputedInteger(int tensor) {
    // An operand of -1 is an optional one that is not used.
    if (tensor < 0 || !notConstant.contains(tensor)) return false;
    final type = reader.byte(tensors[tensor], _tensorType);
    return type == _typeInt32 || type == _typeInt64;
  }

  final codes = reader.offsets(reader.offset(0), _modelOperatorCodes);
  for (final operator in operators) {
    final code = codes[reader.int32(operator, _operatorCodeIndex)];
    // Codes above 126 do not fit the older byte field, which then holds 127.
    final builtin = max(
      reader.byte(code, _operatorCodeByte),
      reader.int32(code, _operatorCodeInt),
    );
    if (builtin == _range) return true;
    final inputs = reader.ints(operator, _operatorInputs);
    final values = _valueOperands[builtin] ?? 0;
    if (inputs.skip(values).any(isComputedInteger)) return true;
    if (values == 0 &&
        reader.ints(operator, _operatorOutputs).any(isComputedInteger)) {
      return true;
    }
  }
  return false;
}

bool _unknown(int dimension) => dimension < 0;

/// The few FlatBuffers reads [withDefaultShapes] needs.
class _FlatBuffer {
  _FlatBuffer(this._data);

  final ByteData _data;

  /// Follows the offset stored at [position].
  int offset(int position) =>
      position + _data.getUint32(position, Endian.little);

  /// Position of [field] in the table at [table], or null when it is not set.
  int? _field(int table, int field) {
    final vtable = table - _data.getInt32(table, Endian.little);
    final entry = 4 + 2 * field;
    if (entry >= _data.getUint16(vtable, Endian.little)) return null;
    final relative = _data.getUint16(vtable + entry, Endian.little);
    return relative == 0 ? null : table + relative;
  }

  int byte(int table, int field) {
    final position = _field(table, field);
    return position == null ? 0 : _data.getUint8(position);
  }

  int int32(int table, int field) {
    final position = _field(table, field);
    return position == null ? 0 : _data.getInt32(position, Endian.little);
  }

  ({int start, int length}) vector(int table, int field) {
    final position = _field(table, field);
    if (position == null) return (start: 0, length: 0);
    final vector = offset(position);
    return (start: vector + 4, length: _data.getUint32(vector, Endian.little));
  }

  List<int> ints(int table, int field) {
    final (:start, :length) = vector(table, field);
    return [
      for (int i = 0; i < length; i++)
        _data.getInt32(start + 4 * i, Endian.little),
    ];
  }

  /// The tables of the vector of tables in [field].
  List<int> offsets(int table, int field) {
    final (:start, :length) = vector(table, field);
    return [for (int i = 0; i < length; i++) offset(start + 4 * i)];
  }
}
