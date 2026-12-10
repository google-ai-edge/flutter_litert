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
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:quiver/check.dart';
import '../bindings/bindings.dart';
import '../bindings/tensorflow_lite_bindings_generated.dart';

import '../ffi/helper.dart';
import '../util/flutter_asset_utils_stub.dart'
    if (dart.library.ui) '../util/flutter_asset_utils.dart';
import '../custom_allocation_flags.dart';
import 'custom_allocation.dart';
import 'error_reporter.dart';
import 'interpreter_options.dart';
import 'model.dart';
import 'signature_runner.dart';
import 'tensor.dart';
import 'tflite_status.dart';

/// LiteRT interpreter for running inference on a model.
class Interpreter {
  final Pointer<TfLiteInterpreter> _interpreter;
  final bool _hasActiveDelegate;
  Pointer<Uint8>? _modelBuffer;
  bool _deleted = false;
  bool _allocated = false;
  int _lastInferenceDurationMicroseconds = 0;
  // Reused: monotonic and allocation-free, unlike DateTime.now() per run.
  final Stopwatch _inferenceStopwatch = Stopwatch();

  /// Returns the LiteRT runtime version string.
  static String get version =>
      tfliteBinding.TfLiteVersion().cast<Utf8>().toDartString();

  /// The major version of the `.tflite` model file schema the runtime
  /// supports.
  ///
  /// Mirrors `TfLiteSchemaVersion` in the TensorFlow Lite C API (`c_api.h`)
  /// and `TensorFlowLite.schemaVersion()` in the official Java API. "Model
  /// files using schema versions different to this may not be supported by
  /// the current version of the TF Lite Runtime."
  static int get schemaVersion => tfliteBinding.TfLiteSchemaVersion();

  /// The version of the TensorFlow Lite Extension APIs (the APIs for custom
  /// ops and delegates) that the loaded runtime supports, for example
  /// `"2.22.0"`.
  ///
  /// Mirrors `TfLiteExtensionApisVersion` in the TensorFlow Lite C API
  /// (`c_api.h`, TF v2.22.0): "the version number of the TF Lite Extension
  /// APIs supported by the (potentially dynamically loaded) TF Lite Runtime
  /// library. The TF Lite "Extension APIs" are the APIs for extending TF Lite
  /// with custom ops and delegates." It uses semantic versioning, like
  /// [version].
  ///
  /// Throws an [UnsupportedError] when the runtime does not export
  /// `TfLiteExtensionApisVersion`, as with the Google Play services runtime.
  static String get extensionApisVersion {
    if (!tfliteProvidesSymbol('TfLiteExtensionApisVersion')) {
      throw tfliteSymbolUnsupported(
        'TfLiteExtensionApisVersion',
        'Interpreter.extensionApisVersion',
      );
    }
    return tfliteBinding.TfLiteExtensionApisVersion()
        .cast<Utf8>()
        .toDartString();
  }

  List<Tensor>? _inputTensors;
  List<Tensor>? _outputTensors;

  ErrorReporterHandle? _errorReporter;

  // Allocations set with setCustomAllocationForTensor, by tensor index. Held
  // so the memory stays reachable (and cannot be freed) while in use.
  final Map<int, CustomAllocation> _customAllocations = {};

  int? _inputTensorsCount;
  int? _outputTensorsCount;

  /// Duration of the last inference call in microseconds.
  int get lastInferenceDurationMicroseconds =>
      _lastInferenceDurationMicroseconds;

  /// Whether interpreter creation successfully applied a hardware delegate.
  ///
  /// This can be false even when the supplied [InterpreterOptions] contained a
  /// delegate, because delegate application is best-effort and creation may
  /// retry with equivalent CPU-only options.
  bool get hasActiveDelegate => _hasActiveDelegate;

  /// Duration of the last native inference call in microseconds.
  ///
  /// Deprecated in favor of [lastInferenceDurationMicroseconds], which uses a
  /// platform-neutral name and consistent microseconds casing.
  @Deprecated(
    'Use lastInferenceDurationMicroseconds instead. '
    'This alias will be removed in a future major release.',
  )
  int get lastNativeInferenceDurationMicroSeconds =>
      lastInferenceDurationMicroseconds;

