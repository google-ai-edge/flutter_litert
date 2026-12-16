// Prints the size and SHA-256 of every demo model file, to paste into
// lib/src/demo_model_manifest.dart when a file is added or resized:
//
//     dart run tool/print_checksums.dart
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:demo_models/src/demo_model_bytes.dart';

const sizes = {
  'demo_base.bin': 2048,
  'demo_extra.bin': 8192,
  'demo_large.bin': 65000,
  'demo_small.bin': 4096,
  'demo_unused.bin': 1024,
};

void main() {
  for (final MapEntry(key: name, value: size) in sizes.entries) {
    stdout.writeln('$name $size ${sha256.convert(demoModelBytes(name, size))}');
  }
}
