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

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:litert/ffi.dart' as litert_ffi;

import 'android_runtime_shim.dart';
import 'litert_loader.dart';

const int kLiteRtAnyTypeInt = 2;
const int kLiteRtAnyTypeString = 8;
const int kLiteRtAnyTypeVoidPtr = 9;
const int kLiteRtEnvOptionTagCompilerPluginLibraryDir = 0;
const int kLiteRtEnvOptionTagDispatchLibraryDir = 1;
const int kLiteRtEnvOptionTagCompilerCacheDir = 18;
const int kLiteRtEnvOptionTagRuntimeLibraryDir = 22;
const int kLiteRtEnvOptionTagSystemRuntimeHandle = 23;
const int kLiteRtEnvOptionTagAutoRegisterAccelerators = 24;
const int kLiteRtEnvOptionTagContext = 28;
const int kLiteRtEnvOptionTagSystemGpuAcceleratorHandle = 30;

/// LiteRtLayout:
/// { uint rank:7; uint has_strides:1; int32 dims[8]; uint32 strides[8]; }
///
/// Opaque because Dart FFI has no bitfields. Since LiteRT 2.3.0 both
/// bitfields share one 4-byte unit on every compiler, MSVC included (size
/// 68, dims at 4, strides at 36; pinned by static_asserts in
/// `litert/c/litert_layout.h`, see google-ai-edge/LiteRT#7459). Before 2.3.0
/// MSVC used 72 bytes. Dart never reads the fields; it only allocates,
/// copies, and passes these structs through the C API, so sizing via
/// [kLiteRtLayoutByteSize] is sufficient.
final class LiteRtLayout extends Opaque {}

/// LiteRtRankedTensorType:
/// { int32 element_type; LiteRtLayout layout; }
///
/// Opaque for the same reason as [LiteRtLayout]: 72 bytes on every platform
/// (76 with MSVC before LiteRT 2.3.0). The element type is an int32 at
/// offset 0 and the layout starts at [kLiteRtRankedTensorTypeLayoutOffset].
final class LiteRtRankedTensorType extends Opaque {}

/// ABI size of [LiteRtLayout].
const int kLiteRtLayoutByteSize = 68;

/// ABI size of [LiteRtRankedTensorType].
const int kLiteRtRankedTensorTypeByteSize = 72;

/// Byte offset of the layout field within [LiteRtRankedTensorType].
const int kLiteRtRankedTensorTypeLayoutOffset = 4;

/// LiteRtAny:
/// { int32 type; union { bool; int64; double; const char*; const void*; } }
/// ABI size is 16 bytes on the supported 64-bit desktop builds.
final class LiteRtAny extends Struct {
  @Int32()
  external int type;

  external LiteRtAnyValue value;
}

final class LiteRtAnyValue extends Union {
  @Uint8()
  external int boolValue;

  @Int64()
  external int intValue;

  @Double()
  external double realValue;

  external Pointer<Utf8> strValue;

  external Pointer<Void> ptrValue;
}

/// LiteRtEnvOption:
/// { int32 tag; LiteRtAny value; }
/// ABI size is 24 bytes with [value] at offset 8 on 64-bit builds.
final class LiteRtEnvOption extends Struct {
  @Int32()
  external int tag;

  external LiteRtAny value;
}

typedef LiteRtOpaquePayloadDeleterNative = Void Function(Pointer<Void>);

// Every bundled native runtime is LiteRT 2.3.x, whose model loaders take the
// environment as their first argument (added in 2.1.6 under the same symbol
// names).
int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Void>>)
_bindCreateModelFromFile(DynamicLibrary dylib) =>
    dylib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Void>>),
      int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Void>>)
    >('LiteRtCreateModelFromFile');

int Function(Pointer<Void>, Pointer<Void>, int, Pointer<Pointer<Void>>)
_bindCreateModelFromBuffer(DynamicLibrary dylib) =>
    dylib.lookupFunction<
      Int32 Function(
        Pointer<Void>,
        Pointer<Void>,
        IntPtr,
        Pointer<Pointer<Void>>,
      ),
      int Function(Pointer<Void>, Pointer<Void>, int, Pointer<Pointer<Void>>)
    >('LiteRtCreateModelFromBuffer');