  Interpreter._(
    this._interpreter, {
    required bool hasActiveDelegate,
    bool skipAllocate = false,
  }) : _hasActiveDelegate = hasActiveDelegate {
    if (!skipAllocate) {
      allocateTensors();
    }
  }

  /// Creates interpreter from model
  ///
  /// Throws [ArgumentError] is unsuccessful.
  factory Interpreter._create(Model model, {InterpreterOptions? options}) {
    var interpreter = tfliteBinding.TfLiteInterpreterCreate(
      model.base,
      options?.base ?? cast<TfLiteInterpreterOptions>(nullptr),
    );
    var hasActiveDelegate =
        isNotNull(interpreter) && (options?.hasDelegate ?? false);
    if (!isNotNull(interpreter) && (options?.hasDelegate ?? false)) {
      // The configured delegate could not be applied to this model/runtime.
      // Preserve all non-delegate options when retrying on CPU.
      stderr.writeln(
        'flutter_litert: interpreter creation failed with the configured '
        'delegate; falling back to CPU.',
      );
      final fallbackOptions = options!.copyWithoutDelegates();
      try {
        interpreter = tfliteBinding.TfLiteInterpreterCreate(
          model.base,
          fallbackOptions.base,
        );
      } finally {
        fallbackOptions.delete();
      }
      hasActiveDelegate = false;
    }
    checkArgument(
      isNotNull(interpreter),
      message: 'Unable to create interpreter.',
    );
    // Transfer buffer ownership: the interpreter references model weight data
    // directly via zero-copy, so the buffer must stay alive until the
    // interpreter is destroyed.
    // The interpreter keeps calling the options' error reporter after the
    // options are deleted, so it holds its own reference to the listener.
    // The CPU fallback's options share that listener (copyWithoutDelegates),
    // so this is the listener of the interpreter in both cases.
    final errorReporter = options == null
        ? null
        : interpreterOptionsErrorReporter[options];
    errorReporter?.retain();
    try {
      return Interpreter._(interpreter, hasActiveDelegate: hasActiveDelegate)
        .._modelBuffer = model.detachBuffer()
        .._errorReporter = errorReporter;
    } catch (_) {
      // allocateTensors() failed, so no Interpreter owns the native
      // interpreter or the listener reference. Delete the interpreter first:
      // it must not outlive the listener it reports to.
      tfliteBinding.TfLiteInterpreterDelete(interpreter);
      errorReporter?.release();
      rethrow;
    }
  }

  /// Creates [Interpreter] from a model file
  ///
  /// Throws [ArgumentError] if unsuccessful.
  ///
  /// Example:
  ///
  /// ```dart
  /// final dataFile = await getFile('assets/your_model.tflite');
  /// final interpreter = Interpreter.fromFile(dataFile);
  ///
  /// Future<File> getFile(String fileName) async {
  ///   final appDir = await getTemporaryDirectory();
  ///   final appPath = appDir.path;
  ///   final fileOnDevice = File('$appPath/$fileName');
  ///   final rawAssetFile = await rootBundle.load(fileName);
  ///   final rawBytes = rawAssetFile.buffer.asUint8List();
  ///   await fileOnDevice.writeAsBytes(rawBytes, flush: true);
  ///   return fileOnDevice;
  /// }
  /// ```
  factory Interpreter.fromFile(File modelFile, {InterpreterOptions? options}) {
    final model = Model.fromFile(modelFile.path);
    try {
      return Interpreter._create(model, options: options);
    } finally {
      model.delete();
    }
  }

  /// Creates interpreter from a [buffer].
  ///
  /// Prefer [fromBytes] for new cross-platform code. This synchronous
  /// constructor remains for `tflite_flutter` compatibility on native
  /// platforms.
  ///
  /// Throws [ArgumentError] if unsuccessful.
  ///
  /// Example:
  ///
  /// ```dart
  ///   final buffer = await getBuffer('assets/your_model.tflite');
  ///   final interpreter = Interpreter.fromBuffer(buffer);
  ///
  ///   Future<Uint8List> getBuffer(String filePath) async {
  ///       final rawAssetFile = await rootBundle.load(filePath);
  ///       final rawBytes = rawAssetFile.buffer.asUint8List();
  ///       return rawBytes;
  ///   }
  /// ```
  factory Interpreter.fromBuffer(
    Uint8List buffer, {
    InterpreterOptions? options,
  }) {
    final model = Model.fromBuffer(buffer);
    try {
      return Interpreter._create(model, options: options);
    } finally {
      model.delete();
    }
  }

