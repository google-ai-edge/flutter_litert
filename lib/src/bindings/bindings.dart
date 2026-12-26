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

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_litert/src/bindings/android_runtime_shim.dart';
import 'package:flutter_litert/src/bindings/litert_loader.dart';
import 'package:flutter_litert/src/bindings/tensorflow_lite_bindings_generated.dart';
import 'package:flutter_litert/src/delegates/delegate_library_loader.dart';

/// Top-level finals are initialized lazily on first access in Dart.
final DynamicLibrary _dylib = () {
  // The bundled runtime exports the TfLite C API from the same library as the
  // LiteRt C API, so Interpreter and CompiledModel share one handle.
  if (Platform.isAndroid) {
    return litertDynamicLibrary;
  }

  if (Platform.isIOS) {
    return DynamicLibrary.process();
  }

  // Desktop platforms support multiple loading strategies for testing
  if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
    return _loadDesktopLibrary();
  }

  throw UnsupportedError('Unknown platform: ${Platform.operatingSystem}');
}();

DynamicLibrary _loadDesktopLibrary() {
  final List<String> attemptedPaths = [];

  final String libName;
  if (Platform.isMacOS) {
    libName = 'libtensorflowlite_c-mac.dylib';
  } else if (Platform.isLinux) {
    libName = 'libtensorflowlite_c-linux.so';
  } else {
    libName = 'libtensorflowlite_c-win.dll';
  }

  final List<String> paths;
  if (Platform.isMacOS) {
    final packagePath = _resolvePackagePath('flutter_litert');
    paths = [
      ...delegateBundlePaths(libName),
      if (packagePath != null)
        '$packagePath/macos/flutter_litert/Sources/flutter_litert/Resources/$libName',
    ];
  } else {
    final execDir = Directory(Platform.resolvedExecutable).parent.path;
    final subDir = Platform.isLinux ? 'lib/' : '';
    final packagePath = _resolvePackagePath('flutter_litert');
    final platformDir = Platform.isLinux
        ? linuxBundledLibraryDir(Abi.current())
        : 'windows';
    paths = [
      '$execDir/$subDir$libName',
      if (packagePath != null && platformDir != null)
        '$packagePath/$platformDir/$libName',
    ];
  }

  final lib = probeLibraryPaths(
    envVar: 'TFLITE_LIB_PATH',
    paths: paths,
    attemptedPaths: attemptedPaths,
  );
  if (lib != null) return lib;

  throw UnsupportedError(
    'Failed to load TensorFlow Lite library. Attempted paths:\n'
    '${attemptedPaths.map((p) => '  - $p').join('\n')}\n\n'
    'Solutions:\n'
    '  1. For production apps: Ensure native libraries are bundled correctly\n'
    '  2. For testing: Set TFLITE_LIB_PATH environment variable:\n'
    '     TFLITE_LIB_PATH=/path/to/library flutter test\n'
    '  3. For testing: Ensure libraries exist in the project fallback locations',
  );
}

/// Resolves the root directory of a Dart package by reading
/// `.dart_tool/package_config.json`. Returns `null` if the package cannot be
/// found. This is used during `flutter test` to locate native libraries
/// bundled inside the flutter_litert package source tree.
String? _resolvePackagePath(String packageName) {
  try {
    final configFile = File(
      '${Directory.current.path}/.dart_tool/package_config.json',
    );
    if (!configFile.existsSync()) return null;

    final config = jsonDecode(configFile.readAsStringSync()) as Map;
    final packages = config['packages'] as List?;
    if (packages == null) return null;

    for (final pkg in packages) {
      if (pkg is Map && pkg['name'] == packageName) {
        final rootUri = pkg['rootUri'] as String?;
        if (rootUri == null) continue;

        if (rootUri.startsWith('file://')) {
          return Uri.parse(rootUri).toFilePath();
        }
        // rootUri is relative to .dart_tool/ directory
        final resolved = configFile.parent.uri.resolve(rootUri);
        return resolved.toFilePath();
      }
    }
  } catch (_) {
    // Silently fail; best-effort fallback
  }
  return null;
}

/// Play services client library that exports the TfLite C API as Gms* symbols.
const String playServicesTfLiteLibrary = 'libtensorflowlite_jni_gms_client.so';

/// Bindings to the TfLite C API of the Google Play services runtime.
///
/// Thrown readiness errors are not cached: Dart re-runs a top-level final's
/// initializer after it throws, so this binds once the runtime is ready.
TensorFlowLiteBindings _playServicesBindings() {
  ensurePlayServicesInterpreterReady();
  final library = DynamicLibrary.open(playServicesTfLiteLibrary);
  return TensorFlowLiteBindings.fromLookup(<T extends NativeType>(name) {
    try {
      return library.lookup<T>('Gms$name');
    } on ArgumentError {
      throw playServicesUnsupported(
        name,
        'Use the default bundled runtime for this feature.',
      );
    }
  });
}

/// TensorFlowLite Bindings
final tfliteBinding = usesPlayServicesRuntime
    ? _playServicesBindings()
    : TensorFlowLiteBindings(_dylib);

/// Looks up an optional TfLite C API symbol in the runtime [tfliteBinding]
/// uses, or returns null when that runtime does not export it.
///
/// Use it for functions that only some runtimes export (the Play services
/// client and the Windows DLL lack several), so that an older or different
/// runtime gives a clear [UnsupportedError] at call time instead of a crash at
/// load time. The Play services client exports its C API with a `Gms` prefix.
Pointer<T>? lookupOptionalTfLiteSymbol<T extends NativeType>(String name) {
  // Touch the bindings first: on Play services this waits for the runtime.
  tfliteBinding;
  final DynamicLibrary library;
  final String symbol;
  if (usesPlayServicesRuntime) {
    library = DynamicLibrary.open(playServicesTfLiteLibrary);
    symbol = 'Gms$name';
  } else {
    library = _dylib;
    symbol = name;
  }
  if (!library.providesSymbol(symbol)) return null;
  return library.lookup<T>(symbol);
}

/// Whether the runtime [tfliteBinding] uses exports the TfLite C API function
/// [name].
bool tfliteProvidesSymbol(String name) =>
    lookupOptionalTfLiteSymbol<Void>(name) != null;

/// The error for [feature] when the loaded runtime does not export [symbol].
UnsupportedError tfliteSymbolUnsupported(String symbol, String feature) {
  if (usesPlayServicesRuntime) {
    return playServicesUnsupported(
      '$feature ($symbol)',
      'Use the default bundled runtime for this feature.',
    );
  }
  return UnsupportedError(
    'flutter_litert: $feature needs the TensorFlow Lite C function $symbol, '
    'which the loaded runtime library does not export.',
  );
}
