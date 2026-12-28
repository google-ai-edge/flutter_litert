import 'dart:typed_data';

/// Builds the bytes of a .tflite model with only the fields a test needs, for
/// models no converter writes. Nothing here can run.

/// Tensor types and operator codes of the TFLite schema.
const float32 = 0, int32 = 2, int64 = 4;
const opAdd = 0, opReshape = 22, opStridedSlice = 45, opArgMax = 56;
const opShape = 77, opRange = 96, opWhere = 109, opBroadcastTo = 130;

/// A tensor. [signature] is left out of the model when null.
class TensorSpec {
  const TensorSpec(this.shape, {this.signature, this.type = float32});
  final List<int> shape;
  final List<int>? signature;
  final int type;
}

/// An operator reading and writing the tensors with these indices.
class OperatorSpec {
  const OperatorSpec(this.code, this.inputs, this.outputs);
  final int code;
  final List<int> inputs, outputs;
}

class SubgraphSpec {
  const SubgraphSpec({
    required this.tensors,
    this.inputs = const [0],
    this.outputs = const [1],
    this.operators = const [],
  });
  final List<TensorSpec> tensors;
  final List<int> inputs, outputs;
  final List<OperatorSpec> operators;
}

/// Set [byteCodes] to false to leave the older operator code field out.
Uint8List buildModel(List<SubgraphSpec> subgraphs, {bool byteCodes = true}) {
  final codes = {
    for (final subgraph in subgraphs)
      for (final operator in subgraph.operators) operator.code,
  }.toList();
  final writer = _Writer()..int32s([0]);
  writer.bytes.addAll('TFL3'.codeUnits);
  writer.link(0, () {
    return writer.table({
      0: 3, // version
      1: () => writer.tables([
        for (final code in codes)
          // Codes above 126 are only in the int field, the byte holds 127.
          {if (byteCodes) 0: _Byte(code < 127 ? code : 127), 3: code},
      ]),
      2: () => writer.tables([
        for (final subgraph in subgraphs)
          {
            0: () => writer.tables([
              for (final tensor in subgraph.tensors)
                {
                  0: () => writer.vector(tensor.shape),
                  1: _Byte(tensor.type),
                  if (tensor.signature case final signature?)
                    7: _SharedVector(signature),
                },
            ]),
            1: () => writer.vector(subgraph.inputs),
            2: () => writer.vector(subgraph.outputs),
            3: () => writer.tables([
              for (final operator in subgraph.operators)
                {
                  0: codes.indexOf(operator.code),
                  1: () => writer.vector(operator.inputs),
                  2: () => writer.vector(operator.outputs),
                },
            ]),
          },
      ]),
    });
  });
  writer.finish();
  return Uint8List.fromList(writer.bytes);
}

class _Byte {
  const _Byte(this.value);
  final int value;
}

/// A vector that is stored once for all the fields with equal values, which the
/// file format allows.
class _SharedVector {
  const _SharedVector(this.values);
  final List<int> values;
}

/// Writes FlatBuffers objects front to back, so every offset points forward.
class _Writer {
  final List<int> bytes = [];

  /// The positions of the fields that point to each shared vector.
  final Map<String, (List<int>, List<int>)> _shared = {};

  List<int> _int32(int value) => [
    for (int shift = 0; shift < 32; shift += 8) (value >> shift) & 0xff,
  ];

  void int32s(List<int> values) => bytes.addAll(values.expand(_int32));

  /// Stores at [position] the offset of the object [write] appends.
  void link(int position, int Function() write) {
    final target = write();
    bytes.setRange(position, position + 4, _int32(target - position));
  }

  /// Appends the shared vectors.
  void finish() {
    for (final (values, positions) in _shared.values) {
      final start = vector(values);
      for (final position in positions) {
        link(position, () => start);
      }
    }
  }

  int vector(List<int> values) {
    final start = bytes.length;
    int32s([values.length, ...values]);
    return start;
  }

  int tables(List<Map<int, Object>> tables) {
    final start = vector(List.filled(tables.length, 0));
    for (int i = 0; i < tables.length; i++) {
      link(start + 4 + 4 * i, () => table(tables[i]));
    }
    return start;
  }

  /// A table whose [fields] are an int32, a [_Byte], a [_SharedVector], or a
  /// function that writes the object the field points to. Every field takes four bytes.
  int table(Map<int, Object> fields) {
    final slots = fields.keys.fold(0, (n, field) => field >= n ? field + 1 : n);
    final numbers = fields.keys.toList();
    final vtable = bytes.length;
    final vtableSize = 4 + 2 * slots;
    final start = (vtable + vtableSize + 3) & ~3;
    for (final value in [
      vtableSize,
      4 + 4 * numbers.length,
      for (int field = 0; field < slots; field++)
        numbers.contains(field) ? 4 + 4 * numbers.indexOf(field) : 0,
    ]) {
      bytes.addAll([value & 0xff, value >> 8]);
    }
    while (bytes.length < start) {
      bytes.add(0);
    }
    int32s([
      start - vtable,
      for (final value in fields.values)
        switch (value) {
          _Byte(:final value) => value,
          final int value => value,
          _ => 0,
        },
    ]);
    for (int i = 0; i < numbers.length; i++) {
      final position = start + 4 + 4 * i;
      switch (fields[numbers[i]]) {
        case final int Function() write:
          link(position, write);
        case _SharedVector(:final values):
          _shared.putIfAbsent('$values', () => (values, [])).$2.add(position);
      }
    }
    return start;
  }
}