  /// Creates an interpreter from raw model [bytes].
  ///
  /// This is the async, cross-platform spelling of [fromBuffer]. On native
  /// platforms it completes immediately after constructing the interpreter.
  static Future<Interpreter> fromBytes(
    Uint8List bytes, {
    InterpreterOptions? options,
  }) async {
    return Interpreter.fromBuffer(bytes, options: options);
  }

  /// Creates interpreter from a [assetName]
  ///
  /// Place your `.tflite` file in your assets folder.
  ///
  /// Example:
  ///
  /// ```dart
  /// final interpreter = await tfl.Interpreter.fromAsset('assets/your_model.tflite');
  /// ```
  static Future<Interpreter> fromAsset(
    String assetName, {
    InterpreterOptions? options,
  }) async {
    Uint8List buffer = await loadAssetBytes(assetName);
    return Interpreter.fromBuffer(buffer, options: options);
  }

  /// Creates interpreter from an address.
  ///
  /// Typically used for passing interpreter between isolates.
  /// [allocated] defaults to true because fromAddress is typically called
  /// after tensors have already been allocated on the original interpreter.
  /// This avoids redundant (and potentially thread-unsafe) allocateTensors()
  /// calls when used across isolate boundaries.
  factory Interpreter.fromAddress(
    int address, {
    bool allocated = true,
    bool deleted = false,
    bool hasActiveDelegate = false,
  }) {
    final interpreter = Pointer<TfLiteInterpreter>.fromAddress(address);
    return Interpreter._(
        interpreter,
        hasActiveDelegate: hasActiveDelegate,
        skipAllocate: allocated,
      )
      .._deleted = deleted
      .._allocated = allocated;
  }

  /// Destroys the interpreter instance.
  void close() {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    // The C API requires signature runners to be deleted before the
    // interpreter they came from.
    for (final runner in _runSignatureRunners.values) {
      if (!runner.isClosed) runner.close();
    }
    _runSignatureRunners.clear();
    tfliteBinding.TfLiteInterpreterDelete(_interpreter);
    if (_modelBuffer != null) {
      calloc.free(_modelBuffer!);
      _modelBuffer = null;
    }
    _errorReporter?.release();
    _errorReporter = null;
    _customAllocations.values.forEach(releaseCustomAllocation);
    _customAllocations.clear();
    _deleted = true;
  }

  /// Updates allocations for all tensors.
  void allocateTensors() {
    checkTfLiteStatus(
      'TfLiteInterpreterAllocateTensors',
      tfliteBinding.TfLiteInterpreterAllocateTensors(_interpreter),
    );
    _allocated = true;
  }

  /// Runs inference for the loaded graph.
  void invoke() {
    checkState(_allocated, message: 'Interpreter not allocated.');
    checkTfLiteStatus(
      'TfLiteInterpreterInvoke',
      tfliteBinding.TfLiteInterpreterInvoke(_interpreter),
    );
  }

  /// Requests cancellation of the in-flight [invoke] (and of in-flight
  /// invocations of every [SignatureRunner] built from this interpreter).
  ///
  /// Mirrors `TfLiteInterpreterCancel` in the TensorFlow Lite C API
  /// (`c_api.h`): "This only cancels `TfLiteInterpreterInvoke` calls that
  /// happen before calling this and it does not cancel subsequent
  /// invocations." Non-blocking and thread safe, so it is meant to be called
  /// from another thread or isolate (for example through [address]) while
  /// [invoke] runs. A cancelled [invoke] throws a [StateError] reporting
  /// `kTfLiteCancelled`.
  ///
  /// Returns false when cancellation was not enabled with
  /// [InterpreterOptions.cancellable], since the C API then returns
  /// `kTfLiteError`. The Java equivalent is `Interpreter.setCancelled(true)`.
  bool cancel() {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    return tfliteBinding.TfLiteInterpreterCancel(_interpreter) ==
        TfLiteStatus.kTfLiteOk;
  }

