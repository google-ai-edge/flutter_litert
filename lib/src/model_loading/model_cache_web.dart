import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'model_fetch.dart' show ModelPartSink, ModelResumablePartSink;

/// Browser model cache backed by Cache Storage (`window.caches`).
///
/// Entries live in the cache named `<packageName>-<releaseTag>`. A file
/// larger than [maxEntryBytes] is stored as several parts of at most that
/// size, plus an index entry written last, because browsers often refuse a
/// single entry of several hundred MB. Where Cache Storage is unavailable
/// (insecure origins, some private browsing modes) or rejects a write
/// (quota), files are kept in memory for the lifetime of the page instead,
/// shared by every cache with the same name, and [onWriteFailed] is called.
class ModelCache {
  /// Creates a cache. [directory] is ignored on the web. [onWriteFailed]
  /// is called when Cache Storage refuses to store a file, which is then
  /// kept in memory only (until the page is reloaded).
  ModelCache({
    required String packageName,
    required String releaseTag,
    String? directory,
    void Function(String fileName, Object error)? onWriteFailed,
  }) : _cacheName = '$packageName-$releaseTag',
       _onWriteFailed = onWriteFailed;

  /// The largest Cache Storage entry written (128 MiB); a larger file is
  /// split into parts of this size. Tests may lower it.
  static int maxEntryBytes = 128 << 20;

  /// False: the web has no files to stream into or hand out.
  static const bool supportsFiles = false;

  final String _cacheName;
  final void Function(String fileName, Object error)? _onWriteFailed;

  static final Map<String, Map<String, Uint8List>> _memoryCaches = {};

  /// The index entry of a file stored in parts: its number of parts and
  /// total size (the body is empty).
  static const String _partsHeader = 'x-model-parts';
  static const String _sizeHeader = 'x-model-size';

  Map<String, Uint8List> get _memory =>
      _memoryCaches.putIfAbsent(_cacheName, () => {});

  /// Returns the cached bytes of [fileName], or null when not cached.
  Future<Uint8List?> read(String fileName) async {
    final cache = await _open();
    if (cache != null) {
      try {
        final bytes = await _read(cache, fileName);
        if (bytes != null) return bytes;
      } catch (_) {
        // Fall back to the in-memory copy, if any.
      }
    }
    return _memory[fileName];
  }

  Future<Uint8List?> _read(web.Cache cache, String fileName) async {
    final response = await cache.match(_key(fileName)).toDart;
    if (response == null) return null;
    final parts = int.tryParse(response.headers.get(_partsHeader) ?? '');
    if (parts == null) {
      final buffer = await response.arrayBuffer().toDart;
      return buffer.toDart.asUint8List();
    }
    final size = int.tryParse(response.headers.get(_sizeHeader) ?? '');
    if (size == null || parts < 1) return null;
    final bytes = Uint8List(size);
    var at = 0;
    for (var i = 0; i < parts; i++) {
      final part = await cache.match(_partKey(fileName, i)).toDart;
      if (part == null) return null;
      final chunk = (await part.arrayBuffer().toDart).toDart.asUint8List();
      if (at + chunk.length > size) return null;
      bytes.setAll(at, chunk);
      at += chunk.length;
    }
    return at == size ? bytes : null;
  }

  /// Stores [bytes] as [fileName].
  ///
  /// When Cache Storage refuses it (quota, storage disabled), the bytes are
  /// kept in memory for this page instead and [onWriteFailed] (of the
  /// constructor) receives the error; this method still completes normally,
  /// since the file was loaded.
  Future<void> write(String fileName, Uint8List bytes) async {
    final cache = await _open();
    if (cache != null) {
      try {
        await _write(cache, fileName, bytes);
        _memory.remove(fileName);
        return;
      } catch (e) {
        // Quota exceeded or storage disabled: keep the bytes in memory.
        _memory[fileName] = bytes;
        _onWriteFailed?.call(fileName, e);
        return;
      }
    }
    _memory[fileName] = bytes;
    _onWriteFailed?.call(
      fileName,
      StateError('Cache Storage is not available on this page.'),
    );
  }

  Future<void> _write(web.Cache cache, String fileName, Uint8List bytes) async {
    // Whatever was stored before goes first, so a crash midway never leaves
    // an index that points at parts of another write.
    await _delete(cache, fileName);
    if (bytes.length <= maxEntryBytes) {
      await cache.put(_key(fileName), web.Response(bytes.toJS)).toDart;
      return;
    }
    final parts = (bytes.length + maxEntryBytes - 1) ~/ maxEntryBytes;
    try {
      for (var i = 0; i < parts; i++) {
        final start = i * maxEntryBytes;
        final end = start + maxEntryBytes < bytes.length
            ? start + maxEntryBytes
            : bytes.length;
        final chunk = Uint8List.sublistView(bytes, start, end);
        await cache.put(_partKey(fileName, i), web.Response(chunk.toJS)).toDart;
      }
      final headers = web.Headers()
        ..set(_partsHeader, '$parts')
        ..set(_sizeHeader, '${bytes.length}');
      await cache
          .put(
            _key(fileName),
            web.Response(null, web.ResponseInit(headers: headers)),
          )
          .toDart;
    } catch (_) {
      await _deleteParts(cache, fileName);
      rethrow;
    }
  }