/// Bindings for the LiteRT Next C API surface used by [CompiledModel].
///
/// The bundled runtime delegates directly to `package:litert/ffi.dart`
/// (`@Native` bindings backed by `package:litert`'s build hook). On Android in
/// Google Play services mode (`flutterLitert.runtime=playServices` or `auto`
/// when Play services is chosen), [LiteRtBindings] binds dynamically to the
/// `libflutter_litert_runtime.so` forwarder shim instead.
final class LiteRtBindings {
  /// Binds directly to `package:litert`'s `@Native` LiteRT C API functions.
  LiteRtBindings.bundled()
    : createEnvironment = ((numOptions, options, environment) =>
          litert_ffi.LiteRtCreateEnvironment(
            numOptions,
            options.cast<litert_ffi.LiteRtEnvOption>(),
            environment.cast<litert_ffi.LiteRtEnvironment>(),
          )),
      destroyEnvironment = ((environment) =>
          litert_ffi.LiteRtDestroyEnvironment(environment.cast())),
      createOptions = ((options) =>
          litert_ffi.LiteRtCreateOptions(options.cast())),
      destroyOptions = ((options) =>
          litert_ffi.LiteRtDestroyOptions(options.cast())),
      setOptionsHardwareAccelerators = ((options, hardwareAccelerators) =>
          litert_ffi.LiteRtSetOptionsHardwareAccelerators(
            options.cast(),
            hardwareAccelerators,
          )),
      createOpaqueOptions = ((identifier, payload, deleter, options) =>
          litert_ffi.LiteRtCreateOpaqueOptions(
            identifier.cast<Char>(),
            payload,
            deleter,
            options.cast(),
          )),
      destroyOpaqueOptions = ((options) =>
          litert_ffi.LiteRtDestroyOpaqueOptions(options.cast())),
      addOpaqueOptions = ((options, opaqueOptions) =>
          litert_ffi.LiteRtAddOpaqueOptions(
            options.cast(),
            opaqueOptions.cast(),
          )),
      createModelFromFile = ((environment, filename, model) =>
          litert_ffi.LiteRtCreateModelFromFile(
            environment.cast(),
            filename.cast<Char>(),
            model.cast(),
          )),
      createModelFromBuffer = ((environment, bufferAddr, bufferSize, model) =>
          litert_ffi.LiteRtCreateModelFromBuffer(
            environment.cast(),
            bufferAddr,
            bufferSize,
            model.cast(),
          )),
      destroyModel = ((model) => litert_ffi.LiteRtDestroyModel(model.cast())),
      createCompiledModel = ((environment, model, options, compiledModel) =>
          litert_ffi.LiteRtCreateCompiledModel(
            environment.cast(),
            model.cast(),
            options.cast(),
            compiledModel.cast(),
          )),
      destroyCompiledModel = ((compiledModel) =>
          litert_ffi.LiteRtDestroyCompiledModel(compiledModel.cast())),
      getModelSignature = ((model, signatureIndex, signature) =>
          litert_ffi.LiteRtGetModelSignature(
            model.cast(),
            signatureIndex,
            signature.cast(),
          )),
      getNumSignatureInputs = ((signature, numInputs) =>
          litert_ffi.LiteRtGetNumSignatureInputs(
            signature.cast(),
            numInputs.cast(),
          )),
      getNumSignatureOutputs = ((signature, numOutputs) =>
          litert_ffi.LiteRtGetNumSignatureOutputs(
            signature.cast(),
            numOutputs.cast(),
          )),
      getSignatureInputTensorByIndex = ((signature, index, tensor) =>
          litert_ffi.LiteRtGetSignatureInputTensorByIndex(
            signature.cast(),
            index,
            tensor.cast(),
          )),
      getSignatureOutputTensorByIndex = ((signature, index, tensor) =>
          litert_ffi.LiteRtGetSignatureOutputTensorByIndex(
            signature.cast(),
            index,
            tensor.cast(),
          )),
      getRankedTensorType = ((tensor, rankedTensorType) =>
          litert_ffi.LiteRtGetRankedTensorType(
            tensor.cast(),
            rankedTensorType.cast<litert_ffi.LiteRtRankedTensorType>(),
          )),
      getCompiledModelInputBufferRequirements =
          ((compiledModel, signatureIndex, inputIndex, requirements) =>
              litert_ffi.LiteRtGetCompiledModelInputBufferRequirements(
                compiledModel.cast(),
                signatureIndex,
                inputIndex,
                requirements.cast(),
              )),
      getCompiledModelOutputBufferRequirements =
          ((compiledModel, signatureIndex, outputIndex, requirements) =>
              litert_ffi.LiteRtGetCompiledModelOutputBufferRequirements(
                compiledModel.cast(),
                signatureIndex,
                outputIndex,
                requirements.cast(),
              )),
      getTensorBufferRequirementsBufferSize = ((requirements, bufferSize) =>
          litert_ffi.LiteRtGetTensorBufferRequirementsBufferSize(
            requirements.cast(),
            bufferSize.cast<Size>(),
          )),
      destroyTensorBufferRequirements = ((requirements) =>
          litert_ffi.LiteRtDestroyTensorBufferRequirements(
            requirements.cast(),
          )),
      createManagedTensorBufferFromRequirements =
          ((environment, tensorType, requirements, buffer) =>
              litert_ffi.LiteRtCreateManagedTensorBufferFromRequirements(
                environment.cast(),
                tensorType.cast<litert_ffi.LiteRtRankedTensorType>(),
                requirements.cast(),
                buffer.cast(),
              )),
      createTensorBufferFromHostMemory =
          ((tensorType, hostBufferAddr, hostBufferSize, deallocator, buffer) =>
              litert_ffi.LiteRtCreateTensorBufferFromHostMemory(
                tensorType.cast<litert_ffi.LiteRtRankedTensorType>(),
                hostBufferAddr,
                hostBufferSize,
                deallocator.cast(),
                buffer.cast(),
              )),
      destroyTensorBuffer = ((buffer) =>
          litert_ffi.LiteRtDestroyTensorBuffer(buffer.cast())),
      getTensorBufferType = ((buffer, bufferType) =>
          litert_ffi.LiteRtGetTensorBufferType(
            buffer.cast(),
            bufferType.cast<UnsignedInt>(),
          )),
      lockTensorBuffer = ((buffer, hostMemAddr, lockMode) =>
          litert_ffi.LiteRtLockTensorBuffer(
            buffer.cast(),
            hostMemAddr,
            lockMode,
          )),
      unlockTensorBuffer = ((buffer) =>
          litert_ffi.LiteRtUnlockTensorBuffer(buffer.cast())),
      runCompiledModel =
          ((
            compiledModel,
            signatureIndex,
            numInputBuffers,
            inputBuffers,
            numOutputBuffers,
            outputBuffers,
          ) => litert_ffi.LiteRtRunCompiledModel(
            compiledModel.cast(),
            signatureIndex,
            numInputBuffers,
            inputBuffers.cast(),
            numOutputBuffers,
            outputBuffers.cast(),
          )),
      isFullyAccelerated = ((compiledModel, fullyAccelerated) =>
          litert_ffi.LiteRtCompiledModelIsFullyAccelerated(
            compiledModel.cast(),
            fullyAccelerated.cast<Bool>(),
          )),
      runCompiledModelAsync =
          ((
            compiledModel,
            signatureIndex,
            numInputBuffers,
            inputBuffers,
            numOutputBuffers,
            outputBuffers,
            asyncFlag,
          ) => litert_ffi.LiteRtRunCompiledModelAsync(
            compiledModel.cast(),
            signatureIndex,
            numInputBuffers,
            inputBuffers.cast(),
            numOutputBuffers,
            outputBuffers.cast(),
            asyncFlag.cast<Bool>(),
          )),
      getCompiledModelInputTensorLayout =
          ((compiledModel, signatureIndex, inputIndex, layout) =>
              litert_ffi.LiteRtGetCompiledModelInputTensorLayout(
                compiledModel.cast(),
                signatureIndex,
                inputIndex,
                layout.cast<litert_ffi.LiteRtLayout>(),
              )),
      getCompiledModelOutputTensorLayouts =
          ((
            compiledModel,
            signatureIndex,
            numLayouts,
            layouts,
            updateAllocation,
          ) => litert_ffi.LiteRtGetCompiledModelOutputTensorLayouts(
            compiledModel.cast(),
            signatureIndex,
            numLayouts,
            layouts.cast<litert_ffi.LiteRtLayout>(),
            updateAllocation != 0,
          )),
      hasTensorBufferEvent = ((buffer, hasEvent) =>
          litert_ffi.LiteRtHasTensorBufferEvent(
            buffer.cast(),
            hasEvent.cast<Bool>(),
          )),
      getTensorBufferEvent = ((buffer, event) =>
          litert_ffi.LiteRtGetTensorBufferEvent(buffer.cast(), event.cast())),
      clearTensorBufferEvent = ((buffer) =>
          litert_ffi.LiteRtClearTensorBufferEvent(buffer.cast())),
      waitEvent = ((event, timeoutInMs) =>
          litert_ffi.LiteRtWaitEvent(event.cast(), timeoutInMs)),
      destroyEvent = ((event) => litert_ffi.LiteRtDestroyEvent(event.cast()));