  /// Run for single input and output
  void run(Object input, Object output) {
    final outputCount = _outputTensorsCount ??=
        tfliteBinding.TfLiteInterpreterGetOutputTensorCount(_interpreter);
    if (outputCount != 1) {
      // Preserve the map path and its missing-output failure mode.
      runForMultipleInputs([input], <int, Object>{0: output});
      return;
    }
    // Single-output fast path: same steps as runForMultipleInputs without
    // allocating and indexing the one-entry output map.
    _inputTensors = null;
    _outputTensors = null;
    runInference([input]);
    Tensor(
      tfliteBinding.TfLiteInterpreterGetOutputTensor(_interpreter, 0),
    ).copyTo(output);
  }

  /// Run for multiple inputs and outputs
  void runForMultipleInputs(List<Object> inputs, Map<int, Object> outputs) {
    if (outputs.isEmpty) {
      throw ArgumentError('Input error: Outputs should not be null or empty.');
    }
    // Invalidate cached tensor handles before each run so we always use
    // fresh pointers from the interpreter. TFLite may relocate internal
    // tensor storage between invocations (e.g. XNNPACK workspace reuse).
    _inputTensors = null;
    _outputTensors = null;
    runInference(inputs);
    // Fresh per-index pointers without rebuilding the wrapper list (the
    // count is stable between allocateTensors calls, the pointers are not).
    final outputCount = _outputTensorsCount ??=
        tfliteBinding.TfLiteInterpreterGetOutputTensorCount(_interpreter);
    for (var i = 0; i < outputCount; i++) {
      Tensor(
        tfliteBinding.TfLiteInterpreterGetOutputTensor(_interpreter, i),
      ).copyTo(outputs[i]!);
    }
  }

  /// Just run inference
  void runInference(List<Object> inputs) {
    if (inputs.isEmpty) {
      throw ArgumentError('Input error: Inputs should not be null or empty.');
    }

    final inputCount = _inputTensorsCount ??=
        tfliteBinding.TfLiteInterpreterGetInputTensorCount(_interpreter);
    if (inputs.length > inputCount) {
      throw RangeError.range(inputs.length - 1, 0, inputCount - 1, 'inputs');
    }

    // Steady-state fast path: allocated and no resize needed. One pass with
    // a fresh pointer per index, no wrapper list churn. Any resize or
    // missing allocation falls through to the two-pass path below, which
    // re-reads every pointer because resize/allocate relocates tensors.
    var deferred = !_allocated;
    for (int i = 0; i < inputs.length && !deferred; i++) {
      final tensor = Tensor(
        tfliteBinding.TfLiteInterpreterGetInputTensor(_interpreter, i),
      );
      final newShape = tensor.getInputShapeIfDifferent(inputs[i]);
      if (newShape != null) {
        resizeInputTensor(i, newShape);
        deferred = true;
      } else {
        tensor.setTo(inputs[i]);
      }
    }

    if (deferred) {
      for (int i = 0; i < inputs.length; i++) {
        final tensor = Tensor(
          tfliteBinding.TfLiteInterpreterGetInputTensor(_interpreter, i),
        );
        final newShape = tensor.getInputShapeIfDifferent(inputs[i]);
        if (newShape != null) {
          resizeInputTensor(i, newShape);
        }
      }

      if (!_allocated) {
        allocateTensors();
      }

      for (int i = 0; i < inputs.length; i++) {
        Tensor(
          tfliteBinding.TfLiteInterpreterGetInputTensor(_interpreter, i),
        ).setTo(inputs[i]);
      }
    }

    _inferenceStopwatch
      ..reset()
      ..start();
    invoke();
    _inferenceStopwatch.stop();
    _lastInferenceDurationMicroseconds =
        _inferenceStopwatch.elapsedMicroseconds;
  }

  List<Tensor> _buildTensorList(int count, Tensor Function(int) getter) =>
      List.generate(count, getter, growable: false);