  /// Removes [fileName] from the cache, if present.
  Future<void> delete(String fileName) async {
    _memory.remove(fileName);
    final cache = await _open();
    if (cache == null) return;
    try {
      await _delete(cache, fileName);
    } catch (_) {
      // Storage became unavailable; nothing left to delete.
    }
  }

  /// Deletes the parts of [fileName], then its index (or its single entry).
  ///
  /// The index goes last, so a delete that is cut short (the tab closes)
  /// leaves an index with parts missing, which reads as not cached, and the
  /// parts are found by their keys, not by counting up from part 0: no
  /// order of an interrupted write or delete leaves an entry that the next
  /// [_delete] of the file does not find.
  Future<void> _delete(web.Cache cache, String fileName) async {
    await _deleteParts(cache, fileName);
    await cache.delete(_key(fileName)).toDart;
  }

  /// Deletes every part of [fileName]: each entry of the cache whose key is
  /// a part key of the file, whatever its number.
  Future<void> _deleteParts(web.Cache cache, String fileName) async {
    // As the browser writes the key of an entry.
    final prefix = '${web.URL(_key(fileName).toDart).href}?part=';
    for (final request in (await cache.keys().toDart).toDart) {
      if (request.url.startsWith(prefix)) {
        await cache.delete(request).toDart;
      }
    }
  }

  /// Null: the web cache has no folder (it is the Cache Storage cache
  /// `<packageName>-<releaseTag>`).
  Future<String?> directoryPath() async => null;

  /// Nothing to do on the web: Cache Storage never moved.
  Future<void> clearLegacy(Iterable<String> fileNames) async {}

  /// Removes the files named [fileNames] (with their parts, also the parts
  /// an interrupted write or delete left); every other entry stays.
  ///
  /// The Cache Storage cache itself is deleted once it holds nothing more.
  Future<void> clear(Iterable<String> fileNames) async {
    final names = fileNames.toSet();
    if (names.isEmpty) return;
    for (final name in names) {
      _memory.remove(name);
    }
    final storage = _storage();
    if (storage == null) return;
    try {
      if (!(await storage.has(_cacheName).toDart).toDart) return;
      final cache = await storage.open(_cacheName).toDart;
      for (final name in names) {
        await _delete(cache, name);
      }
      if ((await cache.keys().toDart).toDart.isEmpty) {
        await storage.delete(_cacheName).toDart;
      }
    } catch (_) {
      // Storage became unavailable; nothing left to delete.
    }
  }

  /// Unsupported on the web ([supportsFiles] is false).
  Future<String> pathOf(String fileName) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<ModelPartSink> openPart(String fileName) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<String> commit(
    String fileName,
    String path, {
    required String sha256,
    bool keepSource = false,
  }) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<void> stamp(String fileName, String sha256) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<bool> isStamped(String fileName, String sha256, int size) =>
      _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<(int, String)?> hashOf(String path) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<int> removeStaleParts(
    String fileName,
    Duration age, {
    String? sha256,
    Duration? resumableAge,
  }) => _noFiles();

  /// Unsupported on the web ([supportsFiles] is false).
  Future<ModelResumablePartSink?> openResumablePart(
    String fileName, {
    required String sha256,
    required int size,
  }) => _noFiles();

  static Never _noFiles() =>
      throw UnsupportedError('Model files have no path on the web.');

  Future<web.Cache?> _open() async {
    final storage = _storage();
    if (storage == null) return null;
    try {
      return await storage.open(_cacheName).toDart;
    } catch (_) {
      return null;
    }
  }

  /// The Cache Storage of this page, or null where the browser hides it.
  static web.CacheStorage? _storage() {
    final caches = web.window.getProperty<JSAny?>('caches'.toJS);
    return caches.isUndefinedOrNull ? null : caches as web.CacheStorage;
  }

  /// A synthetic, never-fetched URL that identifies [fileName] in the cache.
  static JSString _key(String fileName) =>
      'https://model-cache.invalid/${Uri.encodeComponent(fileName)}'.toJS;

  /// The key of part [index] of a file stored in parts.
  static JSString _partKey(String fileName, int index) =>
      'https://model-cache.invalid/${Uri.encodeComponent(fileName)}'
              '?part=$index'
          .toJS;
}
