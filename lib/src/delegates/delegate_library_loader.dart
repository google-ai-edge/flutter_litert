import 'dart:ffi';
import 'dart:io';

/// Returns the package-relative directory holding prebuilt Linux native
/// libraries for [abi], or `null` when this package bundles no prebuilt
/// libraries for that architecture.
String? linuxBundledLibraryDir(Abi abi) => switch (abi) {
  Abi.linuxX64 => 'linux/lib',
  Abi.linuxArm64 => 'linux/lib/arm64',
  _ => null,
};

/// Formats a failed [DynamicLibrary.open] attempt for diagnostics, preserving
/// the underlying OS loader reason (for example a wrong ELF architecture or
/// missing glibc symbol version) without repeating the path prefix.
String formatLibraryLoadFailure(String label, String path, Object error) {
  var detail = '$error'.trim();
  const invalidArgPrefix = 'Invalid argument(s): ';
  if (detail.startsWith(invalidArgPrefix)) {
    detail = detail.substring(invalidArgPrefix.length).trim();
  }
  final openPrefix = "Failed to load dynamic library '$path': ";
  if (detail.startsWith(openPrefix)) {
    detail = detail.substring(openPrefix.length).trim();
  }
  final pathPrefix = '$path: ';
  if (detail.startsWith(pathPrefix)) {
    detail = detail.substring(pathPrefix.length).trim();
  }
  if (detail.isEmpty) return label;
  return '$label ($detail)';
}

/// Returns the standard app-bundle search paths for a macOS delegate dylib
/// bundled inside `flutter_litert`'s resource directories.
List<String> delegateBundlePaths(String libName) {
  final appBundle = Directory(Platform.resolvedExecutable).parent.parent;
  return [
    '${appBundle.path}/Resources/$libName',
    '${appBundle.path}/Frameworks/flutter_litert.framework/Versions/A/Resources/$libName',
    '${appBundle.path}/Frameworks/flutter_litert.framework/Resources/$libName',
    '${appBundle.path}/Resources/flutter_litert_flutter_litert.bundle/Contents/Resources/$libName',
  ];
}

/// Tries to open a [DynamicLibrary] from [paths], optionally checking [envVar]
/// first. Appends all attempted entries to [attemptedPaths] for error
/// reporting. Returns the loaded library, or `null` if all attempts fail.
DynamicLibrary? probeLibraryPaths({
  String? envVar,
  required List<String> paths,
  required List<String> attemptedPaths,
}) => probeLibraryPathsWithPath(
  envVar: envVar,
  paths: paths,
  attemptedPaths: attemptedPaths,
)?.library;

/// Like [probeLibraryPaths], but also returns the exact candidate passed to
/// [DynamicLibrary.open].
///
/// This is useful for integration tests that must prove a production app loaded
/// its bundled resource rather than a package-checkout fallback.
({DynamicLibrary library, String path})? probeLibraryPathsWithPath({
  String? envVar,
  required List<String> paths,
  required List<String> attemptedPaths,
}) {
  if (envVar != null) {
    final envPath = Platform.environment[envVar];
    if (envPath != null && envPath.isNotEmpty) {
      final label = '$envVar: $envPath';
      try {
        final library = DynamicLibrary.open(envPath);
        attemptedPaths.add(label);
        return (library: library, path: envPath);
      } catch (e) {
        attemptedPaths.add(formatLibraryLoadFailure(label, envPath, e));
      }
    }
  }
  for (final path in paths) {
    try {
      final library = DynamicLibrary.open(path);
      attemptedPaths.add(path);
      return (library: library, path: path);
    } catch (e) {
      attemptedPaths.add(formatLibraryLoadFailure(path, path, e));
    }
  }
  return null;
}

/// Opens a delegate dylib on macOS using a standard search strategy:
/// 1. Check [getCached] for a previously loaded library
/// 2. Try environment variable override via [envVar]
/// 3. Iterate [bundlePaths] in order
/// 4. Throw UnsupportedError with attempted paths if none found
DynamicLibrary openDelegateLibrary({
  required String envVar,
  required List<String> bundlePaths,
  required String description,
  required DynamicLibrary? Function() getCached,
  required void Function(DynamicLibrary) setCached,
}) {
  final cached = getCached();
  if (cached != null) return cached;

  final List<String> attemptedPaths = [];
  final lib = probeLibraryPaths(
    envVar: envVar,
    paths: bundlePaths,
    attemptedPaths: attemptedPaths,
  );
  if (lib != null) {
    setCached(lib);
    return lib;
  }

  throw UnsupportedError(
    '$description library not found. Attempted paths:\n'
    '${attemptedPaths.map((p) => '  - $p').join('\n')}\n\n'
    'Solutions:\n'
    '  1. Set $envVar environment variable to the library path\n'
    '  2. The $description requires macOS on Apple Silicon (arm64)\n',
  );
}
