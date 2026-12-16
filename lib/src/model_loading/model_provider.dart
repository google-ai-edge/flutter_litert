/// Where a package gets its model files: the app's bundled assets, a
/// download, both, or the app's own loader.
///
/// Each package exposes a subclass (such as `MyModels`) with the four
/// constructors; its detectors call [ModelProvider.load].
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'model_cache.dart';
import 'model_errors.dart';
import 'model_fetch.dart';
import 'model_http.dart';
import 'model_manifest.dart';
import 'model_progress.dart';

enum _Mode { bundled, download, bundledThenDownload, custom }

/// Loads a package's model files in one of four modes.
///
/// Subclasses add the package's manifest and exception type.
abstract class ModelProvider {
  /// Reads files from the app's assets only; never uses the network.
  ///
  /// Without [directory], each file comes from its default folder
  /// ([ModelManifest.bundledDirectoryOf]; a file of another package from
  /// that package's folder, then from [ModelManifest.bundledDirectory]).
  /// With [directory], every file comes from that one folder.
  ModelProvider.bundled(this.manifest, {String? directory, AssetBundle? bundle})
    : _mode = _Mode.bundled,
      _directory = directory == null ? null : _trimSlash(directory),
      _bundle = bundle,
      _hosts = null,
      allowedModels = null,
      _cacheDirectory = null,
      _downloader = null,
      _onCacheWriteFailed = null,
      _custom = null;

  /// Downloads files on first use and caches them.
  ///
  /// [hosts] replace the default hosts (spread the package's `defaultHosts`
  /// to keep them as fallbacks). [allowedModels], when given, is the only
  /// set of files this provider ever downloads; any other file fails with
  /// [ModelErrorReason.notAllowed] without touching the network, also when
  /// a copy of it is in the download cache already. [fetcher]
  /// performs every HTTP GET (default: [ModelFetcher.platform], `dart:io`
  /// natively and the browser's `fetch` on the web).
  ///
  /// [headerTimeout] (default: [timeout]) is the longest wait for a host's
  /// response headers, counted from the start of a request, so connecting
  /// is part of it; [timeout] is the longest silence after that, between
  /// two chunks of a file. With the default [fetcher] on native platforms,
  /// [timeout] is also the longest wait for a connection, so a host that
  /// cannot be reached fails after the shorter of the two. On the web,
  /// [onCacheWriteFailed] receives a file the browser refused to store (a
  /// full quota, or no Cache Storage on this page): it is then kept in
  /// memory for this page only (default: a line in the app's log).
  ///
  /// On native platforms a download streams into a `.part` file in the cache
  /// folder, next to the final file, and is renamed into place once its
  /// SHA-256 is verified, so a large file is never held whole in memory
  /// while it downloads; a cut download resumes where it stopped when the
  /// host supports HTTP ranges.
  ModelProvider.download(
    this.manifest, {
    List<String>? hosts,
    Set<String>? allowedModels,
    String? cacheDirectory,
    int attemptsPerHost = 3,
    Duration timeout = const Duration(seconds: 30),
    ModelFetcher? fetcher,
    Duration? headerTimeout,
    void Function(String file, Object error)? onCacheWriteFailed,
  }) : _mode = _Mode.download,
       _directory = null,
       _bundle = null,
       _hosts = hosts == null ? null : List.unmodifiable(hosts),
       allowedModels = _checkAllowed(manifest, allowedModels),
       _cacheDirectory = cacheDirectory,
       _downloader = ModelDownloader(
         fetcher: fetcher,
         attemptsPerHost: attemptsPerHost,
         timeout: timeout,
         headerTimeout: headerTimeout,
         retryDelay: debugRetryDelay,
       ),
       _onCacheWriteFailed = onCacheWriteFailed,
       _custom = null;

  /// Uses the bundled copy of a file when the app has one, and downloads
  /// the others (only those in [allowedModels], when given). [directory]
  /// works as in [ModelProvider.bundled], the other parameters as in
  /// [ModelProvider.download].
  ModelProvider.bundledThenDownload(
    this.manifest, {
    String? directory,
    AssetBundle? bundle,
    List<String>? hosts,
    Set<String>? allowedModels,
    String? cacheDirectory,
    int attemptsPerHost = 3,
    Duration timeout = const Duration(seconds: 30),
    ModelFetcher? fetcher,
    Duration? headerTimeout,
    void Function(String file, Object error)? onCacheWriteFailed,
  }) : _mode = _Mode.bundledThenDownload,
       _directory = directory == null ? null : _trimSlash(directory),
       _bundle = bundle,
       _hosts = hosts == null ? null : List.unmodifiable(hosts),
       allowedModels = _checkAllowed(manifest, allowedModels),
       _cacheDirectory = cacheDirectory,
       _downloader = ModelDownloader(
         fetcher: fetcher,
         attemptsPerHost: attemptsPerHost,
         timeout: timeout,
         headerTimeout: headerTimeout,
         retryDelay: debugRetryDelay,
       ),
       _onCacheWriteFailed = onCacheWriteFailed,
       _custom = null;