  /// Gets all input tensors associated with the model.
  List<Tensor> getInputTensors() {
    return _inputTensors ??= _buildTensorList(
      tfliteBinding.TfLiteInterpreterGetInputTensorCount(_interpreter),
      (i) => Tensor(
        tfliteBinding.TfLiteInterpreterGetInputTensor(_interpreter, i),
      ),
    );
  }

  /// The number of input tensors of the model.
  ///
  /// Mirrors `TfLiteInterpreterGetInputTensorCount` in the C API and
  /// `Interpreter.getInputTensorCount()` in the official Java API.
  int get inputTensorCount {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    return _inputTensorsCount ??=
        tfliteBinding.TfLiteInterpreterGetInputTensorCount(_interpreter);
  }

  /// The number of output tensors of the model.
  ///
  /// Mirrors `TfLiteInterpreterGetOutputTensorCount` in the C API and
  /// `Interpreter.getOutputTensorCount()` in the official Java API.
  int get outputTensorCount {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    return _outputTensorsCount ??=
        tfliteBinding.TfLiteInterpreterGetOutputTensorCount(_interpreter);
  }

  /// Gets all output tensors associated with the model.
  List<Tensor> getOutputTensors() {
    return _outputTensors ??= _buildTensorList(
      tfliteBinding.TfLiteInterpreterGetOutputTensorCount(_interpreter),
      (i) => Tensor(
        tfliteBinding.TfLiteInterpreterGetOutputTensor(_interpreter, i),
      ),
    );
  }

  /// Resize input tensor for the given tensor index. `allocateTensors` must be called again afterward.
  void resizeInputTensor(int tensorIndex, List<int> shape) {
    final dimensionSize = shape.length;
    final dimensions = calloc<Int>(dimensionSize);
    final externalTypedData = dimensions.cast<Int32>().asTypedList(
      dimensionSize,
    );
    externalTypedData.setRange(0, dimensionSize, shape);
    final status = tfliteBinding.TfLiteInterpreterResizeInputTensor(
      _interpreter,
      tensorIndex,
      dimensions,
      dimensionSize,
    );
    calloc.free(dimensions);
    checkTfLiteStatus('TfLiteInterpreterResizeInputTensor', status);
    _inputTensors = null;
    _outputTensors = null;
    _inputTensorsCount = null;
    _outputTensorsCount = null;
    _allocated = false;
  }

  /// Gets the input Tensor for the provided input index.
  Tensor getInputTensor(int index) {
    _inputTensorsCount ??= tfliteBinding.TfLiteInterpreterGetInputTensorCount(
      _interpreter,
    );
    if (index < 0 || index >= _inputTensorsCount!) {
      throw ArgumentError('Invalid input Tensor index: $index');
    }
    if (_inputTensors != null) {
      return _inputTensors![index];
    }

    final inputTensor = Tensor(
      tfliteBinding.TfLiteInterpreterGetInputTensor(_interpreter, index),
    );
    return inputTensor;
  }

  /// Gets the output Tensor for the provided output index.
  Tensor getOutputTensor(int index) {
    _outputTensorsCount ??= tfliteBinding.TfLiteInterpreterGetOutputTensorCount(
      _interpreter,
    );
    if (index < 0 || index >= _outputTensorsCount!) {
      throw ArgumentError('Invalid output Tensor index: $index');
    }
    if (_outputTensors != null) {
      return _outputTensors![index];
    }
    final outputTensor = Tensor(
      tfliteBinding.TfLiteInterpreterGetOutputTensor(_interpreter, index),
    );
    return outputTensor;
  }

  int _findTensorIndex(String opName, List<Tensor> tensors, String kind) {
    for (var i = 0; i < tensors.length; i++) {
      if (tensors[i].name == opName) return i;
    }
    throw ArgumentError(
      "$kind error: '$opName' is not a valid name for any $kind.",
    );
  }

  /// Gets index of an input given the op name of the input.
  int getInputIndex(String opName) =>
      _findTensorIndex(opName, getInputTensors(), 'Input');

  /// Gets index of an output given the op name of the output.
  int getOutputIndex(String opName) =>
      _findTensorIndex(opName, getOutputTensors(), 'Output');

