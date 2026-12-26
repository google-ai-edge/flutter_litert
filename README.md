<p align="center">
  <img src="assets/litert-banner.png" alt="flutter_litert: performant on-device ML inference for Flutter" width="100%">
</p>

<p align="center">
<a href="https://flutter.dev"><img src="https://img.shields.io/badge/Platform-Flutter-02569B?logo=flutter" alt="Platform"></a>
<a href="https://dart.dev"><img src="https://img.shields.io/badge/language-Dart-blue" alt="Language: Dart"></a>
<br>
<a href="https://pub.dev/packages/flutter_litert"><img src="https://img.shields.io/pub/v/flutter_litert?label=pub.dev&labelColor=333940&logo=dart" alt="Pub Version"></a>
<a href="https://pub.dev/packages/flutter_litert/score"><img src="https://img.shields.io/pub/points/flutter_litert?color=2E8B57&label=pub%20points" alt="pub points"></a>
<a href="https://github.com/google-ai-edge/flutter_litert/actions/workflows/flutter-ci.yml"><img src="https://github.com/google-ai-edge/flutter_litert/actions/workflows/flutter-ci.yml/badge.svg" alt="Flutter CI"></a>
<a href="https://github.com/google-ai-edge/flutter_litert/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-007A88.svg?logo=apache" alt="License"></a>
</p>

<hr>

A Flutter plugin for on-device ML inference using LiteRT (formerly TensorFlow Lite), with bundled native runtimes for Android, iOS, macOS, Windows, and Linux, plus web runtimes for Flutter Web.

