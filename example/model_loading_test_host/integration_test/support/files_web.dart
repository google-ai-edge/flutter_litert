import 'dart:typed_data';

/// Whether this platform keeps downloaded files on disk.
const bool filesOnDisk = false;

/// Whether this is Android or iOS.
bool get isMobile => false;

Future<String> applicationSupportPath() =>
    throw UnsupportedError('No files on the web');

Future<Uint8List> readFileBytes(String path) =>
    throw UnsupportedError('No files on the web');

bool fileExists(String path) => throw UnsupportedError('No files on the web');

Future<String> writeDemoFile(String name, int size, {bool corrupt = false}) =>
    throw UnsupportedError('No files on the web');

/// Not measurable from a page.
int currentRss() => 0;
