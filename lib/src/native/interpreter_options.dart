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

import 'package:ffi/ffi.dart';
import 'package:quiver/check.dart';
import '../bindings/bindings.dart';
import '../bindings/tensorflow_lite_bindings_generated.dart';
import 'delegate.dart';
import 'error_reporter.dart';
import 'tflite_status.dart';
import '../custom_ops/transpose_conv_bias.dart';

final class _CustomOpConfiguration {
  const _CustomOpConfiguration({
    required this.name,
    required this.registration,
    required this.minVersion,
    required this.maxVersion,
  });

  final String name;
  final Pointer<TfLiteRegistration> registration;
  final int minVersion;
  final int maxVersion;
}

/// LiteRT interpreter options.
class InterpreterOptions {
  final Pointer<TfLiteInterpreterOptions> _options;
  final List<Pointer<Char>> _customOpNames = [];
  final List<_CustomOpConfiguration> _customOps = [];
  bool _deleted = false;
  bool _hasDelegate = false;
  bool _hasMediaPipeCustomOps = false;
  bool _cancellable = false;
  int? _threads;

  Pointer<TfLiteInterpreterOptions> get base => _options;

  /// Whether a delegate has been added via [addDelegate].
  ///
  /// Lets interpreter creation fall back to CPU if the delegate cannot be
  /// applied to a model on the current runtime.
  bool get hasDelegate => _hasDelegate;

  /// Configured CPU thread count, or null when the runtime default is used.
  int? get threads => _threads;

  InterpreterOptions._(this._options);

  /// Creates a new options instance.
  factory InterpreterOptions() =>
      InterpreterOptions._(tfliteBinding.TfLiteInterpreterOptionsCreate());

  /// Destroys the options instance.
  void delete() {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    tfliteBinding.TfLiteInterpreterOptionsDelete(_options);
    for (final name in _customOpNames) {
      calloc.free(name);
    }
    _customOpNames.clear();
    interpreterOptionsErrorReporter[this]?.release();
    interpreterOptionsErrorReporter[this] = null;
    _deleted = true;
  }

  /// Sets the number of CPU threads to use.
  set threads(int threads) {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    _threads = threads;
    tfliteBinding.TfLiteInterpreterOptionsSetNumThreads(_options, threads);
  }

  /// Whether interpreters created from these options can cancel in-flight
  /// invocations with `Interpreter.cancel` and `SignatureRunner.cancel`.
  ///
  /// Mirrors `InterpreterApi.Options.isCancellable()` in the official Java
  /// API. Defaults to false, as in the C API.
  bool get cancellable => _cancellable;

  /// Enables or disables cancellation of in-flight invocations with
  /// `Interpreter.cancel` and `SignatureRunner.cancel`.
  ///
  /// Mirrors `TfLiteInterpreterOptionsEnableCancellation` in the TensorFlow
  /// Lite C API (`c_api.h`): "By default it is disabled and calling to
  /// `TfLiteInterpreterCancel` will return kTfLiteError." The Java
  /// equivalent is `InterpreterApi.Options.setCancellable`.
  ///
  /// Set this before creating the interpreter.
  set cancellable(bool value) {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    checkTfLiteStatus(
      'TfLiteInterpreterOptionsEnableCancellation',
      tfliteBinding.TfLiteInterpreterOptionsEnableCancellation(_options, value),
    );
    _cancellable = value;
  }

  /// The callback that receives error messages from interpreters created
  /// from these options, or null for the runtime's default reporter.
  void Function(String message)? get errorReporter =>
      interpreterOptionsErrorReporter[this]?.callback;

  /// Sets a custom error reporter for interpreters created from these
  /// options.
  ///
  /// Mirrors `TfLiteInterpreterOptionsSetErrorReporter` in the TensorFlow Lite
  /// C API (`c_api.h`): "Sets a custom error reporter for interpreter
  /// execution." Without one, the runtime's default reporter writes errors to
  /// stderr (logcat on Android). Setting null restores that default.
  ///
  /// The C API calls the reporter synchronously with a printf-style format and
  /// arguments. flutter_litert formats the message natively and delivers the
  /// finished string to [errorReporter] asynchronously, in order, on the
  /// isolate that set it, even when the interpreter runs on another isolate
  /// (for example through `IsolateInterpreter`). So the failing call returns
  /// (or throws) before the callback sees its message. Messages are delivered
  /// while the options or any interpreter created from them is alive;
  /// messages still queued when the last of them is closed are dropped.
  ///
  /// Errors raised while the model is loaded, before the interpreter exists,
  /// still go to the default reporter. Set this before creating the
  /// interpreter.
  ///
  /// Throws an [UnsupportedError] when flutter_litert's native helper library
  /// is not available on this platform.
  set errorReporter(void Function(String message)? reporter) {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    _setErrorReporterHandle(
      reporter == null ? null : ErrorReporterHandle(reporter),
    );
  }