  LiteRtBindings(DynamicLibrary dylib)
    : createEnvironment = dylib
          .lookupFunction<
            Int32 Function(
              Int32,
              Pointer<LiteRtEnvOption>,
              Pointer<Pointer<Void>>,
            ),
            int Function(int, Pointer<LiteRtEnvOption>, Pointer<Pointer<Void>>)
          >('LiteRtCreateEnvironment'),
      destroyEnvironment = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyEnvironment'),
      createOptions = dylib
          .lookupFunction<
            Int32 Function(Pointer<Pointer<Void>>),
            int Function(Pointer<Pointer<Void>>)
          >('LiteRtCreateOptions'),
      destroyOptions = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyOptions'),
      setOptionsHardwareAccelerators = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Int32),
            int Function(Pointer<Void>, int)
          >('LiteRtSetOptionsHardwareAccelerators'),
      createOpaqueOptions = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Void>,
              Pointer<NativeFunction<LiteRtOpaquePayloadDeleterNative>>,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Void>,
              Pointer<NativeFunction<LiteRtOpaquePayloadDeleterNative>>,
              Pointer<Pointer<Void>>,
            )
          >('LiteRtCreateOpaqueOptions'),
      destroyOpaqueOptions = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyOpaqueOptions'),
      addOpaqueOptions = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Void>),
            int Function(Pointer<Void>, Pointer<Void>)
          >('LiteRtAddOpaqueOptions'),
      createModelFromFile = _bindCreateModelFromFile(dylib),
      createModelFromBuffer = _bindCreateModelFromBuffer(dylib),
      destroyModel = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyModel'),
      createCompiledModel = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            )
          >('LiteRtCreateCompiledModel'),
      destroyCompiledModel = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyCompiledModel'),
      getModelSignature = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, IntPtr, Pointer<Pointer<Void>>),
            int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
          >('LiteRtGetModelSignature'),
      getNumSignatureInputs = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<IntPtr>),
            int Function(Pointer<Void>, Pointer<IntPtr>)
          >('LiteRtGetNumSignatureInputs'),
      getNumSignatureOutputs = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<IntPtr>),
            int Function(Pointer<Void>, Pointer<IntPtr>)
          >('LiteRtGetNumSignatureOutputs'),
      getSignatureInputTensorByIndex = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, IntPtr, Pointer<Pointer<Void>>),
            int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
          >('LiteRtGetSignatureInputTensorByIndex'),
      getSignatureOutputTensorByIndex = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, IntPtr, Pointer<Pointer<Void>>),
            int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
          >('LiteRtGetSignatureOutputTensorByIndex'),
      getRankedTensorType = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<LiteRtRankedTensorType>),
            int Function(Pointer<Void>, Pointer<LiteRtRankedTensorType>)
          >('LiteRtGetRankedTensorType'),
      getCompiledModelInputBufferRequirements = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<Pointer<Void>>,
            ),
            int Function(Pointer<Void>, int, int, Pointer<Pointer<Void>>)
          >('LiteRtGetCompiledModelInputBufferRequirements'),
      getCompiledModelOutputBufferRequirements = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<Pointer<Void>>,
            ),
            int Function(Pointer<Void>, int, int, Pointer<Pointer<Void>>)
          >('LiteRtGetCompiledModelOutputBufferRequirements'),
      getTensorBufferRequirementsBufferSize = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<IntPtr>),
            int Function(Pointer<Void>, Pointer<IntPtr>)
          >('LiteRtGetTensorBufferRequirementsBufferSize'),
      destroyTensorBufferRequirements = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyTensorBufferRequirements'),
      createManagedTensorBufferFromRequirements = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<LiteRtRankedTensorType>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<Void>,
              Pointer<LiteRtRankedTensorType>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            )
          >('LiteRtCreateManagedTensorBufferFromRequirements'),
      createTensorBufferFromHostMemory = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<LiteRtRankedTensorType>,
              Pointer<Void>,
              IntPtr,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<LiteRtRankedTensorType>,
              Pointer<Void>,
              int,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
            )
          >('LiteRtCreateTensorBufferFromHostMemory'),
      destroyTensorBuffer = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyTensorBuffer'),
      getTensorBufferType = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Int32>),
            int Function(Pointer<Void>, Pointer<Int32>)
          >('LiteRtGetTensorBufferType'),
      lockTensorBuffer = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>, Int32),
            int Function(Pointer<Void>, Pointer<Pointer<Void>>, int)
          >('LiteRtLockTensorBuffer'),
      unlockTensorBuffer = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('LiteRtUnlockTensorBuffer'),
      runCompiledModel = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<Pointer<Void>>,
              IntPtr,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<Void>,
              int,
              int,
              Pointer<Pointer<Void>>,
              int,
              Pointer<Pointer<Void>>,
            )
          >('LiteRtRunCompiledModel'),
      // Bound unconditionally: verified present in both the shipped macOS
      // dylib and the shipped Linux .so. Unlike LiteRtGetStatusString, which
      // is absent on Linux, this needs no optional lookup.
      isFullyAccelerated = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>),
            int Function(Pointer<Void>, Pointer<Uint8>)
          >('LiteRtCompiledModelIsFullyAccelerated'),
      runCompiledModelAsync = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<Pointer<Void>>,
              IntPtr,
              Pointer<Pointer<Void>>,
              Pointer<Uint8>,
            ),
            int Function(
              Pointer<Void>,
              int,
              int,
              Pointer<Pointer<Void>>,
              int,
              Pointer<Pointer<Void>>,
              Pointer<Uint8>,
            )
          >('LiteRtRunCompiledModelAsync'),
      getCompiledModelInputTensorLayout = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<LiteRtLayout>,
            ),
            int Function(Pointer<Void>, int, int, Pointer<LiteRtLayout>)
          >('LiteRtGetCompiledModelInputTensorLayout'),
      getCompiledModelOutputTensorLayouts = dylib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              IntPtr,
              IntPtr,
              Pointer<LiteRtLayout>,
              Uint8,
            ),
            int Function(Pointer<Void>, int, int, Pointer<LiteRtLayout>, int)
          >('LiteRtGetCompiledModelOutputTensorLayouts'),
      hasTensorBufferEvent = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>),
            int Function(Pointer<Void>, Pointer<Uint8>)
          >('LiteRtHasTensorBufferEvent'),
      getTensorBufferEvent = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>),
            int Function(Pointer<Void>, Pointer<Pointer<Void>>)
          >('LiteRtGetTensorBufferEvent'),
      clearTensorBufferEvent = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('LiteRtClearTensorBufferEvent'),
      waitEvent = dylib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Int64),
            int Function(Pointer<Void>, int)
          >('LiteRtWaitEvent'),
      destroyEvent = dylib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('LiteRtDestroyEvent');

  final int Function(int, Pointer<LiteRtEnvOption>, Pointer<Pointer<Void>>)
  createEnvironment;
  final void Function(Pointer<Void>) destroyEnvironment;

  final int Function(Pointer<Pointer<Void>>) createOptions;
  final void Function(Pointer<Void>) destroyOptions;
  final int Function(Pointer<Void>, int) setOptionsHardwareAccelerators;

  final int Function(
    Pointer<Utf8>,
    Pointer<Void>,
    Pointer<NativeFunction<LiteRtOpaquePayloadDeleterNative>>,
    Pointer<Pointer<Void>>,
  )
  createOpaqueOptions;
  final void Function(Pointer<Void>) destroyOpaqueOptions;
  final int Function(Pointer<Void>, Pointer<Void>) addOpaqueOptions;

  final int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Void>>)
  createModelFromFile;
  final int Function(Pointer<Void>, Pointer<Void>, int, Pointer<Pointer<Void>>)
  createModelFromBuffer;
  final void Function(Pointer<Void>) destroyModel;

  final int Function(
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Pointer<Void>>,
  )
  createCompiledModel;
  final void Function(Pointer<Void>) destroyCompiledModel;

  final int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
  getModelSignature;
  final int Function(Pointer<Void>, Pointer<IntPtr>) getNumSignatureInputs;
  final int Function(Pointer<Void>, Pointer<IntPtr>) getNumSignatureOutputs;
  final int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
  getSignatureInputTensorByIndex;
  final int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
  getSignatureOutputTensorByIndex;
  final int Function(Pointer<Void>, Pointer<LiteRtRankedTensorType>)
  getRankedTensorType;

  final int Function(Pointer<Void>, int, int, Pointer<Pointer<Void>>)
  getCompiledModelInputBufferRequirements;
  final int Function(Pointer<Void>, int, int, Pointer<Pointer<Void>>)
  getCompiledModelOutputBufferRequirements;
  final int Function(Pointer<Void>, Pointer<IntPtr>)
  getTensorBufferRequirementsBufferSize;
  final void Function(Pointer<Void>) destroyTensorBufferRequirements;

  final int Function(
    Pointer<Void>,
    Pointer<LiteRtRankedTensorType>,
    Pointer<Void>,
    Pointer<Pointer<Void>>,
  )
  createManagedTensorBufferFromRequirements;
  final int Function(
    Pointer<LiteRtRankedTensorType>,
    Pointer<Void>,
    int,
    Pointer<Void>,
    Pointer<Pointer<Void>>,
  )
  createTensorBufferFromHostMemory;
  final void Function(Pointer<Void>) destroyTensorBuffer;
  final int Function(Pointer<Void>, Pointer<Int32>) getTensorBufferType;
  final int Function(Pointer<Void>, Pointer<Pointer<Void>>, int)
  lockTensorBuffer;
  final int Function(Pointer<Void>) unlockTensorBuffer;

  final int Function(
    Pointer<Void>,
    int,
    int,
    Pointer<Pointer<Void>>,
    int,
    Pointer<Pointer<Void>>,
  )
  runCompiledModel;

  /// `LiteRtCompiledModelIsFullyAccelerated`: writes 1 to the out-param when
  /// every op went to a selected hardware accelerator.
  final int Function(Pointer<Void>, Pointer<Uint8>) isFullyAccelerated;

  final int Function(
    Pointer<Void>,
    int,
    int,
    Pointer<Pointer<Void>>,
    int,
    Pointer<Pointer<Void>>,
    Pointer<Uint8>,
  )
  runCompiledModelAsync;

  final int Function(Pointer<Void>, int, int, Pointer<LiteRtLayout>)
  getCompiledModelInputTensorLayout;
  final int Function(Pointer<Void>, int, int, Pointer<LiteRtLayout>, int)
  getCompiledModelOutputTensorLayouts;

  final int Function(Pointer<Void>, Pointer<Uint8>) hasTensorBufferEvent;
  final int Function(Pointer<Void>, Pointer<Pointer<Void>>)
  getTensorBufferEvent;
  final int Function(Pointer<Void>) clearTensorBufferEvent;
  final int Function(Pointer<Void>, int) waitEvent;
  final void Function(Pointer<Void>) destroyEvent;
}

final litert = usesPlayServicesRuntime
    ? LiteRtBindings(litertDynamicLibrary)
    : LiteRtBindings.bundled();
