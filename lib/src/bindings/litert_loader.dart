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

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_litert/src/bindings/android_runtime_shim.dart';
import 'package:flutter_litert/src/delegates/delegate_library_loader.dart';
import 'package:litert/ffi.dart' as litert_ffi;

String? _androidNativeLibraryDir;
bool _androidNativeLibraryDirResolved = false;
DynamicLibrary? _appleCoreMlNpuAcceleratorLibrary;
String? _macOsCoreMlNpuAcceleratorPath;

typedef _RegisterAppleCoreMlNpuNative = Int32 Function(Pointer<Void>);
typedef _RegisterAppleCoreMlNpuDart = int Function(Pointer<Void>);
typedef _AppleCoreMlNpuDelegatedNodeCountNative = Int32 Function();
typedef _AppleCoreMlNpuDelegatedNodeCountDart = int Function();

/// Directory containing the LiteRT runtime library, when explicitly required.
///
/// `package:litert`'s bundled `libLiteRt` resolves its sibling GPU accelerator
/// automatically on every platform (`$ORIGIN` on Linux, `@rpath` and
/// `@loader_path` on Apple frameworks and dylibs, `GetModuleHandleExA` on
/// Windows, and the native library directory on Android), so no explicit
/// `kLiteRtEnvOptionTagRuntimeLibraryDir` is needed.
String? get litertRuntimeDir => null;

/// Extracted Android native-library directory, when available.
///
/// Qualcomm NPU support requires `useLegacyPackaging = true`, so the libraries
/// are real files in this directory rather than entries loaded directly from
/// the APK. LiteRT's compiler-plugin and dispatch scanners both need that
/// filesystem path.
String? get androidNativeLibraryDir {
  if (!Platform.isAndroid || usesPlayServicesRuntime) return null;
  if (!_androidNativeLibraryDirResolved) {
    _ensureBundledLiteRtLoaded();
    _androidNativeLibraryDir = _resolveAndroidNativeLibraryDir();
    _androidNativeLibraryDirResolved = true;
  }
  return _androidNativeLibraryDir;
}

void _ensureBundledLiteRtLoaded() {
  final options = calloc<litert_ffi.LiteRtOptions>();
  try {
    if (litert_ffi.LiteRtCreateOptions(options) == 0 &&
        options.value != nullptr) {
      litert_ffi.LiteRtDestroyOptions(options.value);
    }
  } finally {
    calloc.free(options);
  }
}

/// Exact path passed to `dlopen` for the macOS NPU bridge, once loaded.
///
/// Exposed from this internal loader for production-bundle integration tests.
String? get macOsCoreMlNpuAcceleratorPath => _macOsCoreMlNpuAcceleratorPath;

/// Registers flutter_litert's CoreML-backed Apple NPU accelerator.
///
/// On iOS the bridge is linked into the plugin and resolves the patched
/// TensorFlowLiteCCoreML functions from the process. On macOS it is loaded
/// lazily from the resource bundle with its dedicated delegate sibling.
int registerAppleCoreMlNpuAccelerator(Pointer<Void> environment) {
  if (!(Platform.isIOS || Platform.isMacOS)) {
    throw UnsupportedError(
      'The CoreML NPU accelerator is available on Apple platforms only.',
    );
  }
  if (Platform.isMacOS && Abi.current() != Abi.macosArm64) {
    throw UnsupportedError(
      'The CoreML NPU accelerator requires an Apple Silicon Mac.',
    );
  }

  var library = _appleCoreMlNpuAcceleratorLibrary;
  if (library == null) {
    if (Platform.isIOS) {
      library = DynamicLibrary.process();
    } else {
      const libName = 'libLiteRtCoreMlNpuAccelerator.dylib';
      final attemptedPaths = <String>[];
      final packagePath = _resolvePackagePath('flutter_litert');
      final executableDir = Directory(Platform.resolvedExecutable).parent.path;
      final loaded = probeLibraryPathsWithPath(
        envVar: 'LITERT_NPU_LIB_PATH',
        paths: [
          ...delegateBundlePaths(libName),
          '$executableDir/$libName',
          if (packagePath != null)
            '$packagePath/macos/flutter_litert/Sources/flutter_litert/Resources/$libName',
          libName,
        ],
        attemptedPaths: attemptedPaths,
      );
      if (loaded == null) {
        throw UnsupportedError(
          'LiteRT CoreML NPU accelerator library not found. Attempted paths:\n'
          '${attemptedPaths.map((p) => '  - $p').join('\n')}\n\n'
          'The accelerator requires macOS 14 or newer on Apple Silicon. For '
          'local testing, set LITERT_NPU_LIB_PATH to the bridge dylib.',
        );
      }
      library = loaded.library;
      _macOsCoreMlNpuAcceleratorPath = loaded.path;
    }
    _appleCoreMlNpuAcceleratorLibrary = library;
  }

  final register = library
      .lookupFunction<
        _RegisterAppleCoreMlNpuNative,
        _RegisterAppleCoreMlNpuDart
      >('FlutterLiteRtRegisterCoreMlNpuAccelerator');
  return register(environment);
}

