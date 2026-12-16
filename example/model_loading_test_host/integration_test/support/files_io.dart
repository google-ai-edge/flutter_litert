import 'dart:io';
import 'dart:typed_data';

import 'package:demo_models/testing.dart';
import 'package:path_provider/path_provider.dart';

/// Whether this platform keeps downloaded files on disk.
const bool filesOnDisk = true;

/// Whether this is Android or iOS, where the core's app folder must be
/// path_provider's application support directory.
bool get isMobile => Platform.isAndroid || Platform.isIOS;

/// path_provider's application support directory.
Future<String> applicationSupportPath() async =>
    (await getApplicationSupportDirectory()).path;

/// The bytes of the file at [path].
Future<Uint8List> readFileBytes(String path) => File(path).readAsBytes();

/// Whether a file exists at [path].
bool fileExists(String path) => File(path).existsSync();

/// Writes the demo file [name] of [size] bytes (with its first byte
/// flipped when [corrupt]) to a new folder in the temporary directory and
/// returns its path, as an app's own download tool would.
Future<String> writeDemoFile(
  String name,
  int size, {
  bool corrupt = false,
}) async {
  // On macOS the temporary directory path_provider names
  // (`Library/Caches/<bundle id>` in the app's container) may not exist yet.
  final temp = await Directory(
    (await getTemporaryDirectory()).path,
  ).create(recursive: true);
  final dir = await temp.createTemp('model_import');
  final bytes = demoModelBytes(name, size);
  if (corrupt) bytes[0] ^= 0xff;
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

/// The resident set size of this process in bytes.
int currentRss() => ProcessInfo.currentRss;