  /// Installs [handle] as these options' error reporter and takes over the
  /// caller's reference to it, releasing the handle it replaces.
  void _setErrorReporterHandle(ErrorReporterHandle? handle) {
    tfliteBinding.TfLiteInterpreterOptionsSetErrorReporter(
      _options,
      handle == null ? nullptr : handle.reporter.cast(),
      handle == null ? nullptr : handle.userData,
    );
    interpreterOptionsErrorReporter[this]?.release();
    interpreterOptionsErrorReporter[this] = handle;
  }

  /// Adds delegate to Interpreter Options
  void addDelegate(Delegate delegate) {
    tfliteBinding.TfLiteInterpreterOptionsAddDelegate(_options, delegate.base);
    _hasDelegate = true;
  }

  /// Registers a custom op with these interpreter options.
  ///
  /// [registration] must point to a valid `TfLiteRegistration` returned by your
  /// native custom-op library. The registration's contents must remain valid
  /// for the lifetime of every interpreter created from these options.
  ///
  /// The op [name] must match the custom op name embedded in the `.tflite`
  /// model. This method keeps the native op-name string alive until [delete].
  ///
  /// Call this before creating the interpreter.
  ///
  /// Example:
  /// ```dart
  /// final options = InterpreterOptions();
  /// options.addCustomOp(
  ///   name: 'MyCustomOpName',
  ///   registration: registrationPointer,
  /// );
  /// final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
  /// ```
  void addCustomOp<T extends NativeType>({
    required String name,
    required Pointer<T> registration,
    int minVersion = 1,
    int maxVersion = 1,
  }) {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    checkArgument(
      name.isNotEmpty,
      message: 'Custom op name must not be empty.',
    );
    checkArgument(
      minVersion >= 1,
      message: 'minVersion must be greater than or equal to 1.',
    );
    checkArgument(
      maxVersion >= minVersion,
      message: 'maxVersion must be greater than or equal to minVersion.',
    );

    final opName = name.toNativeUtf8().cast<Char>();
    _customOpNames.add(opName);
    _customOps.add(
      _CustomOpConfiguration(
        name: name,
        registration: registration.cast<TfLiteRegistration>(),
        minVersion: minVersion,
        maxVersion: maxVersion,
      ),
    );
    tfliteBinding.TfLiteInterpreterOptionsAddCustomOp(
      _options,
      opName,
      registration.cast<TfLiteRegistration>(),
      minVersion,
      maxVersion,
    );
  }

  /// Registers MediaPipe custom ops (like Convolution2DTransposeBias).
  ///
  /// Call this before creating an interpreter for MediaPipe models that use
  /// custom operations (e.g., Selfie Segmentation).
  ///
  /// Example:
  /// ```dart
  /// final options = InterpreterOptions();
  /// options.addMediaPipeCustomOps();
  /// final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
  /// ```
  void addMediaPipeCustomOps() {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    TransposeConvBiasOp.registerWithOptions(_options);
    _hasMediaPipeCustomOps = true;
  }

  /// Creates equivalent options without hardware delegates.
  ///
  /// Used when interpreter creation cannot apply a configured delegate. CPU
  /// fallback must retain thread tuning, cancellation, the error reporter and
  /// custom-op registrations rather than retrying with an empty options
  /// object.
  ///
  /// The copy shares this object's error-reporter listener (it holds its own
  /// reference) instead of opening a second one.
  InterpreterOptions copyWithoutDelegates() {
    checkState(!_deleted, message: 'InterpreterOptions already deleted.');
    final copy = InterpreterOptions();
    final threads = _threads;
    if (threads != null) copy.threads = threads;
    if (_cancellable) copy.cancellable = true;
    // Share the listener rather than opening a second one. An interpreter
    // created from the copy reports to the copy's listener, and Interpreter
    // deletes the copy straight after creating it. Interpreter retains the
    // listener of the original options, so both must be the same listener.
    final handle = interpreterOptionsErrorReporter[this];
    if (handle != null) copy._setErrorReporterHandle(handle..retain());
    if (_hasMediaPipeCustomOps) copy.addMediaPipeCustomOps();
    for (final customOp in _customOps) {
      copy.addCustomOp(
        name: customOp.name,
        registration: customOp.registration,
        minVersion: customOp.minVersion,
        maxVersion: customOp.maxVersion,
      );
    }
    return copy;
  }
}
