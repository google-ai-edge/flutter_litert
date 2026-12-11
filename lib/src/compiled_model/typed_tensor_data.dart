/*
 * Copyright 2026 flutter_litert authors. All Rights Reserved.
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

import 'dart:typed_data';

import '../tensor_type.dart';

// The typed list each CompiledModel element type is read and written as, for
// CompiledModel.runTyped. Shared by the native and web implementations.
//
// LiteRT's Kotlin TensorBuffer reads and writes Float, Int (int32), Int16,
// Int8, Long (int64) and Boolean arrays, and C++ TensorBuffer::Write<T> /
// Read<T> takes any element type. Dart has a typed list for every fixed-size
// numeric type, so each tensor maps to the list with the same element layout;
// the types Dart has no list for are passed as their raw bits or bytes.

/// Name of the typed list [runTyped] uses for [type], or null when
/// CompiledModel cannot read or write that type at all (string, resource,
/// variant and noType tensors hold no fixed-size data).
String? typedDataNameFor(TensorType type) => switch (type) {
  TensorType.float32 || TensorType.complex64 => 'Float32List',
  TensorType.float64 || TensorType.complex128 => 'Float64List',
  TensorType.int8 => 'Int8List',
  TensorType.uint8 ||
  TensorType.boolean ||
  TensorType.int4 ||
  TensorType.uint4 ||
  TensorType.int2 ||
  TensorType.float8e4m3fn ||
  TensorType.float8e5m2 => 'Uint8List',
  TensorType.int16 => 'Int16List',
  TensorType.uint16 ||
  TensorType.float16 ||
  TensorType.bfloat16 => 'Uint16List',
  TensorType.int32 => 'Int32List',
  TensorType.uint32 => 'Uint32List',
  TensorType.int64 => 'Int64List',
  TensorType.uint64 => 'Uint64List',
  TensorType.noType ||
  TensorType.string ||
  TensorType.resource ||
  TensorType.variant => null,
};

/// Bytes per element of the typed list [typedDataNameFor] names for [type],
/// or null for an unsupported type.
int? typedDataElementSizeFor(TensorType type) =>
    switch (typedDataNameFor(type)) {
      'Float32List' || 'Int32List' || 'Uint32List' => 4,
      'Float64List' || 'Int64List' || 'Uint64List' => 8,
      'Int16List' || 'Uint16List' => 2,
      'Int8List' || 'Uint8List' => 1,
      _ => null,
    };

/// Whether [data] is the typed list [runTyped] expects for a [type] tensor.
bool typedDataMatches(TensorType type, TypedData data) =>
    switch (typedDataNameFor(type)) {
      'Float32List' => data is Float32List,
      'Float64List' => data is Float64List,
      'Int8List' => data is Int8List,
      'Uint8List' => data is Uint8List,
      'Int16List' => data is Int16List,
      'Uint16List' => data is Uint16List,
      'Int32List' => data is Int32List,
      'Uint32List' => data is Uint32List,
      'Int64List' => data is Int64List,
      'Uint64List' => data is Uint64List,
      _ => false,
    };

/// A new typed list for a [type] tensor holding a copy of [bytes].
///
/// [bytes] must be a whole number of elements long. Throws
/// [UnsupportedError] for a type [typedDataNameFor] rejects.
TypedData typedDataFromBytes(TensorType type, Uint8List bytes) {
  final size = typedDataElementSizeFor(type);
  if (size == null) {
    throw UnsupportedError(
      'CompiledModel cannot read ${type.name} tensors: they hold no '
      'fixed-size data.',
    );
  }
  if (bytes.lengthInBytes % size != 0) {
    throw ArgumentError.value(
      bytes.lengthInBytes,
      'bytes.lengthInBytes',
      'is not a whole number of ${typedDataNameFor(type)} elements',
    );
  }
  // A fresh, aligned copy: the source may be a view into native memory that
  // is unlocked or reused once this returns.
  final copy = Uint8List.fromList(bytes).buffer;
  final count = bytes.lengthInBytes ~/ size;
  return switch (typedDataNameFor(type)) {
    'Float32List' => copy.asFloat32List(0, count),
    'Float64List' => copy.asFloat64List(0, count),
    'Int8List' => copy.asInt8List(0, count),
    'Int16List' => copy.asInt16List(0, count),
    'Uint16List' => copy.asUint16List(0, count),
    'Int32List' => copy.asInt32List(0, count),
    'Uint32List' => copy.asUint32List(0, count),
    'Int64List' => copy.asInt64List(0, count),
    'Uint64List' => copy.asUint64List(0, count),
    _ => copy.asUint8List(0, count),
  };
}

/// The bytes of [data], as a view (no copy).
Uint8List typedDataBytes(TypedData data) =>
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);

/// Checks that [data] can be written to a [type] tensor of [byteSize] bytes.
///
/// Throws [UnsupportedError] for a type CompiledModel cannot write and
/// [ArgumentError] for the wrong list type or length. [label] names the
/// argument in the error, such as `inputs[0]`.
void checkTypedInput(
  TensorType type,
  int byteSize,
  TypedData data,
  String label,
) {
  final name = typedDataNameFor(type);
  if (name == null) {
    throw UnsupportedError(
      'CompiledModel cannot write ${type.name} tensors: they hold no '
      'fixed-size data.',
    );
  }
  if (!typedDataMatches(type, data)) {
    throw ArgumentError.value(
      data.runtimeType,
      label,
      'A ${type.name} tensor takes a $name.',
    );
  }
  if (data.lengthInBytes != byteSize) {
    final size = typedDataElementSizeFor(type)!;
    throw ArgumentError.value(
      data.lengthInBytes ~/ size,
      '$label.length',
      'Expected ${byteSize ~/ size} $name elements ($byteSize bytes).',
    );
  }
}
