import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:quiver/check.dart';

/// A block of memory that an `Interpreter` uses as a tensor's buffer instead of
/// its own arena, set with `Interpreter.setCustomAllocationForTensor`.
///
/// Mirrors `TfLiteCustomAllocation` in the TensorFlow Lite C API
/// (`common.h`, TF v2.22.0): "Defines a custom memory allocation not owned by
/// the runtime. `data` should be aligned to kDefaultTensorAlignment defined in
/// lite/util.h. (Currently 64 bytes)". Like the C struct it is a [data]
/// pointer and a size in [bytes].
///
/// "The runtime does NOT take ownership of the underlying memory", and the
/// memory must outlive every interpreter that uses it. The default
/// constructor allocates zeroed memory aligned to [defaultTensorAlignment]
/// that this object owns; [CustomAllocation.fromPointer] wraps memory the
/// caller owns. An interpreter keeps a reference to each allocation it uses
/// until it is closed, and [free] refuses to free memory an open interpreter
/// still uses.
///
/// Not available on the web, where the JS runtimes manage tensor memory.
class CustomAllocation implements Finalizable {
  /// `kDefaultTensorAlignment` in `tensorflow/lite/util.h` (TF v2.22.0): the
  /// alignment in bytes the runtime expects for [data] unless
  /// `CustomAllocationFlags.skipAlignCheck` is passed.
  static const int defaultTensorAlignment = 64;

  static final _finalizer = NativeFinalizer(calloc.nativeFree);

  /// Start of the memory the runtime reads and writes.
  final Pointer<Void> data;

  /// Size of the memory at [data], in bytes. It must be at least the size of
  /// the tensor it is assigned to; the runtime checks that in
  /// `Interpreter.allocateTensors` and again when a tensor is resized.
  final int bytes;

  // The calloc'd block [data] lies in when this object owns it, else null.
  final Pointer<Uint8>? _owned;
  bool _freed = false;
  int _users = 0;

  CustomAllocation._(this.data, this.bytes, this._owned);

  /// Allocates [bytes] bytes of zeroed native memory, aligned to
  /// [defaultTensorAlignment], owned by this object.
  ///
  /// The memory is released by [free], or when this object is garbage
  /// collected (an interpreter that uses it keeps it reachable until the
  /// interpreter is closed).
  ///
  /// Throws an [ArgumentError] if [bytes] is not positive.
  factory CustomAllocation(int bytes) {
    checkArgument(bytes > 0, message: 'bytes must be positive: $bytes');
    final block = calloc<Uint8>(bytes + defaultTensorAlignment - 1);
    final aligned =
        (block.address + defaultTensorAlignment - 1) &
        ~(defaultTensorAlignment - 1);
    final allocation = CustomAllocation._(
      Pointer<Void>.fromAddress(aligned),
      bytes,
      block,
    );
    _finalizer.attach(
      allocation,
      block.cast(),
      detach: allocation,
      externalSize: bytes + defaultTensorAlignment - 1,
    );
    return allocation;
  }

  /// Wraps [bytes] bytes of memory at [data] that the caller allocated and
  /// frees.
  ///
  /// The caller must keep the memory valid until every interpreter that uses
  /// it is closed. [data] should be aligned to [defaultTensorAlignment];
  /// otherwise `Interpreter.setCustomAllocationForTensor` fails unless it is
  /// given `CustomAllocationFlags.skipAlignCheck`.
  ///
  /// Throws an [ArgumentError] if [data] is null or [bytes] is not positive.
  factory CustomAllocation.fromPointer(Pointer<Void> data, int bytes) {
    checkArgument(data != nullptr, message: 'data must not be null.');
    checkArgument(bytes > 0, message: 'bytes must be positive: $bytes');
    return CustomAllocation._(data, bytes, null);
  }

  /// Whether this object owns its memory (it was made by the default
  /// constructor).
  bool get ownsMemory => _owned != null;

  /// Whether [free] has been called.
  bool get isFreed => _freed;

  /// The memory as bytes, a view without a copy.
  ///
  /// Throws a [StateError] once [free] has been called.
  Uint8List asUint8List() {
    checkState(!_freed, message: 'CustomAllocation already freed.');
    return data.cast<Uint8>().asTypedList(bytes);
  }

  /// Releases the memory if this object owns it, and marks it freed either
  /// way.
  ///
  /// Throws a [StateError] while an open interpreter still uses it (close the
  /// interpreter first) or if it was already freed.
  void free() {
    checkState(!_freed, message: 'CustomAllocation already freed.');
    checkState(
      _users == 0,
      message:
          'CustomAllocation is still used by $_users open interpreter '
          'tensor(s); close the interpreter first.',
    );
    _freed = true;
    final owned = _owned;
    if (owned != null) {
      _finalizer.detach(this);
      calloc.free(owned);
    }
  }
}

/// Records that an interpreter tensor uses [allocation].
void retainCustomAllocation(CustomAllocation allocation) => allocation._users++;

/// Records that an interpreter tensor no longer uses [allocation].
void releaseCustomAllocation(CustomAllocation allocation) =>
    allocation._users--;