  /// Gets every file from [load] (the app's own storage, authentication or
  /// server). The bytes are used as returned.
  ModelProvider.custom(
    this.manifest,
    Future<Uint8List> Function(String file) load,
  ) : _mode = _Mode.custom,
      _directory = null,
      _bundle = null,
      _hosts = null,
      allowedModels = null,
      _cacheDirectory = null,
      _downloader = null,
      _onCacheWriteFailed = null,
      _custom = load;

  /// The wait before the first retry at a host (then doubled). Tests may
  /// shorten it before creating a provider.
  @visibleForTesting
  static Duration debugRetryDelay = const Duration(seconds: 1);

  /// The package's files and hosts.
  final ModelManifest manifest;

  /// The only files this provider downloads, takes from the download cache
  /// or imports into it, or null for all of them. It does not restrict
  /// bundled files.
  final Set<String>? allowedModels;

  final _Mode _mode;

  /// The one folder every bundled file comes from, or null for each file's
  /// default folder.
  final String? _directory;
  final AssetBundle? _bundle;
  final List<String>? _hosts;
  final String? _cacheDirectory;
  final ModelDownloader? _downloader;
  final void Function(String file, Object error)? _onCacheWriteFailed;
  final Future<Uint8List> Function(String file)? _custom;

  final Map<String, ModelCache> _caches = {};
  final Map<String, Future<Uint8List>> _inFlight = {};
  final Map<String, Future<String>> _inFlightFiles = {};

  /// The progress of the running download of each file, for every call
  /// that waits for it.
  final Map<String, _SharedProgress> _progress = {};

  /// A `.part` file not written to for this long was left by a process
  /// that died mid-download, and is deleted before a new download of the
  /// same file starts.
  static const Duration _stalePartAge = Duration(hours: 1);

  /// How long the resumable `.part` file of a download that did not finish
  /// is kept for a later run to continue. Long enough for an app that is
  /// opened again only days later (or waits for Wi-Fi) to keep what it has;
  /// it holds at most one partial copy per file version, so nothing piles
  /// up meanwhile, and a part for an older version goes at once.
  static const Duration _resumablePartAge = Duration(days: 7);

  /// Whether downloads stream into files (every native platform) rather
  /// than memory (the web).
  static bool get _files => ModelCache.supportsFiles;

  AssetBundle get _assets => _bundle ?? rootBundle;

  bool get _downloads =>
      _mode == _Mode.download || _mode == _Mode.bundledThenDownload;

  bool get _hasBundle =>
      _mode == _Mode.bundled || _mode == _Mode.bundledThenDownload;