This package is the official successor to [`tflite_flutter`](https://pub.dev/packages/tflite_flutter), the TensorFlow Lite plugin for Flutter, and keeps that interpreter API source-compatible on native platforms. This plugin adds the modern LiteRT Next CompiledModel path, auto bundles the native dynamic libraries, adds newer utilities, adds and improves delegate support, and adds web support.

<!--
  Demo WebPs below: encode ALL-KEYFRAMES so no frame blends over a previous one.
  The rounded phone bezels carry semi-transparent shadow pixels; under
  dispose:none + blend:yes some browser GPU compositors accumulate them
  frame-over-frame and darken the corners ("black corners"). Encoding every
  frame as a full-canvas keyframe (blend=no) makes that impossible.
  Encode: img2webp -kmin 1 -kmax 1 -exact -lossy -q <Q> -m 6 -d <ms> <frames...>
  Keep each file under 10 MB.

  Size these with percentage width= (NOT height=). pub.dev's README stylesheet
  forces `img{height:auto}`, discarding any height= attribute, so height-sized
  devices render at natural width (1238px / 939px) and wrap onto separate lines.
  Percentage width= is honored by both pub.dev and GitHub (see the 100% banner
  above), scales with the column, and keeps the phone and laptop side by side.
  The phone is ~0.61 aspect and the laptop ~1.31, so 30% + 64% renders them at
  matching height while the total stays under 100% (they never wrap).
-->
<p align="center">
  <img src="assets/pose-then-face-demo.webp" alt="Real-time on-device pose detection and face mesh tracking running on iPhone, built with flutter_litert" width="30%" align="middle">
  &nbsp;&nbsp;&nbsp;
  <img src="assets/hand-detection-demo.webp" alt="Real-time on-device hand tracking running on a laptop, built with flutter_litert" width="64%" align="middle">
  <br>
  <sub><i style="color: #888; display: inline-block; margin-bottom: 5px;">Performant, cross-platform on-device ML inference, from a single Flutter codebase.</i></sub>
</p>

## Two runtimes, one package

`flutter_litert` supports two inference APIs: `CompiledModel`, the recommended default, and `Interpreter`, for cases that need it.

- **`CompiledModel` (LiteRT Next), recommended.** The modern path and the recommended way to get GPU and NPU acceleration. See [CompiledModel (LiteRT Next)](#compiledmodel-litert-next) 
- **`Interpreter` (classic), fully supported.** The TensorFlow Lite / LiteRT runtime, source-compatible with `tflite_flutter`. See [Interpreter (classic API)](#interpreter-classic-api)

## Features

- `CompiledModel` (LiteRT Next), the recommended path. Use an explicit
  accelerator policy, including GPU-first Auto with a complete CPU retry, or
  request an exact accelerator set. See
  [CompiledModel (LiteRT Next)](#compiledmodel-litert-next).
- The classic `Interpreter` API remains fully supported when needed.
- Auto-bundled native libraries. No hand-built `.so`, `.dll`, or `.dylib` files: just add the dependency and it works on Android, iOS, macOS, Windows, and Linux (plus web via `initializeWeb()`). See [Platform support](#platform-support).
- LiteRT from Google Play services on Android (opt-in). Set one Gradle property and the APK ships without its own LiteRT runtime, or ships it only as a fallback for devices without Play services. See [LiteRT from Google Play services](#litert-from-google-play-services-android).
- Interpreter delegates. XNNPACK (CPU) on all native platforms, plus Metal and CoreML on Apple platforms. None are deprecated: `CompiledModel` is the newer API but currently miscomputes some models, so delegate-backed `Interpreter` inference stays a first-class path. Android has no Interpreter GPU delegate since 4.0.0; its GPU path is `CompiledModel`. See [Delegates](#delegates).
- On-device training with weight persistence and [variable tensor inspection](#inspecting-variable-tensors). See [On-device training](#on-device-training).
- Custom ops. MediaPipe's `Convolution2DTransposeBias` is included on native platforms, and you can register your own. See [Custom ops](#custom-ops).
- Isolate support. Background-thread inference via `IsolateInterpreter` on native platforms (web provides a compatibility wrapper).
- Web support. Two interchangeable runtimes: `tflite-js` (CPU/WASM) and Google's LiteRT.js with an optional WebGPU path. See [Web support](#web-support).

## Quick start

Start with `CompiledModel`, the recommended LiteRT Next path. Its Auto policy
tries strict GPU at fp32, then reconstructs the complete model on CPU if GPU
construction fails:

```dart
import 'package:flutter_litert/flutter_litert.dart';

final model = CompiledModel.fromFileWithConfig('model.tflite');

final outputs = model.run(inputs); // List<Float32List> in, List<Float32List> out
model.close();
```

See [CompiledModel (LiteRT Next)](#compiledmodel-litert-next) for accelerator selection, precision options, and the zero-copy hot path.

Use the classic `Interpreter` when you need on-device training, custom ops,
named signatures, quantized or integer I/O, or a drop-in `tflite_flutter`
replacement:

```dart
import 'package:flutter_litert/flutter_litert.dart';

final interpreter = await Interpreter.fromAsset('model.tflite');

// Prepare input and output buffers
var input = [/* your input data */];
var output = List.filled(outputSize, 0.0).reshape([1, outputSize]);

interpreter.run(input, output);
```

See [Interpreter (classic API)](#interpreter-classic-api) for isolates, delegates, training, and custom ops.

## Demos and examples

### Examples

A full native example app is available on pub.dev: [flutter_litert example](https://pub.dev/packages/flutter_litert/example). It depends on bundled assets from this repo's `example/` directory (`.tflite` model, label map, and sample images), so if you copy code from pub.dev, clone the repo and run it from `example/`:

```sh
git clone https://github.com/google-ai-edge/flutter_litert
cd flutter_litert/example
flutter run
```

For web, see [Web support](#web-support).

The optional `flutter_litert_flex` addon has a dedicated integration host in `example/flex_test_host` that proves it installs and runs on its own. The main example does not depend on it, because Android has no flex delegate since 4.0.0 and an Android build that includes the addon fails. `FlexDelegate` is deprecated since 4.1.2 and will be removed in 5.0.0, together with this host (see [FlexDelegate (deprecated)](#flexdelegate-for-complex-model-training)).

### Demos

Packages built on flutter_litert:

| Package | Description | Includes Web |
|---------|-------------|--------------|
| [face_detection_tflite](https://pub.dev/packages/face_detection_tflite) | Face detection, 468-point mesh, iris tracking, segmentation | ✓ |
| [hand_detection](https://pub.dev/packages/hand_detection) | Hand detection, landmarks, gesture recognition | ✓ |
| [pose_detection](https://pub.dev/packages/pose_detection) | Body pose estimation with 33 keypoints | ✓ |
| [object_detection](https://pub.dev/packages/object_detection) | Object detection with bounding boxes and labels | |
| [animal_detection](https://pub.dev/packages/animal_detection) | Animal detection with species classification and pose | |
| [cat_detection](https://pub.dev/packages/cat_detection) | Cat face detection, landmarks, breed identification | |
| [dog_detection](https://pub.dev/packages/dog_detection) | Dog face detection, landmarks, breed identification | |

## LiteRT from Google Play services (Android)

Use the LiteRT runtime from Google Play services instead of packaging it in the APK. It covers both `Interpreter` and `CompiledModel`, and is set at build time:

```properties
# android/gradle.properties
flutterLitert.runtime=playServices
```

| Value | APK contains | Device without Play services |
|---|---|---|
| `playServices` | No LiteRT runtime | Initialization throws `LiteRtRuntimeUnavailableException` |
| `auto` | Both runtimes, so it is larger than the default build | Uses the bundled runtime |

Initialize once, from the main isolate, before creating any model. On other platforms and with the default build this returns immediately, so it can stay in cross-platform code.

```dart
final status = await initializeAndroidRuntime(enableGpu: true);
if (!status.isReady) {
  // One of the two runtimes failed; the status says which and why.
  debugPrint('$status');
}
```

- **GPU.** `CompiledModel` with `Accelerator.gpu` only. Not every device has it yet: when it is missing, the first launch runs on the CPU while it downloads, so check `status.gpuAvailable`. Ask for it on the first call, because the first successful initialization fixes GPU support for the process. That call can take tens of seconds, so keep the app in a loading state.
- **Timeout.** Play services downloads the runtime on first use. After `timeout` (5 minutes by default) the call reports failure, and the next call retries.
- **`auto`.** The first call picks a runtime for the whole process, and `status.runtime` says which. Creating a model before then throws a `StateError`. Play services is chosen even when it has no GPU.
- **Not available.** Directly constructed delegates, custom ops, `Accelerator.npu` (except when `auto` picks the bundled runtime) and `flutter_litert_flex`. `PerformanceConfig.gpu()` runs on the CPU with a warning.
- **Requires.** Kotlin Gradle plugin 2.3 or newer, and Hilt 2.60.1 or newer if the app uses Hilt. `minSdk` 24 applies to every Android build since 4.0.0, not only this mode.

[`example/play_services_test_host`](example/play_services_test_host) is a minimal app built this way. Its GPU test has not run in CI yet, because neither CI device has the accelerator.

## Migrating from tflite_flutter

[`tflite_flutter`](https://pub.dev/packages/tflite_flutter) is no longer
maintained. This package began as a fork of it and keeps the `Interpreter` API
source-compatible on native platforms, so most projects migrate by changing two
lines.

**1. Swap the dependency.**

```yaml
dependencies:
  # tflite_flutter: ^0.11.0
  flutter_litert: ^4.6.0
```

**2. Change the import.**

```dart
// import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:flutter_litert/flutter_litert.dart';
```

Existing `Interpreter` code keeps working unchanged: `Interpreter.fromAsset`,
`fromFile`, `fromBuffer`, `run`, `runForMultipleInputs`, `InterpreterOptions`,
`getInputTensors`, `getOutputTensors`, signature runners, and the delegate
classes all keep their names and signatures. The exception is the Android GL/CL
`GpuDelegateV2`, which flutter_litert 4.0.0 removed: on Android, use
`CompiledModel` with `Accelerator.gpu` for the GPU. Android apps also need
`minSdk` 24.

**3. Delete your native library setup.** This is the step most projects forget.
`tflite_flutter` required you to download `libtensorflowlite_c` yourself and
wire it into each platform build, usually through `install.sh`, a Podfile
tweak, or a CMake edit. flutter_litert bundles the native runtimes for every
supported platform, so all of that can go.

### What you gain

- **Bundled native runtimes.** No `install.sh`, no manually vendored `.so`,
  `.dylib`, or `.dll`.
- **Flutter Web**, which `tflite_flutter` never supported. See
  [Web support](#web-support).
- **The `CompiledModel` API** (LiteRT Next) for GPU and NPU acceleration, which
  is where current upstream development happens. See
  [CompiledModel (LiteRT Next)](#compiledmodel-litert-next).
- **Working delegates**, including Metal on macOS and Core ML, plus diagnostics
  such as `verifyCompiledModel` for catching a backend that silently returns
  wrong output.
- Maintenance: LiteRT runtimes are updated here as upstream ships them.

### Worth knowing

- `CompiledModel` is float32-only. Quantized and integer I/O, on-device
  training, custom ops, and named signatures stay on the classic `Interpreter`,
  which is fully supported and not deprecated.
- Delegate construction is unchanged, but GPU behaviour differs by platform:
  Metal on Apple platforms, and on Android only through `CompiledModel`. Read [Accelerator selection and precision](#accelerator-selection-and-precision)
  before assuming a delegate engaged; a delegate that fails to apply can fall
  back to CPU without an error.

## CompiledModel (LiteRT Next)

`CompiledModel` is the LiteRT Next inference path and the recommended way to run models with GPU or NPU acceleration. Instead of manually creating and attaching a delegate, you request a set of accelerators and the runtime selects the best available backend (CPU, GPU, or NPU) for the model. This follows Google's [LiteRT Next guidance](https://developers.google.com/edge/litert/next/get_started). Supported on Android, iOS, macOS, Windows, Linux, and web (async API only; see [CompiledModel on the web](#compiledmodel-on-the-web)).

`CompiledModel` runs Float32 models only (`run()` takes `List<Float32List>` and returns `List<Float32List>`). For on-device training, custom ops, named signatures, or quantized and integer I/O, use the [Interpreter (classic API)](#interpreter-classic-api) instead.

### Accelerator selection and precision

For most applications, use the policy API added in 3.9.0:

```dart
final model = CompiledModel.fromFileWithConfig(
  'model.tflite',
  config: const CompiledModelConfig.auto(),
  onFallback: (error) => print('GPU unavailable; using CPU: $error'),
);
```

The policies are deliberately explicit about two different kinds of fallback:

| Policy | First construction request | Complete retry if it throws |
|---|---|---|
| `auto` | `{gpu}` at fp32 by default | `{cpu}` |
| `cpu` | `{cpu}` | none |
| `gpu` | `{gpu}` | none |
| `gpuWithCpuFallback` | `{gpu, cpu}` | `{cpu}` |
| `npu` | `{npu}` | none |
| `npuWithCpuFallback` | `{npu, cpu}` | `{cpu}` |

- **Strict GPU/NPU** means the package does not perform a complete CPU retry.
  It does not promise every operation was placed on that accelerator; inspect
  `isFullyAccelerated` for whole-graph placement.
- **Mixed GPU+CPU or NPU+CPU** gives LiteRT both accelerators in one
  construction request, allowing it to partition operations between them.
- **Complete CPU retry** discards the failed preferred construction and builds
  a new CPU-only model. `onFallback` receives the first error.
- **Auto** is strict GPU first, followed by a complete CPU retry. It does not
  start with a mixed `{gpu, cpu}` graph, benchmark candidates, select NPU, or
  validate numerical output.

Construction success is not proof that a backend is correct for a model. Use
`verifyCompiledModel` or application-level golden tests before enabling a
backend in production, particularly for an arbitrary custom model.

The model exposes the decision without requiring callers to infer it:

```dart
print(model.requestedConfig);        // CompiledModelConfig.auto(...)
print(model.requestedAccelerators);  // {Accelerator.gpu}
print(model.accelerators);           // effective construction set
print(model.didFallback);            // complete retry or runtime narrowing
print(model.isFullyAccelerated);     // whole-graph placement diagnostic
```

`didFallback` does not report operation-level CPU placement inside a successful
mixed graph. It reports a complete retry, an unavailable mixed NPU request that
was narrowed, or a WebGPU request on web that resolved to WASM.

The synchronous `fromFileWithConfig` and `fromBufferWithConfig` factories work
on native platforms. Use `fromBufferWithConfigAsync` for portable native/web
code.

The original exact-set API remains available and keeps its behavior:

```dart
final model = CompiledModel.fromFile(
  'model.tflite',
  accelerators: {Accelerator.gpu, Accelerator.cpu}, // GPU with CPU fallback
  precision: Precision.fp32, // the default
);
final outputs = model.run(inputs); // List<Float32List> in, List<Float32List> out
model.close();
```

- Include `Accelerator.cpu` in the `accelerators` set to allow CPU placement when compilation succeeds. When a bundled GPU accelerator is present but cannot initialize, combined `{gpu, cpu}` compilation can still fail instead of falling back internally. Use the convenience factory below when a working GPU-to-CPU retry is required.
- `precision` accepts `Precision.fp16` or `Precision.fp32`, and defaults to
  `Precision.fp32` (on the web an unset precision is left to LiteRT.js; see
  [CompiledModel on the web](#compiledmodel-on-the-web)). Across the 29 published detection models, strict-GPU fp32
  matched a plain-CPU reference for every model that compiled on all four GPU
  architectures measured, while fp16 matched only 4 of 18 on Adreno, 5 of 18 on
  Xclipse, 4 of 18 on Apple Metal, and 1 of 12 on Mali. Google's LiteRT Python
  API reproduces those Apple figures, so this is upstream numerical behaviour
  rather than a binding artefact: fp16 has roughly three decimal digits of
  mantissa and these graphs emit pixel-space coordinates. Treat `fp16` as a
  per-model opt-in you have validated on the target GPU. See
  [GPU vendor matrix](test/benchmark/GPU_VENDOR_MATRIX.md).
- On iOS 16+ and macOS 14+ Apple Silicon, `Accelerator.npu` uses a dedicated
  Core ML `CPUAndNeuralEngine` backend, validated on physical hardware for both.
  Strict `{npu}` places a full graph for only 1 of 29 published models, so
  `{npu, cpu}` is the practical request; about half its models match a CPU
  reference. See
  [CompiledModel NPU on Apple platforms](#compiledmodel-npu-on-apple-platforms).
- On Android, `Accelerator.gpu` uses the bundled OpenCL/GL accelerator on `arm64-v8a` and `x86_64`. `armeabi-v7a` is CPU-only, because the accelerator is not packaged for it. Since 4.0.0 this is the only GPU path on Android: the `Interpreter` has no GPU delegate there.
- On Android API 31+ arm64, `Accelerator.npu` can use an app-provided LiteRT
  vendor runtime. NPU binaries are SoC-specific and are not bundled by default.
  See [CompiledModel NPU on Android](#compiledmodel-npu-on-android).

### GPU with CPU fallback (convenience method)

For the common "GPU if available, otherwise CPU" case there is a convenience method:

```dart
final model = CompiledModel.fromBufferWithGpuFallback(modelBytes);
```

This maps to `CompiledModelConfig.gpuWithCpuFallback()`: it first requests the
mixed `{gpu, cpu}` graph. If construction fails because the GPU is unavailable,
an operation is unsupported, or a driver fails, it reports the error through
the optional `onFallback` callback and retries CPU-only.
`CompiledModel.fromBufferWithGpuFallbackAsync` provides the same path through
the portable async API. Existing callers retain their previous behavior.

Android emulators are a common case: the accelerator library can register, but emulators do not provide working OpenCL, so direct `{gpu, cpu}` compilation returns an error. The fallback factories catch that error and return a CPU model.

### Verifying a CompiledModel

A backend can compile, report `kLiteRtStatusOk`, and still return wrong
numbers. `verifyCompiledModel` catches that by running one deterministic input
through the `CompiledModel` and through a plain-CPU `Interpreter` built from the
same bytes (`PerformanceConfig.disabled`, so no delegate is involved), then
comparing the outputs:

```dart
final model = CompiledModel.fromBuffer(
  bytes,
  accelerators: {Accelerator.gpu, Accelerator.cpu},
);
final check = verifyCompiledModel(bytes, model);
if (!check.agrees) {
  print(check); // deviation as a % of the output range, or why it was skipped
  model.close();
  // fall back to a CPU model, or do not offer this backend
}
```

- The comparison is relative: the largest absolute difference divided by the
  reference output's range. The default tolerance,
  `kDefaultBackendTolerance`, is 1%. Across five models on macOS, healthy
  configurations deviated by at most 0.068% and known-corrupt ones by 42% or
  more.
- It consumes one inference on the model. Run it once at initialization, and
  discard a model that fails rather than reusing it.
- Only single-input float32 models are checked. Anything else returns
  `skipped` with `agrees == false`, so an unchecked model is never reported as
  verified.
- It is available on native platforms only; the web build does not export it.

### NPU support status

NPU maturity differs sharply by platform. Treat this table as the contract:

| Platform | Status | Backend | Notes |
|---|---|---|---|
| **macOS** | **Works; accuracy is model-specific** | Core ML, Apple Neural Engine | Apple Silicon, macOS 14+. Strict `{npu}` places a full graph for 1 of 29 published models; `{npu, cpu}` runs 24 of 29 with 12 matching a CPU reference. Working does not mean safe to enable blindly: validate each model. |
| **iOS** | **Works; accuracy is model-specific** | Core ML, Apple Neural Engine | iOS 16+, from `coreml-ios-v1.1.0`. Earlier releases shipped a Core ML framework predating the NPU entry points, so registration failed on device with `kLiteRtStatusErrorUnsupported`. Measured on a physical iPhone 15 Pro: strict `{npu}` places a full graph for 1 of 29 published models, and `{npu, cpu}` runs 24 of 29 with 12 matching a CPU reference. Identical to macOS on both counts. |
| **Android** | **Qualcomm only** | Qualcomm HTP | Qualcomm Hexagon is the one vendor implemented so far. LiteRT also documents MediaTek, Google Tensor, and Samsung Exynos NPUs; those are not wired up here yet. The vendor runtime is app-provided and never bundled, so a default build packages no NPU libraries and a request without one fails with an actionable error. Validated on SM8550/v73, SM8650/v75, and SM8750/v79: strict `{npu}` places 21 of 29 published models entirely on the NPU, 11 of which match a CPU reference. |
| **Windows** | **Not implemented** | - | LiteRT supports Intel NPUs through an [OpenVINO backend](https://developers.google.com/edge/litert/next/intel), which covers Intel Core Ultra. flutter_litert has no bindings for it yet. Qualcomm Snapdragon X and AMD XDNA have no LiteRT path at all. |
| **Linux** | **Not implemented** | - | Same Intel OpenVINO path as Windows, same absence of bindings. |
| **Web** | **Not applicable** | - | `Accelerator.npu` throws. Use WebGPU through `Accelerator.gpu`. |

### Deciding at runtime whether to offer NPU

There is no `isNpuAvailable` probe, and a device-capability check would not be
the right one anyway. Three things must hold before NPU is worth offering a
user, and only the third is about their experience:

1. a vendor runtime is present in the app;
2. it matches this device's SoC;
3. it produces correct output **for the model you are running**.

You could satisfy the first two by inspecting the device and still ship a
toggle that returns wrong results, because roughly half the models on the mixed
NPU path miss a CPU reference on every platform measured. So attempt it and
check:

```dart
CompiledModel? tryNpu(Uint8List bytes) {
  if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return null;

  final CompiledModel model;
  try {
    model = CompiledModel.fromBuffer(
      bytes,
      accelerators: {Accelerator.npu, Accelerator.cpu},
    );
  } catch (_) {
    return null; // no usable runtime for this SoC, or compilation refused
  }

  if (!model.accelerators.contains(Accelerator.npu)) {
    model.close();
    return null; // no runtime present; the request degraded to CPU
  }

  final check = verifyCompiledModel(bytes, model);
  if (!check.agrees) {
    model.close();
    return null; // dispatched to the NPU, but the numbers are wrong
  }

  return model; // safe to offer
}
```

Offer the NPU option only when this returns non-null, and cache the answer:
the cost is one compilation plus one inference, which belongs at startup rather
than on a settings toggle.

The `try`/`catch` is not optional. The degrade path checks whether a dispatch
library is *present*, not whether it matches the SoC. An app bundling the
Qualcomm runtime and running on a MediaTek device has the library, attempts the
NPU, and throws during compilation.

The same shape works for GPU. Substitute `Accelerator.gpu`, or use
[`CompiledModel.fromBufferWithGpuFallback`](#gpu-with-cpu-fallback-convenience-method),
which handles the retry but does not verify accuracy.

### NPU accuracy is bounded by fp16, and that cannot be configured away

The Apple Neural Engine is fp16 hardware. Core ML converts a float32 model to
fp16 to run on it, and `CoreMlDelegateOptions` exposes no precision control,
because there is nothing to control: fp32 is not on offer. The same is true of
`Accelerator.npu` on Apple, which routes through Core ML.

That matters because fp16 carries roughly three decimal digits of mantissa,
and detection and landmark models emit pixel-space coordinates. Measured across
the 29 published models on macOS, every model the Core ML delegate computed
incorrectly was computed correctly on an fp32 path, and most of them are the
same models that fail on GPU fp16:

| | Models |
|---|---:|
| Inaccurate under Core ML | 11 |
| ...also inaccurate on GPU fp16 | 8 |
| ...also inaccurate on Metal fp16 | 9 |
| ...that any fp32 path gets right | all of them |

So Core ML, Metal fp16, and CompiledModel GPU fp16 are one failure wearing
three hats.

A physical iPhone 15 Pro reproduces this exactly: 24 of 29 models on Core ML
with 13 accurate, and `{npu, cpu}` running 24 with 12 accurate, matching an M4
Mac model for model. Two Neural Engine generations, the same failures on the
same graphs, which is what a precision limit looks like rather than a driver
quirk on one chip.

The practical consequence is a real asymmetry between GPU and NPU:

- **GPU**: choosing `Precision.fp32` fixes it. That is why fp32 is now the
  default.
- **NPU**: there is no equivalent. The hardware is fp16 and the API has no
  knob, so a model that loses too much precision on the Neural Engine cannot be
  rescued by configuration.

For NPU the only options are to validate that specific model against a CPU
reference and accept the result, or not to use the NPU for it. Run
`verifyCompiledModel` at initialisation rather than assuming; a graph can
dispatch fully to the accelerator and still return wrong numbers, which is
exactly what the physical-device runs found on both Apple and Qualcomm
hardware.

Note also that Core ML *accepting* a model implies nothing about correctness.
The bundled Core ML build carries a patch that fixes a spurious rejection of
global-spatial `MEAN`, which moved four models from rejected to executing on
both macOS and iOS. Three of those four now produce inaccurate output where
previously they were rejected and fell back to CPU. The patch did not cause
that; it exposed precision behaviour the rejection had been masking.

On Android specifically: the NPU runtime is never bundled, because each SoC
vendor needs its own. A device with no matching runtime is expected, not an
error case. Strict `{Accelerator.npu}` throws an actionable `UnsupportedError`
there, while a mixed request such as `{Accelerator.npu, Accelerator.cpu}` drops
the unavailable NPU and continues on the fallback you asked for. The model's
`accelerators` getter reports the effective set, so compare it against what you
requested if you need to know which path you got.

Accuracy is also model-specific on NPU hardware. In physical-device testing,
some models matched their CPU reference within tolerance while others did not,
on otherwise fully dispatched graphs. Validate each model on each target SoC
before enabling NPU in production.

### CompiledModel NPU on Apple platforms

iOS 16 or newer and macOS 14 or newer on Apple Silicon can request the Apple
Neural Engine:

```dart
// Every TFLite op must be accepted by the Core ML accelerator.
final strict = CompiledModel.fromFile(
  'model.tflite',
  accelerators: {Accelerator.npu},
);

// Core ML gets first choice; XNNPACK handles the remaining operations.
final mixed = CompiledModel.fromFile(
  'model.tflite',
  accelerators: {Accelerator.npu, Accelerator.cpu},
);
```

The backend uses `MLComputeUnitsCPUAndNeuralEngine`, which excludes the GPU.
Apple added it in iOS 16 and macOS 13, and the macOS LiteRT runtime itself
needs macOS 14. On iOS 15, strict `{npu}` throws an `UnsupportedError` and
`{npu, cpu}` drops the NPU and runs on CPU (check `accelerators` on the
result). Apple does not expose a Neural-Engine-only compute-unit mode, so Core ML may
still place unsupported layers on the CPU internally. Strict `{npu}` means the
whole TFLite graph was accepted by the Core ML delegate; it cannot promise that
every Core ML layer ran on the ANE.

The mixed mode registers Core ML before XNNPACK. It also rejects compilation if
Core ML claims zero nodes, instead of silently returning a CPU-only model.
`{npu, gpu}` is not supported on Apple platforms in this implementation because
LiteRT delegate ordering would make the selected backend ambiguous.

Always validate a production model with
[`verifyCompiledModel`](#verifying-a-compiledmodel): ANE arithmetic
can change outputs, and some model architectures exceed the default 1%
tolerance even though Core ML successfully delegates nodes.
`isFullyAccelerated` is not an NPU-engagement detector in mixed mode because
XNNPACK can delegate the remainder. The tested model matrix, known incompatible
models, build details, and exact semantics are in
[macOS CompiledModel NPU](doc/macos_compiled_model_npu.md) and
[iOS CompiledModel NPU](doc/ios_compiled_model_npu.md). The iOS simulator
validates integration only, because it has no Neural Engine; the iOS figures in
[NPU support status](#npu-support-status) come from a physical iPhone 15 Pro.

### CompiledModel NPU on Android

> **This is not a drop-in feature.** Unlike Apple, where the Neural Engine
> works with no setup, Android NPU requires *you* to supply the vendor runtime.
> Qualcomm's public QAIRT archive is a ~3.0 GB one-time download on your build
> machine. Seven of its libraries, plus LiteRT's two Qualcomm libraries from
> Google Maven, are staged and wired into Gradle by absolute path. What ships is
> far smaller: **about 117 MB per SoC generation**, or ~350 MB if you bundle
> v73, v75, and v79 together. A fused APK covers **one
> generation only**, so broad distribution wants Play Feature Delivery, which
> sends a device just the module matching its chip. Budget real integration
> time, and expect this to suit apps shipping to known hardware more than
> general consumer releases.
>
> The capability is worth it where it fits: Qualcomm HTP placed 21 of 29
> published models entirely on the NPU, against 1 of 29 for Apple's Core ML.

Android NPU support uses LiteRT's official compiler-plugin and dispatch
architecture. The app supplies the runtime module matching its device; when
`Accelerator.npu` is requested, `flutter_litert` creates a dedicated environment
with both `CompilerPluginLibraryDir` and `DispatchLibraryDir` pointed at
Android's extracted native-library directory. CPU/GPU-only builds do not scan
or load these libraries.

Requirements:

- Android API 31 or newer and `arm64-v8a`;
- a vendor/SoC supported by the selected LiteRT runtime;
- the Qualcomm runtime libraries matching the bundled LiteRT version (2.4.1):
  `libLiteRtCompilerPlugin_Qualcomm.so` and `libLiteRtDispatch_Qualcomm.so`
  from the `com.google.ai.edge.litert:litert-npu-runtime-qualcomm:2.4.1` AAR,
  plus the seven QAIRT 2.52.0.261104 libraries for the device's HTP
  generation;
- `packaging { jniLibs { useLegacyPackaging = true } }` in the app module,
  because LiteRT must scan real files rather than compressed APK entries.

The plugin manifest exposes the device-provided Qualcomm
`libcdsprpc.so` library to apps targeting Android 12+ as an optional
`uses-native-library`; consuming apps need no manifest change of their own.

For production, use conditional Play Feature Delivery modules, which deliver
only the runtime matching the device. The example app contains reference wiring
for SM8550/v73, SM8650/v75, and SM8750/v79, with the module scaffolding checked
in at
[`example/android/qualcomm_npu_feature_modules`](example/android/qualcomm_npu_feature_modules).
Copy that folder, fill each module's `src/main/jni/arm64-v8a` with the two
LiteRT Qualcomm libraries and that generation's seven QAIRT libraries, then
point `flutterLitert.qualcommNpuFeatureRoot` at the copy to build an Android App
Bundle with mutually targeted feature modules. Unsupported devices receive the
base module without Qualcomm binaries. The plugin intentionally does not bundle
every vendor runtime into ordinary APKs.

```properties
# example/android/gradle.properties (absolute path required)
flutterLitert.qualcommNpuFeatureRoot=/path/to/prepared/qualcomm_npu_feature_modules
```

For a local or Firebase Test Lab APK, a single prepared Qualcomm runtime can be
fused directly. Point the Gradle property at one filled `arm64-v8a` directory:

```properties
# android/gradle.properties (absolute path required)
flutterLitert.qualcommNpuRuntimeDir=/path/to/prepared/qualcomm_npu_feature_modules/qualcomm_runtime_v73/src/main/jni/arm64-v8a
```

The manual workflow
[`.github/workflows/android-npu-testlab.yml`](.github/workflows/android-npu-testlab.yml)
does this preparation step by step, with pinned SHA-256 digests, and is the
reference for which archive paths to extract.

HTP v73 targets the Galaxy S23's SM8550, v75 the Galaxy S24 Ultra's SM8650,
and v79 the Galaxy S25 Ultra's SM8750. Each directory must contain one
Qualcomm compiler plugin, one dispatch library, and all seven QAIRT JIT/runtime
libraries; the Gradle task rejects incomplete or multi-vendor sets before an
APK is built. The LiteRT and QAIRT versions move together: a runtime prepared
for flutter_litert 3.10.x (LiteRT 2.2.0, QAIRT 2.47.0.260601) must be rebuilt.

Use strict `{Accelerator.npu}` to prove that the complete graph can run on the
NPU. `{Accelerator.npu, Accelerator.cpu}` intentionally permits partial
placement and CPU fallback:

```dart
final strict = CompiledModel.fromBuffer(
  modelBytes,
  accelerators: {Accelerator.npu},
  precision: Precision.fp32,
);

final mixed = CompiledModel.fromBuffer(
  modelBytes,
  accelerators: {Accelerator.npu, Accelerator.cpu},
  precision: Precision.fp32,
);
```

On an Android device that received no NPU runtime, strict `{npu}` still throws
an actionable `UnsupportedError`. A mixed request drops only the unavailable
NPU and continues with its explicitly requested GPU/CPU fallback; the model's
`accelerators` reports that effective set.

JIT artifacts are cached in the app's temporary/cache directory. Always run
strict known-output and CPU-reference checks on each supported SoC/model
combination before enabling mixed placement in production. Setup details and
the physical-device validation matrix are tracked in
[Android CompiledModel NPU](doc/android_compiled_model_npu.md).

Physical Galaxy S23/v73, Galaxy S24 Ultra/v75, and Galaxy S25 Ultra/v79
validation fully dispatched the strict smoke model to HTP. Sweeps on all three
generations dispatched MobileFaceNet within the default correctness tolerance.
Selfie multiclass segmentation and heavy pose also dispatched completely, but
missed the conservative 1% CPU-reference tolerance and must not be enabled
without application-level accuracy validation. These results were recorded with
LiteRT 2.1.6 and QAIRT 2.47. On LiteRT 2.3.2 with QAIRT 2.50, the Galaxy S23
model matrix has so far been re-run; the guide lists what changed there,
including NPU cells that selfie segmentation no longer passes. The matrix has
not yet been re-run on LiteRT 2.4.1 with QAIRT 2.52.

### CompiledModel GPU on Android

Android builds bundle `libLiteRtClGlAccelerator.so` by default for `arm64-v8a` and `x86_64`. GPU compilation requires a compatible physical device and driver. `armeabi-v7a` continues to use `libLiteRt.so` on the CPU.

The plugin manifest declares the vendor libraries the accelerators may load (`libcdsprpc.so`, `libOpenCL.so` and variants, and `libvndksupport.so`) as optional `uses-native-library` entries, which Android 12+ requires for apps targeting SDK 31+. Apps need no manifest changes of their own.

Apps that do not use CompiledModel GPU acceleration can remove the accelerator from their Android builds:

```properties
# android/gradle.properties
flutterLitert.bundleGpuAccelerator=false
```

The accelerator adds about 3.3 MB on arm64 or 3.9 MB on x86_64 before APK compression. ABI-split APKs and Play-delivered app bundles normally deliver only the matching ABI. This property affects only the CompiledModel accelerator. The classic Interpreter shares the same `libLiteRt.so` and has no GPU delegate on Android, so it is unaffected.

### GPU kernel cache

By default every `CompiledModel` compiles its GPU kernels again on each load.
Pass a `GpuCompilationCache` to keep them on disk:

```dart
final cacheDir = await getApplicationCacheDirectory(); // path_provider
final model = CompiledModel.fromFileWithConfig(
  modelPath,
  config: CompiledModelConfig.gpuWithCpuFallback(
    gpuCache: GpuCompilationCache(
      directory: '${cacheDir.path}/litert_gpu',
      key: 'face_decoder_v3', // change it whenever the model changes
    ),
  ),
);
```

* Put the directory in the app's cache directory; it is created if missing.
  It must be an absolute path.
* The key must identify the exact model: include a model version or content
  hash, otherwise a changed model may reuse stale entries. LiteRT tells its
  entries apart by the key, the GPU options, the GPU backend and the tensor
  sizes, not by the weights, so a retrained model with the same shapes
  needs a new key.
* The key does not need to change with `precision`: LiteRT puts the
  precision in each entry's fingerprint, so fp16 and fp32 kernels are kept
  side by side under one key. The key only needs to change with the model.
* `directory` and `key` must not be empty or contain double quotes or line
  breaks, and `key` must not contain `/` or `\`: LiteRT names the cache file
  after the key, so a separator would point into a folder that does not
  exist. A bad setting, or a directory that cannot be created, throws
  (`ArgumentError` or `FileSystemException`) before compilation starts, so
  `auto` and `gpuWithCpuFallback` do not hide it behind the CPU fallback.
* Only the GPU attempt uses it; the CPU fallback is unaffected. It is
  ignored for CPU/NPU policies and on the web, and may be ignored by the
  Play services runtime if it does not forward GPU options.
* The first load still pays the full compile cost and writes
  `<key>_mldrift_program_cache.bin` in the directory. With
  `programCache: false` nothing is written or read; the directory is still
  created.
* The load-time saving was measured on Android. On macOS (Metal) the cache
  is written, reused in the same process and in a new one, and gives
  identical outputs, but a CI run showed no faster load, so do not count on
  a speedup on Apple platforms.

### GPU storage type and backend

Some GPU drivers compute some ops wrong in LiteRT's default GPU setup. Two
`CompiledModelConfig` settings change that setup:

```dart
final model = CompiledModel.fromFileWithConfig(
  modelPath,
  config: const CompiledModelConfig.gpu(
    gpuStorageType: GpuStorageType.buffer, // buffer_storage_type = 1
  ),
);
```

* `gpuStorageType: GpuStorageType.buffer` stores tensors in GPU buffers
  instead of the storage the GPU delegate picks for the device. LiteRT also
  defines a Texture2D value, but its GPU delegate treats it like the
  default, so the plugin does not offer it. The GPU accelerators this plugin
  bundles pass the setting on; its effect was checked on Android only.
* `gpuBackend` picks the GPU API of Android's GPU accelerator:
  `GpuBackend.openCl` (`backend = 1`) or `GpuBackend.openGl`
  (`backend = 3`, OpenGL ES). LiteRT's own comment on that value
  (`litert/c/litert_common.h`, tags v2.3.2 and v2.4.1) is
  `kLiteRtGpuBackendOpenGl = 3,  // Experimental, do not use.` By default
  the accelerator uses OpenCL, and OpenGL ES when the device has no OpenCL;
  with `openCl` a device without OpenCL fails instead.
* Of the accelerators this plugin bundles, only Android's reads
  `gpuBackend`: the bundled Metal (iOS, macOS) and WebGPU (Windows, Linux)
  accelerators have a single API and ignore it. So when the policy uses the
  GPU, a value other than `GpuBackend.auto` throws `UnsupportedError` on
  those platforms and on the web. A desktop app that supplies its own
  runtime (`FLUTTER_LITERT_BUNDLE_DESKTOP_RUNTIME` OFF) gets the same check.
* Neither setting is a safe global default. Measured with
  `CompiledModelConfig.gpu(precision: Precision.fp32, ...)` on a single 3x3
  stride-1 `CONV_2D` (16 to 8 channels) and on the full YOLO26n detector,
  10 runs each, as the largest deviation from the CPU output, in units of
  the output's range:

  | Device (Android 14, LiteRT 2.3.2) | `auto` | `buffer` | `openGl` |
  |---|---|---|---|
  | Galaxy S24 (Adreno 750) | 0.16–0.69 (wrong) | 1.4e-6 | 1.4e-6 |
  | Xperia 1 V (Adreno 740) | 2e-6 | 0.7–6.8 (wrong) | 1.4e-6 |

  These two phones are the only devices measured. The S24 case is
  [ml-drift#36](https://github.com/google-ai-edge/ml-drift/issues/36).
  Choose the setting per device and check the outputs on that device, for
  example with `verifyCompiledModel`:

  ```dart
  // Only for a device whose outputs were checked with this setting.
  final config = CompiledModelConfig.gpu(
    gpuBackend: deviceNeedsOpenGl ? GpuBackend.openGl : GpuBackend.auto,
  );
  ```

* With a `GpuCompilationCache`, LiteRT's
  `DelegateKernel::ComputeOptionsFingerprint()` includes both
  `use_buffer_storage_type` and the GPU backend name in each entry's
  fingerprint (checked in LiteRT 2.3.2, 2.4.1 and head source), matching the
  cache section above. On-device cache reuse across `gpuStorageType` or
  `gpuBackend` switches has not been measured yet, so use a distinct `key` if
  you want separate cache files until you verify reuse on your target device.
* On Android, `GpuBackend.openGl` uses its own isolate-wide LiteRT environment
  rather than sharing the default OpenCL environment, avoiding an upstream
  LiteRT delegate-environment type confusion when an isolate uses both
  `openGl` and `auto`/`openCl`.
* `auto`, the default for both, sends nothing: the GPU options are the same
  as without the settings. Like `gpuCache`, both are used only by the GPU
  attempt; CPU and NPU policies and the CPU fallback ignore them. On the
  web, LiteRT.js has neither, and when the policy uses the GPU a value
  other than `auto` throws `UnsupportedError`. The Play services runtime
  may not honour them if it does not forward GPU options.
* A setting that cannot apply throws before compilation starts, so `auto`
  and `gpuWithCpuFallback` do not hide it behind the CPU fallback.

### CompiledModel on the web

On the web, `CompiledModel` is backed by Google's LiteRT.js runtime: `Accelerator.cpu` maps to the WASM backend and `Accelerator.gpu` to WebGPU. Compilation and inference are Promise-based in the browser, so only the asynchronous API is available there. The async variants also work on native (where they wrap the synchronous path), so portable code should use them:

```dart
final model = await CompiledModel.fromBufferWithConfigAsync(
  modelBytes,
  config: const CompiledModelConfig.auto(),
);
final outputs = await model.runAsync(inputs);
model.close();
```

`CompiledModel.fromBufferWithGpuFallbackAsync(modelBytes)` remains the async
counterpart of `fromBufferWithGpuFallback` and likewise works on every
platform.

Web specifics:

- The synchronous factories (`fromFile`, `fromFileWithConfig`, `fromBuffer`,
  `fromBufferWithConfig`, `fromBufferWithGpuFallback`) and `run` throw
  `UnsupportedError` on the web; use the async variants.
- LiteRT.js selects one named backend rather than accepting a native
  accelerator mask. On web, `gpuWithCpuFallback` and an exact `{gpu, cpu}`
  request therefore mean "try WebGPU, then reconstruct on WASM" rather than a
  native mixed-accelerator construction.
- `model.accelerators` reports what LiteRT.js actually resolved: `{Accelerator.gpu}` for a fully accelerated WebGPU model, `{Accelerator.cpu}` for WASM, and `{Accelerator.gpu, Accelerator.cpu}` when the runtime reports a WebGPU model as only partially accelerated.
- When WebGPU cannot place the whole model, LiteRT.js (2.5.0 and later, including the bundled 2.6.0) returns a partially delegated WebGPU model on browsers with JSPI (such as current Chrome) and recompiles on WASM on browsers without it. Requests that allow a CPU fallback accept the WASM model; a strict `CompiledModelConfig.gpu()` or `{Accelerator.gpu}` request throws `StateError` instead of silently running on the CPU.
- `precision` is sent to LiteRT.js as `gpuOptions.precision` for WebGPU compiles; WASM has no precision option. On the web an unset `precision` sends nothing, so LiteRT.js picks fp16 when the GPU supports `shader-f16` and fp32 otherwise, as before 4.0.0. This differs from the native default of `Precision.fp32`: pass `precision: Precision.fp32` (or set it on the `CompiledModelConfig`) for the same precision on every platform. An explicit `Precision.fp16` on a GPU without fp16 support can fail the WebGPU compile; policies with a CPU fallback then build on WASM.
- The zero-copy `TensorBufferMode.hostMemory` path is native-only.
- The first `fromBufferAsync` call auto-loads the LiteRT.js runtime from jsDelivr, exactly like `LiteRtInterpreter`; call `configureLiteRtWebLoader(...)` first to self-host the module and WASM files or to disable auto-loading.
- Inference-time WebGPU failures (device lost, GPU out of memory) throw `LiteRtRuntimeError`, the same typed error the web `LiteRtInterpreter` uses; dispose the model and rebuild it with `{Accelerator.cpu}` to recover.

### Zero-copy hot path

`CompiledModel.run` takes a `List<Float32List>` (one entry per input tensor) and returns a fresh `List<Float32List>` (one per output tensor). For a hot path that avoids those per-call allocations, build the model with `tensorBufferMode: TensorBufferMode.hostMemory` and use `writeInput`, `dispatch`, and `readOutput`, which read and write the native tensor buffers in place.

```dart
final model = CompiledModel.fromFile(
  'model.tflite',
  accelerators: {Accelerator.gpu, Accelerator.cpu},
  tensorBufferMode: TensorBufferMode.hostMemory, // required for the zero-copy path
);

// `input` and `output` are Float32List views over the native tensor buffers.
model.writeInput(0, (input) => input.setAll(0, inputData));
model.dispatch();
model.readOutput(0, (output) {
  // read or process `output` in place, without an extra copy
});

model.close();
```

> The default is `TensorBufferMode.managed`. `writeInput`, `dispatch`, and `readOutput` throw a `StateError` unless the model is built with `TensorBufferMode.hostMemory`. The zero-copy path is native-only; it is not available on the web.

### Async inference

`run` and the zero-copy `dispatch` are synchronous: the native call runs on the calling isolate and blocks it until inference finishes. `CompiledModel` also exposes `runAsync` (and, for the zero-copy path, `dispatchAsync`), which return a `Future` and run that same native call on a lazily spawned, per-model helper isolate:

```dart
final outputs = await model.runAsync(inputs); // Future<List<Float32List>>
```

`runAsync` takes and returns the same `List<Float32List>` shape as `run`. It is not a faster way to run the model: it issues the identical native call, so inference latency is the same and each call adds one isolate message round trip. What it buys you is a free calling isolate. Because the blocking call executes on the helper isolate, the calling isolate's event loop keeps servicing timers, microtasks, and UI work while the model runs, so `runAsync` keeps the UI thread responsive without you managing your own isolate. Prefer `run` when blocking the caller is acceptable and the model is very fast, or when you are already calling from a background isolate you own (there, plain `run` avoids the extra hop). Concurrent calls against the same model are serialized in FIFO order because they share its native I/O buffers, so do not mutate `inputs` until the returned future completes. `dispatchAsync` is the zero-copy counterpart to `dispatch`, using the same `writeInput`, `dispatchAsync`, `readOutput` sequence.

> **Helper-isolate threading caveat.** The helper runs the model on a different thread than the one that compiled it. CPU and Apple Metal accelerators are safe. `runAsync` with thread-affine mobile GPU stacks (some Android OpenGL/OpenCL drivers) is unvalidated; prefer `run` there until it is.

### Coming from the Interpreter delegate API

On iOS and macOS you do not have to migrate at all: nothing in the `Interpreter` API is deprecated, including the Metal and CoreML delegates. On Android, `CompiledModel` is the only GPU path since 4.0.0, because the Android Interpreter GPU delegate (`GpuDelegateV2`) was removed with the move to LiteRT 2.x. Migrate where `CompiledModel` measurably wins for your models, and verify it with `verifyCompiledModel` before trusting it (see [Verifying a CompiledModel](#verifying-a-compiledmodel)).

Before (Interpreter plus GPU delegate):

```dart
final options = InterpreterOptions();
options.addDelegate(GpuDelegate()); // Metal on iOS and macOS, or CoreMlDelegate()
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);

interpreter.run(input, output);
interpreter.close();
```

After (CompiledModel):

```dart
final model = CompiledModel.fromFileWithConfig('model.tflite');

final outputs = model.run(inputs); // List<Float32List> in, List<Float32List> out
model.close();
```

What changes:

| Interpreter API | CompiledModel API |
|-----------------|-------------------|
| `Interpreter.fromAsset` / `fromFile` / `fromBuffer` | `CompiledModel.fromFileWithConfig` / `fromBufferWithConfig` |
| `options.addDelegate(GpuDelegate())` (or CoreML) | `CompiledModelConfig.auto()` or an explicit policy |
| `GpuDelegateOptions(allowPrecisionLoss: true)` | `precision: Precision.fp16` (or `Precision.fp32`) |
| `interpreter.run(input, output)` with nested lists | `model.run(inputs)` returning `List<Float32List>` |
| `interpreter.close()` | `model.close()` |

## Interpreter (classic API)

The classic `Interpreter` runs on the TensorFlow Lite / LiteRT runtime and is source-compatible with `tflite_flutter`. It is fully supported and is the right choice for web, on-device training, custom ops, named signatures, and quantized or integer I/O.

```dart
import 'package:flutter_litert/flutter_litert.dart';

final interpreter = await Interpreter.fromAsset('model.tflite');

// Prepare input and output buffers
var input = [/* your input data */];
var output = List.filled(outputSize, 0.0).reshape([1, outputSize]);

interpreter.run(input, output);
```

For inference off the main thread (native platforms):

```dart
final interpreter = await Interpreter.fromAsset('model.tflite');
final isolateInterpreter = await IsolateInterpreter.create(address: interpreter.address);

await isolateInterpreter.run(input, output);
```

To check which TFLite runtime version is loaded:

```dart
print('TFLite version: ${Interpreter.version}'); // e.g. "2.22.0"
```

### Delegates

> **Nothing here is deprecated.** The Metal and CoreML delegates stay first-class, because `CompiledModel` cannot yet
> replace them everywhere: it returns `kLiteRtStatusOk` while leaving the output buffer unwritten for models whose output
> tensor ends up dynamic, which includes heatmap models with a deconvolution head.
>
> **The Android GPU delegate (`GpuDelegateV2`) was removed in 4.0.0.** 3.7.0 said no removal was scheduled. That changed
> when the Android `Interpreter` moved to LiteRT 2.x, which has no Interpreter GPU delegate. On Android, use
> [`CompiledModel`](#compiledmodel-litert-next) with `Accelerator.gpu` for the GPU. `PerformanceConfig.gpu()` still works
> there, on XNNPACK with a one-time warning.
>
> Prefer [`PerformanceConfig`](#performanceconfig) over constructing delegates directly, and gate any `CompiledModel`
> adoption behind `verifyCompiledModel`.

Delegates accelerate inference by offloading computation to specialized hardware (GPU, Neural Engine, etc.). All delegates are passed to the interpreter via `InterpreterOptions.addDelegate()`:

```dart
final options = InterpreterOptions();
options.addDelegate(XNNPackDelegate());
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

#### Delegate availability

| Delegate | Platform | Hardware | Class |
|----------|----------|----------|-------|
| XNNPACK | Android, iOS, macOS, Windows, Linux | CPU (optimized SIMD) | `XNNPackDelegate` |
| Metal | iOS, macOS (arm64 only on macOS) | GPU (Metal) | `GpuDelegate` |
| CoreML | iOS, macOS (arm64 only on macOS) | Neural Engine / GPU / CPU | `CoreMlDelegate` |
| Flex (deprecated, removed in 5.0.0) | iOS, macOS, Windows, Linux | CPU (TensorFlow ops) | `FlexDelegate` |

Android has no Interpreter GPU delegate and no Flex delegate since 4.0.0, because LiteRT 2.x provides neither. For the GPU on Android, use [`CompiledModel`](#compiledmodel-litert-next) with `Accelerator.gpu`.

`FlexDelegate` is deprecated since 4.1.2: Google no longer supports the Flex delegate for running legacy TensorFlow ops ([google-ai-edge/LiteRT#6458](https://github.com/google-ai-edge/LiteRT/issues/6458)). Convert the model to builtin LiteRT ops. It keeps working on iOS, macOS, Linux, and Windows in 4.x and will be removed in 5.0.0. See [FlexDelegate (deprecated)](#flexdelegate-for-complex-model-training).

#### XNNPACK (all native platforms)

XNNPACK is a CPU delegate that uses SIMD instructions for faster inference. It works on every native platform and is a good default accelerator. It is not deprecated.

```dart
final options = InterpreterOptions();
options.addDelegate(XNNPackDelegate(
  options: XNNPackDelegateOptions(numThreads: 4),
));
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

XNNPACK options:

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `numThreads` | `int` | `1` | Number of threads for parallel computation |
| `flags` | `int` | `0` | Bitmask of XNNPACK flags (QS8, QU8, FORCE_FP16). A value of `0` enables QS8 and QU8 quantization by default. |
| `weightCacheFilePath` | `String?` | `null` | Path to cache packed weights on disk for faster subsequent loads |

Weight caching example:

```dart
final cacheDir = await getApplicationSupportDirectory();
final options = InterpreterOptions();
options.addDelegate(XNNPackDelegate(
  options: XNNPackDelegateOptions(
    numThreads: 4,
    weightCacheFilePath: '${cacheDir.path}/xnnpack_cache.bin',
  ),
));
```

<details>
<summary><strong>Metal delegate (iOS and macOS)</strong></summary>

> Prefer [`PerformanceConfig`](#performanceconfig) unless you need this level of control. [`CompiledModel`](#compiledmodel-litert-next) with `accelerators: {Accelerator.gpu, Accelerator.cpu}` is an alternative, but verify it with `verifyCompiledModel` first.

The Metal delegate uses Apple's Metal API for GPU-accelerated inference on iOS and macOS. The native library is bundled automatically on both platforms.

```dart
final options = InterpreterOptions();
options.addDelegate(GpuDelegate());
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

> **macOS note:** The Metal delegate requires Apple Silicon (arm64). Benchmarks show **~3.4x faster** inference than XNNPACK on M-series chips (MobileNet V1: 2.7ms Metal vs 9.1ms XNNPACK 4-thread on M1).

Metal delegate options:

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `allowPrecisionLoss` | `bool` | `false` | Allow FP16 for performance |
| `waitType` | `int` | `Passive` | `TFLGpuDelegateWaitType` value (Passive, Active, DoNotWait, Aggressive) |
| `enableQuantization` | `bool` | `true` | Enable quantized model support |

</details>

<details>
<summary><strong>CoreML delegate (iOS and macOS)</strong></summary>

> Prefer [`PerformanceConfig`](#performanceconfig) unless you need this level of control. [`CompiledModel`](#compiledmodel-litert-next) with `accelerators: {Accelerator.npu, Accelerator.cpu}` is an alternative, but verify it with `verifyCompiledModel` first. Apple platforms cannot combine `Accelerator.npu` with `Accelerator.gpu`; that request throws.

The CoreML delegate uses Apple's CoreML framework, which can dispatch to the Neural Engine, GPU, or CPU depending on the model and device. The native library is bundled automatically on both platforms.

```dart
final options = InterpreterOptions();
// enabledDevices defaults to the Neural Engine, so the common case needs no options.
options.addDelegate(CoreMlDelegate());
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

> **macOS note:** The CoreML delegate requires Apple Silicon (arm64). On M-series chips, CoreML can dispatch to the Neural Engine for potentially faster inference than both XNNPACK and Metal on supported models.

CoreML delegate options:

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `enabledDevices` | `int` | `DevicesWithNeuralEngine` | Which devices to use (`AllDevices` or `DevicesWithNeuralEngine`) |
| `coremlVersion` | `int` | `0` | CoreML version to target (0 = latest available) |
| `maxDelegatedPartitions` | `int` | `0` | Max partitions (0 = unlimited) |
| `minNodesPerPartition` | `int` | `2` | Minimum nodes per delegated partition |

</details>

#### Platform recommendations

| Platform | Recommended delegate | Notes |
|----------|---------------------|-------|
| Android | `XNNPackDelegate` | Safe default, and the only Interpreter accelerator on Android since 4.0.0. For the GPU, use `CompiledModel` with `Accelerator.gpu` and check it with `verifyCompiledModel`. |
| iOS | `GpuDelegate` (Metal) | Best general performance. Add `CoreMlDelegate` for Neural Engine models. |
| macOS | `GpuDelegate` (Apple Silicon) or `XNNPackDelegate` | Metal/CoreML delegate dylibs are arm64-only. Use XNNPACK on Intel Macs or use `PerformanceConfig.auto()`, which selects XNNPACK on macOS. |
| Windows | `XNNPackDelegate` | XNNPACK symbols are bundled in the DLL. |
| Linux | `XNNPackDelegate` | XNNPACK symbols are bundled in the shared library. |
| Web | None for tflite-js; `LiteRtInterpreter` for LiteRT.js | Native-style delegates are no-ops on web. Use `LiteRtInterpreter.fromBytes(..., accelerator: 'webgpu')` for the WebGPU path. |

### On-device training

`flutter_litert` supports [on-device training](https://ai.google.dev/edge/litert/examples/on_device_training/overview) on native platforms via `SignatureRunner`, which lets you call named entry points (signatures) in a TFLite model. On-device training adjusts an existing model's weights using new data. The `.tflite` model architecture is fixed at export time and is never modified on-device.

Two persistence approaches are supported:

1. **Lightweight (`get_weights`/`set_weights`)**: Weights are extracted via builtin ops and serialized in Dart. Works with the standard bundled native runtime, no Flex delegate or extra downloads required. This is the recommended approach.
2. **Checkpoint-based (`save`/`restore`), deprecated**: Uses `tf.raw_ops.SaveV2`/`RestoreV2` with `SELECT_TF_OPS` to write TensorFlow checkpoint files directly from the model. Requires the [Flex delegate](#flexdelegate-for-complex-model-training), which is deprecated since 4.1.2 and will be removed in 5.0.0, and it is not available on Android since 4.0.0. Use `get_weights`/`set_weights` for new models.

#### Lightweight persistence (get_weights/set_weights)

A training-capable model using this approach exposes four signatures: `train`, `infer`, `get_weights`, and `set_weights`.

##### Preparing a training model (Python)

Export a TensorFlow model with named signatures:

```python
class MyModel(tf.Module):
    def __init__(self):
        self.w = tf.Variable([[0.0]], dtype=tf.float32)
        self.b = tf.Variable([0.0], dtype=tf.float32)

    @tf.function(input_signature=[
        tf.TensorSpec([1, 1], tf.float32),
        tf.TensorSpec([1, 1], tf.float32),
    ])
    def train(self, x, y):
        with tf.GradientTape() as tape:
            pred = tf.matmul(x, self.w) + self.b
            loss = tf.reduce_mean(tf.square(pred - y))
        grads = tape.gradient(loss, [self.w, self.b])
        self.w.assign_sub(0.01 * grads[0])
        self.b.assign_sub(0.01 * grads[1])
        return {'loss': loss}

    @tf.function(input_signature=[tf.TensorSpec([1, 1], tf.float32)])
    def infer(self, x):
        return {'output': tf.matmul(x, self.w) + self.b}

    @tf.function(input_signature=[])
    def get_weights(self):
        return {'w': self.w.read_value(), 'b': self.b.read_value()}

    @tf.function(input_signature=[
        tf.TensorSpec([1, 1], tf.float32),
        tf.TensorSpec([1], tf.float32),
    ])
    def set_weights(self, w, b):
        self.w.assign(w)
        self.b.assign(b)
        return {'w': self.w.read_value(), 'b': self.b.read_value()}
```

Convert with `TFLITE_BUILTINS` only, no Flex delegate or `SELECT_TF_OPS` needed:

```python
converter = tf.lite.TFLiteConverter.from_saved_model(saved_model_dir)
converter.target_spec.supported_ops = [tf.lite.OpsSet.TFLITE_BUILTINS]
converter.experimental_enable_resource_variables = True
tflite_model = converter.convert()
```

> **Important:** `set_weights` must return the assigned values (via `read_value()`) so the TFLite converter doesn't dead-code-eliminate the `AssignVariable` ops.

See `scripts/generate_training_model.py` for a complete working example.

##### Training loop (Dart)

```dart
final interpreter = await Interpreter.fromAsset('training_model.tflite');

// Train
final trainRunner = interpreter.getSignatureRunner('train');
final loss = Float32List(1);
for (int i = 0; i < 100; i++) {
  trainRunner.run({'x': [[inputValue]], 'y': [[targetValue]]}, {'loss': loss});
  print('Step $i, loss: ${loss[0]}');
}
trainRunner.close();

// Infer with trained weights
final inferRunner = interpreter.getSignatureRunner('infer');
final output = [[0.0]];
inferRunner.run({'x': [[inputValue]]}, {'output': output});
print('Prediction: ${output[0][0]}');
inferRunner.close();
```

##### Persisting trained weights across app sessions

The `.tflite` model file is read-only, so trained weights live in memory and are lost when the interpreter is closed. Use `get_weights` and `set_weights` to persist them:

```dart
// After training, save weights to disk
final getRunner = interpreter.getSignatureRunner('get_weights');
final w = [[0.0]];
final b = [0.0];
getRunner.run({}, {'w': w, 'b': b});
getRunner.close();

final file = File('${appDocDir.path}/weights.json');
await file.writeAsString(jsonEncode({'w': w, 'b': b}));
```

```dart
// On next app launch, restore weights
final saved = jsonDecode(await File('${appDocDir.path}/weights.json').readAsString());
final setRunner = interpreter.getSignatureRunner('set_weights');
setRunner.run({'w': saved['w'], 'b': saved['b']}, {});
setRunner.close();

// Model is now in the same trained state as before
```

This uses only TFLite builtin ops (`ReadVariable`, `AssignVariable`), no Flex delegate, no extra native libraries. It works with the standard bundled runtime on native platforms.

#### Inspecting variable tensors

You can inspect a model's trainable (variable) tensors at runtime, useful for debugging training or verifying weight restoration:

```dart
final interpreter = await Interpreter.fromAsset('training_model.tflite');
interpreter.allocateTensors();

final count = interpreter.getVariableTensorCount();
print('Model has $count trainable tensors');

for (var i = 0; i < count; i++) {
  final tensor = interpreter.getVariableTensor(i);
  print('  [$i] ${tensor.name}: ${tensor.shape} (${tensor.type})');
}
```

`resetVariableTensors()` sets every variable tensor to zero (an int8 tensor to its quantization zero point), the state `allocateTensors()` also leaves them in. It does not restore values from the `.tflite` file: LiteRT's reset only zeroes the memory. To get the model's values back, close the interpreter and create a new one from the model.

#### Checkpoint-based persistence (save/restore)

> **Deprecated.** This approach needs the Flex delegate, which Google no longer supports ([google-ai-edge/LiteRT#6458](https://github.com/google-ai-edge/LiteRT/issues/6458)). `FlexDelegate` is deprecated since 4.1.2 and will be removed in 5.0.0. For new models, export builtin-op `get_weights`/`set_weights` signatures and use [lightweight persistence](#lightweight-persistence-get_weightsset_weights) (for example with `ModelCheckpoint`) instead.

This approach uses `tf.raw_ops.SaveV2` and `tf.raw_ops.RestoreV2` with `SELECT_TF_OPS`. It writes TensorFlow checkpoint files (`.index` + `.data-00000-of-00001`) directly from the model. It requires the Flex delegate, which runs on iOS, macOS, Linux, and Windows in 4.x but not on Android since 4.0.0.

##### Preparing a save/restore model (Python)

Export a model with `save` and `restore` signatures that take a checkpoint path string:

```python
class MyModel(tf.Module):
    def __init__(self):
        self.w = tf.Variable([[0.0]], dtype=tf.float32, name='weight')
        self.b = tf.Variable([0.0], dtype=tf.float32, name='bias')

    @tf.function(input_signature=[
        tf.TensorSpec([1, 1], tf.float32),
        tf.TensorSpec([1, 1], tf.float32),
    ])
    def train(self, x, y):
        with tf.GradientTape() as tape:
            pred = tf.matmul(x, self.w) + self.b
            loss = tf.reduce_mean(tf.square(pred - y))
        grads = tape.gradient(loss, [self.w, self.b])
        self.w.assign_sub(0.01 * grads[0])
        self.b.assign_sub(0.01 * grads[1])
        return {'loss': loss}

    @tf.function(input_signature=[tf.TensorSpec([1, 1], tf.float32)])
    def infer(self, x):
        return {'output': tf.matmul(x, self.w) + self.b}

    @tf.function(input_signature=[
        tf.TensorSpec(shape=[1], dtype=tf.string, name='checkpoint_path'),
    ])
    def save(self, checkpoint_path):
        save_op = tf.raw_ops.SaveV2(
            prefix=checkpoint_path[0],
            tensor_names=tf.constant(['weight', 'bias']),
            shape_and_slices=tf.constant(['', '']),
            tensors=[self.w.read_value(), self.b.read_value()],
        )
        with tf.control_dependencies([save_op]):
            return {'status': tf.identity(tf.constant(0, dtype=tf.int32))}

    @tf.function(input_signature=[
        tf.TensorSpec(shape=[1], dtype=tf.string, name='checkpoint_path'),
    ])
    def restore(self, checkpoint_path):
        restored = tf.raw_ops.RestoreV2(
            prefix=checkpoint_path[0],
            tensor_names=tf.constant(['weight', 'bias']),
            shape_and_slices=tf.constant(['', '']),
            dtypes=[tf.float32, tf.float32],
        )
        self.w.assign(tf.reshape(restored[0], [1, 1]))
        self.b.assign(tf.reshape(restored[1], [1]))
        return {'status': tf.constant(0, dtype=tf.int32)}
```

Convert with `SELECT_TF_OPS` enabled:

```python
converter = tf.lite.TFLiteConverter.from_saved_model(saved_model_dir)
converter.target_spec.supported_ops = [
    tf.lite.OpsSet.TFLITE_BUILTINS,
    tf.lite.OpsSet.SELECT_TF_OPS,
]
converter.experimental_enable_resource_variables = True
tflite_model = converter.convert()
```

> **Important:** `save` must use a control dependency and return a value (e.g. `status`) so the TFLite converter does not dead-code-eliminate the checkpoint write op.

See `scripts/generate_training_model_flex.py` for a complete working example.

##### Save/restore in Dart

```dart
// Requires flutter_litert_flex in pubspec.yaml (iOS, macOS, Windows, Linux).
// FlexDelegate is deprecated and will be removed in 5.0.0.
final flex = await FlexDelegate.create();
final options = InterpreterOptions();
options.addDelegate(flex);
final interpreter = Interpreter.fromFile(model, options: options);
final loss = Float32List(1);
final status = [0];

// Train
final train = interpreter.getSignatureRunner('train');
for (int i = 0; i < 100; i++) {
  train.run({'x': [[value]], 'y': [[target]]}, {'loss': loss});
}
train.close();

// Save checkpoint to disk
final save = interpreter.getSignatureRunner('save');
save.run({'checkpoint_path': ['${appDocDir.path}/model.ckpt']}, {'status': status});
save.close();
```

```dart
// On next app launch, restore from checkpoint
final flex = await FlexDelegate.create();
final options = InterpreterOptions();
options.addDelegate(flex);
final interpreter = Interpreter.fromFile(model, options: options);
final status = [0];

final restore = interpreter.getSignatureRunner('restore');
restore.run({'checkpoint_path': ['${appDocDir.path}/model.ckpt']}, {'status': status});
restore.close();

// Model weights are now restored, ready for inference or continued training
```

##### Choosing a persistence approach

| | Lightweight (`get_weights`/`set_weights`) | Checkpoint (`save`/`restore`) |
|---|---|---|
| **Extra download** | None | Flex delegate (platform-dependent size) |
| **Platforms** | All native platforms | iOS, macOS, Linux, Windows (not Android) |
| **File format** | JSON, `.flwt`, or any Dart serialization | TF checkpoint (`.index` + `.data`) |
| **Ops required** | `TFLITE_BUILTINS` only | `SELECT_TF_OPS` |
| **Status** | Recommended | Deprecated, removed in 5.0.0 |
| **Best for** | New models, size-constrained apps | Existing `SaveV2`/`RestoreV2` models until they are converted |
| **Model prep** | `get_weights`/`set_weights` signatures | `save`/`restore` signatures with `tf.raw_ops.SaveV2`/`RestoreV2` |

#### FlexDelegate for complex model training

> **Deprecated since 4.1.2, removed in 5.0.0.** Google no longer supports the Flex delegate for running legacy TensorFlow ops ([google-ai-edge/LiteRT#6458](https://github.com/google-ai-edge/LiteRT/issues/6458)) and no longer updates its tooling ([google-ai-edge/LiteRT#3273](https://github.com/google-ai-edge/LiteRT/issues/3273)). Google's guidance is to convert the model to standard LiteRT ops. `FlexDelegate` still works in 4.x on the platforms below, and using it now shows a deprecation warning. Plan the migration before 5.0.0.

The weight persistence approach above works with models whose training graph uses only TFLite builtins. Training models with layers like `Conv2D` or `BatchNormalization` can generate gradient ops (e.g., `Conv2DBackpropFilter`) that need `SELECT_TF_OPS`. Those models run only with the **Flex delegate**, a separate native package whose library size depends on the platform, supported on iOS, macOS, Linux, and Windows.

> **Not on Android since 4.0.0.** LiteRT 2.x has no flex delegate (Select TF ops) for Android. There, `FlexDelegate.isAvailable` is false, `FlexDelegate()` and `FlexDelegate.create()` throw an `UnsupportedError`, and an Android build that includes `flutter_litert_flex` fails with a message saying so. For Android, reconvert the model to LiteRT built-in ops, or stay on `flutter_litert` 3.10.x with `flutter_litert_flex` 1.3.0.

Add [`flutter_litert_flex`](https://pub.dev/packages/flutter_litert_flex) to your `pubspec.yaml`:

```yaml
dependencies:
  flutter_litert: ^4.6.0
  flutter_litert_flex: ^2.1.0
```

Use the matching versions:

| flutter_litert | flutter_litert_flex | Flex platforms |
| --- | --- | --- |
| 4.1.0 or newer | 2.1.0 | iOS 15+, macOS, Linux (x86_64), Windows |
| 4.0.x | 2.0.0 | iOS 15+, macOS, Linux, Windows |
| 3.10.x | 1.3.0 | Android, iOS, macOS, Linux, Windows |

That's it. The native library is downloaded or linked automatically on the first build for supported native platforms. Then create the delegate with the async constructor, which works on every supported platform:

```dart
final flex = await FlexDelegate.create();
final options = InterpreterOptions();
options.addDelegate(flex);
final interpreter = Interpreter.fromFile(model, options: options);
```

> **Note:** Dense-only models (linear regression, MLP classifiers) do not need the Flex delegate, their gradient ops decompose into TFLite builtins. The Flex delegate is only needed when training convolutional or batch-normalized layers.

### Custom ops

`flutter_litert` bundles MediaPipe's `Convolution2DTransposeBias` custom op out of the box on native platforms. To use it, call `addMediaPipeCustomOps()` on your interpreter options before creating the interpreter:

```dart
final options = InterpreterOptions();
options.addMediaPipeCustomOps();
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

This is required for models like MediaPipe Selfie Segmentation (the binary `selfie_segmenter.tflite` and `selfie_segmenter_landscape.tflite` variants). The [`face_detection_tflite`](https://pub.dev/packages/face_detection_tflite) package uses this for its selfie segmentation feature. The web runtimes do not expose a native custom-op registration API.

#### Adding your own custom ops

If your TFLite model uses a custom op that isn't already bundled, you need to provide three things: a C implementation, per-platform native builds, and Dart FFI registration. The bundled `Convolution2DTransposeBias` op (in `src/custom_ops/`) serves as a complete working example.

##### 1. Write the C implementation

Implement the four TFLite op callbacks and export a registration function:

```c
#include "tensorflow_lite/common.h"
#include "tensorflow_lite/c_api.h"

static void* MyOpInit(TfLiteContext* context, const char* buffer, size_t length) {
    // Parse custom_options, allocate state. Return a pointer to your state.
}

static void MyOpFree(TfLiteContext* context, void* buffer) {
    // Free state allocated in Init.
}

static TfLiteStatus MyOpPrepare(TfLiteContext* context, TfLiteNode* node) {
    // Validate input/output tensor shapes, types, and dimensions.
    // Do NOT call context->ResizeTensor for custom ops, validate
    // against the shapes the model graph already defines.
    return kTfLiteOk;
}

static TfLiteStatus MyOpEval(TfLiteContext* context, TfLiteNode* node) {
    // Run the actual computation.
    return kTfLiteOk;
}

static TfLiteRegistration g_registration = {
    MyOpInit,
    MyOpFree,
    MyOpPrepare,
    MyOpEval,
    NULL,                   // profiling_string
    kTfLiteBuiltinCustom,   // builtin_code
    "MyCustomOpName",       // custom_name (must match the op name in your .tflite model)
    1,                      // version
    NULL,                   // registration_external
};

// Export with visibility so the linker doesn't strip it and FFI can find it
__attribute__((used, visibility("default")))
TfLiteRegistration* MyPlugin_RegisterMyCustomOp(void) {
    return &g_registration;
}
```

##### 2. Build and bundle per platform

Each platform needs to compile your C code and make the resulting library available at runtime.

**Android**: Add a CMakeLists.txt that compiles your `.c` into a shared library, and point to it from your plugin's `android/build.gradle`:

```gradle
android {
    externalNativeBuild {
        cmake { path "../src/CMakeLists.txt" }
    }
}
```

**Linux / Windows**: In your plugin's `linux/CMakeLists.txt` or `windows/CMakeLists.txt`, add your source directory as a subdirectory and include the resulting library in `bundled_libraries`:

```cmake
add_subdirectory("../src" "${CMAKE_CURRENT_BINARY_DIR}/my_custom_ops")
set(my_plugin_bundled_libraries $<TARGET_FILE:my_custom_ops> PARENT_SCOPE)
```

**macOS**: Either pre-build a universal `.dylib` and ship it as a CocoaPods resource in your `.podspec`:

```ruby
s.resources = ['my_custom_ops.dylib']
```

Or compile from source using a script phase.

**iOS**: Static linking is required. Create a forwarder `.c` file in `ios/Classes/` that `#include`s your implementation:

```c
// ios/Classes/my_custom_ops.c
#include "../../src/my_custom_op.c"

// Force-load so the linker doesn't strip the symbol
__attribute__((used))
void MyPlugin_ForceLoadCustomOps(void) {
    (void)MyPlugin_RegisterMyCustomOp;
}
```

Then call the force-load function from your Swift/ObjC plugin registration to prevent dead code elimination.

##### 3. Register from Dart via FFI

Load the native library and register the op with the interpreter options:

```dart
import 'dart:ffi';
import 'dart:io';
import 'package:flutter_litert/flutter_litert.dart';

// Load the native library (platform-specific)
final DynamicLibrary customOpsLib = Platform.isIOS
    ? DynamicLibrary.process()  // iOS: statically linked
    : DynamicLibrary.open('libmy_custom_ops.so');  // Android/Linux/etc.

// Look up the registration function
final registerFn = customOpsLib.lookupFunction<
    Pointer<Void> Function(),
    Pointer<Void> Function()
>('MyPlugin_RegisterMyCustomOp');

final registration = registerFn();

// Register before creating the interpreter
final options = InterpreterOptions();
options.addCustomOp(
  name: 'MyCustomOpName',
  registration: registration,
  minVersion: 1,
  maxVersion: 1,
);
final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
```

#### Custom Ops Tips

- **The registration must remain valid.** `InterpreterOptions.addCustomOp(...)` keeps the op-name string alive until `InterpreterOptions.delete()`, but the returned registration pointer should point to static/native storage that remains valid for every interpreter created from those options.
- **iOS linker stripping.** Even if the C symbol is compiled in, the linker will strip it if nothing references it. You need a force-load function called from your plugin's Swift/ObjC registration code.
- **Windows CRT heap mismatch.** If your custom op DLL calls `malloc` but TFLite frees with its own `free` (from a different DLL), you get heap corruption. Resolve `TfLiteIntArrayCreate` from the TFLite DLL at runtime so allocations use TFLite's heap. See `src/custom_ops/transpose_conv_bias.c` for a working example.
- **Web is not supported.** The TFLite.js/WASM runtime does not have a custom op registration API.

## Inference utilities

`flutter_litert` includes common utilities for building detection and inference pipelines, so you don't have to rewrite boilerplate across projects.

### PerformanceConfig

Unified hardware acceleration configuration. Instead of manually wiring up delegates per platform, declare what you want:

```dart
import 'package:flutter_litert/flutter_litert.dart';

// Let InterpreterFactory apply its current auto-mode delegate mapping
final config = PerformanceConfig.auto(numThreads: 4);

// Or pick explicitly
final config = PerformanceConfig.gpu();
final config = PerformanceConfig.coreml();
final config = PerformanceConfig.xnnpack(numThreads: 2);
final config = PerformanceConfig.disabled; // no delegate
```

`PerformanceConfig.gpu()` uses Metal on iOS and macOS. On Android it uses XNNPACK since 4.0.0, and prints a one-time warning, because the Android Interpreter has no GPU delegate there; for the GPU on Android, use `CompiledModel` with `Accelerator.gpu`. Other platforms run it on CPU.

#### Auto mode platform selection

`PerformanceConfig.auto()` currently maps platforms this way:

| Platform | Delegate | Notes |
|----------|----------|-------|
| **iOS** | Metal GPU | Best performance on Apple devices |
| **Android** | XNNPACK | Reliable across all devices, no init overhead |
| **macOS** | XNNPACK | SIMD vectorization (NEON on ARM, AVX on x86) |
| **Windows** | XNNPACK | SIMD vectorization (AVX on x86) |
| **Linux** | XNNPACK | SIMD vectorization |

### InterpreterFactory

`InterpreterFactory` supports native platforms only (Android, iOS, macOS,
Windows, and Linux). Import `package:flutter_litert/native.dart` in native-only
code so the factory and its native interpreter types resolve consistently in
the analyzer and IDE. Use this import for the examples below:

```dart
import 'package:flutter_litert/native.dart';

final config = PerformanceConfig.auto(numThreads: 4);
final (options, delegate) = InterpreterFactory.create(config);

final interpreter = await Interpreter.fromAsset('model.tflite', options: options);
interpreter.allocateTensors();

// For models with MediaPipe custom ops (e.g. selfie segmentation):
final (mediaPipeOptions, mediaPipeDelegate) =
    InterpreterFactory.create(config, addMediaPipeCustomOps: true);
final mediaPipeInterpreter = await Interpreter.fromAsset('model.tflite', options: mediaPipeOptions);
mediaPipeInterpreter.allocateTensors();
```

`InterpreterFactory.create()` returns both the configured `InterpreterOptions` and the `Delegate` (if one was created). The delegate is needed if you want to manage its lifecycle or decide whether to use an `IsolateInterpreter`:

```dart
// Returns an isolate only when it helps: no active hardware delegate, and not on macOS.
final isolate = await InterpreterFactory.createIsolateIfNeeded(interpreter, delegate);
```

For acceleration selection in code shared by native and web apps, use
`CompiledModel.fromBufferWithConfigAsync` with
`const CompiledModelConfig.auto()` through
`package:flutter_litert/flutter_litert.dart`; see
[CompiledModel configuration](#compiledmodel-litert-next).
Its auto policy tries GPU first and retries on CPU if construction fails;
it differs from `PerformanceConfig.auto()`'s native delegate mapping.

### InterpreterPool

`InterpreterPool` also supports native platforms only and requires
`package:flutter_litert/native.dart`.

Round-robin pool of interpreters that serializes overlapping async calls per slot with a per-slot lock. Useful when you need to interleave inference work (e.g. processing video frames) without XNNPACK thread contention:

```dart
import 'package:flutter_litert/native.dart';

final pool = InterpreterPool(poolSize: 3);
await pool.initialize(
  (options, delegate) async {
    final interp = await Interpreter.fromAsset('model.tflite', options: options);
    interp.resizeInputTensor(0, [1, 224, 224, 3]);
    interp.allocateTensors();
    return interp;
  },
  performanceConfig: PerformanceConfig.auto(numThreads: 2),
);

// Each call gets exclusive access to one interpreter (round-robin)
final result = await pool.withInterpreter((interpreter, isolate) async {
  if (isolate != null) {
    await isolate.run(input, output);
  } else {
    interpreter.run(input, output);
  }
  return output;
});

await pool.dispose();
```

### SSD anchor generation

Generates anchor boxes for SSD-style detection models (MediaPipe face detection, palm detection, etc.):

```dart
import 'package:flutter_litert/flutter_litert.dart';

final anchors = generateAnchors(SSDAnchorOptions(
  numLayers: 4,
  minScale: 0.1484375,
  maxScale: 0.75,
  inputSizeHeight: 128,
  inputSizeWidth: 128,
  anchorOffsetX: 0.5,
  anchorOffsetY: 0.5,
  strides: [8, 16, 16, 16],
  aspectRatios: [1.0],
  reduceBoxesInLowestLayer: false,
  interpolatedScaleAspectRatio: 1.0,
  fixedAnchorSize: true,
));

// Each anchor is [xCenter, yCenter, width, height] in normalized coordinates
// Use these to decode raw detection model outputs into bounding boxes
```

### Letterbox coordinate mapping

Transforms bounding box coordinates from letterbox (padded/resized) space back to original image space:

```dart
import 'package:flutter_litert/flutter_litert.dart';

// After running detection on a letterboxed image:
final originalBox = scaleFromLetterbox(
  [x1, y1, x2, y2],  // box in letterbox space
  ratio,              // scale ratio from letterbox preprocessing
  dw,                 // horizontal padding
  dh,                 // vertical padding
);
```

## Live camera

Running a model on a live camera stream is the single most repeated piece of
work in an on-device vision app, and almost none of it is model-specific. Every
such app has to pack each frame into something a model can consume, keep the
work off the UI thread, drop frames it cannot keep up with, get the rotation
right on every device orientation and camera, and map results back onto a
preview that is almost certainly a different size and aspect ratio than the
frame. flutter_litert ships that entire scaffold.

The package deliberately does **not** depend on a camera plugin. You own the
`CameraController`; these helpers cover everything between the frame arriving
and the result being drawn.

### Choosing an image library: use OpenCV for live video

flutter_litert depends on no image library at all. Decoding, resizing, and
packing pixels into a tensor belong to the application, and the choice is
usually between native OpenCV bindings such as
[`opencv_dart`](https://pub.dev/packages/opencv_dart) and the pure-Dart
[`image`](https://pub.dev/packages/image) package.

For live video, use OpenCV. Both libraries running the identical pipeline the
example app uses per frame, decode JPEG then letterbox resize then pad then
normalise to `Float32List`, on a 1920x1080 frame into a 320x320 model input,
median of 20 iterations on an M4 Mac:

| Library | Per frame | Headroom left at 30 fps |
|---|---:|---:|
| `opencv_dart` (native) | **5.4 ms** | 27.9 ms for inference |
| `image` (pure Dart) | **82.5 ms** | none, already 2.5x over budget |

The 15x ratio matters less than the absolute number. A 30 fps stream gives you
33.3 ms per frame in total, so pure-Dart preprocessing exceeds the entire
budget before the model runs at all, capping a live pipeline near 12 fps with a
hypothetically free model. Native preprocessing leaves most of the budget for
inference.

Both figures scale with source pixels rather than model input size, because
decode and resize dominate. The same comparison on a smaller 640x427 frame
measured 1.9 ms against 24.4 ms.

`image` is the better choice when frame rate is not involved: a photo the user
picked, a single still, a batch job, or a server. 82 ms is invisible once, and
it avoids a large native dependency.

That dependency has a real cost worth knowing before you take it. OpenCV
bindings pull a substantial native build, and `opencv_dart` currently fails to
link for the iOS simulator (`ld: framework 'UIKit' not found` from its dartcv
backend), so any app depending on it cannot run simulator builds or
simulator-based CI. If you need both live camera performance and simulator
tests, keep the OpenCV dependency out of the target that hosts those tests.

Reproduce with
[`preprocessing_benchmark_test.dart`](example/integration_test/preprocessing_benchmark_test.dart):

```sh
cd example
flutter test integration_test/preprocessing_benchmark_test.dart -d macos
```

### The pipeline

```
CameraController.startImageStream
        │
        ▼
  FrameThrottle            drop frames while one is in flight
        │
        ▼
  rotationForFrame         sensor + device orientation -> upright rotation
        │
        ▼
  prepareCameraFrame       CameraImage -> backend-neutral CameraFrame
        │
        ▼
  ── isolate boundary ──   cameraFrameRpcFields / cameraFrameFromRpcMessage
        │
        ▼
  your model               IsolateInterpreter or CompiledModel
        │
        ▼
  detectionSize            post-rotation, post-downscale size for mapping
        │
        ▼
  CoverFitTransform        detector coords -> preview coords (+ mirroring)
```

### The helpers

| Helper | Purpose |
|---|---|
| `prepareCameraFrame(...)` | Packs planes into a backend-neutral `CameraFrame`. No copy for a single-plane BGRA/RGBA frame. |
| `prepareCameraFrameFromImage(obj)` | Same, accepting any `CameraImage`-shaped object (`width`, `height`, `planes`), so this package needs no `camera` dependency. |
| `CameraFrame.decodePlan()` | Backend-neutral decode instructions: colour conversion, rotation, stride padding (BGRA/RGBA), visible size, and operation order. |
| `rotationForFrame(...)` | Upright rotation from sensor orientation, device orientation, and lens direction. |
| `detectionSize(...)` | Post-rotation, post-downscale size. This is the coordinate space your results live in. |
| `FrameThrottle` | Single-slot gate; drops frames arriving while one is still processing. |
| `FpsCounter` | On-screen FPS without hand-rolling a timer. |
| `CoverFitTransform` | Maps detector coordinates onto a cover-fitted preview, with front-camera mirroring. |
| `barQuarterTurns(...)` | Quarter turns for rotating overlay chrome with the device. |
| `cameraFrameRpcFields` / `cameraFrameFromRpcMessage` | Serialize a `CameraFrame` across an isolate boundary. |
| `OneEuroFilter` | Landmark smoothing; removes jitter without the lag of a moving average. |

### Why throttling matters

A camera stream delivers frames faster than on-device inference can consume
them. Without a gate, every frame queues work: latency grows without bound and
the displayed result drifts further behind reality, while the frame rate looks
fine. Processing one frame at a time and dropping the rest is almost always
correct for a live preview.

`FrameThrottle` exists because the hand-rolled version has a specific failure
mode: a mutable `_busy` flag whose reset is not in a `finally` wedges the gate
closed forever the first time inference throws, and the preview silently stops
updating. The busy check and set happen synchronously before the first `await`,
so on Dart's single-threaded event loop there is no race between overlapping
stream callbacks.

```dart
final _throttle = FrameThrottle();

void _onFrame(CameraImage image) {
  _throttle.run(() async {
    // Frames arriving during this body are dropped, not queued.
  });
}
```

### Orientation

Getting an upright frame is the most device-specific part of the pipeline, and
`rotationForFrame` encapsulates the platform differences:

- **Android** uses the combined `(sensor ± deviceRotation) % 360` formula, where
  the sign depends on whether the camera is front- or back-facing.
- **iOS** assumes the camera plugin has already rotated the stream per
  `AVCaptureConnection.videoOrientation`, so a rotation is returned only when
  the device is in portrait and the frame arrived in landscape-sensor layout.
- **Desktop and web** return `null`; `camera_desktop` and the web backend deliver
  already-upright frames.

Pass `deviceOrientation` from `CameraController.value.deviceOrientation` on
mobile, falling back to a `MediaQuery`-derived value while the controller is
still initializing.

### Minimal integration

```dart
import 'package:camera/camera.dart';
import 'package:flutter_litert/flutter_litert.dart';

final _throttle = FrameThrottle();
final _fpsCounter = FpsCounter();

void _onCameraImage(CameraImage image) {
  _throttle.run(() async {
    final rotation = rotationForFrame(
      width: image.width,
      height: image.height,
      sensorOrientation: camera.sensorOrientation,
      isFrontCamera: camera.lensDirection == CameraLensDirection.front,
      deviceOrientation: controller.value.deviceOrientation,
    );

    // The coordinate space your results will be in.
    final size = detectionSize(
      width: image.width,
      height: image.height,
      rotation: rotation,
      maxDim: 640,
    );

    final frame = prepareCameraFrameFromImage(image, rotation: rotation);
    if (frame == null) return; // unrecognised plane layout

    final results = await runYourModel(frame);

    if (_fpsCounter.tick() && mounted) setState(() => _fps = _fpsCounter.fps);
    if (mounted) setState(() { _results = results; _imageSize = size; });
  });
}
```

`runYourModel` is the one piece left to you: feed the `CameraFrame` to an
`IsolateInterpreter` or a `CompiledModel` (see the runtime sections above) and
decode the output into whatever your overlay draws.

### Crossing the isolate boundary

Keeping inference off the UI thread means the frame has to reach an isolate.
`CameraFrame` is designed for that: `cameraFrameRpcFields` flattens it into a
message map plus a byte payload, and `cameraFrameFromRpcMessage` rebuilds it on
the other side.

```dart
// Sender (UI isolate)
final fields = cameraFrameRpcFields(frame, {'mode': mode.name, 'maxDim': 640});
sendPort.send(fields);

// Receiver (detection isolate)
final frame = cameraFrameFromRpcMessage(message, bytes);
final plan = frame.decodePlan();
// Map plan.conversion / plan.rotation to your image backend's constants
// (for example OpenCV COLOR_* and ROTATE_*) and decode here, off the UI thread.
```

This is the pattern the detector packages use: colour conversion and rotation
happen **inside** the detection isolate, so the UI thread never touches image
data.

A YUV frame of odd width or height is packed one column or row larger, with the
last column or row repeated, because YUV420 colour conversion needs even
dimensions. `plan.visibleWidth` and `plan.visibleHeight` keep the real size:
crop the converted image to it when it is larger (`plan.hasStridePadding` stays
`false` for YUV, as in 4.4.0, so existing decoders never crop a YUV source
buffer). For `packYuv420`, a reuse buffer (`into:`) must have the even-rounded
length `w * h * 3 ~/ 2`. No camera plugin is known to deliver an odd size in
practice: CoreVideo (iOS and macOS; checked on macOS) rounds the chroma size up,
Android 6 to 11 rounds it down (the last real chroma column and row are
repeated), and Android 12+ refuses `Image.getPlanes()` for odd-size `YUV_420_888`
images.

### Drawing the overlay

The preview is cover-fitted, so it is cropped rather than letterboxed, and the
front camera is mirrored. `CoverFitTransform` folds scale, offset, and mirroring
into one object so a painter never does the arithmetic by hand:

```dart
@override
void paint(Canvas canvas, Size size) {
  final t = CoverFitTransform.cover(
    sourceWidth: imageSize.width,   // from detectionSize(...)
    sourceHeight: imageSize.height,
    viewWidth: size.width,
    viewHeight: size.height,
    mirror: isFrontCamera,
  );
  for (final p in landmarks) {
    canvas.drawCircle(t.map(p.x, p.y), t.scaleLength(3), paint);
  }
}
```

Scale lengths with `t.scaleLength(...)` rather than a raw constant, otherwise
stroke widths and marker radii change size with the preview.

> **Common mistake:** mapping against the raw `CameraImage` dimensions instead of
> the value returned by `detectionSize(...)`. After rotation and downscale those
> are different, and the overlay drifts, most visibly in landscape.

### Desktop streaming

`package:camera` has no streaming implementation for Windows, macOS, or Linux.
Add [`camera_desktop`](https://pub.dev/packages/camera_desktop) or
`startImageStream` throws
`UnimplementedError: onStreamedFrameAvailable() is not implemented`.

```yaml
dependencies:
  camera: ^0.12.0
  camera_desktop: ^2.0.0   # Windows, macOS, Linux streaming
```

Linux and Windows frames arrive as a single 4-channel BGRA plane, and so do
macOS frames by default. On macOS, `camera_desktop` 2.1+ delivers 2-plane NV12
(`format.raw` 875704438, the `420v` pixel format) instead when the
`CameraController` asks for `ImageFormatGroup.yuv420`. On iOS,
`camera_avfoundation` delivers a single BGRA plane (`format.raw` 1111970369,
with no `bytesPerPixel`) by default and for `ImageFormatGroup.bgra8888`, and
2-plane NV12 for `ImageFormatGroup.yuv420` (the BGRA shape was read from
`camera_avfoundation` 0.11.1 and has not been run on a physical iPhone). Web
frames from `camera_web` 0.3.6+ arrive as a single 4-channel plane too.
`prepareCameraFrameFromImage` decodes all of these. It reads a single plane's
byte order from `CameraImage.format.raw`, so `camera_desktop` 2.x (`'BGRA'`),
`camera_desktop` 1.x (`'RGBA'` on Linux and Windows), `camera_avfoundation` on
iOS (`1111970369`) and `camera_web` 0.3.6+ (`'rgba8888'`) all decode correctly
without an `isBgra` argument. (If you call the lower-level `prepareCameraFrame`
yourself with an iOS BGRA frame, pass `pixelStride: 4`, since `bytesPerPixel`
is null.)

On Android, set `imageFormatGroup: ImageFormatGroup.yuv420` on the
`CameraController` to prevent a JPEG fallback (`ImageFormatGroup.nv21` delivers
a single packed plane and is not decoded by `prepareCameraFrameFromImage`).

### Working demos

Four published packages are built on this pipeline, and each ships an example
app with a complete live-camera screen: throttling, orientation handling, camera
switching, cover-fit overlays, and FPS reporting. They all use the same helper
set in the same order, so any one of them reads as a reference implementation.

| Package | Live camera entry point | Extra options |
|---|---|---|
| [`face_detection_tflite`](https://pub.dev/packages/face_detection_tflite) | `detectFacesFromCameraImage(...)` | `mode:` |
| [`pose_detection`](https://pub.dev/packages/pose_detection) | `detectFromCameraImage(...)` | |
| [`hand_detection`](https://pub.dev/packages/hand_detection) | `detectFromCameraImage(...)` | |
| [`object_detection`](https://pub.dev/packages/object_detection) | `detectFromCameraImage(...)` | `options:` |

Beyond the package-specific option, the signature is identical across all four:

```dart
Future<List<T>> detectFromCameraImage(
  Object cameraImage, {
  CameraFrameRotation? rotation,
  bool? isBgra,
  int? maxDim,
});
```

Each exposes two levels: a one-call `...FromCameraImage` that performs packing,
colour conversion, rotation, and downscale inside its detection isolate, and a
lower-level `...FromCameraFrame` that takes a `CameraFrame` you built yourself,
for when you want to control rotation or share one frame across detectors.

## Model loading types for packages

`package:flutter_litert/model_loading.dart` is for packages built on
flutter_litert whose models are too large to publish with their code. The
package keeps a manifest of its model files (name, size, SHA-256 and hosts),
and the apps that use it choose where the files come from:

| Mode | What the app does | At run time |
|---|---|---|
| A. Bundled, chosen for you (the default) | Runs `dart run <package>:download_models` before the build | The files are app assets. No network. |
| B. Bundled, chosen by you | Runs `download_models --models a,b` or `--all` | The same as A. |
| C. Downloaded | Nothing before the build | Each file is downloaded on first use, checked against its SHA-256 and cached. |
| D. Mixed | Bundles some files | Bundled files first; the others are downloaded, or refused when they are not in `allowedModels`. |
| Custom | Passes a function | The app's own storage, server or authentication. |

This is the model loading core (version 3.3, `modelLoadingCoreVersion`
`'3.3'`) that the detection packages (face_detection_tflite, pose_detection,
hand_detection, object_detection, animal_detection, cat_detection,
dog_detection) carried as a copy up to core v3.2. It contains no package
name, model list, host or URL: all of those live in each package's generated
manifest.

### The libraries

| Import | Contents | Runs |
|---|---|---|
| `package:flutter_litert/model_loading.dart` | `ModelProvider` (the `bundled`, `download`, `bundledThenDownload` and `custom` constructors), `ModelFetcher`, `ModelRangeFetcher`, `ModelFetchResponse`, `ModelNetworkException`, `ModelRedirectException`, `parseContentRangeStart`, `ModelSha256`, `sha256Hex`, and everything in `model_loading_manifest.dart` | In the app, on every platform including the web. Imports Flutter. |
| `package:flutter_litert/model_loading_manifest.dart` | `ModelManifest`, `ModelFile`, `ModelHost`, `ModelSource`, `ModelUsage`, `ModelOption`, `scanModelUsage`, `ModelException`, `ModelErrorReason`, `ModelAttempt`, `ModelDownloadProgress`, `modelLoadingCoreVersion` and `isModelLoadingCoreCompatible` | Anywhere: pure Dart, with no Flutter and no `dart:io` import. |
| `package:flutter_litert/model_loading_cli.dart` | `runModelCli`, `addPubspecAsset`, the exit codes `cliExitOk` (0), `cliExitFailure` (1) and `cliExitUsage` (64), the fetcher and SHA-256 types, and everything in `model_loading_manifest.dart` | Only under `dart run`: pure Dart with `dart:io`, no Flutter import, directly or transitively. |

None of them is exported by `package:flutter_litert/flutter_litert.dart`. An
app normally never imports them: it uses the models class of the package it
depends on.

### Building a package on it

A package needs four things, and the generator writes all of them:

1. a manifest (`lib/src/model_loading/<package>_model_manifest.dart`), pure
   Dart, so that both the app and the command can import it;
2. a models class and an exception type
   (`lib/src/model_loading/<package>_models.dart`);
3. a public export file (`lib/src/model_loading/<package>_model_loading.dart`),
   exported by every public library of the package, native and web;
4. the command, `bin/download_models.dart`.

#### Generating them

The generator (`core/gen_wrapper.py`) lives in
[`hugocornellier/model-loading-kit`](https://github.com/hugocornellier/model-loading-kit)
(or you can write the four files by hand, using the generated templates below
as a reference):

```sh
python3 core/gen_wrapper.py --package my_detection --prefix My --out . \
  --core flutter_litert
```

With `--core flutter_litert` the generated files import flutter_litert's
libraries, the models class asserts that the resolved flutter_litert has core
3.3 or a newer 3.x, and nothing is copied into
`lib/src/model_loading/core/`. The package's `test/model_loading/` keeps only
the three helpers its generated models test uses (`test_manifest.dart`,
`test_cache_directory_io.dart`, `test_cache_directory_web.dart`); the core's
own tests are flutter_litert's.

The inputs, one file each per package:

| Input | What it holds |
|---|---|
| `releases/<package>.json` | Every asset of the models release: `{"<file>": {"sha256", "size", "in_git", ...}}`. Only files matching `--include` (default `*.tflite`) become model files. |
| `hosts/<package>.json` | The hosts, in order: `{"release_tag", "hosts": [{"id": "github" or "huggingface", "label", "native": <base URL>, "web": <base URL>, "files": "*" or [names], "web_files": "*", "in_git" or [names]}]}`. A file gets only the hosts that carry it. |
| `descriptions/<package>.json` | One line per file: `{"<file>": "<what it is for>"}`. |
| `usage/<package>.json` | The usage map for `--auto` (see [The usage map](#the-usage-map)). |

Other flags: `--release-tag` (default `models-v1`), `--include <glob>`
(repeatable), `--usage <path>` (default `usage/<package>.json`) and
`--no-format`. The generator uses the Python standard library only and runs
`dart format` on what it writes.

#### The manifest

Generated; shown here so you know what it holds:

```dart
// lib/src/model_loading/my_detection_model_manifest.dart
import 'package:flutter_litert/model_loading_manifest.dart';

const _github = ModelHost(
  id: 'github',
  label: 'GitHub',
  base: 'https://github.com/me/my_detection/releases/download/models-v1',
);

const _githubWeb = ModelHost(
  id: 'github',
  label: 'GitHub',
  base: 'https://raw.githubusercontent.com/me/my_detection/models-v1/assets/models',
);

const ModelManifest myDetectionModelManifest = ModelManifest(
  package: 'my_detection',
  modelsClass: 'MyModels',
  bundledDirectory: 'assets/my_detection/models',
  files: [
    ModelFile(
      name: 'detector.tflite',
      sizeBytes: 1048576,
      sha256: '0000000000000000000000000000000000000000000000000000000000000000',
      description: 'Finds the objects.',
      package: 'my_detection',
      version: 'models-v1',
      nativeHosts: [_github],
      webHosts: [_githubWeb],
    ),
    ModelFile(
      name: 'detector_large.tflite',
      sizeBytes: 8388608,
      sha256: '1111111111111111111111111111111111111111111111111111111111111111',
      description: 'The more accurate detector.',
      package: 'my_detection',
      version: 'models-v1',
      nativeHosts: [_github],
      webHosts: [_githubWeb],
    ),
  ],
  usage: ModelUsage(
    triggers: ['MyDetector'],
    baseFiles: [],
    options: [
      ModelOption(
        parameter: 'model',
        enumType: 'MyModel',
        defaultValue: 'small',
        values: {
          'small': ['detector.tflite'],
          'large': ['detector_large.tflite'],
        },
      ),
    ],
    tokens: {
      'MyModel.small': ['detector.tflite'],
      'MyModel.large': ['detector_large.tflite'],
      'MyModel.values': ['detector.tflite', 'detector_large.tflite'],
    },
  ),
);
```

| `ModelFile` field | Meaning |
|---|---|
| `name`, `sizeBytes`, `sha256`, `description` | The file, its size in bytes, its lowercase hex SHA-256 and one line about it. |
| `package`, `version` | The package that owns the file and its release tag. They name the download cache folder: `<package>/<version>`. |
| `nativeHosts`, `webHosts` | The hosts that carry the file, in order, off and on the web. |
| `bundledDirectory` | The asset folder of a file owned by another package (see [Files shared between packages](#files-shared-between-packages)); null for the package's own files, which use `ModelManifest.bundledDirectory`. |

A `ModelHost` is an `id` (the kind of host, such as `github` or
`huggingface`), a `label` (shown in messages, such as `GitHub`) and a `base`
URL; the file is served at `<base>/<name>`.

#### The models class

Generated; this is what it contains, without its doc comments:

```dart
// lib/src/model_loading/my_detection_models.dart
import 'package:flutter/foundation.dart';
import 'package:flutter_litert/model_loading.dart';

import 'my_detection_model_manifest.dart';

const String _generatedForCore = '3.3';

bool _coreIsCompatible() => isModelLoadingCoreCompatible(major: 3, minor: 3);

const String _coreMismatch =
    'This package was generated for model loading core $_generatedForCore, '
    'but the resolved flutter_litert has core $modelLoadingCoreVersion. '
    'Upgrade flutter_litert.';

/// A model file of my_detection could not be loaded.
class MyModelException extends ModelException {
  const MyModelException({
    required super.reason,
    required super.file,
    required super.message,
    super.attempts,
  });

  @override
  String toString() => 'MyModelException: $message';
}

/// Where my_detection gets its model files.
class MyModels extends ModelProvider {
  MyModels.bundled({super.directory, super.bundle})
    : assert(_coreIsCompatible(), _coreMismatch),
      super.bundled(myDetectionModelManifest);

  MyModels.download({
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.attemptsPerHost,
    super.timeout,
    super.fetcher,
    super.headerTimeout,
    super.onCacheWriteFailed,
  }) : assert(_coreIsCompatible(), _coreMismatch),
       super.download(myDetectionModelManifest);

  MyModels.bundledThenDownload({
    super.directory,
    super.bundle,
    super.hosts,
    super.allowedModels,
    super.cacheDirectory,
    super.attemptsPerHost,
    super.timeout,
    super.fetcher,
    super.headerTimeout,
    super.onCacheWriteFailed,
  }) : assert(_coreIsCompatible(), _coreMismatch),
       super.bundledThenDownload(myDetectionModelManifest);

  MyModels.custom(Future<Uint8List> Function(String file) load)
    : assert(_coreIsCompatible(), _coreMismatch),
      super.custom(myDetectionModelManifest, load);

  /// Every model file, with its size, SHA-256 and hosts.
  static List<ModelFile> get files => myDetectionModelManifest.files;

  /// The hosts [MyModels.download] uses by default on this platform.
  static List<String> get defaultHosts =>
      myDetectionModelManifest.defaultHosts(web: kIsWeb);

  @override
  @protected
  MyModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  }) => MyModelException(
    reason: reason,
    file: file,
    attempts: attempts,
    message: message,
  );
}
```

The export file makes these names public, and nothing else:

```dart
// lib/src/model_loading/my_detection_model_loading.dart
export 'package:flutter_litert/model_loading.dart'
    show
        ModelAttempt,
        ModelDownloadProgress,
        ModelDownloadProgressCallback,
        ModelErrorReason,
        ModelException,
        ModelFetchResponse,
        ModelFetcher,
        ModelFile,
        ModelHost;
export 'my_detection_models.dart' show MyModelException, MyModels;
```

#### The command

`bin/download_models.dart`:

```dart
import 'dart:io';

import 'package:flutter_litert/model_loading_cli.dart';
import 'package:my_detection/src/model_loading/my_detection_model_manifest.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runModelCli(arguments, myDetectionModelManifest);
}
```

`runModelCli(arguments, manifest, {ModelFetcher? fetcher, StringSink? out,
StringSink? err, String? workingDirectory, Duration retryDelay})` returns the
exit code; the named parameters are for tests.

#### The detector

Every public API that loads models takes one parameter, `MyModels? models`.
Inside, use `final provider = models ?? MyModels.bundled();` and
`await provider.load(name)` for exactly the files the configuration needs, on
first use. Add a static `modelFilesFor(...)` with the same configuration
arguments that returns that list, so apps can call `missing`, `download` and
`isAvailable` for a configuration:

```dart
class MyDetector {
  MyDetector({this.model = MyModel.small});

  final MyModel model;

  static List<String> modelFilesFor({MyModel model = MyModel.small}) => [
    model == MyModel.small ? 'detector.tflite' : 'detector_large.tflite',
  ];

  Future<void> initialize({MyModels? models}) async {
    final provider = models ?? MyModels.bundled();
    for (final file in modelFilesFor(model: model)) {
      final Uint8List bytes = await provider.load(file);
      // Interpreter.fromBuffer(bytes), ...
    }
  }
}
```

For a large model, `loadFile(name)` returns the path of the verified file in
the download cache instead of its bytes, so the detector can use
`Interpreter.fromFile` and never hold the file in memory. It needs a
download mode on a native platform; keep `load` for bundled files, custom
loaders and the web (see [loadFile and importFile](#loadfile-and-importfile)).

Providers and `rootBundle` do not cross isolates: load the bytes on the
calling isolate and send them (for example as `TransferableTypedData`).

Keep the usage map and `modelFilesFor` in agreement with a test: for every
combination of options, `scanModelUsage` of a one-line call must equal
`modelFilesFor` with the same options.

### The usage map

`dart run <package>:download_models` with no flags (or `--auto`) scans the
app's `lib/**/*.dart` for the uses the manifest's `ModelUsage` lists, and
bundles the files they need. The generator reads it from
`usage/<package>.json`:

```json
{
  "triggers": ["MyDetector"],
  "base_files": [],
  "options": [
    {"parameter": "enableExtra", "default": "false",
     "values": {"true": [], "false": []}},
    {"parameter": "model", "enum": "MyModel", "default": "small",
     "enabled_by": "enableExtra",
     "values": {"small": ["detector.tflite"], "large": ["detector_large.tflite"]}}
  ],
  "tokens": {
    "MyModel.small": ["detector.tflite"],
    "MyModel.large": ["detector_large.tflite"],
    "MyModel.values": ["detector.tflite", "detector_large.tflite"]
  },
  "include": {"other_package": ["shared.tflite"]}
}
```

| Key (`ModelUsage` / `ModelOption` field) | Meaning |
|---|---|
| `triggers` (`triggers`) | The class or function names that mean "the package is used". A match is the name as a whole word, with an optional `.named` part and an optional call. |
| `base_files` (`baseFiles`) | Files needed whenever a trigger is used. |
| `options` (`options`) | Named arguments of a trigger call that choose files. `parameter`, `enum` (`enumType`, absent for a bool), `default` (`defaultValue`) and `values` (the files of each value; a bool's keys are `true` and `false`). |
| `enabled_by` (`enabledBy`) | The name of another option that gates this one. Alone, it must name a bool option, and this option needs files only where that bool can be true. |
| `enabled_values` (`enabledValues`) | With `enabled_by` naming an enum option: the values of that option for which this option needs files, such as `"enabled_by": "mode", "enabled_values": ["full", "poseOnly"]`. |
| `tokens` (`tokens`) | Any other name anywhere in `lib/` that needs files, such as an enum value stored in a variable, or `Enum.values`. A token inside a trigger call's own option argument is not counted again. |
| `include` | The files of another package this package uses (see [Files shared between packages](#files-shared-between-packages)). |

How the scan decides:

- Comments and the text inside strings are removed first. There is no
  analyzer: it reads names, not types.
- For each call of a trigger, the call's top-level named arguments are read
  (nested parentheses, brackets and braces are handled). A missing argument
  takes its default. `true`, `false`, `Enum.value` and `.value` are
  constants and take that value's files. Anything else (a variable, a
  condition) takes the files of every value, and the reason says so.
- An option whose gate cannot be open in that call (its `enabled_by` bool can
  only be `false`, or its `enabled_by` enum can only take values outside
  `enabled_values`) is skipped.
- If a trigger is mentioned but never called, the defaults are used once.
- If no trigger appears at all, nothing is bundled and the command exits
  with code 1.
- The command prints one reason per decision, such as
  `lib/main.dart:12: MyDetector(...) -> detector_large.tflite` or
  `lib/main.dart:20: uses MyModel.values -> detector.tflite, detector_large.tflite`.

### What the package's apps get

Every mode is a constructor of the package's models class:

```dart
// A and B. Before the build: dart run my_detection:download_models
await detector.initialize(); // = models: MyModels.bundled()

// C. Downloaded on first use, or ahead of time with progress.
final models = MyModels.download();
final files = MyDetector.modelFilesFor(model: MyModel.large);
if ((await models.missing(files)).isNotEmpty) {
  await models.download(files, onProgress: (p) => print(p.fraction));
}
await detector.initialize(models: models);

// D. Bundled files first; only detector_large.tflite may be downloaded.
await detector.initialize(
  models: MyModels.bundledThenDownload(
    allowedModels: {'detector_large.tflite'},
  ),
);

// Custom. The bytes are used as returned: no SHA-256 check, no cache.
await detector.initialize(
  models: MyModels.custom((file) => myStorage.read(file)),
);
```

`bundled({String? directory, AssetBundle? bundle})` reads from `directory`
(default: each file's asset folder) through `bundle` (default `rootBundle`),
and never uses the network.

`download(...)` and `bundledThenDownload(...)` take these options, all
optional:

| Option | Default | What it does |
|---|---|---|
| `hosts` | `MyModels.defaultHosts` | The hosts to download from, in order. Replaces the defaults; spread `...MyModels.defaultHosts` after your own to keep them as fallbacks. |
| `allowedModels` | every file | The only files this provider may load from the download cache or download. Any other non-bundled file fails with `notAllowed` without touching the network (also when cached already), is reported as not available by `isAvailable` and listed by `missing`, and is refused by `download` and `importFile`. A name that is not a file of the package throws `ArgumentError` when the provider is created. |
| `cacheDirectory` | the app's data folder | Where downloads are stored, on native platforms. Ignored on the web. |
| `attemptsPerHost` | `3` | Attempts at each host before the next one. At least 1, or `ArgumentError`. |
| `timeout` | 30 seconds | The longest silence between two parts of a file; with the built-in native fetcher, also the longest wait for a connection. Positive, or `ArgumentError`. |
| `headerTimeout` | `timeout` | The longest wait for a host's response headers, counted from the start of the request (so connecting is part of it). Raise it for a fetcher that answers only once it has the whole file. Positive, or `ArgumentError`. |
| `fetcher` | `ModelFetcher.platform(timeout: timeout, headerTimeout: headerTimeout)` | Performs every HTTP GET. |
| `onCacheWriteFailed` | a line in the app's log | On the web: called with a file the browser refused to store (a full quota, or no Cache Storage on this page) and the error. The file still loads, from memory, for this page only. |
| `directory`, `bundle` | as in `bundled` | `bundledThenDownload` only. |

The methods, the same in every mode:

| Member | What it does |
|---|---|
| `load(file)` | The bytes of `file`. Concurrent loads of one file share one download. |
| `loadFile(file, {onProgress})` | The path of `file` in the download cache, downloaded first when it is not there. A call that joins a running download of the same file receives its progress from the bytes received so far. Download modes on native platforms only (see [loadFile and importFile](#loadfile-and-importfile)). |
| `importFile(file, path, {keepSource})` | Puts a copy the app downloaded itself into the cache, after checking its size and SHA-256 (fails with `notAllowed` if `file` is not in `allowedModels`). Returns its path in the cache. |
| `missing(files)` | The files that are not available (neither bundled nor, when allowed, cached). Never uses the network. Always empty for custom. |
| `download(files, {onProgress})` | Downloads and caches the missing files without loading them; a call joining a running download receives its progress from the bytes received so far. With `bundled`, a missing file fails with `notBundled`; a file not in `allowedModels` fails with `notAllowed`; both before anything is downloaded. |
| `isAvailable(file)` | Bundled, or (when in `allowedModels`) cached with the right SHA-256 (a bad cached copy is deleted). Always true for custom. |
| `remove(file)`, `clearCache()` | Delete one cached file (any file of the manifest), or the cached copies of the package's own files and partial downloads of them (except parts held by a running download). On Windows, when no `cacheDirectory:` was passed, `clearCache()` also deletes the package's own model files that earlier releases cached in roaming AppData (and empty folders they leave). `clearCache()` deletes nothing else: not another file in a `cacheDirectory:` folder, not the files of another package it uses (that package and the app may still need them). They do nothing for `bundled` and custom. |
| `sourcesFor(file)` | The URLs that would be tried for `file`, in order (none for `bundled` and custom). |
| `MyModels.files`, `MyModels.defaultHosts` | The manifest's files, and the default hosts on this platform. |

`onProgress` receives `ModelDownloadProgress`: `file`, `fileIndex` (from 0),
`fileCount` (the files being downloaded), `fileBytes` and `fileTotal` (this
file), `bytes` and `totalBytes` (all files) and `fraction` (`bytes /
totalBytes`, 0.0 to 1.0). An event comes when 0.5 % more of the file has
arrived or 100 ms have passed since the last one, not once per network chunk
(over 100,000 chunks for a 600 MB file over HTTPS). The last event of a successful download has a
`fraction` of 1.0; when nothing is missing there is one event with
`fileCount` 0. An error thrown by `onProgress` stops the download, keeps any
resumable part and propagates to the caller unchanged instead of being retried.

#### hosts and defaultHosts

`defaultHosts` is the list of the hosts of the package's own files, in
manifest order, for the current platform (`ModelManifest.defaultHosts(web:)`).
When `hosts` is given:

- A URL that is a host of any file in the manifest (native or web) stands
  for its kind (its `id`): for each file it means that file's own host of
  that kind on this platform, and a file that has no host of that kind skips
  it. So on the web a GitHub release URL becomes the file's
  `raw.githubusercontent.com` host, and a package's default hosts also reach
  another package's files through that package's hosts.
- Any other URL is a plain base: the file is fetched from
  `<base>/<file name>`, and its label in messages is the host name.
- Trailing slashes are trimmed, empty entries skipped and a URL is tried
  only once. `hosts: []` means nothing is downloaded: reason `notFound`.

Every file is checked against the SHA-256 in the manifest, whichever host
served it, so any mirror is safe.

#### Retries and resumed downloads

Each host gets `attemptsPerHost` attempts, with waits of 1 s and then 2 s,
for a network error, a timeout, HTTP 408, 429 or 5xx, a connection cut
before the end of the file, and a wrong SHA-256. Any other status moves to
the next host at once (404 counts as `notFound`, the others as
`httpError`), except a client error (400, 403, ..., other than 404, 408, 416
or 429) to a ranged request, which falls back once to a plain GET for the whole
file without using up an attempt; redirects that do not lead to the file
(`ModelRedirectException`) also move on at once as `httpError`. Bytes are
hashed while they stream, so there is no second pass over a large file.

When a connection is cut after part of a file arrived, and the fetcher is a
`ModelRangeFetcher` (the built-in one is), the next request asks for the rest
only (`Range: bytes=<received>-`), so the bytes already received are not
sent again. A resume that added bytes from that host does not use up an
attempt, up to 20 resumes per host (a failed try at a host that sent nothing
always counts). A host that ignores the range (it answers 200, or a 206
for another offset) is read again from the start.

On Android, iOS, macOS, Linux and Windows this also works across app
restarts. The download goes to `<file>.<first 16 hex digits of its
SHA-256>.part`, with a small `.part.json` record of the URL, size, SHA-256
and the host's validator (a strong `ETag`, else `Last-Modified`). When the
app is killed, crashes or loses the network, the next download of that file
tries the host the part came from first (then the others in order) and
continues where the part ends: it sends `Range: bytes=<length>-` with that
validator as `If-Range` (the built-in native fetcher, when the host sent a
strong `ETag` or `Last-Modified`), so a host whose file changed answers 200
and the download starts again from zero. A custom `ModelRangeFetcher` resumes
without `If-Range`: a file put together from two versions fails the SHA-256
check and is downloaded again from zero. Progress starts from the bytes already
on disk. The part is used only for the same URL, size and SHA-256, and only
with a `ModelRangeFetcher`; otherwise it is deleted and the download starts
from zero. A resumed file whose SHA-256 is wrong is downloaded again from zero;
the resumed try does not count as one of the host's attempts. While one
isolate or process holds a file's part (an exclusive lock on `<part>.lock` on
POSIX or on `<part>.json` on Windows, plus a `<part>.<pid>.<process
instance>.lock` claim file between isolates on POSIX), another one downloading
the same file at the same time writes to a part of its own.

#### loadFile and importFile

On Android, iOS, macOS, Linux and Windows, a download streams into a `.part`
file in the cache folder, next to the final file (`<file>.<first 16 hex digits
of its SHA-256>.part`, or `<file>.<pid>.<random>.part` when another download
holds that one), is hashed as it arrives, and is renamed into place once its
SHA-256 matches. The whole file is never in memory while it downloads,
whatever its size.

```dart
final models = MyModels.download();
final path = await models.loadFile(
  'detector_large.tflite',
  onProgress: (p) => print(p.fraction),
);
final interpreter = Interpreter.fromFile(File(path));
```

`loadFile` writes a `<file>.verified` stamp next to the verified file (its
SHA-256, size and modification time as they were when the file was hashed), so
a later call returns the path without hashing the file again while size and
modification time are unchanged (a same-size rewrite that restores the original
modification time is not detected). It throws `UnsupportedError` on the web, in
the `bundled` and custom modes, and for a file the app bundles (a bundled asset
has no path; use `load`).

`importFile(file, path, {bool keepSource = false})` is for an app that
downloads a file with its own tool, for example a system download manager
that keeps going in the background. The file at `path` is checked against the
manifest's size and SHA-256, then moved into the cache (copied when it is on
another volume, or when `keepSource` is true), and `load`, `loadFile` and
`isAvailable` find it without the network. A file with the wrong SHA-256 is
left where it is and fails with `checksumMismatch`. See
[background_downloader](#background_downloader-wi-fi-only-and-background-downloads).

#### fetcher

`ModelFetcher.platform({Duration timeout, Duration? headerTimeout})` is the
built-in fetcher. On native platforms it is a `dart:io` `HttpClient` per
GET, following up to 10 redirects (throwing `ModelRedirectException` on a loop
or beyond 10 hops): `headerTimeout` (default `timeout`) is the longest wait for
the response headers from the start of the request, `timeout` is also the
longest wait to connect (so connecting fails after the shorter of the two), and
a body that goes silent for longer than `timeout` fails with a
`TimeoutException`. On the web it is the browser's `fetch`, read as a stream so
progress updates during each file (`headerTimeout` covers connecting plus
headers; `timeout` covers silence while the reader waits for body data). Both
are `ModelRangeFetcher`s.

`dart:io` reads the proxy only from the `http_proxy`, `https_proxy` and
`no_proxy` environment variables, which apps on Android and iOS do not have.
So on mobile the built-in fetcher ignores the system proxy (a VPN app's
proxy, a company Wi-Fi's proxy) and connects directly, and it has no
"Wi-Fi only" setting. To use the system's HTTP stack, pass a fetcher (the
recipes below).

Pass a subclass to use your own HTTP stack:

```dart
class MyFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) async {
    final response = await myHttp.get(uri);
    return ModelFetchResponse(
      statusCode: response.statusCode,
      contentLength: response.contentLength,
      body: response.byteStream,
    );
  }
}

final models = MyModels.download(fetcher: MyFetcher());
```

`get` follows redirects itself, returns every status as it is, and throws
only when there is no answer at all (throw `ModelRedirectException` when
redirects do not lead to the file, so the download reports `httpError` and
moves on without retrying). The provider does the retries, the
timeouts and the SHA-256 check. `fetcher` replaces the `httpClient`
(`package:http`) option of core v3 and v3.1.

To let a cut download resume, also implement `ModelRangeFetcher`:
`getFrom(uri, start)` sends `Range: bytes=<start>-` and returns the 206
answer with `rangeStart` set from its `Content-Range` header
(`parseContentRangeStart` reads it). A fetcher that implements only `get`
keeps working, and every retry starts from the beginning of the file.

#### Recipes: the system's HTTP stack, proxies and Wi-Fi only

flutter_litert does not depend on `package:http`. These recipes are app
code: the app adds `http` (1.5.0 or newer, for `AbortableRequest`) and the
client package it chooses. This adapter turns any `package:http` client into
a `ModelFetcher` that resumes cut downloads:

```dart
import 'dart:async';

import 'package:flutter_litert/model_loading.dart';
import 'package:http/http.dart' as http;

/// A ModelFetcher over any package:http client.
class HttpClientModelFetcher extends ModelFetcher
    implements ModelRangeFetcher {
  HttpClientModelFetcher(this.client);

  final http.Client client;

  @override
  Future<ModelFetchResponse> get(Uri uri) => getFrom(uri, 0);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: abort.future,
    )..maxRedirects = 10;
    if (start > 0) request.headers['Range'] = 'bytes=$start-';
    final response = await client.send(request);
    StreamSubscription<List<int>>? subscription;
    late final StreamController<List<int>> body;
    body = StreamController<List<int>>(
      onListen: () => subscription = response.stream.listen(
        body.add,
        onError: body.addError,
        onDone: body.close,
      ),
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        // The provider cancels the body on a timeout: end the request too.
        if (!abort.isCompleted) abort.complete();
        return subscription?.cancel();
      },
    );
    return ModelFetchResponse(
      statusCode: response.statusCode,
      contentLength: response.contentLength,
      rangeStart: parseContentRangeStart(response.headers['content-range']),
      body: body.stream,
    );
  }
}
```

**iOS and macOS: cupertino_http.** `NSURLSession` uses the system proxy, and
its configuration can forbid cellular and expensive (hotspot) networks:

```dart
import 'package:cupertino_http/cupertino_http.dart';

MyModels wifiOnlyModels({required bool wifiOnly}) {
  final config = URLSessionConfiguration.defaultSessionConfiguration()
    ..allowsCellularAccess = !wifiOnly
    ..allowsExpensiveNetworkAccess = !wifiOnly
    ..timeoutIntervalForRequest = const Duration(seconds: 30);
  return MyModels.download(
    fetcher: HttpClientModelFetcher(
      CupertinoClient.fromSessionConfiguration(config),
    ),
  );
}
```

**Android: cronet_http.** Cronet uses the system proxy:

```dart
import 'package:cronet_http/cronet_http.dart';

MyModels cronetModels() {
  final engine = CronetEngine.build(
    cacheMode: CacheMode.disabled,
    enableHttp2: true,
    enableQuic: true,
  );
  return MyModels.download(
    fetcher: HttpClientModelFetcher(
      CronetClient.fromCronetEngine(engine, closeEngine: true),
    ),
  );
}
```

Cronet comes from Google Play services by default; build with
`--dart-define=cronetHttpNoPlay=true` to embed it instead. Cronet has no
Wi-Fi only setting: for that on Android, use background_downloader.

##### background_downloader: Wi-Fi only and background downloads

background_downloader downloads to a file, also while the app is in the
background, and can wait for Wi-Fi. Hand the finished file to `importFile`,
which checks it and caches it:

```dart
import 'package:background_downloader/background_downloader.dart';

Future<void> downloadInBackground(MyModels models, String name) async {
  final task = DownloadTask(
    url: models.sourcesFor(name).first.uri.toString(),
    filename: name,
    baseDirectory: BaseDirectory.temporary,
    requiresWiFi: true,
    retries: 3,
    allowPause: true,
  );
  final result = await FileDownloader().download(task);
  if (result.status != TaskStatus.complete) {
    throw StateError('$name: ${result.status} ${result.exception}');
  }
  await models.importFile(name, await task.filePath());
}
```

`models` must be a `download` or `bundledThenDownload` provider. On Android,
background_downloader ignores the system proxy unless the app sets one:
`FileDownloader().configure(globalConfig: (Config.proxy, (address, port)))`.

### The `download_models` command

Run in the app's root folder:

```sh
dart run my_detection:download_models                 # --auto: what lib/ uses
dart run my_detection:download_models --models a.tflite,b.tflite
dart run my_detection:download_models --all
dart run my_detection:download_models --list
dart run my_detection:download_models --help
```

| Flag | What it does |
|---|---|
| (none), `--auto` | Scans `lib/` with the usage map and bundles what it needs, printing each reason. Then names the files in the package's folder (or the `--out` folder) that the code no longer needs; it never deletes them. |
| `--models <file>,<file>` | Exactly these files. Repeatable. |
| `--all` | Every file. |
| `--list` | Every file with its size, description, SHA-256 and native host labels (and, for a package that also uses another package's files, the owner and the asset folder of each file). Downloads nothing. |
| `--out <dir>` | Every file into this one folder (inside the app, not its root) instead of each file's own folder. Load them with `MyModels.bundled(directory: '<dir>')`. |
| `--host <url>` | Replaces the default hosts; repeatable, tried in order, with the same meaning as `hosts`. |
| `--force` | Downloads again even when a verified copy is there. |
| `--no-pubspec` | Prints the `pubspec.yaml` lines instead of adding them. |
| `-h`, `--help` | Prints the help. |

Only one of `--auto`, `--models` and `--all` per run; `--help` and `--list`
ignore the others. `--x value` and `--x=value` both work. A file already
there with the right SHA-256 is skipped. Each file streams to a `.part` file
next to its target, hashed as it arrives, and is renamed into place once
verified. Each host gets 3 attempts (1 s and 2 s waits, 30 s timeout), and a
cut download resumes; there are no flags for these. Each folder written to
is added under `flutter:` `assets:` in `pubspec.yaml` (`    - <folder>/`;
`ModelManifest.pubspecAssetLine` is the line for the package's own folder),
unless it is listed already, the folder is outside the current folder, or
`pubspec.yaml` writes `flutter:` or `assets:` in flow style (in which case a
warning prints the lines to add and exit code stays `0`). While downloading,
SIGINT (Ctrl-C) and, off Windows, SIGTERM delete `.part` files being written
and exit with `130`/`143`; parts left by a killed run are swept at the start of
the next run. Exit codes: `0` done, `1` a file failed, no `lib/` folder, an
output folder could not be created, or `--auto` found no use, `64` invalid
arguments.

### Where downloads are stored

`<app folder>/<ModelFile.package>/<ModelFile.version>/`, where the app folder
is:

| Platform | App folder |
|---|---|
| Android | `/data/user/<n>/<application id>/files` (or `/data/data/<application id>/files`), the same as `path_provider`'s `getApplicationSupportDirectory()`. If it cannot be found, a folder under the temporary folder, with a note printed once. |
| iOS | `<app container>/Library/Application Support`, the same as `getApplicationSupportDirectory()`. |
| macOS | `~/Library/Application Support/<CFBundleIdentifier>` (read from `Contents/Info.plist`, else the executable name), the same as `getApplicationSupportDirectory()`. |
| Windows | `%LOCALAPPDATA%\<executable name>` (`path_provider` uses `%APPDATA%\<company>\<product>`). |
| Linux | `$XDG_DATA_HOME/<executable name>` when it is an absolute path, else `~/.local/share/<executable name>` (`path_provider` uses the application id when the app has one). |
| Web | Cache Storage, in a cache named `<package>-<version>`; in memory for the page's lifetime when Cache Storage is not available or full. |

On Windows, the package's own model files that earlier releases (with their own
copy of the core, through `path_provider`) cached under
`%APPDATA%\<company>\<product>\<package>\` are deleted by name (with the
folders they leave empty) the first time a `download` or `bundledThenDownload`
provider of the package opens its download cache in a run, and by
`clearCache()`. Nothing is deleted there when `cacheDirectory:` is passed.

`cacheDirectory:` wins on native platforms: every file goes straight into it,
with no subfolders. It can be any folder of the app: `clearCache()` deletes
only the package's own model files there (and partial downloads and stamps of
them, except parts held by a running download), never another file. Next to
`<file>`, the cache may create `<file>.verified`, `<file>.<sha16>.part`,
`<file>.<sha16>.part.json`, `<file>.<sha16>.part.lock` (POSIX only),
`<file>.<sha16>.part.<pid>.<instance>.lock` (POSIX only) and
`<file>.<pid>.<hex>.part`. Writes go to a `.part` file and are then
renamed. The part a download can continue after a restart (see
[Retries and resumed downloads](#retries-and-resumed-downloads)) is kept for
7 days after its last write, then deleted the next time that file is
downloaded; a part for another SHA-256 of the file (an older version) is
deleted the next time that file is downloaded, whatever its age. Any other
`.part` file left by an app that was killed mid-download is deleted the next
time that file is downloaded, once it is more than an hour old (a younger one
may belong to another isolate or process that is still writing). A folder that
cannot be found or written (for example `LOCALAPPDATA` or `HOME` not set) gives
`cacheWriteFailed` from `load`, `loadFile`, `download` and `importFile`.

On the web, a file larger than 128 MiB is stored in Cache Storage as
128 MiB parts plus an index entry written last, so a browser that limits the
size of one entry still caches it. An index whose parts are not all there
reads as not cached, and an interrupted delete or write leaves no parts that a
later write or `clearCache()` cannot remove. When the browser refuses a write
(a full quota, or no Cache Storage on the page), `onCacheWriteFailed` is called
and the file is kept in memory for the page.

### Errors

A file that cannot be loaded throws the package's exception, a
`ModelException` with `file`, `reason` (a `ModelErrorReason`), `attempts`
(every `ModelAttempt` in order: the bundle check, the `allowedModels` check,
then each download; each with `host`, `uri`, `reason`, `statusCode`,
`detail` and `outcome`) and `message` (a one-line summary such as
`no bundled copy; GitHub 3x 503; Hugging Face 3x offline`, then the fix).

| `ModelErrorReason` | When | The fix |
|---|---|---|
| `notBundled` | `bundled` and the file is not an asset. | Run the command the message names (`dart run <package>:download_models --models <file>`), add the folder to `pubspec.yaml`, rebuild; or download at run time. |
| `notAllowed` | The file is not in `allowedModels`. Nothing was downloaded. | Add it to `allowedModels`, bundle it, or use a configuration that does not need it. |
| `offline` | No host could be reached, or the connection was lost during the download and did not come back. | Check the network; the platform notes below; on the web, CORS. |
| `timeout` | Every attempt timed out (or some were offline and the rest timed out). | Check the connection, or pass a longer `timeout:`. |
| `notFound` | Every host answered 404, or no host carries the file. | Check that each host serves `<host>/<file>`, or spread `defaultHosts` into `hosts`. |
| `httpError` | Other HTTP errors, redirects that did not end, a host that kept cutting the connection before the end of the file, or a mix. | Try again later; `attempts` shows each answer. |
| `checksumMismatch` | A host sent bytes with the wrong SHA-256, or `importFile` was given another file. | Fix the mirror; on a public network, sign in to its captive portal. |
| `cacheWriteFailed` | The cache could not be used (folder or part could not be created, a write failed during the download, or the verified file could not be stored, imported or read back). | Free some storage, or pass a writable `cacheDirectory:`. |

A host that answered and then kept cutting the connection was reachable, so it
is not reported as `offline`: its attempt says `The connection was cut after
<received> of <size> bytes`, and the reason is `httpError`. If the connection
dropped mid-download and every host tried afterwards was unreachable, the
overall reason is `offline`.

`ArgumentError` is thrown for a file name that is not in the manifest, and
for an `attemptsPerHost` below 1 or a `timeout` or `headerTimeout` that is
not positive.

### Platform notes

Runtime downloads (C and D) only; bundled models need nothing.

- Android release builds need
  `<uses-permission android:name="android.permission.INTERNET"/>`.
- Sandboxed macOS apps need `com.apple.security.network.client` in
  `DebugProfile.entitlements` and `Release.entitlements`.
- iOS, Linux and Windows need nothing.
- On the web every host must send CORS headers. `raw.githubusercontent.com`
  and Hugging Face do; GitHub release downloads
  (`github.com/<owner>/<repo>/releases/download/...`) do not, which is why the
  manifest has separate `webHosts`. A resumed download needs nothing more:
  a single `bytes=<start>-` range is a CORS-safelisted request header.

The `offline`, `timeout` and web messages repeat these hints.

### Files shared between packages

A package can use files of another package (cat_detection and dog_detection
use four files of animal_detection). In the usage JSON:
`"include": {"animal_detection": ["superanimal_ssdlite_float16.tflite", ...]}`
(or `"*"`). The generator embeds them with the owner's hosts and checksums,
`package: 'animal_detection'`, and `bundledDirectory:
'assets/animal_detection/models'`. Then:

- `bundled()` without `directory:` reads such a file from its owner's folder
  first, then from the package's own folder. With `directory:`, that folder
  is the only one, for every file.
- The command writes each file to its owner's folder and adds every folder
  it used to `pubspec.yaml`. A file that is already there with the right
  SHA-256 is skipped, whichever package's command put it there. The
  unused-file note never names a file in another package's folder.
- The download cache is the owner's (`<app folder>/animal_detection/...`), so
  a file downloaded through one package is found by the others; `remove` acts
  on it too, but only the owner's `clearCache` deletes it.
- `defaultHosts` lists only the package's own hosts; a default host in
  `hosts` still reaches the owner's host of the same kind.

`ModelManifest.bundledDirectoryOf(name)` and
`ModelManifest.bundledDirectories` give the folders.

### The core version

```dart
import 'package:flutter_litert/model_loading_manifest.dart';

const String version = modelLoadingCoreVersion; // '3.3'
```

`modelLoadingCoreMajor` (3) and `modelLoadingCoreMinor` (3) are its parts. A
minor version only adds to the one before it. Generated code asserts
`isModelLoadingCoreCompatible(major: 3, minor: 3)`, so an app that resolves a
flutter_litert with an older core fails in debug builds with a message that
says to upgrade flutter_litert. flutter_litert 4.4.0 has core 3.1 (the manifest
library only); 4.5.0 has core 3.3.

### No dependencies

These libraries add no dependency to flutter_litert. The SHA-256 is built in
(`ModelSha256`, `sha256Hex`; FIPS 180-4, the same digest on the VM, dart2js
and dart2wasm, and for files over 512 MB), HTTP is `dart:io`'s `HttpClient`
and the browser's `fetch` through `package:web` (which flutter_litert already
depends on), and the app folder is found without `path_provider`. No
`crypto`, `http` or `path_provider`.

### Moving a package from its copy of the core

See [MIGRATING_MODEL_LOADING.md](MIGRATING_MODEL_LOADING.md).

## Platform support

iOS requires **iOS 15.0 or newer** for both CocoaPods and Swift Package Manager.
The bundled LiteRT frameworks are built for iOS 15.0 and load at app launch.
If your Xcode SDK requires a newer deployment target, raise the app's
`IPHONEOS_DEPLOYMENT_TARGET` for every build configuration. CocoaPods apps must
also raise `platform :ios, '…'` in `ios/Podfile` and run `pod install` again.

If a build still reports `12.0` in a `CMAKE_TRY_COMPILE` target, check the
dependency invoking CMake: flutter_litert's iOS integration uses prebuilt
xcframeworks and does not invoke CMake. That dependency's iOS CMake configure
step must pass [`-DCMAKE_OSX_DEPLOYMENT_TARGET=15.0`](https://cmake.org/cmake/help/latest/variable/CMAKE_OSX_DEPLOYMENT_TARGET.html)
before compiler checks run, then regenerate its cached build configuration.
If that dependency builds through a Dart build hook, its target must not be
higher than the iOS version Flutter passes to build hooks (15.0 on Flutter
3.47.5), even when the app targets a newer iOS: Flutter writes that version
into the hook framework's `Info.plist`, and App Store Connect rejects the build
during processing (ITMS-90208) when the binary inside needs a newer iOS.
The `minimum_os_version` in `build-coreml-macos.yml` applies only to macOS.
For example, `opencv_dart` uses `dartcv4`, whose `2.2.1+4` build hook hardcodes
`-DDEPLOYMENT_TARGET=12.0`. [Upstream PR #460](https://github.com/rainyl/opencv_dart/pull/460)
removes that override and adds a configurable deployment target. Upgrade to
`opencv_dart` 2.2.2 or newer and ensure `dartcv4` resolves to 2.3.1 or newer
(a direct `dartcv4: ^2.3.1` dependency enforces that minimum). On Flutter
3.47.5 or newer, `dartcv4` 2.3.1 then builds for Flutter's iOS 15 hook target
with no setting in the app.

If the app's `pubspec.yaml` sets
`hooks: user_defines: dartcv4: ios: deployment_target` (earlier versions of
this README asked for it), delete that entry. If you keep it, it must be
exactly `'15.0'`, never the app's higher iOS target.

`dartcv4` 2.3.1 requires `meta: ^1.19.0`. A Flutter SDK whose `flutter_test`
pins `meta` to 1.18.0 cannot resolve this upgrade; use a compatible Flutter SDK
before upgrading the dependency. The example requires Flutter 3.47.5 or newer,
sets its Runner to iOS 15, and leaves the OpenCV hook's target to Flutter.

Raise the Runner target (and CocoaPods platform, if applicable) to iOS 15.0 or
newer, run `flutter pub get`, and regenerate the native build with
`flutter clean` before rebuilding. Raising only the Runner or flutter_litert
target cannot override the old hook's hardcoded value.

The example was verified on Flutter 3.47.5 and Xcode 27.0 with OpenCV built for
iOS 15. A clean iOS 27 simulator build completes the OpenCV CMake probe and the
final Runner link. The published TensorFlow Lite simulator frameworks are
arm64-only, so the example excludes x86_64 for simulator builds.

flutter_litert bundles one native runtime per API on most platforms. The classic `Interpreter` API runs on the TensorFlow Lite / LiteRT runtime, while the `CompiledModel` API (LiteRT Next, the recommended path for GPU and NPU) runs on the `libLiteRt` runtime. On Android both APIs share one `libLiteRt.so` since 4.0.0; elsewhere the two runtimes are bundled side by side and carry their own versions.

| Platform | Interpreter runtime | CompiledModel runtime |
|----------|---------------------|-----------------------|
| Android | LiteRT 2.4.1 (CPU / XNNPACK) | LiteRT 2.4.1, the same library (CPU / OpenCL/GL GPU / app-provided NPU) |
| iOS | TensorFlow Lite 2.22.0 | LiteRT 2.4.1 (CPU / Metal GPU / Core ML NPU) |
| macOS | TensorFlow Lite 2.22.0 | LiteRT 2.4.1 (CPU / Metal GPU / Core ML NPU) |
| Windows | TensorFlow Lite 2.22.0 | LiteRT Next 2.4.1 |
| Linux | TensorFlow Lite 2.22.0 | LiteRT Next 2.4.1 |
| Web | LiteRT.js 2.6.0 / TFLite.js (WASM) | LiteRT.js 2.6.0 (WASM / WebGPU) |

Bundling:
- Android: the runtime comes from Google's official Maven AARs (`com.google.ai.edge.litert`), extracted automatically by Gradle. The plugin takes `libLiteRt.so` for `arm64-v8a`, `armeabi-v7a`, and `x86_64` from the `litert` 2.4.1 AAR, and `libLiteRtClGlAccelerator.so` by default for `arm64-v8a` and `x86_64` from the `litert-gpu` 2.4.1 AAR. The `Interpreter` and `CompiledModel` both load that one `libLiteRt.so`. 32-bit `x86` is not packaged, and `minSdk` is 24. The AARs' Java classes are not added to the app. SoC-specific NPU runtimes remain app-provided.
- iOS: the Interpreter ships as TensorFlowLiteC xcframeworks (SPM remote binary targets, or vendored via CocoaPods); CompiledModel ships as the `LiteRt` and `LiteRtMetalAccelerator` xcframeworks (release `litert-ios-v2.4.1`, the same files for SPM and CocoaPods): the runtime is Google's runtime-only LiteRT 2.4.1 iOS build (only the LiteRT C API exported) and the Metal accelerator is Google's 2.4.1 build, both from `storage.googleapis.com/litert/binaries/2.4.1/`. Both are built for iOS 15.0, which is the plugin's minimum.
- macOS: the Interpreter is the prebuilt TensorFlow Lite C library; CompiledModel is the `libLiteRt` and `libLiteRtMetalAccelerator` pair from the official `ai-edge-litert` 2.4.1 wheel, plus a Core ML NPU delegate built from the LiteRT v2.4.1 source; all bundled via CocoaPods or SPM.
- Windows, Linux: the Interpreter is the prebuilt TensorFlow Lite C library
  bundled via CMake; CompiledModel is the official LiteRT 2.4.1 `libLiteRt`
  library and WebGPU accelerator, bundled via CMake. Windows is x86_64 only;
  Linux supports both x86_64 and arm64. See
  [Linux and Windows build options](#linux-and-windows-build-options) for Linux
  architectures and for leaving the CompiledModel runtime out of the bundle.
- Windows runtime DLLs: since 4.1.0 the Interpreter library (`libtensorflowlite_c-win.dll`) is built with the static C runtime (`/MT`). It imports only `KERNEL32.dll` and needs no Visual C++ redistributable. Google's `libLiteRt.dll` imports `vcruntime140_threads.dll`, which many machines do not have, so the plugin bundles that file next to it. It is Microsoft's unmodified redistributable file from the Visual C++ 2022 redistributable (`Microsoft.VC143.CRT`, version 14.44.35211.0). Without it, `CompiledModel` fails to load on those machines with error 126. `tflite_custom_ops.dll` still uses the dynamic C runtime.
- Web: the Interpreter runs on LiteRT.js (`@litertjs/core@2.6.0`, auto-loaded by `LiteRtInterpreter`) or TFLite.js (`tflite-js@v0.0.1-alpha.10`, loaded via `initializeWeb()`). CompiledModel runs on that same auto-loaded LiteRT.js runtime through its async API; see [CompiledModel on the web](#compiledmodel-on-the-web).

> Intel Macs only: the iOS simulator is not supported under Swift Package Manager on x86_64. You have two options: test using a real iOS device or switch to CocoaPods to use the simulator. This applies to Intel Macs only.

iOS and macOS will be migrated to LiteRT as official CocoaPods artifacts become available.

### Linux and Windows build options

**Skipping the plugin's `CompiledModel` runtime.** By default the plugin bundles its own LiteRT runtime for `CompiledModel`: `libLiteRt.so` and `libLiteRtWebGpuAccelerator.so` on Linux, and `libLiteRt.dll`, `libLiteRtWebGpuAccelerator.dll`, `dxcompiler.dll`, and `dxil.dll` on Windows. The accelerator and the two DirectX Shader Compiler files are downloaded when CMake configures the app. An app that also ships another package's LiteRT runtime under the same file names (LiteRT-LM does) does not use these copies: Flutter installs native assets after plugin libraries, so the other package's files overwrite them in the app bundle. Such an app can turn the plugin's copies off with the CMake option `FLUTTER_LITERT_BUNDLE_DESKTOP_RUNTIME` (default `ON`). The plugin's CMake file is pulled in by the app's generated plugin list, so set the option in the app's own `linux/CMakeLists.txt` and `windows/CMakeLists.txt`, above the line that includes that list:

```cmake
# Do not download or bundle flutter_litert's CompiledModel runtime.
set(FLUTTER_LITERT_BUNDLE_DESKTOP_RUNTIME OFF)

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)
```

With `OFF` the plugin skips a 17.4 MB download and 26 MB of bundle on Linux
x86_64 (15.8 MB and 23 MB on Linux arm64), and a 46 MB download and 53 MB of
bundle on Windows. In both settings it bundles the TensorFlow Lite C library
used by `Interpreter`, the custom ops library, and on Windows
`vcruntime140_threads.dll`, so `Interpreter` is not affected. `CompiledModel`
then runs on whatever `libLiteRt` the app bundle contains (`lib/libLiteRt.so`
next to the executable on Linux, `libLiteRt.dll` next to the executable on
Windows). The plugin does not check that library's version, and it must be
compatible with the LiteRT 2.4.1 C API that the plugin binds. If the bundle has
no `libLiteRt`, creating a `CompiledModel` throws `UnsupportedError`. (An app
started from its project directory, as `flutter run` and `flutter test` do, can
still find the plugin's own `libLiteRt` in the package directory through the
loader's development fallback. A deployed app cannot.)

**Linux architectures.** The plugin bundles prebuilt Linux libraries for both
x86_64 (`linux/lib/`) and arm64 (`linux/lib/arm64/`): the TensorFlow Lite C
library (`Interpreter`), the LiteRT 2.4.1 runtime (`CompiledModel`), and the
matching WebGPU GPU accelerator (fetched by CMake at configure time, gated by
`FLUTTER_LITERT_BUNDLE_DESKTOP_RUNTIME`). The arm64 binaries are built with a
glibc 2.27 floor and no dynamic `libstdc++.so.6` dependency (supporting Ubuntu
18.04+/20.04+/22.04+/24.04+, Debian 10+/11+/12+/13+, Raspberry Pi OS
Bookworm/Trixie, and Jetson JetPack 5/6). The deprecated `FlexDelegate` addon
(`flutter_litert_flex`) remains x86_64 only on Linux. For any other Linux
target (for example `linux-riscv64`) the app still builds, the plugin bundles
only its custom ops library, which is compiled from source, and CMake prints a
warning that no native runtime is available. On such a target `Interpreter`
throws `UnsupportedError` when it is first used, and `CompiledModel` works only
if another package puts a `libLiteRt.so` for that architecture in the bundle's
`lib` directory.

### Open-source notices for the Android runtime

Google's `litert` and `litert-gpu` 2.4.1 AARs carry a `LICENSE` (Apache 2.0) and a `THIRD_PARTY_NOTICE.txt` for the code compiled into `libLiteRt.so` and `libLiteRtClGlAccelerator.so`. Several of those licences (BSD-style ones among them) require the copyright notice to be reproduced with binary redistributions. The plugin extracts only the `.so` files, so it ships both notice files unchanged in [`android/licenses/litert-2.4.1/`](android/licenses/litert-2.4.1/) (the two AARs carry identical copies). An Android app that bundles the plugin's runtime (the default build, or `flutterLitert.runtime=auto`) should include them in its open-source notices. Neither Flutter's `showLicensePage` nor the Android build adds them for you. With `flutterLitert.runtime=playServices` the APK contains no LiteRT runtime from the plugin. An app that packages a Qualcomm NPU runtime should also include the notices from the `litert-npu-runtime-qualcomm` AAR, whose `THIRD_PARTY_NOTICE.txt` differs from these, and from QAIRT.

## Web support

`flutter_litert` supports Flutter Web with three inference surfaces across two runtimes:

1. **`Interpreter`** (standard cross-platform class). Bound to the third-party `tflite-js` runtime via `tf-tflite.min.js`. Pure CPU/WASM execution. Existing API, no setup beyond `initializeWeb()`.
2. **`LiteRtInterpreter`** (opt-in LiteRT.js runtime, since 2.5.0). Google's official **LiteRT.js** runtime. Defaults to WASM; pass `accelerator: 'webgpu'` to use the **WebGPU** delegate with WASM fallback. Same .tflite models, dramatically faster on browsers that support WebGPU. Async: `runForMultipleInputs(...)` returns a `Future`.
3. **`CompiledModel`** (since 3.4.0). The recommended cross-platform API,
   backed by the same LiteRT.js runtime on web. Only the async variants
   (`fromBufferAsync`, `fromBufferWithConfigAsync`,
   `fromBufferWithGpuFallbackAsync`, `runAsync`) are available in the browser.
   See [CompiledModel on the web](#compiledmodel-on-the-web).

### Web Demo / Example

For a complete web demo (with WebGPU), see [`example_web`](example_web): it runs YOLOv8n object detection in the browser on all three web inference surfaces (`CompiledModel`, `LiteRtInterpreter` and `Interpreter`), with WASM and WebGPU.

### Quick start (default tflite-js runtime)

Call `initializeWeb()` before creating an `Interpreter` in a browser. It is a no-op on native, so you can call it unconditionally.

```dart
import 'package:flutter_litert/flutter_litert.dart';

await initializeWeb();

final interpreter = await Interpreter.fromAsset('assets/model.tflite');
// or: final interpreter = await Interpreter.fromBytes(modelBytes);

interpreter.run(input, output);
```

By default, `initializeWeb()` loads the TFLite.js / TensorFlow.js scripts from a CDN. You can pass custom script URLs to self-host the files (for offline use or stricter CSP). The default scripts are pinned to a fixed commit and checked against Subresource Integrity hashes before they run; custom URLs are loaded as given.

### LiteRT.js runtime (WASM or WebGPU)

Use `LiteRtInterpreter` for Google's official LiteRT.js runtime on web. It defaults to WASM; pass `accelerator: 'webgpu'` when you want GPU acceleration. **Zero `index.html` setup**: the runtime is auto-loaded from a CDN on first use.

```dart
import 'package:flutter_litert/flutter_litert.dart';

final lrt = await LiteRtInterpreter.fromBytes(
  modelBytes,
  accelerator: 'webgpu', // omit or use 'wasm' for the default WASM path
);

await lrt.runForMultipleInputs(
  <Object>[inputFloat32List],
  <int, Object>{0: outputFloat32List}, // also accepts ByteBuffer or nested lists
);
```

The first `LiteRtInterpreter.fromBytes(...)` call injects a `<script type="module">` that imports `@litertjs/core` from jsDelivr, calls `loadLiteRt(...)`, and exposes the runtime on `window.LiteRt`. Subsequent calls reuse the loaded module.

To self-host or pin a specific build, call `configureLiteRtWebLoader(...)` once before the first interpreter:

```dart
configureLiteRtWebLoader(
  moduleUrl: '/assets/litertjs/index.js',          // your bundled path
  wasmUrl  : '/assets/litertjs/wasm/',             // a directory, not a single .js file
);
```

Point `wasmUrl` at a **directory** (trailing slash) rather than a specific `.js` file so LiteRT.js can select the right WASM build per engine: the fast relaxed-SIMD build on Chrome and Firefox, and a compatibility build on Safari (which rejects the relaxed-SIMD build at parse time). Pinning `litert_wasm_internal.js` directly bypasses that selection and fails to load on Safari.

Or disable the auto-loader entirely if you want to load it from your own `<script>` tag:

```dart
configureLiteRtWebLoader(autoLoad: false);
```

Notes:

- `runForMultipleInputs` is **async** on this runtime; await it.
- Output buffers may be `Float32List` (preferred, single bulk copy), `ByteBuffer`, or the legacy `List<List<List<double>>>` shape used by tflite-js callers.
- `webgpu` falls back to `wasm` if LiteRT.js cannot compile the model for the WebGPU delegate.
- The WebGPU path is production-ready on Chrome / Edge 113 or newer. Firefox and Safari (the latter behind a flag) also expose WebGPU and compile these models without error, but run them far slower than WASM SIMD (Firefox measured ~22x slower on small vision models), so in practice treat WebGPU as Chromium-only and pass `accelerator: 'wasm'` elsewhere. The `resolveWebAccelerator('auto')` helper below does this gating for you.
- The default loader points at the non-threaded WASM build because the threaded variant requires `SharedArrayBuffer` (which needs COOP/COEP headers Flutter's dev server doesn't set). The SIMD non-threaded variant is still substantially faster than the tflite-js path.

#### Automatic backend selection

Passing `accelerator: 'webgpu'` forces WebGPU (falling back to WASM only if compilation fails). To pick the backend per browser instead, resolve `'auto'` first with `resolveWebAccelerator`:

```dart
final accelerator = await resolveWebAccelerator('auto');
final lrt = await LiteRtInterpreter.fromBytes(modelBytes, accelerator: accelerator);
```

`resolveWebAccelerator` returns `'webgpu'` only on Chromium browsers backed by a hardware GPU adapter, and `'wasm'` everywhere else (Firefox, Safari, software adapters, headless CI). Explicit `'webgpu'` / `'wasm'` values pass through unchanged, and the probe runs once per page load and is cached.

Because a few WebGPU stacks compile and run without error yet are unusably slow, the `WebGpuFallback` mixin also offers `maybeSwapIfWebGpuSlow(probe: ...)`: call it once after an `'auto'` init that landed on WebGPU, and it times a couple of warmup inferences and permanently swaps every runner to WASM if the median exceeds a budget (50ms by default). That mixin also provides `withFallback`, which transparently retries on WASM after a runtime `LiteRtRuntimeError` (WebGPU device loss or GPU OOM).

### Web-specific API differences

- Call `initializeWeb()` before `Interpreter.fromAsset(...)` or `Interpreter.fromBytes(...)` (only required for the tflite-js runtime; `LiteRtInterpreter` does not need it).
- `Interpreter.fromAsset(...)` and `Interpreter.fromBytes(...)` are the supported model-loading APIs on web.
- `Interpreter.fromFile(...)`, `Interpreter.fromBuffer(...)`, and `Interpreter.fromAddress(...)` are not supported on web.
- `IsolateInterpreter.create(address: ...)` is not supported on web. Use the regular `Interpreter` directly (or `IsolateInterpreter.createFromInterpreter(...)`).
- Delegate and interpreter tuning options (GPU/XNNPACK/CoreML/threads) are accepted for API compatibility but are effectively no-ops on the tflite-js `Interpreter`. For GPU on web, use `LiteRtInterpreter` instead.

### Using this from a web app or plugin

- Avoid `dart:io`-only code paths in the browser.
- Load files/images/models as bytes (`Uint8List`) using Flutter assets, HTTP, file picker, or drag-and-drop.
- Run your app with `flutter run -d chrome` and build with `flutter build web`.
- If you are writing a plugin on top of `flutter_litert`, add a web code path that works with bytes instead of file paths / native handles.
- For the LiteRT.js path, rely on the auto-loader by default. Provide your own loader or self-hosted URLs only when your app needs stricter CSP, offline operation, or pinned assets.

## Contributing

`flutter_litert` is developed in Google's internal repository and mirrored to
[GitHub](https://github.com/google-ai-edge/flutter_litert). Pull requests are
welcome: they are reviewed on GitHub, then imported and merged from there. See
[CONTRIBUTING.md](https://github.com/google-ai-edge/flutter_litert/blob/main/CONTRIBUTING.md).

## Credits

Based on [`tflite_flutter`](https://pub.dev/packages/tflite_flutter) by the TensorFlow team and contributors.