/// Returns how many TFLite nodes the most recently compiled Core ML delegate
/// claimed on this isolate's thread.
///
/// The dedicated delegate resets the counter at creation and increments it
/// during graph preparation. A zero result lets the CompiledModel path reject
/// a silent CPU-only fallback even when `Accelerator.cpu` was also requested.
int appleCoreMlNpuLastDelegatedNodeCount() {
  final library = _appleCoreMlNpuAcceleratorLibrary;
  if (library == null) {
    throw StateError('The Apple Core ML NPU accelerator is not registered.');
  }
  final getCount = library
      .lookupFunction<
        _AppleCoreMlNpuDelegatedNodeCountNative,
        _AppleCoreMlNpuDelegatedNodeCountDart
      >('FlutterLiteRtCoreMlNpuGetLastDelegatedNodeCount');
  return getCount();
}

/// Play services forwarder library on Android (`libflutter_litert_runtime.so`).
///
/// In bundled mode, `CompiledModel` binds directly to `package:litert/ffi.dart`
/// (`@Native` bindings) instead of opening a [DynamicLibrary] manually.
final DynamicLibrary litertDynamicLibrary = () {
  if (Platform.isAndroid && usesPlayServicesRuntime) {
    ensurePlayServicesCompiledModelReady();
    return androidRuntimeShim!.library;
  }
  throw StateError(
    'litertDynamicLibrary is only used for Android Play services mode; '
    'bundled platforms bind directly through package:litert/ffi.dart.',
  );
}();

String? _resolveAndroidNativeLibraryDir() {
  final override = Platform.environment['LITERT_ANDROID_NPU_LIB_PATH'];
  if (override != null && override.isNotEmpty) {
    final directory = Directory(override);
    if (directory.existsSync()) {
      return directory.absolute.path;
    }
  }

  // Android does not expose ApplicationInfo.nativeLibraryDir to Dart FFI.
  // Once libLiteRt.so is open, /proc/self/maps provides the same extracted
  // path without requiring an asynchronous platform channel (which would also
  // be unavailable in ordinary worker isolates). APK-backed mappings contain
  // "!" and are deliberately ignored: LiteRT scans directories with the
  // filesystem APIs, so those entries cannot support its NPU plugin loader.
  try {
    for (final line in File('/proc/self/maps').readAsLinesSync()) {
      if (!line.contains('libLiteRt.so')) continue;
      final fields = line.trim().split(RegExp(r'\s+'));
      if (fields.isEmpty) continue;
      var path = fields.last;
      if (path == '(deleted)' && fields.length > 1) {
        path = fields[fields.length - 2];
      }
      if (!path.endsWith('/libLiteRt.so') || path.contains('!')) continue;

      final library = File(path);
      if (!library.existsSync()) continue;
      try {
        return File(library.resolveSymbolicLinksSync()).parent.path;
      } catch (_) {
        return library.absolute.parent.path;
      }
    }
  } catch (_) {
    // Best effort. The NPU creation path reports a targeted setup error when
    // no extracted directory can be resolved.
  }
  return null;
}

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
        final resolved = configFile.parent.uri.resolve(rootUri);
        return resolved.toFilePath();
      }
    }
  } catch (_) {
    // Best-effort fallback for local test runs.
  }
  return null;
}