  /// Creates the package's exception type.
  @protected
  ModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  });

  /// The URLs this provider tries for [file], in order (none for the
  /// bundled and custom modes).
  List<ModelSource> sourcesFor(String file) => _downloads
      ? manifest.sources(file, web: kIsWeb, hosts: _hosts)
      : const [];

  /// Returns the bytes of [file]. Called by the package's detectors.
  ///
  /// Throws the package's model exception when the file cannot be loaded,
  /// and [ArgumentError] for a file the package does not have.
  Future<Uint8List> load(String file) async {
    final entry = manifest.require(file);
    switch (_mode) {
      case _Mode.custom:
        return _custom!(file);
      case _Mode.bundled:
        final bytes = await _loadBundled(file);
        if (bytes != null) return bytes;
        throw _notBundled(file);
      case _Mode.bundledThenDownload:
        final bytes = await _loadBundled(file);
        if (bytes != null) return bytes;
        return _loadDownloaded(entry, bundledFirst: true);
      case _Mode.download:
        return _loadDownloaded(entry, bundledFirst: false);
    }
  }

  /// The files among [files] that are not available ([isAvailable]):
  /// neither bundled nor cached, or not in [allowedModels]. [load] would
  /// download them, or fail (in the bundled mode, and for a file that is
  /// not allowed). Always empty in the custom mode. Never uses the network.
  Future<List<String>> missing(Iterable<String> files) async {
    final names = _checkNames(files);
    final result = <String>[];
    for (final name in names) {
      if (!await isAvailable(name)) result.add(name);
    }
    return result;
  }

  /// Makes [files] available without loading them into a detector:
  /// downloads and caches those that are [missing], reporting the overall
  /// progress to [onProgress].
  ///
  /// Every file is checked first, before anything is downloaded: a file
  /// that is not in [allowedModels] (and not bundled) fails with
  /// [ModelErrorReason.notAllowed], also when a copy of it is in the
  /// cache, and, in the bundled mode, a missing file fails with
  /// [ModelErrorReason.notBundled]. [onProgress] always receives a last
  /// event with a fraction of 1.0 on success.
  ///
  /// A file that another call ([load], [loadFile] or [download]) is
  /// downloading already is not fetched again: this call waits for that
  /// download, and [onProgress] follows it from the bytes it has so far.
  ///
  /// An error thrown by [onProgress] comes out of this call as it is.
  /// Thrown while bytes arrive, it also stops the download of that file:
  /// nothing is retried, every other call that waits for the same download
  /// fails with the same error, and on native platforms the bytes received
  /// stay for the next try.
  Future<void> download(
    Iterable<String> files, {
    ModelDownloadProgressCallback? onProgress,
  }) async {
    final names = _checkNames(files);
    final todo = await missing(names);
    for (final name in todo) {
      if (_mode == _Mode.bundled) throw _notBundled(name);
      if (!_isAllowed(name)) throw _notAllowed(name, bundledFirst: _hasBundle);
    }
    final total = todo.fold<int>(
      0,
      (sum, name) => sum + manifest.require(name).sizeBytes,
    );
    if (todo.isEmpty) {
      onProgress?.call(
        ModelDownloadProgress(
          file: names.isEmpty ? '' : names.last,
          fileIndex: 0,
          fileCount: 0,
          fileBytes: 0,
          fileTotal: 0,
          bytes: 0,
          totalBytes: 0,
        ),
      );
      return;
    }
    var done = 0;
    for (var i = 0; i < todo.length; i++) {
      final entry = manifest.require(todo[i]);
      final size = entry.sizeBytes;
      final report = _reporter(entry, i, todo.length, done, total, onProgress);
      final onBytes = report == null ? null : _throttle(report, size);
      if (_files) {
        // Nothing to hand back: the file is only made available.
        await _loadFile(entry, bundledFirst: _hasBundle, onBytes: onBytes);
      } else {
        await _loadDownloaded(
          entry,
          bundledFirst: _hasBundle,
          onBytes: onBytes,
        );
      }
      report?.call(size);
      done += size;
    }
  }

  /// Returns the path of [file] in the cache, downloading it first when it
  /// is not there, so the app can open it as a file (for example with
  /// `Interpreter.fromFile`) without ever holding it whole in memory.
  ///
  /// For the download and bundledThenDownload modes on native platforms.
  /// The file is verified against its SHA-256 once; a stamp next to it then
  /// lets later calls skip hashing it again while its size and modification
  /// time are unchanged. [onProgress] works as in [download] (with one
  /// file) and receives a last event with a fraction of 1.0 on success;
  /// it also follows a download of [file] that another call started.
  ///
  /// Throws the package's model exception when the file cannot be
  /// downloaded or stored, [UnsupportedError] on the web, in the bundled
  /// and custom modes and for a file this app bundles (a bundled asset has
  /// no file path; use [load]), and [ArgumentError] for a file the package
  /// does not have.
  Future<String> loadFile(
    String file, {
    ModelDownloadProgressCallback? onProgress,
  }) async {
    final entry = manifest.require(file);
    if (!_files) {
      throw UnsupportedError(
        'loadFile($file): model files have no path on the web; use load().',
      );
    }
    if (!_downloads) {
      throw UnsupportedError(
        'loadFile($file) needs ${manifest.modelsClass}.download() or '
        '${manifest.modelsClass}.bundledThenDownload(); use load() here.',
      );
    }
    if (_hasBundle && await _isBundled(file)) {
      throw UnsupportedError(
        'loadFile($file): this app bundles $file, and a bundled asset has no '
        'file path; use load().',
      );
    }
    if (!_isAllowed(file)) throw _notAllowed(file, bundledFirst: _hasBundle);
    final size = entry.sizeBytes;
    final report = _reporter(entry, 0, 1, 0, size, onProgress);
    final path = await _loadFile(
      entry,
      bundledFirst: _hasBundle,
      onBytes: report == null ? null : _throttle(report, size),
    );
    report?.call(size);
    return path;
  }

  /// Puts a copy of [file] that the app downloaded itself (for example with
  /// a system download manager that runs in the background) into the cache,
  /// after checking its size and SHA-256. Returns its path in the cache;
  /// [load] and [loadFile] then use it without the network.
  ///
  /// The file at [path] is moved (copied when it is on another volume, or
  /// when [keepSource] is true). A file with the wrong SHA-256 is left where
  /// it is and fails with [ModelErrorReason.checksumMismatch].
  ///
  /// For the download and bundledThenDownload modes on native platforms;
  /// throws [UnsupportedError] elsewhere, and [ArgumentError] when there is
  /// no file at [path] or the package has no file named [file]. A file
  /// that is not in [allowedModels] fails with
  /// [ModelErrorReason.notAllowed] and is left where it is.
  Future<String> importFile(
    String file,
    String path, {
    bool keepSource = false,
  }) async {
    final entry = manifest.require(file);
    if (!_files || !_downloads) {
      throw UnsupportedError(
        'importFile($file) needs ${manifest.modelsClass}.download() or '
        '${manifest.modelsClass}.bundledThenDownload() on a native platform.',
      );
    }
    if (!_isAllowed(file)) throw _notAllowed(file, bundledFirst: false);
    final cache = _cacheOf(entry);
    final hashed = await cache.hashOf(path);
    if (hashed == null) {
      throw ArgumentError.value(path, 'path', 'No such file');
    }
    final (size, actual) = hashed;
    final expected = entry.sha256.toLowerCase();
    if (size != entry.sizeBytes || actual != expected) {
      final attempts = List<ModelAttempt>.unmodifiable([
        ModelAttempt(
          host: 'import',
          reason: ModelErrorReason.checksumMismatch,
          detail:
              'SHA-256 mismatch: expected $expected, got $actual '
              '($size bytes, expected ${entry.sizeBytes}).',
        ),
      ]);
      throw createException(
        reason: ModelErrorReason.checksumMismatch,
        file: file,
        attempts: attempts,
        message:
            '$file: the file to import ($path) is not the one this version '
            'of ${manifest.package} expects: $size bytes with SHA-256 '
            '$actual, expected ${entry.sizeBytes} bytes with SHA-256 '
            '$expected. It was left in place. Download it again from '
            '${sourcesFor(file).map((s) => s.uri).join(' or ')}.',
      );
    }
    try {
      return await cache.commit(
        file,
        path,
        sha256: expected,
        keepSource: keepSource,
      );
    } on Exception catch (e) {
      throw _cacheWriteFailed(file, const [], e, stage: 'imported');
    }
  }

  /// Whether [file] is available without the network: bundled (bundled
  /// modes) or in the cache with the right SHA-256 (download modes). A
  /// file that is not in [allowedModels] is not available from the cache,
  /// whatever the cache holds: [load] refuses it.
  /// Always true in the custom mode.
  Future<bool> isAvailable(String file) async {
    final entry = manifest.require(file);
    if (_mode == _Mode.custom) return true;
    if (_hasBundle && await _isBundled(file)) return true;
    if (!_downloads || !_isAllowed(file)) return false;
    if (_files) return await _verifiedPath(entry) != null;
    return await _readCache(entry) != null;
  }

  /// Removes the cached copy of [file], if any. Bundled files are never
  /// removed.
  Future<void> remove(String file) async {
    final entry = manifest.require(file);
    if (!_downloads) return;
    await _cacheOf(entry).delete(file);
  }

  /// Removes the cached copies of this package's own model files, and any
  /// partial download of them: one left by a crash, and one kept so that a
  /// download can continue after a restart (with its record and claims),
  /// except a part that a running download still holds. On Windows, when no
  /// `cacheDirectory:` was passed, this also removes the package's own model
  /// files that earlier releases cached under the roaming AppData (and any
  /// folders they leave empty).
  ///
  /// Nothing else is ever deleted: not the other files of a folder passed
  /// as `cacheDirectory:` (it may be the app's own folder), not the files
  /// this package uses from another package (that package and the app may
  /// still need them; [remove] deletes one by name), and never a bundled
  /// file.
  Future<void> clearCache() async {
    if (!_downloads) return;
    final own = <ModelCache, List<String>>{};
    for (final entry in manifest.files) {
      if (entry.package != manifest.package) continue;
      own.putIfAbsent(_cacheOf(entry), () => []).add(entry.name);
    }
    for (final MapEntry(key: cache, value: names) in own.entries) {
      await cache.clear(names);
      await cache.clearLegacy(names);
    }
  }

  /// The folder [file] is cached in (null on the web, which uses Cache
  /// Storage, and in the bundled and custom modes).
  @visibleForTesting
  Future<String?> debugCacheDirectory(String file) async {
    final entry = manifest.require(file);
    if (!_downloads) return null;
    return _cacheOf(entry).directoryPath();
  }

  Future<Uint8List> _loadDownloaded(
    ModelFile entry, {
    required bool bundledFirst,
    void Function(int received)? onBytes,
  }) {
    final name = entry.name;
    if (!_isAllowed(name)) {
      return Future.error(_notAllowed(name, bundledFirst: bundledFirst));
    }
    final pending = _inFlight[name];
    if (pending != null) {
      // The download that is running reports to this caller too.
      _progress[name]?.add(onBytes);
      return pending;
    }
    // On native platforms the download itself is shared in _loadFile, and
    // its progress with it.
    final shared = _files ? null : (_progress[name] = _SharedProgress());
    shared?.add(onBytes);
    final future = _fetchAndCache(
      entry,
      bundledFirst,
      shared == null ? onBytes : shared.report,
    );
    _inFlight[name] = future;
    // A block body on purpose: returning the removed future from the
    // callback would make whenComplete wait for itself forever.
    future.whenComplete(() {
      _inFlight.remove(name);
      if (shared != null) _progress.remove(name);
    }).ignore();
    return future;
  }

  Future<Uint8List> _fetchAndCache(
    ModelFile entry,
    bool bundledFirst,
    void Function(int received)? onBytes,
  ) async {
    final name = entry.name;
    if (_files) {
      // Stream into the cache, then read the verified file once.
      await _loadFile(entry, bundledFirst: bundledFirst, onBytes: onBytes);
      final Uint8List? bytes;
      try {
        bytes = await _cacheOf(entry).read(name);
      } on Exception catch (e) {
        throw _cacheWriteFailed(name, const [], e, stage: 'read');
      }
      if (bytes == null || bytes.length != entry.sizeBytes) {
        throw _cacheWriteFailed(
          name,
          const [],
          StateError('the cached file vanished or changed size'),
          stage: 'read',
        );
      }
      return bytes;
    }
    final cached = await _readCache(entry);
    if (cached != null) return cached;
    final prefix = [if (bundledFirst) ..._bundleAttempts(name)];
    final Uint8List bytes;
    try {
      bytes = await _downloader!.fetch(
        entry,
        sourcesFor(name),
        onBytes: onBytes,
      );
    } on ModelFetchFailure catch (failure) {
      final attempts = List<ModelAttempt>.unmodifiable([
        ...prefix,
        ...failure.attempts,
      ]);
      final reason = failure.reason;
      throw createException(
        reason: reason,
        file: name,
        attempts: attempts,
        message: _downloadMessage(name, reason, attempts),
      );
    }
    try {
      // On the web a refused write keeps the bytes in memory and is
      // reported to onCacheWriteFailed; it does not throw.
      await _cacheOf(entry).write(name, bytes);
    } catch (e) {
      throw _cacheWriteFailed(name, prefix, e, stage: 'downloaded');
    }
    return bytes;
  }

  /// The single download of [entry] into the cache as a file (native
  /// platforms): shared by every caller while it runs.
  Future<String> _loadFile(
    ModelFile entry, {
    required bool bundledFirst,
    void Function(int received)? onBytes,
  }) {
    final name = entry.name;
    if (!_isAllowed(name)) {
      return Future.error(_notAllowed(name, bundledFirst: bundledFirst));
    }
    final pending = _inFlightFiles[name];
    if (pending != null) {
      // The download that is running reports to this caller too.
      _progress[name]?.add(onBytes);
      return pending;
    }
    final shared = _progress[name] = _SharedProgress();
    shared.add(onBytes);
    final future = _fetchToFile(entry, bundledFirst, shared);
    _inFlightFiles[name] = future;
    // A block body on purpose, as in _loadDownloaded.
    future.whenComplete(() {
      _inFlightFiles.remove(name);
      _progress.remove(name);
    }).ignore();
    return future;
  }

  /// Downloads [entry] into a `.part` file, verifying it as it streams in,
  /// and renames it into place. Returns the cached path.
  Future<String> _fetchToFile(
    ModelFile entry,
    bool bundledFirst,
    _SharedProgress progress,
  ) async {
    final name = entry.name;
    final cached = await _verifiedPath(entry);
    if (cached != null) return cached;
    final prefix = [if (bundledFirst) ..._bundleAttempts(name)];
    final cache = _cacheOf(entry);
    final sources = sourcesFor(name);
    final ModelPartSink part;
    ModelHeldPrefix? held;
    try {
      await cache.removeStaleParts(
        name,
        _stalePartAge,
        sha256: entry.sha256,
        resumableAge: _resumablePartAge,
      );
      // The part a closed or killed app left behind, when no other
      // download holds it; otherwise a part of this download's own.
      final resumable = await cache.openResumablePart(
        name,
        sha256: entry.sha256,
        size: entry.sizeBytes,
      );
      if (resumable == null) {
        part = await cache.openPart(name);
      } else {
        part = resumable;
        final origin = resumable.origin;
        if (resumable.length > 0) {
          try {
            if (origin != null &&
                _downloader!.canResume &&
                sources.any((s) => s.uri == origin.uri)) {
              held = ModelHeldPrefix(
                uri: origin.uri,
                validator: origin.validator,
                hash: await resumable.hashHeld(),
              );
            } else {
              await resumable.reset();
            }
          } catch (_) {
            // Its bytes cannot be read, or cannot be dropped: nothing a
            // later try could continue. Let go of it, so that the next try
            // starts a new one.
            await _discard(resumable);
            rethrow;
          }
        }
      }
    } on Exception catch (e) {
      throw _cacheWriteFailed(name, prefix, e, stage: 'started');
    }
    final resumable = part is ModelResumablePartSink ? part : null;
    if (held != null) {
      // Progress starts at the bytes on disk.
      try {
        progress.report(part.length);
      } catch (_) {
        // The app's own callback threw. The part is as good as it was:
        // release it for the next try, and let the error through as it is.
        await _keep(resumable!);
        rethrow;
      }
    }
    try {
      await _downloader!.fetchInto(
        entry,
        sources,
        part,
        onBytes: progress.report,
        held: held,
        onStart: resumable?.recordStart,
      );
    } on ModelFetchFailure catch (failure) {
      if (resumable != null &&
          failure.reason != ModelErrorReason.checksumMismatch) {
        // Kept for the next try, in this run or a later one.
        await _keep(resumable);
      } else {
        await _discard(part);
      }
      final attempts = List<ModelAttempt>.unmodifiable([
        ...prefix,
        ...failure.attempts,
      ]);
      final reason = failure.reason;
      throw createException(
        reason: reason,
        file: name,
        attempts: attempts,
        message: _downloadMessage(name, reason, attempts),
      );
    } catch (e) {
      if (identical(e, progress.error)) {
        // The app's own progress callback threw, not the download. The
        // bytes received are good: they stay for the next try, and the
        // error goes to the caller as it is.
        if (resumable != null) {
          await _keep(resumable);
        } else {
          await _discard(part);
        }
        rethrow;
      }
      await _discard(part);
      if (e is! Exception) rethrow;
      // Writing the .part file failed (a full disk).
      throw _cacheWriteFailed(name, prefix, e, stage: 'downloading');
    }
    try {
      await part.close();
      final path = await cache.commit(
        name,
        part.path,
        sha256: entry.sha256.toLowerCase(),
      );
      await resumable?.finish();
      return path;
    } catch (e) {
      await _discard(part);
      if (e is! Exception) rethrow;
      throw _cacheWriteFailed(name, prefix, e, stage: 'downloaded');
    }
  }

  static Future<void> _keep(ModelResumablePartSink part) async {
    try {
      await part.keep();
    } catch (_) {
      await _discard(part);
    }
  }

  static Future<void> _discard(ModelPartSink part) async {
    try {
      await part.discard();
    } catch (_) {
      // Removed with the next download's stale-part cleanup.
    }
  }

  /// The path of the cached copy of [entry] when it is there with the right
  /// size and SHA-256 (native platforms). A copy without a matching stamp
  /// is hashed once (streamed) and stamped; a wrong copy is deleted.
  Future<String?> _verifiedPath(ModelFile entry) async {
    final cache = _cacheOf(entry);
    final name = entry.name;
    final expected = entry.sha256.toLowerCase();
    try {
      final path = await cache.pathOf(name);
      if (await cache.isStamped(name, expected, entry.sizeBytes)) return path;
      final hashed = await cache.hashOf(path);
      if (hashed == null) return null;
      if (hashed.$1 == entry.sizeBytes && hashed.$2 == expected) {
        await cache.stamp(name, expected);
        return path;
      }
    } catch (_) {
      return null;
    }
    try {
      await cache.delete(name);
    } catch (_) {
      // The next successful download replaces it anyway.
    }
    return null;
  }

  ModelException _cacheWriteFailed(
    String file,
    List<ModelAttempt> prefix,
    Object error, {
    required String stage,
  }) {
    final attempts = List<ModelAttempt>.unmodifiable([
      ...prefix,
      ModelAttempt(
        host: 'cache',
        reason: ModelErrorReason.cacheWriteFailed,
        detail: '$error',
      ),
    ]);
    final what = switch (stage) {
      'downloaded' => 'downloaded and verified, but it could not be stored',
      'imported' => 'verified, but it could not be moved',
      'read' => 'stored, but it could not be read back from',
      'started' => 'could not be downloaded: no file can be created',
      _ => 'could not be written while downloading',
    };
    return createException(
      reason: ModelErrorReason.cacheWriteFailed,
      file: file,
      attempts: attempts,
      message:
          '$file: $what in the cache: $error\n'
          'Free some storage, or pass a writable folder as cacheDirectory: '
          'to ${manifest.modelsClass}.download() or '
          '${manifest.modelsClass}.bundledThenDownload().',
    );
  }

  /// A progress callback for one file of a [download] or [loadFile] call,
  /// or null without [onProgress].
  static void Function(int received)? _reporter(
    ModelFile entry,
    int index,
    int count,
    int done,
    int total,
    ModelDownloadProgressCallback? onProgress,
  ) {
    if (onProgress == null) return null;
    final size = entry.sizeBytes;
    return (received) {
      final fileBytes = received > size ? size : received;
      onProgress(
        ModelDownloadProgress(
          file: entry.name,
          fileIndex: index,
          fileCount: count,
          fileBytes: fileBytes,
          fileTotal: size,
          bytes: done + fileBytes,
          totalBytes: total,
        ),
      );
    };
  }

  /// Passes on at most one byte count per 0.5 % of [size] or per 100 ms
  /// (a large file arrives in tens of thousands of chunks), plus every
  /// count that goes back (a restarted download) and the last one.
  static void Function(int received) _throttle(
    void Function(int received) report,
    int size,
  ) {
    final step = size ~/ 200 < 1 ? 1 : size ~/ 200;
    final clock = Stopwatch()..start();
    var last = -1;
    var lastMs = 0;
    return (received) {
      final now = clock.elapsedMilliseconds;
      if (last >= 0 &&
          received >= last &&
          received - last < step &&
          received < size &&
          now - lastMs < 100) {
        return;
      }
      last = received;
      lastMs = now;
      report(received);
    };
  }

  Future<Uint8List?> _readCache(ModelFile entry) async {
    final cache = _cacheOf(entry);
    final Uint8List? bytes;
    try {
      bytes = await cache.read(entry.name);
    } catch (_) {
      return null;
    }
    if (bytes == null) return null;
    if (bytes.length != entry.sizeBytes ||
        sha256Hex(bytes) != entry.sha256.toLowerCase()) {
      try {
        await cache.delete(entry.name);
      } catch (_) {
        // The next successful download overwrites the entry anyway.
      }
      return null;
    }
    return bytes;
  }

  ModelCache _cacheOf(ModelFile entry) {
    final custom = _cacheDirectory;
    final key = custom ?? '${entry.package}/${entry.version}';
    return _caches.putIfAbsent(key, () {
      final cache = ModelCache(
        packageName: entry.package,
        releaseTag: entry.version,
        directory: custom,
        onWriteFailed: _onCacheWriteFailed ?? _logCacheWriteFailure,
      );
      if (custom == null && entry.package == manifest.package) {
        // Releases before the cache moved to %LOCALAPPDATA% cached in the
        // roaming AppData on Windows: remove those copies, once per process.
        // Only this package's own files, by name; does nothing elsewhere.
        if (_legacyCleared.add(entry.package)) {
          unawaited(cache.clearLegacy(_ownFileNames()));
        }
      }
      return cache;
    });
  }

  static final Set<String> _legacyCleared = {};

  List<String> _ownFileNames() => [
    for (final f in manifest.files)
      if (f.package == manifest.package) f.name,
  ];

  static void _logCacheWriteFailure(String file, Object error) {
    debugPrint(
      'Model cache: $file could not be stored in the browser cache '
      '($error); it is kept in memory until the page is reloaded, then '
      'downloaded again.',
    );
  }

  /// The folders a bundled [file] is looked for in, in order: [_directory]
  /// alone when set, else the file's default folder and then the package's
  /// own folder.
  List<String> _bundleFolders(String file) {
    final directory = _directory;
    if (directory != null) return [directory];
    final primary = manifest.bundledDirectoryOf(file);
    return [
      primary,
      if (primary != manifest.bundledDirectory) manifest.bundledDirectory,
    ];
  }

  List<ModelAttempt> _bundleAttempts(String file) => [
    for (final folder in _bundleFolders(file))
      ModelAttempt(
        host: 'bundle',
        reason: ModelErrorReason.notBundled,
        detail: '$folder/$file is not in the app bundle.',
      ),
  ];

  Future<Uint8List?> _loadBundled(String file) async {
    for (final folder in _bundleFolders(file)) {
      final bytes = await _loadAsset('$folder/$file');
      if (bytes != null) return bytes;
    }
    return null;
  }

  Future<Uint8List?> _loadAsset(String path) async {
    final ByteData data;
    try {
      data = await _assets.load(path);
    } catch (_) {
      return null;
    }
    if (data.lengthInBytes == 0) return null;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<Set<String>?>? _bundledAssets;

  Future<Set<String>?> _loadBundledAssets() async {
    try {
      final assetManifest = await AssetManifest.loadFromAssetBundle(_assets);
      return assetManifest.listAssets().toSet();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isBundled(String file) async {
    final listed = await (_bundledAssets ??= _loadBundledAssets());
    if (listed != null) {
      return _bundleFolders(file).any((f) => listed.contains('$f/$file'));
    }
    return await _loadBundled(file) != null;
  }

  bool _isAllowed(String file) => allowedModels?.contains(file) ?? true;

  List<String> _checkNames(Iterable<String> files) {
    final names = <String>[];
    for (final name in files) {
      manifest.require(name);
      if (!names.contains(name)) names.add(name);
    }
    return names;
  }

  ModelException _notBundled(String file) {
    final folders = _bundleFolders(file);
    final folder = folders.first;
    // download_models writes the file to its default folder unless told
    // otherwise with --out.
    final defaultDirectory = folder == manifest.bundledDirectoryOf(file);
    final owner = manifest.require(file).package;
    final shared = defaultDirectory && owner != manifest.package
        ? '\n$file is a file of $owner, so $folder/ is shared with that '
              'package: an app that uses both bundles the file once.'
        : '';
    final where = folders.length == 1
        ? '$folder/$file is not'
        : 'neither ${folders.map((f) => '$f/$file').join(' nor ')} is';
    return createException(
      reason: ModelErrorReason.notBundled,
      file: file,
      attempts: List.unmodifiable(_bundleAttempts(file)),
      message:
          '$file: no bundled copy ($where an asset of this app).\n'
          'Bundle it: run `${manifest.downloadCommand([file])}'
          '${defaultDirectory ? '' : ' --out $folder'}` in the app '
          'folder (or `dart run ${manifest.package}:download_models` to '
          'bundle every file your code uses), make sure pubspec.yaml lists '
          'the folder under flutter: assets:\n'
          '    - $folder/\n'
          'then rebuild the app (a hot reload does not add assets). Or '
          'download it at run time with ${manifest.modelsClass}.download() '
          'or ${manifest.modelsClass}.bundledThenDownload().$shared',
    );
  }

  ModelException _notAllowed(String file, {required bool bundledFirst}) {
    final attempts = [
      if (bundledFirst) ..._bundleAttempts(file),
      ModelAttempt(
        host: 'allowedModels',
        reason: ModelErrorReason.notAllowed,
        detail: '$file is not in allowedModels.',
      ),
    ];
    return createException(
      reason: ModelErrorReason.notAllowed,
      file: file,
      attempts: List.unmodifiable(attempts),
      message:
          '$file: ${bundledFirst ? 'no bundled copy, and it is ' : ''}'
          'excluded by this app (not in allowedModels), so it is never '
          'downloaded.\n'
          'Add it to allowedModels, bundle it with '
          '`${manifest.downloadCommand([file])}`, or use an option that '
          'does not need it.',
    );
  }

  String _downloadMessage(
    String file,
    ModelErrorReason reason,
    List<ModelAttempt> attempts,
  ) {
    final summary = summarizeAttempts(attempts);
    final bundle =
        'To avoid the network, bundle it: `${manifest.downloadCommand([file])}` '
        'and use ${manifest.modelsClass}.bundled().';
    final String fix;
    if (reason == ModelErrorReason.httpError && attempts.any(isConnectionCut)) {
      fix =
          'The host answered, but the connection was cut before the file '
          'was complete${_downloader!.maxResumesPerHost > 0 ? ', also after resuming' : ''} '
          '(a proxy, firewall or unstable network that drops long '
          'downloads). Try again on a steadier network, or download the file '
          'with the system\'s download manager and hand it over with '
          'importFile(). $bundle';
      return '$file: $summary.\n$fix';
    }
    switch (reason) {
      case ModelErrorReason.offline || ModelErrorReason.timeout:
        fix = kIsWeb
            ? 'Check that the browser is online and that every host sends '
                  'CORS headers (GitHub release downloads do not; '
                  '${manifest.modelsClass}.defaultHosts on the web do). '
                  '$bundle'
            : 'Check that the device is online. Android release builds '
                  'need <uses-permission '
                  'android:name="android.permission.INTERNET"/> in '
                  'AndroidManifest.xml; macOS apps need the '
                  'com.apple.security.network.client entitlement in '
                  'DebugProfile.entitlements and Release.entitlements. '
                  '$bundle';
      case ModelErrorReason.checksumMismatch:
        fix =
            'A host served bytes whose SHA-256 differs from the one this '
            'version of ${manifest.package} expects (a wrong, stale or '
            'corrupted mirror, or a captive portal). Check your hosts. '
            '$bundle';
      case ModelErrorReason.notFound:
        fix =
            'No host has the file. If you set hosts, check that each one '
            'serves <host>/$file, or keep the defaults by spreading '
            '${manifest.modelsClass}.defaultHosts. $bundle';
      default:
        fix = 'The hosts answered with errors; try again later. $bundle';
    }
    return '$file: $summary.\n$fix';
  }

  static String _trimSlash(String directory) =>
      directory.replaceFirst(RegExp(r'/+$'), '');

  static Set<String>? _checkAllowed(
    ModelManifest manifest,
    Set<String>? allowed,
  ) {
    if (allowed == null) return null;
    for (final name in allowed) {
      if (manifest.file(name) == null) {
        throw ArgumentError.value(
          name,
          'allowedModels',
          'Not a model file of ${manifest.package}. Known files: '
              '${manifest.files.map((f) => f.name).join(', ')}',
        );
      }
    }
    return Set.unmodifiable(allowed);
  }
}

/// The progress of one running download, passed on to every call that
/// waits for that download: the one that started it and those that asked
/// for the same file while it ran.
class _SharedProgress {
  final List<void Function(int received)> _callbacks = [];
  int? _received;

  /// What a callback threw from [report], if one did: an error of the
  /// app's own code, which ends the download for every call that waits
  /// for it.
  Object? error;

  /// Adds the callback of one call. A call that joins after bytes were
  /// reported is told the count so far at once.
  void add(void Function(int received)? onBytes) {
    if (onBytes == null) return;
    final received = _received;
    if (received != null) onBytes(received);
    _callbacks.add(onBytes);
  }

  /// Passes [received], the bytes held so far, to every callback.
  void report(int received) {
    _received = received;
    try {
      // By index: a callback may start a call that adds another one.
      for (var i = 0; i < _callbacks.length; i++) {
        _callbacks[i](received);
      }
    } catch (e) {
      error = e;
      rethrow;
    }
  }
}