  /// The interpreter-wide tensor index of the input at [inputIndex] (an index
  /// into the model's inputs, as for [getInputTensor]).
  ///
  /// Mirrors `TfLiteInterpreterGetInputTensorIndex` in the TensorFlow Lite C
  /// API (`c_api_experimental.h`, TF v2.22.0): "Returns the tensor index
  /// corresponding to the input tensor". Tensor indices are what
  /// [setCustomAllocationForTensor] takes. The C function does not check
  /// [inputIndex], so this throws a [RangeError] for an index outside
  /// `0 <= inputIndex < inputTensorCount`.
  ///
  /// Throws an [UnsupportedError] when the runtime does not export the C
  /// function.
  int getInputTensorIndex(int inputIndex) {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    _requireSymbol(
      'TfLiteInterpreterGetInputTensorIndex',
      'Interpreter.getInputTensorIndex',
    );
    RangeError.checkValidIndex(
      inputIndex,
      null,
      'inputIndex',
      tfliteBinding.TfLiteInterpreterGetInputTensorCount(_interpreter),
    );
    return tfliteBinding.TfLiteInterpreterGetInputTensorIndex(
      _interpreter,
      inputIndex,
    );
  }

  /// The interpreter-wide tensor index of the output at [outputIndex] (an
  /// index into the model's outputs, as for [getOutputTensor]).
  ///
  /// Mirrors `TfLiteInterpreterGetOutputTensorIndex` in the TensorFlow Lite C
  /// API (`c_api_experimental.h`, TF v2.22.0): "Returns the tensor index
  /// corresponding to the output tensor". Throws a [RangeError] for an index
  /// outside `0 <= outputIndex < outputTensorCount`, and an
  /// [UnsupportedError] when the runtime does not export the C function.
  int getOutputTensorIndex(int outputIndex) {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    _requireSymbol(
      'TfLiteInterpreterGetOutputTensorIndex',
      'Interpreter.getOutputTensorIndex',
    );
    RangeError.checkValidIndex(
      outputIndex,
      null,
      'outputIndex',
      tfliteBinding.TfLiteInterpreterGetOutputTensorCount(_interpreter),
    );
    return tfliteBinding.TfLiteInterpreterGetOutputTensorIndex(
      _interpreter,
      outputIndex,
    );
  }

  /// Makes the tensor at [tensorIndex] use [allocation] as its buffer instead
  /// of memory in the interpreter's arena, for example to read an output in
  /// place or to share an input buffer with other code.
  ///
  /// Mirrors `TfLiteInterpreterSetCustomAllocationForTensor` in the
  /// TensorFlow Lite C API (`c_api_experimental.h`, TF v2.22.0; the C++
  /// `Interpreter::SetCustomAllocationForTensor`): "Assigns (or reassigns) a
  /// custom memory allocation for the given tensor. `flags` is a bitmask, see
  /// TfLiteCustomAllocationFlags. The runtime does NOT take ownership of the
  /// underlying memory." It is marked "an experimental API and subject to
  /// change". [tensorIndex] is an interpreter-wide tensor index; use
  /// [getInputTensorIndex] or [getOutputTensorIndex] for inputs and outputs.
  ///
  /// The official conditions apply: the tensor must be one the arena
  /// allocates ("In general, this is true for I/O tensors & variable
  /// tensors"), [allocation] must hold at least the tensor's size in bytes
  /// ("This condition is checked again if any tensors are resized"), and
  /// [CustomAllocation.data] must be aligned to
  /// [CustomAllocation.defaultTensorAlignment] unless [flags] contains
  /// [CustomAllocationFlags.skipAlignCheck].
  ///
  /// "User needs to call TfLiteInterpreterAllocateTensors() after this", so
  /// this marks the interpreter unallocated: call [allocateTensors] before
  /// [invoke] ([run] and [runForMultipleInputs] do it for you). A buffer that
  /// is too small makes [allocateTensors] throw.
  ///
  /// The interpreter keeps [allocation] until it is closed or the tensor is
  /// given another allocation, and [CustomAllocation.free] refuses to free it
  /// meanwhile.
  ///
  /// Throws a [RangeError] for an invalid [tensorIndex], a [StateError] if the
  /// allocation was freed or the runtime rejects it (a tensor the arena does
  /// not allocate, or misaligned data), and an [UnsupportedError] when the
  /// runtime does not export the C function.
  void setCustomAllocationForTensor(
    int tensorIndex,
    CustomAllocation allocation, {
    int flags = CustomAllocationFlags.none,
  }) {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    checkState(!allocation.isFreed, message: 'CustomAllocation already freed.');
    _requireSymbol(
      'TfLiteInterpreterSetCustomAllocationForTensor',
      'Interpreter.setCustomAllocationForTensor',
    );
    // The C function indexes the tensor array without a bounds check;
    // TfLiteInterpreterGetTensor returns null for an invalid index.
    if (tensorIndex < 0 ||
        (tfliteProvidesSymbol('TfLiteInterpreterGetTensor') &&
            tfliteBinding.TfLiteInterpreterGetTensor(
                  _interpreter,
                  tensorIndex,
                ) ==
                nullptr)) {
      throw RangeError.value(
        tensorIndex,
        'tensorIndex',
        'Not a tensor index of this interpreter',
      );
    }
    final custom = calloc<TfLiteCustomAllocation>();
    try {
      custom.ref
        ..data = allocation.data
        ..bytes = allocation.bytes;
      checkTfLiteStatus(
        'TfLiteInterpreterSetCustomAllocationForTensor',
        tfliteBinding.TfLiteInterpreterSetCustomAllocationForTensor(
          _interpreter,
          tensorIndex,
          custom,
          flags,
        ),
      );
    } finally {
      calloc.free(custom);
    }
    retainCustomAllocation(allocation);
    final previous = _customAllocations[tensorIndex];
    _customAllocations[tensorIndex] = allocation;
    if (previous != null) releaseCustomAllocation(previous);
    _allocated = false;
    // Tensor wrappers cache nothing about the buffer, but the cached lists
    // are rebuilt after the next allocation like after a resize.
    _inputTensors = null;
    _outputTensors = null;
  }

