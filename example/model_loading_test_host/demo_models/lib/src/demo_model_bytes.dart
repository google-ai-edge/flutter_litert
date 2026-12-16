/// The bytes of the demo model files, made up from their names.
///
/// The files are not models: the loading core only moves and checks bytes.
/// Generating them keeps binary files out of the repository and lets the
/// test server serve exactly what the manifest's SHA-256 values expect.
///
/// Pure Dart, and every intermediate value stays below 2^53, so it gives the
/// same bytes on the Dart VM and compiled to JavaScript.
library;

import 'dart:typed_data';

/// The contents of the demo file [name] with [size] bytes.
Uint8List demoModelBytes(String name, int size) {
  var state = 7;
  for (final unit in name.codeUnits) {
    state = (state * 31 + unit) % 65537;
  }
  final bytes = Uint8List(size);
  for (var i = 0; i < size; i++) {
    state = (state * 75 + 74) % 65537;
    bytes[i] = state & 0xff;
  }
  return bytes;
}
