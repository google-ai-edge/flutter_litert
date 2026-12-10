export 'unsupported/custom_allocation.dart'
    if (dart.library.io) 'native/custom_allocation.dart'
    if (dart.library.js_interop) 'web/custom_allocation.dart';