  static void _requireSymbol(String symbol, String feature) {
    if (!tfliteProvidesSymbol(symbol)) {
      throw tfliteSymbolUnsupported(symbol, feature);
    }
  }

  /// Sets every variable tensor to zero (an int8 tensor to its quantization
  /// zero point), the same state [allocateTensors] leaves them in.
  ///
  /// This does not restore values from the `.tflite` file: LiteRT's
  /// `TfLiteInterpreterResetVariableTensors` only zeroes the memory. To get
  /// the model's values back, close this interpreter and create a new one
  /// from the model.
  void resetVariableTensors() {
    checkState(
      !_deleted,
      message: 'Should not access interpreter after it has been closed.',
    );
    tfliteBinding.TfLiteInterpreterResetVariableTensors(_interpreter);
  }

  /// Returns the number of variable (trainable) tensors in the model.
  int getVariableTensorCount() {
    checkState(
      !_deleted,
      message: 'Should not access interpreter after it has been closed.',
    );
    return tfliteBinding.TfLiteInterpreterGetVariableTensorCount(_interpreter);
  }

  /// Gets the variable (trainable) tensor at the given [index].
  Tensor getVariableTensor(int index) {
    checkState(
      !_deleted,
      message: 'Should not access interpreter after it has been closed.',
    );
    final count = getVariableTensorCount();
    if (index < 0 || index >= count) {
      throw ArgumentError('Invalid variable Tensor index: $index');
    }
    return Tensor(
      tfliteBinding.TfLiteInterpreterGetVariableTensor(_interpreter, index),
    );
  }

  /// Returns the address to the interpreter
  int get address => _interpreter.address;

  /// Whether tensors have been allocated.
  bool get isAllocated => _allocated;

  /// Whether this interpreter has been closed.
  bool get isDeleted => _deleted;

  // ---------------------------------------------------------------------------
  // Signature / SignatureRunner APIs
  // ---------------------------------------------------------------------------

  /// Returns the number of signatures defined in the model.
  ///
  /// Training-capable models typically expose multiple signatures:
  /// `train`, `infer`, `get_weights`, and `set_weights`.
  int get signatureCount =>
      tfliteBinding.TfLiteInterpreterGetSignatureCount(_interpreter);

