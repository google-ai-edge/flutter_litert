import 'dart:ffi';
import 'dart:io';

import '../delegates/delegate_library_loader.dart';

DynamicLibrary? _customOpsLibrary;

/// Loads flutter_litert's native helper library (`tflite_custom_ops`), which
/// holds the MediaPipe custom ops and the error reporter trampoline.
///
/// Returns null when it cannot be found. A successful load is cached.
/// Populates [outAttemptedPaths] (if provided) with the desktop paths tried.
DynamicLibrary? loadCustomOpsLibrary([List<String>? outAttemptedPaths]) {
  return _customOpsLibrary ??= _probeCustomOpsLibrary(outAttemptedPaths);
}

/// Attempts to load the custom ops library from various locations.
/// Populates [outAttemptedPaths] (if provided) with tried paths for desktop
/// platforms; callers can include them in error messages.
DynamicLibrary? _probeCustomOpsLibrary([List<String>? outAttemptedPaths]) {
  // iOS: Custom ops are statically linked into the app via CocoaPods.
  if (Platform.isIOS) {
    try {
      return DynamicLibrary.process();
    } catch (_) {
      try {
        return DynamicLibrary.executable();
      } catch (_) {
        return null;
      }
    }
  }

  // Android: Custom ops are built as a separate .so via CMake.
  if (Platform.isAndroid) {
    try {
      return DynamicLibrary.open('libtflite_custom_ops.so');
    } catch (_) {
      return null;
    }
  }

  String libName;
  if (Platform.isMacOS) {
    libName = 'libtflite_custom_ops.dylib';
  } else if (Platform.isLinux) {
    libName = 'libtflite_custom_ops.so';
  } else if (Platform.isWindows) {
    libName = 'tflite_custom_ops.dll';
  } else {
    return null;
  }

  // Build the full ordered search path list for this desktop platform.
  final List<String> paths;
  if (Platform.isMacOS) {
    final appBundle = Directory(Platform.resolvedExecutable).parent.parent;
    paths = [
      ...delegateBundlePaths(libName),
      '${appBundle.path}/Frameworks/$libName',
      '${Directory.current.path}/macos/$libName',
    ];
  } else if (Platform.isLinux) {
    paths = [
      '${Directory(Platform.resolvedExecutable).parent.path}/lib/$libName',
    ];
  } else {
    paths = ['${Directory(Platform.resolvedExecutable).parent.path}/$libName'];
  }

  final attempted = outAttemptedPaths ?? <String>[];
  return probeLibraryPaths(
    envVar: 'TFLITE_CUSTOM_OPS_PATH',
    paths: paths,
    attemptedPaths: attempted,
  );
}
