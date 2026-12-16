// `dart:ffi` does not exist on the web, where the cache never reads it.
export 'model_windows_version_none.dart'
    if (dart.library.ffi) 'model_windows_version_ffi.dart';