  /// Returns the key (name) of the signature at [index].
  ///
  /// Use [signatureKeys] to list all signature keys at once.
  String getSignatureKey(int index) {
    return tfliteBinding.TfLiteInterpreterGetSignatureKey(
      _interpreter,
      index,
    ).cast<Utf8>().toDartString();
  }

  /// Returns the keys of all signatures defined in the model.
  ///
  /// For a training-capable model this typically returns:
  /// `['train', 'infer', 'get_weights', 'set_weights']`.
  List<String> get signatureKeys =>
      List.generate(signatureCount, getSignatureKey, growable: false);

  // Runners that runSignature keeps per key, as the Java Interpreter does; the
  // null key (the default signature) is stored under null.
  final Map<String?, SignatureRunner> _runSignatureRunners = {};

  /// Runs model inference on the signature identified by [signatureKey].
  ///
  /// Mirrors `runSignature(inputs, outputs, signatureKey)` in the official
  /// Java `InterpreterApi`
  /// (TF v2.22.0): [inputs] maps each input name in the signature to an input
  /// object, and [outputs] maps output names to the objects to fill. "This
  /// may be empty if the caller wishes to query the Tensor data directly after
  /// inference." Inputs and outputs take the same objects as [run]; an input
  /// whose shape differs from its tensor's resizes that tensor first.
  ///
  /// When [signatureKey] is null this runs the default signature, which is
  /// what Java's two-argument `runSignature(inputs, outputs)` does. The C API
  /// (`TfLiteInterpreterGetSignatureRunner` with a null key) then picks the
  /// signature on the primary subgraph, or, for a model with no signatures, a
  /// placeholder signature over the model's inputs and outputs.
  ///
  /// The runner for each key is created once and reused, and [close] deletes
  /// it. Use [getSignatureRunner] when you need the runner itself.
  ///
  /// Throws an [ArgumentError] if [inputs] is empty ("Input error: Inputs
  /// should not be null or empty.", as in Java), if the signature or a tensor
  /// name is not found, and a [StateError] if inference fails.
  void runSignature(
    Map<String, Object> inputs,
    Map<String, Object> outputs, [
    String? signatureKey,
  ]) {
    checkState(!_deleted, message: 'Interpreter already deleted.');
    checkArgument(
      inputs.isNotEmpty,
      message: 'Input error: Inputs should not be null or empty.',
    );
    final runner = _runSignatureRunners[signatureKey] ??= signatureKey == null
        ? _defaultSignatureRunner()
        : getSignatureRunner(signatureKey);
    runner.run(inputs, outputs);
  }

  SignatureRunner _defaultSignatureRunner() {
    final runner = tfliteBinding.TfLiteInterpreterGetSignatureRunner(
      _interpreter,
      nullptr,
    );
    checkArgument(
      isNotNull(runner),
      message:
          'The model has no default signature. '
          'Available signatures: ${signatureKeys.join(', ')}',
    );
    return SignatureRunner(runner);
  }

  /// Returns a [SignatureRunner] for the signature identified by [signatureKey].
  ///
  /// The caller is responsible for calling [SignatureRunner.close] on the
  /// returned runner before this [Interpreter] is closed.
  ///
  /// Throws [ArgumentError] if [signatureKey] is not found in the model.
  ///
  /// Example, run a training step:
  /// ```dart
  /// final trainRunner = interpreter.getSignatureRunner('train');
  /// final lossBuffer = Float32List(1);
  /// trainRunner.run({'x': imageData, 'y': labels}, {'loss': lossBuffer});
  /// print('Loss: ${lossBuffer[0]}');
  /// trainRunner.close();
  /// ```
  SignatureRunner getSignatureRunner(String signatureKey) {
    final keyPtr = signatureKey.toNativeUtf8();
    try {
      final runner = tfliteBinding.TfLiteInterpreterGetSignatureRunner(
        _interpreter,
        keyPtr.cast(),
      );
      checkArgument(
        isNotNull(runner),
        message:
            'Signature "$signatureKey" not found. '
            'Available signatures: ${signatureKeys.join(', ')}',
      );
      return SignatureRunner(runner);
    } finally {
      calloc.free(keyPtr);
    }
  }
}
