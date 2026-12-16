import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'model_app_folder.dart';
import 'model_fetch.dart' show ModelPartSink, ModelResumablePartSink;
import 'model_sha256.dart';
import 'model_windows_version.dart';

/// File-system model cache for Android, iOS, macOS, Linux and Windows.
///
/// Files live in [directory] when given, otherwise in
/// `<app folder>/<packageName>/<releaseTag>/`, where the app folder is the
/// one [resolveModelAppFolder] finds (on Android and iOS, the folder
/// `path_provider`'s `getApplicationSupportDirectory()` returns).
class ModelCache {
  /// Creates a cache. Nothing touches the disk until the first operation.
  ///
  /// [onWriteFailed] is for the web cache, which keeps a file in memory
  /// when the browser refuses to store it; here a failed write throws, so it
  /// is never called.
  ModelCache({
    required this.packageName,
    required this.releaseTag,
    String? directory,
    void Function(String fileName, Object error)? onWriteFailed,
  }) : _customDirectory = directory;

  /// Whether this cache stores real files, so a download can stream into
  /// one ([openPart], [commit]) and its path can be handed out. True on
  /// every native platform.
  static const bool supportsFiles = true;

  /// The Dart package whose models are cached.
  final String packageName;

  /// The release tag the cached files belong to.
  final String releaseTag;

  final String? _customDirectory;
  Future<Directory>? _directory;

  static final Random _random = Random();

  /// Returns the cached bytes of [fileName], or null when not cached.
  Future<Uint8List?> read(String fileName) async {
    try {
      return await (await _file(fileName)).readAsBytes();
    } on PathNotFoundException {
      return null;
    }
  }

  /// Stores [bytes] as [fileName].
  ///
  /// The bytes go to a uniquely named `.part` file that is then renamed into
  /// place, so a crash never leaves a truncated file under the final name and
  /// two processes writing the same file never share a `.part` file.
  Future<void> write(String fileName, Uint8List bytes) async {
    final directory = await _resolveDirectory();
    await directory.create(recursive: true);
    final target = await _file(fileName);
    final suffix = _random.nextInt(1 << 32).toRadixString(16);
    final part = File('${target.path}.$pid.$suffix.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(target.path);
    } on FileSystemException {
      if (await part.exists()) await part.delete();
      // Another writer may have renamed its copy into place first.
      if (!await target.exists()) rethrow;
    }
  }

  /// Removes [fileName] (and its verification stamp) from the cache, if
  /// present.
  Future<void> delete(String fileName) async {
    _hashed.remove(canonicalPath((await _file(fileName)).path));
    for (final name in [fileName, '$fileName$_stampSuffix']) {
      try {
        await (await _file(name)).delete();
      } on PathNotFoundException {
        // Already gone.
      }
    }
  }

  /// The suffix of the stamp file `<name>.verified` that [commit] writes
  /// next to a verified file: its SHA-256, size and modification time.
  static const String _stampSuffix = '.verified';

  /// The `.part` files this isolate has open, which [removeStaleParts] and
  /// [clear] leave alone, each as its [canonicalPath].
  static final Set<String> _openParts = {};

  /// [path] in the one form paths are compared in ([_openParts],
  /// [_heldResumables]): absolute, with `.` and `..` segments resolved and
  /// no doubled or trailing separator; on Windows also with `\` for `/` and
  /// in lower case, since file names there ignore case. So a folder passed
  /// as `dir/`, `dir/.` or `sub/../dir` is the same folder as `dir`. Links
  /// are not resolved.
  ///
  /// On Windows this is for paths written with a drive (`C:\x`, `c:/X`,
  /// which give the same form) or as a share (`\\server\share\x`). A path
  /// that starts with one separator (no drive), `C:x` (relative to that
  /// drive's current folder, read here as `C:\x`) and a `\\?\` path are not
  /// given their full form: each still has one form of its own, but not the
  /// form of the same folder written with a drive.
  ///
  /// [windows] and [current] (the folder a relative path starts from)
  /// default to this platform's; tests pass them.
  static String canonicalPath(String path, {bool? windows, String? current}) {
    final onWindows = windows ?? Platform.isWindows;
    final separator = onWindows ? r'\' : '/';
    String native(String p) => onWindows ? p.replaceAll('/', r'\') : p;
    var full = native(path);
    final rooted = onWindows
        ? RegExp(r'^(\\|[A-Za-z]:)').hasMatch(full)
        : full.startsWith('/');
    if (!rooted) {
      full = '${native(current ?? Directory.current.path)}$separator$full';
    }
    // The drive or the share of a Windows path is kept as it is.
    final root = onWindows
        ? RegExp(r'^(\\\\[^\\]+\\[^\\]+|[A-Za-z]:)?').stringMatch(full)!
        : '';
    final segments = <String>[];
    for (final segment in full.substring(root.length).split(separator)) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (segments.isNotEmpty) segments.removeLast();
      } else {
        segments.add(segment);
      }
    }
    final joined = '$root$separator${segments.join(separator)}';
    return onWindows ? joined.toLowerCase() : joined;
  }

  /// The name of the file at [path], which a folder listing returned: what
  /// follows its last separator (on Windows, `\` or `/`).
  static String _nameOf(String path) => path.substring(
    path.lastIndexOf(Platform.isWindows ? RegExp(r'[\\/]') : '/') + 1,
  );

  /// The path [fileName] has (or will have) in the cache.
  Future<String> pathOf(String fileName) async => (await _file(fileName)).path;

  /// A new, uniquely named `.part` file for [fileName], open for writing.
  ///
  /// It is named `<fileName>.<pid>.<hex>.part`, as the parts of [write].
  Future<ModelPartSink> openPart(String fileName) async {
    final directory = await _resolveDirectory();
    await directory.create(recursive: true);
    final target = await _file(fileName);
    final suffix = _random.nextInt(1 << 32).toRadixString(16);
    final part = File('${target.path}.$pid.$suffix.part');
    final raf = await part.open(mode: FileMode.write);
    _openParts.add(canonicalPath(part.path));
    return _FileSink(part, raf);
  }

  /// The `.part` file of [fileName] that outlives the app, open for
  /// writing after the bytes it already holds, or null when another
  /// download (in this isolate, another isolate or another process) holds
  /// it, or when it cannot be used (see below).
  ///
  /// It is named `<fileName>.<first 16 hex digits of sha256>.part`, so a
  /// new version of the file in the manifest never continues an old one,
  /// and a small `<part>.json` next to it records the source and server
  /// validator of its bytes ([ModelResumablePartSink.origin]). Bytes
  /// recorded for another [sha256] or [size], bytes with no record, and a
  /// file longer than [size] are dropped.
  ///
  /// Only one holder at a time, in three layers:
  ///
  /// - In this isolate, [_heldResumables]: checked and set in one step.
  /// - Between the isolates of a process, where a file lock belongs to the
  ///   whole process (Android, iOS, macOS, Linux): the claim file
  ///   `<part>.<pid>.<process instance>.lock`, created with an exclusive
  ///   create, which only one isolate can win. It holds the winner's
  ///   [_owner] and is deleted when the part is kept, discarded or
  ///   finished. Its name is this run of the process ([processInstance]),
  ///   so what an earlier run left never stands in the way.
  /// - Between processes (on Windows, where a lock belongs to a handle,
  ///   also between isolates, and no claim file is made): an exclusive
  ///   lock held for as long as the part is open — on `<part>.lock` on
  ///   POSIX, and on `<part>.json` on Windows. Keeping the POSIX lock
  ///   separate from `<part>.json` lets another isolate of the same
  ///   process read `<part>.json` and check [_recordedOwnerMayLive]
  ///   without opening and closing the locked inode (on POSIX, closing any
  ///   handle to a file drops every `fcntl` lock the whole process has on
  ///   it).
  ///
  /// The operating system drops the lock of a process that dies, so a part
  /// left by a killed app is free again, and it has finished writing it. A
  /// claim is never taken from another isolate, whatever its age: there is
  /// no way to tell that an isolate of this process is gone, and a holder
  /// that lost its claim could not give up its lock without dropping the
  /// new holder's. So when an isolate ends without giving its part up (it
  /// was killed, or the app was hot restarted, in the middle of a
  /// download), that file has no resumable part in this process until the
  /// process ends; its downloads still work, into parts of their own. The
  /// same holds where [processInstance] is not known (iOS, macOS) for a
  /// part left by a killed run when this run has that run's process id.
  ///
  /// The part, its record, its lock file and its claim are never opened
  /// through a link: with a link at one of those names this returns null.
  /// So it does, for this call only, when [processInstance] could not be
  /// read.
  Future<ModelResumablePartSink?> openResumablePart(
    String fileName, {
    required String sha256,
    required int size,
  }) async {
    final directory = await _resolveDirectory();
    await directory.create(recursive: true);
    final target = await _file(fileName);
    final sha = sha256.toLowerCase();
    final part = File('${target.path}.${sha.substring(0, 16)}.part');
    final hold = await _hold(part.path);
    if (hold == null) return null;
    try {
      final recorded = hold.recorded;
      final url = recorded['url'];
      final uri = url is String ? Uri.tryParse(url) : null;
      final validator = recorded['validator'];
      final origin =
          uri != null &&
              recorded['sha256'] == sha &&
              recorded['size'] == size &&
              (validator == null || validator is String)
          ? (uri: uri, validator: validator as String?)
          : null;
      final raf = await part.open(mode: FileMode.append);
      try {
        var length = await raf.length();
        if (origin == null || length > size) {
          await raf.truncate(0);
          length = 0;
        }
        await raf.setPosition(length);
        final sink = _ResumablePart(
          part,
          raf,
          length,
          hold,
          sha,
          size,
          length == 0 ? null : origin,
        );
        await sink._writeRecord();
        _openParts.add(hold.key);
        return sink;
      } catch (_) {
        await raf.close();
        rethrow;
      }
    } catch (_) {
      await hold.release(keep: true);
      rethrow;
    }
  }

  /// The resumable parts this isolate holds or is taking, each as its
  /// [canonicalPath]: from the start of [openResumablePart] (or of a
  /// clean-up of the part) until they are kept, discarded or finished.
  static final Set<String> _heldResumables = {};

  /// The suffix of the record next to a resumable part: `<part>.json`.
  static const String _recordSuffix = '.json';

  /// The suffix of the cross-process lock file next to a resumable part on
  /// POSIX: `<part>.lock`. Separate from `<part>.json` so reading the record
  /// never opens and closes the `fcntl`-locked inode.
  static const String _lockSuffix = '.lock';

  /// The suffix of the claim next to a resumable part, after the process
  /// id and the process instance: `<part>.<pid>.<instance>.lock`.
  static const String _claimSuffix = '.lock';

  /// Hook run in tests right before [_lockFile] is called. Null outside tests.
  static Future<void> Function()? debugBeforeLock;

  /// Hook run in tests right before [commit] renames the source into place.
  /// Null outside tests.
  static Future<void> Function()? debugBeforeCommitRename;

  /// Whether a file lock belongs to the whole process, so that the
  /// isolates of a process need the claim file to tell who holds a part.
  /// False on Windows, where a lock belongs to the handle that took it.
  static final bool _locksPerProcess = !Platform.isWindows;

  /// How long after the last write to a part (or to its record) an owner
  /// that only the record names (see [_recordedOwnerMayLive]) still counts
  /// as live.
  static const Duration _ownerLife = Duration(hours: 1);

  /// How old another process's claim must be before it is removed by the
  /// holder of the record's lock ([_Hold.release]). A younger one may
  /// belong to a process that has just created it and is about to take the
  /// lock; that takes a few file operations.
  static const Duration _claimSetup = Duration(seconds: 10);

  /// Where the lock of a record file sits: one byte far past its content,
  /// so on Windows (where a lock is mandatory) the content stays readable.
  static const int _lockAt = 1 << 30;

  /// What tells this run of the process from an earlier one that had the
  /// same process id (in a container every run may have the same): on
  /// Linux and Android the time the process started, field 22 of
  /// `/proc/self/stat`, in clock ticks since the system started. `0` on
  /// the other platforms, and where there is no such file: no such thing
  /// is known there. Null when the file is there but could not be read
  /// this time; nothing is assumed then (see [openResumablePart]), since
  /// every isolate of a process must arrive at the same value.
  static String? get processInstance {
    final known = _processInstance;
    if (known != null) return known;
    if (!Platform.isLinux && !Platform.isAndroid) return _processInstance = '0';
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      return _processInstance = startTimeOf(stat) ?? '0';
    } on PathNotFoundException {
      return _processInstance = '0';
    } on Exception {
      return null;
    }
  }

  static String? _processInstance;

  /// Field 22 (`starttime`) of the Linux `/proc/<pid>/stat` line [stat], or
  /// null when it is not a number there. It is counted from the last `)`:
  /// field 2, the command name, may itself hold spaces and parentheses.
  static String? startTimeOf(String stat) {
    final end = stat.lastIndexOf(')');
    if (end < 0) return null;
    // The first of these is field 3.
    final fields = stat.substring(end + 1).trim().split(RegExp(r'\s+'));
    if (fields.length < 20) return null;
    final start = fields[19];
    return RegExp(r'^[0-9]+$').hasMatch(start) ? start : null;
  }

  /// Whether another process [otherPid] with [otherInstance] is confirmed
  /// alive via `/proc/<pid>/stat` (Linux and Android).
  static bool _processIsAlive(String otherPid, String otherInstance) {
    if ((!Platform.isLinux && !Platform.isAndroid) || otherInstance == '0') {
      return false;
    }
    try {
      final stat = File('/proc/$otherPid/stat').readAsStringSync();
      return startTimeOf(stat) == otherInstance;
    } on Exception {
      return false;
    }
  }

  static final int _isolateNumber = _random.nextInt(1 << 32);

  /// This isolate's name in the claim and the record of a part it holds:
  /// the process id, the [processInstance] and a number that tells the
  /// isolates of the process apart. Only used once [processInstance] is
  /// known.
  static String get _owner => '$pid $processInstance $_isolateNumber';

  /// Takes the resumable part at [partPath] for this isolate: its claim
  /// (where there are claims), then its cross-process lock. Null when
  /// another download holds it, when the part, its record, its lock file or
  /// its claim is a link, or when [processInstance] could not be read.
  static Future<_Hold?> _hold(String partPath) async {
    final key = canonicalPath(partPath);
    // Checked and added with no await between: one holder in this isolate.
    if (!_heldResumables.add(key)) return null;
    _Hold? hold;
    try {
      return hold = await _claimAndLock(key, partPath);
    } finally {
      if (hold == null) _heldResumables.remove(key);
    }
  }

  static Future<_Hold?> _claimAndLock(String key, String partPath) async {
    final instance = processInstance;
    if (instance == null) return null;
    final record = File('$partPath$_recordSuffix');
    final lockFile = _locksPerProcess ? File('$partPath$_lockSuffix') : record;
    final claim = _locksPerProcess
        ? File('$partPath.$pid.$instance$_claimSuffix')
        : null;
    for (final path in [
      partPath,
      record.path,
      if (_locksPerProcess) lockFile.path,
      ?claim?.path,
    ]) {
      if (await FileSystemEntity.isLink(path)) return null;
    }
    if (claim != null && !await _claim(claim)) return null;
    // Whether the claim is (still) this isolate's to delete.
    var claimed = claim != null;
    RandomAccessFile? lockRaf;
    try {
      if (_locksPerProcess) {
        // Check the unlocked record and our claim BEFORE opening lockFile: on
        // POSIX, opening and closing lockFile drops every fcntl lock this
        // process holds on it, so we must not touch lockFile when another
        // isolate of this process may hold the part.
        final preRead = await _readRecordFile(record);
        if (await _recordedOwnerMayLive(preRead, record.path, partPath)) {
          return null;
        }
        if (await _claimIsOwn(claim!) != true) {
          claimed = false;
          return null;
        }
      }
      final hook = debugBeforeLock;
      if (hook != null) await hook();
      lockRaf = await _lockFile(lockFile);
      if (lockRaf == null) return null;
      // Before anything is written: another process may have removed the
      // claim while this isolate had not locked lockFile yet (see
      // [_Hold.release]). From here on nobody else has the lock, so nobody
      // removes it.
      if (claim != null && await _claimIsOwn(claim) != true) {
        claimed = false;
        return null;
      }
      final recorded = _locksPerProcess
          ? await _readRecordFile(record)
          : await _readRecordRaf(lockRaf);
      if (await _recordedOwnerMayLive(recorded, record.path, partPath)) {
        return null;
      }
      final hold = _Hold(
        key,
        partPath,
        claim,
        record,
        lockFile,
        lockRaf,
        recorded,
      );
      lockRaf = null;
      claimed = false;
      return hold;
    } finally {
      if (lockRaf != null) {
        try {
          await lockRaf.close();
        } on FileSystemException {
          // Closed already.
        }
      }
      // Verify the claim is still ours before deleting: if another isolate
      // recreated it after _claimSetup elapsed while _lockFile failed,
      // deleting it would remove the active isolate's claim.
      if (claimed && await _claimIsOwn(claim!) == true) {
        await _deleteQuietly(claim);
      }
    }
  }

  /// Makes [claim] this isolate's: the file that tells the isolates of this
  /// run of the process which of them holds a part. False when another
  /// isolate has it; it is never taken from one (see [openResumablePart]).
  ///
  /// A claim that already holds this isolate's [_owner] is its own, left
  /// when a release could not delete it: the isolate has the part's key in
  /// [_heldResumables], so no other download of this isolate is using it.
  static Future<bool> _claim(File claim) async {
    if (await _createClaim(claim)) return true;
    return await _claimIsOwn(claim) == true;
  }

  /// Creates [file], which must not exist, holding [_owner]. False when it
  /// exists or cannot be written.
  static Future<bool> _createClaim(File file) async {
    try {
      await file.create(exclusive: true);
    } on FileSystemException {
      return false;
    }
    try {
      await file.writeAsString(_owner, flush: true);
      return true;
    } on FileSystemException {
      await _deleteQuietly(file);
      return false;
    }
  }

  /// Whether [claim] holds this isolate's [_owner]: false when it is gone
  /// or holds something else (another isolate's owner, or nothing yet),
  /// null when it could not be read, which says nothing about whose it is.
  static Future<bool?> _claimIsOwn(File claim) async {
    try {
      return await claim.readAsString() == _owner;
    } on PathNotFoundException {
      return false;
    } on Exception {
      return null;
    }
  }

  /// Whether the owner that [recorded] (the content of the locked record
  /// at [recordPath]) names may still be writing the part at [partPath].
  ///
  /// On Windows a lock belongs to the handle that took it, so holding the
  /// lock already proves no other isolate or process holds the part. On
  /// POSIX a record names its owner while the part is held, and keeps the
  /// name when the app is killed: holding the lock proves another process
  /// is gone, and another [processInstance] proves an earlier run with this
  /// process id is gone. One of this very run has a claim and this isolate
  /// would not be here, unless that claim was deleted by hand: it then
  /// counts as live while the part or the record was written within
  /// [_ownerLife], since a live download writes to its part all the time.
  static Future<bool> _recordedOwnerMayLive(
    Map<String, Object?> recorded,
    String recordPath,
    String partPath,
  ) async {
    if (!_locksPerProcess) return false;
    final owner = recorded['owner'];
    if (owner is! String || owner == _owner) return false;
    final fields = owner.split(' ');
    if (fields.first != '$pid') return false;
    // `<pid> <instance> <number>`; `0` and an owner without one: unknown.
    final instance = fields.length > 2 ? fields[1] : '0';
    if (instance != '0' &&
        processInstance != '0' &&
        instance != processInstance) {
      return false;
    }
    final now = DateTime.now();
    for (final path in [recordPath, partPath]) {
      final stat = await FileStat.stat(path);
      // A time in the future (the clock was set back) counts by its
      // distance.
      if (stat.type != FileSystemEntityType.notFound &&
          now.difference(stat.modified).abs() < _ownerLife) {
        return true;
      }
    }
    return false;
  }

  /// Opens and exclusively locks [file] at [_lockAt]. Null when another
  /// process (on Windows, any other handle) holds the lock or [file] cannot
  /// be opened. Where there are claims, only for the isolate that has the
  /// claim of the part and found no live owner of this process in the record.
  static Future<RandomAccessFile?> _lockFile(File file) async {
    final RandomAccessFile raf;
    try {
      raf = await file.open(mode: FileMode.append);
    } on FileSystemException {
      return null;
    }
    try {
      await raf.lock(FileLock.exclusive, _lockAt, _lockAt + 1);
      return raf;
    } on FileSystemException {
      await raf.close();
      return null;
    }
  }

  /// Reads and decodes the JSON object in [record], or an empty map when it
  /// does not exist, cannot be read, or is malformed.
  static Future<Map<String, Object?>> _readRecordFile(File record) async {
    try {
      final bytes = await record.readAsBytes();
      return _decodeRecord(bytes);
    } on FileSystemException {
      return const {};
    }
  }

  /// Reads and decodes the JSON object from the open record handle [raf].
  static Future<Map<String, Object?>> _readRecordRaf(
    RandomAccessFile raf,
  ) async {
    try {
      await raf.setPosition(0);
      final bytes = await raf.read(await raf.length());
      return _decodeRecord(bytes);
    } on FileSystemException {
      return const {};
    }
  }

  static Map<String, Object?> _decodeRecord(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map<String, Object?>) return decoded;
    } on FormatException {
      // Cut short by a crash: no usable record.
    }
    return const {};
  }

  /// Deletes the resumable part at [partPath], its record and the claims
  /// other runs left next to it, when no download holds the part. Returns
  /// whether they were deleted.
  static Future<bool> _removeResumable(String partPath) async {
    final hold = await _hold(partPath);
    if (hold == null) return false;
    await hold.release(keep: false, part: File(partPath));
    return true;
  }

  /// Moves the verified file at [path] into place as [fileName] and stamps
  /// it with [sha256], so later loads compare its size and modification time
  /// with the stamp instead of hashing the whole file again. Returns the
  /// cached path.
  ///
  /// [path] is renamed when it can be. When it is on another volume, or
  /// [keepSource] is true, it is copied (through a `.part` file, then
  /// renamed), and without [keepSource] the source is deleted after the
  /// copy.
  ///
  /// The stamp describes the file as it was when its content was checked.
  /// For a file [hashOf] read (an import), that is its size and
  /// modification time before it was read: when they have changed since,
  /// nothing is moved and this throws a [FileSystemException]. For any
  /// other file (a `.part` file a download wrote and hashed as it wrote),
  /// it is the file as it is now, before it is moved. A file that changes
  /// between that and the stamp gets no stamp.
  Future<String> commit(
    String fileName,
    String path, {
    required String sha256,
    bool keepSource = false,
  }) async {
    final directory = await _resolveDirectory();
    await directory.create(recursive: true);
    final target = await _file(fileName);
    final source = File(path);
    final sourceKey = canonicalPath(path);
    final hashed = _hashed.containsKey(sourceKey);
    final seen = _hashed.remove(sourceKey);

    // The source now; for one [hashOf] read, only as it was then.
    Future<FileStat> unchanged() async {
      final stat = await source.stat();
      if (hashed &&
          (seen == null ||
              seen.$3 != sha256.toLowerCase() ||
              stat.size != seen.$1 ||
              stat.modified != seen.$2)) {
        throw FileSystemException(
          'The file changed while its SHA-256 was checked',
          path,
        );
      }
      return stat;
    }

    var moved = await unchanged();
    // An old stamp must never describe the new file.
    await _deleteQuietly(File('${target.path}$_stampSuffix'));
    Future<void> copy() async {
      final part = await openPart(fileName);
      await part.close();
      try {
        await source.copy(part.path);
        await unchanged();
        moved = await File(part.path).stat();
        await File(part.path).rename(target.path);
      } catch (_) {
        await part.discard();
        rethrow;
      }
    }

    if (keepSource) {
      await copy();
    } else {
      final beforeRename = debugBeforeCommitRename;
      if (beforeRename != null) await beforeRename();
      var renamed = false;
      try {
        await source.rename(target.path);
        renamed = true;
      } on FileSystemException {
        // Another volume (or Windows refusing to replace a file): copy.
        await copy();
        await _deleteQuietly(source);
      }
      if (renamed && hashed) {
        final after = await target.stat();
        if (after.type != FileSystemEntityType.file ||
            after.size != moved.size ||
            after.modified != moved.modified) {
          await _deleteQuietly(target);
          throw FileSystemException(
            'The file changed while its SHA-256 was checked',
            path,
          );
        }
      }
    }
    await _writeStamp(target, sha256, moved.size, moved.modified);
    return target.path;
  }

  /// What [hashOf] saw of each file it read, by [canonicalPath]: its size
  /// and modification time before it was read, and its SHA-256. Null for a
  /// file that changed while it was read. Taken out by [stamp] and
  /// [commit].
  final Map<String, (int, DateTime, String)?> _hashed = {};

  /// Writes the verification stamp of [fileName] after [hashOf] read the
  /// cached file and found [sha256].
  ///
  /// The stamp holds [sha256] and the size and modification time the file
  /// had before it was read, and is only written when the file still has
  /// them. So nothing is written when [hashOf] has not read the file since
  /// the last stamp, found another SHA-256, or the file changed while or
  /// after it was read; and nothing through a link at the stamp's name.
  ///
  /// What a stamp detects later ([isStamped]) is a change of the file's
  /// size or modification time. It does not detect a rewrite with the same
  /// size that leaves the modification time as it was (set back, or made
  /// within the same tick of the file system's clock as the change before
  /// it): that needs the full hash, which the stamp is there to avoid.
  Future<void> stamp(String fileName, String sha256) async {
    final target = await _file(fileName);
    final seen = _hashed.remove(canonicalPath(target.path));
    if (seen == null || seen.$3 != sha256.toLowerCase()) return;
    await _writeStamp(target, sha256, seen.$1, seen.$2);
  }

  /// Writes the stamp of [target] for [sha256] when it has [size] and
  /// [modified] (what it had when its content was checked), and the stamp's
  /// name is not a link.
  Future<void> _writeStamp(
    File target,
    String sha256,
    int size,
    DateTime modified,
  ) async {
    final stampFile = File('${target.path}$_stampSuffix');
    if (await FileSystemEntity.isLink(stampFile.path)) return;
    final stat = await target.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != size ||
        stat.modified != modified) {
      return;
    }
    await stampFile.writeAsString(
      '${sha256.toLowerCase()} $size ${modified.millisecondsSinceEpoch}',
      flush: true,
    );
  }

  /// Whether [fileName] carries a stamp for [sha256] and [size] that still
  /// matches its size and modification time.
  ///
  /// A stamp written in the same tick of the file system's clock as the
  /// file's last change (one second on HFS+ and FAT) cannot tell a later
  /// change in that tick apart, so it does not count: the file is hashed
  /// once more and stamped again, as git treats a "racily clean" file.
  ///
  /// So the stamp must be newer than the file. A file whose modification
  /// time is ahead of the clock (the clock was set back, or the file was
  /// written before the device had the time) would then never count, and be
  /// hashed on every start. Its stamp counts while that time is still more
  /// than [_clockTick] ahead: until the clock gets there, any change gives
  /// the file an earlier time, which shows. Once the clock has passed it,
  /// the file is hashed once more and its new stamp is newer than it.
  Future<bool> isStamped(String fileName, String sha256, int size) async {
    final target = await _file(fileName);
    try {
      final stampFile = File('${target.path}$_stampSuffix');
      final stamp = await stampFile.readAsString();
      final stat = await target.stat();
      final stamped = await stampFile.stat();
      return stat.type == FileSystemEntityType.file &&
          stat.size == size &&
          (stat.modified.isBefore(stamped.modified) ||
              stat.modified.isAfter(DateTime.now().add(_clockTick))) &&
          stamp ==
              '${sha256.toLowerCase()} $size '
                  '${stat.modified.millisecondsSinceEpoch}';
    } on FileSystemException {
      return false;
    }
  }

  /// The coarsest step of a file's modification time (FAT: two seconds).
  static const Duration _clockTick = Duration(seconds: 2);

  /// The size and SHA-256 of the file at [path], read in chunks (the file
  /// is never held whole in memory). Null when there is no such file.
  ///
  /// The size and modification time the file had before it was read are
  /// kept for [stamp] and [commit], which only stamp a file that still has
  /// them; a file that changed while it was read gets no stamp.
  Future<(int, String)?> hashOf(String path) async {
    final key = canonicalPath(path);
    _hashed.remove(key);
    final hash = ModelSha256();
    final FileStat before;
    try {
      before = await FileStat.stat(path);
      await for (final chunk in File(path).openRead()) {
        hash.add(chunk);
      }
    } on FileSystemException {
      return null;
    }
    final length = hash.length;
    final sha256 = hash.closeHex();
    final after = await FileStat.stat(path);
    _hashed[key] =
        before.type == FileSystemEntityType.file &&
            before.size == length &&
            after.size == length &&
            after.modified == before.modified
        ? (length, before.modified, sha256)
        : null;
    return (length, sha256);
  }

  /// Deletes the `.part` files of [fileName] that were last written to more
  /// than [age] ago: a process killed mid-download leaves them behind.
  /// Returns how many were deleted.
  ///
  /// A `.part` file still being written is left alone: this isolate's own
  /// open ones are skipped, and another isolate's or process's live
  /// download writes to its file far more often than [age] (a download that
  /// stalls for longer than its timeout fails).
  ///
  /// The resumable part ([openResumablePart]) for [sha256] is kept for
  /// [resumableAge] (default: [age]); a resumable part of any other
  /// version of the file can never be continued and goes at once. One that
  /// a download holds is never deleted; one that [openResumablePart] would
  /// hand out is. The claims that killed processes left next to a part go
  /// with it (and whenever the part is next kept, discarded or finished).
  ///
  /// A `.part` file is only ever taken for [fileName]'s when the name
  /// before its suffix is exactly [fileName]: the suffix of a resumable
  /// part has 16 hex digits and the random suffix of any other at most 8,
  /// so `model.1.<16 hex digits>.part` is the resumable part of `model.1`
  /// and never a part of `model`.
  Future<int> removeStaleParts(
    String fileName,
    Duration age, {
    String? sha256,
    Duration? resumableAge,
  }) async {
    final directory = await _resolveDirectory();
    final separator = Platform.pathSeparator;
    final names = {fileName};
    final current = sha256 == null
        ? null
        : '$fileName.${sha256.toLowerCase().substring(0, 16)}.part';
    final resumables = <String>{};
    var removed = 0;
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        final name = _nameOf(path);
        final resumable = _resumablePartOf(name, names);
        if (resumable != null) {
          final partPath = '${directory.path}$separator$resumable';
          if (!resumables.add(partPath)) continue;
          if (resumable == current) {
            try {
              // The part's own time: its record is written once, at the
              // start, and the part at every write.
              final part = File(partPath);
              final modified = await part.exists()
                  ? (await part.stat()).modified
                  : (await entity.stat()).modified;
              if (DateTime.now().difference(modified) < (resumableAge ?? age)) {
                continue;
              }
            } on FileSystemException {
              continue;
            }
          }
          if (await _removeResumable(partPath)) removed++;
          continue;
        }
        if (!_isPartOf(name, names) ||
            _openParts.contains(canonicalPath(path))) {
          continue;
        }
        try {
          final modified = (await entity.stat()).modified;
          if (DateTime.now().difference(modified) < age) continue;
          await entity.delete();
          removed++;
        } on FileSystemException {
          // Gone meanwhile, or still open (Windows): not ours to remove.
        }
      }
    } on FileSystemException {
      // Nothing cached yet.
    }
    return removed;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Already gone.
    }
  }

  /// Removes the files named [fileNames], their verification stamps and the
  /// `.part` files a write of one of them left behind
  /// (`<name>.<pid>.<suffix>.part`, after a crash), with the resumable
  /// `<name>.<sha>.part` files, their `.part.json` records, their POSIX
  /// `.part.lock` lock files and their `.part.<pid>.<instance>.lock` claims.
  ///
  /// A `.part` file this isolate has open is left alone. So is a resumable
  /// part that a download holds, with its record and claims: one this
  /// isolate holds, one whose record another process (on Windows, any other
  /// handle) has locked, and one that an isolate of this process has
  /// claimed. That claim also stands when its isolate ended without giving
  /// the part up; the part is then removed by a clear in a later run of the
  /// app (see [openResumablePart]). Every other resumable part is removed,
  /// whoever left it.
  ///
  /// Nothing else in the folder is touched: it may be the app's own folder
  /// (passed as `cacheDirectory:`) or hold another package's files.
  Future<void> clear(Iterable<String> fileNames) async {
    final names = fileNames.toSet();
    if (names.isEmpty) return;
    await _clearIn(await _resolveDirectory(), names);
  }

  /// Removes the files named [fileNames], as [clear] does, from the folder
  /// this package's releases cached in on Windows before the cache moved to
  /// `%LOCALAPPDATA%` (see [legacyFolder]), in every release folder there,
  /// then the release and package folders when they are left empty.
  ///
  /// Does nothing for a cache in a folder passed as `cacheDirectory:`, or
  /// when there is no such folder. Never throws.
  Future<void> clearLegacy(Iterable<String> fileNames) async {
    final names = fileNames.toSet();
    if (_customDirectory != null || names.isEmpty) return;
    try {
      final root = legacyFolder();
      // Never the current cache, should the two folders ever be the same.
      if (root == null ||
          canonicalPath(root) == canonicalPath(appFolder().path)) {
        return;
      }
      final package = Directory('$root${Platform.pathSeparator}$packageName');
      final releases = await package
          .list(followLinks: false)
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      for (final release in releases) {
        await _clearIn(release, names);
        await _deleteIfEmpty(release);
      }
      await _deleteIfEmpty(package);
    } on Exception {
      // Not there, or in use: the files are only left behind.
    }
  }

  static Future<void> _deleteIfEmpty(Directory directory) async {
    try {
      if (await directory.list().isEmpty) await directory.delete();
    } on FileSystemException {
      // Not empty after all, or gone.
    }
  }

  /// The folder a package's earlier releases cached in on Windows (with
  /// their own copy of the core, through `path_provider`'s application
  /// support folder under the roaming AppData), or null on other platforms.
  /// Replaceable in tests.
  static String? Function() legacyFolder = _windowsLegacyFolder;

  static String? _windowsLegacyFolder() {
    if (!Platform.isWindows) return null;
    final roaming = Platform.environment['APPDATA'];
    if (roaming == null || roaming.isEmpty) return null;
    final executable = Platform.resolvedExecutable;
    final (company, product) = readWindowsVersionNames(executable);
    return legacyWindowsSupportFolder(
      roamingAppData: roaming,
      executable: executable,
      company: company,
      product: product,
    );
  }

  Future<void> _clearIn(Directory directory, Set<String> names) async {
    final separator = Platform.pathSeparator;
    final resumables = <String>{};
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        final name = _nameOf(path);
        if (_openParts.contains(canonicalPath(path))) continue;
        final resumable = _resumablePartOf(name, names);
        if (resumable != null) {
          final partPath = '${directory.path}$separator$resumable';
          if (!resumables.add(partPath)) continue;
          try {
            await _removeResumable(partPath);
          } on FileSystemException {
            // In use: left for the next clear.
          }
          continue;
        }
        if (names.contains(name) ||
            _isPartOf(name, names) ||
            _isStampOf(name, names)) {
          try {
            await entity.delete();
          } on PathNotFoundException {
            // Removed by another process meanwhile.
          }
        }
      }
    } on PathNotFoundException {
      // Nothing cached yet.
    }
  }

  /// The shape of the `.part` files [write] and [openPart] create:
  /// `.<pid>.<hex>.part`, with at most 8 hex digits (a 32-bit number), so
  /// that the 16 of a resumable part are never taken for them.
  static final RegExp _partSuffix = RegExp(r'\.[0-9]+\.[0-9a-f]{1,8}\.part$');

  /// Whether [name] is a `.part` file [write] made for one of [names].
  static bool _isPartOf(String name, Set<String> names) {
    final match = _partSuffix.firstMatch(name);
    return match != null && names.contains(name.substring(0, match.start));
  }

  /// The shape of a resumable part and of the files next to it:
  /// `.<16 hex digits>.part`, then nothing, `.json` (its record, or a temp
  /// file `.json.<pid>.<hex>.tmp` from an interrupted write), `.lock` (its
  /// POSIX cross-process lock file) or `.<pid>.<process instance>.lock` (a
  /// claim).
  static final RegExp _resumableSuffix = RegExp(
    r'(\.[0-9a-f]{16}\.part)'
    r'(?:\.json(?:\.[0-9]+\.[0-9a-f]{1,8}\.tmp)?|\.(?:[0-9]+\.[0-9]+\.)?lock)?$',
  );

  /// The name of the resumable part [name] is (or is the record or a claim
  /// of) for one of [names], or null.
  static String? _resumablePartOf(String name, Set<String> names) {
    final match = _resumableSuffix.firstMatch(name);
    if (match == null || !names.contains(name.substring(0, match.start))) {
      return null;
    }
    return name.substring(0, match.start) + match.group(1)!;
  }

  static bool _isStampOf(String name, Set<String> names) =>
      name.endsWith(_stampSuffix) &&
      names.contains(name.substring(0, name.length - _stampSuffix.length));

  /// The folder the files are stored in.
  Future<String> directoryPath() async => (await _resolveDirectory()).path;

  Future<File> _file(String fileName) async => File(
    '${(await _resolveDirectory()).path}${Platform.pathSeparator}$fileName',
  );

  Future<Directory> _resolveDirectory() => _directory ??= _createDirectory();

  Future<Directory> _createDirectory() async {
    final custom = _customDirectory;
    if (custom != null) return Directory(custom);
    final folder = appFolder();
    final note = folder.note;
    if (note != null && _reported.add(note)) {
      // A fallback folder: say so once, in the app's log.
      // ignore: avoid_print
      print('Model cache: ${folder.path} is used because $note.');
    }
    final separator = Platform.pathSeparator;
    return Directory(
      '${folder.path}$separator$packageName$separator$releaseTag',
    );
  }

  static final Set<String> _reported = {};

  /// The app folder of this device (see [resolveModelAppFolder]).
  static ModelAppFolder appFolder() => resolveModelAppFolder(
    operatingSystem: Platform.operatingSystem,
    environment: Platform.environment,
    systemTemp: Directory.systemTemp.path,
    executable: Platform.resolvedExecutable,
    readText: (path) {
      final file = File(path);
      return file.existsSync() ? file.readAsStringSync() : null;
    },
  );
}

/// A [ModelPartSink] over a `.part` file, so a download is never held whole
/// in memory.
///
/// Chunks are gathered into one reused buffer of [_bufferBytes] and written
/// a buffer at a time: an asynchronous write copies what it is given, and a
/// write per network chunk (often a view into a socket buffer, copied once
/// more) made the heap of a fast download grow by about 100 MB before the
/// garbage collector caught up, against about 40 MB this way.
class _FileSink implements ModelPartSink {
  _FileSink(this._file, this._raf, [this._length = 0]);

  static const int _bufferBytes = 1 << 20;

  final File _file;
  final RandomAccessFile _raf;
  final Uint8List _buffer = Uint8List(_bufferBytes);
  int _buffered = 0;
  int _length;
  bool _closed = false;

  @override
  String get path => _file.path;

  @override
  int get length => _length;

  @override
  Future<void>? add(List<int> chunk) {
    _length += chunk.length;
    if (_buffered + chunk.length < _bufferBytes) {
      _buffer.setRange(_buffered, _buffered + chunk.length, chunk);
      _buffered += chunk.length;
      return null;
    }
    return _addAndWrite(chunk);
  }

  Future<void> _addAndWrite(List<int> chunk) async {
    var at = 0;
    while (at < chunk.length) {
      final take = chunk.length - at < _bufferBytes - _buffered
          ? chunk.length - at
          : _bufferBytes - _buffered;
      _buffer.setRange(_buffered, _buffered + take, chunk, at);
      _buffered += take;
      at += take;
      if (_buffered == _bufferBytes) await _writeBuffer();
    }
  }

  Future<void> _writeBuffer() async {
    if (_buffered == 0) return;
    final count = _buffered;
    _buffered = 0;
    await _raf.writeFrom(_buffer, 0, count);
  }

  @override
  Future<void> reset() async {
    _buffered = 0;
    await _raf.truncate(0);
    await _raf.setPosition(0);
    _length = 0;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    ModelCache._openParts.remove(ModelCache.canonicalPath(_file.path));
    try {
      await _writeBuffer();
      await _raf.flush();
    } finally {
      await _raf.close();
    }
  }

  @override
  Future<void> discard() async {
    // Nothing left to write for a file about to be deleted.
    _buffered = 0;
    try {
      await close();
    } on FileSystemException {
      // Closing failed (a full disk); delete it anyway.
    }
    await ModelCache._deleteQuietly(_file);
  }
}

/// A resumable part this isolate holds: its claim file (where there are
/// claims), its record, and its cross-process lock file (see
/// [ModelCache.openResumablePart]).
class _Hold {
  _Hold(
    this.key,
    this.partPath,
    this.claim,
    this.record,
    this.lockFile,
    this.lockRaf,
    this.recorded,
  );

  /// The part's [ModelCache.canonicalPath], in [ModelCache._heldResumables].
  final String key;

  /// The path of the part.
  final String partPath;

  /// The claim file, which holds [ModelCache._owner]; null on Windows.
  final File? claim;

  /// The record file (`<part>.json`).
  final File record;

  /// The locked file (`<part>.lock` on POSIX; same as [record] on Windows)
  /// and its open, locked handle.
  final File lockFile;
  final RandomAccessFile lockRaf;

  /// What the record held when the hold was acquired.
  final Map<String, Object?> recorded;

  /// Gives the part up. Unless [keep], deletes [part], [record] and
  /// [lockFile]. On POSIX, [part], [record] and [lockFile] are deleted while
  /// [lockRaf] is still held so we never unlink a new holder's lock file; on
  /// Windows, [lockRaf] (which is [record]) is closed before [record] is
  /// deleted. The claim goes last (only if it still holds this isolate's
  /// owner), so no other isolate takes the part before the rest is done.
  ///
  /// While the lock is still held, the claims and temp records that other
  /// dead runs left next to the part are removed ([_removeOtherClaims]).
  Future<void> release({required bool keep, File? part}) async {
    try {
      if (!keep && part != null) await ModelCache._deleteQuietly(part);
      await _removeOtherClaims();
      if (ModelCache._locksPerProcess) {
        if (!keep) {
          await ModelCache._deleteQuietly(record);
          await ModelCache._deleteQuietly(lockFile);
        }
        try {
          await lockRaf.close();
        } on FileSystemException {
          // Closed already.
        }
      } else {
        try {
          await lockRaf.close();
        } on FileSystemException {
          // Closed already.
        }
        if (!keep) {
          await ModelCache._deleteQuietly(record);
          await ModelCache._deleteQuietly(
            File('$partPath${ModelCache._lockSuffix}'),
          );
        }
      }
      if (claim != null && await ModelCache._claimIsOwn(claim!) == true) {
        await ModelCache._deleteQuietly(claim!);
      }
    } finally {
      ModelCache._heldResumables.remove(key);
    }
  }

  /// Deletes the claims of this part that are not this run's (and any temp
  /// record left by a killed process's atomic write).
  ///
  /// This isolate holds the cross-process lock, so no other process holds
  /// the part. A claim with this process id and another process instance is
  /// an earlier run's and goes at once. One of another process is kept while
  /// that process is confirmed alive (Linux/Android `/proc/<pid>/stat`), and
  /// otherwise goes once it is [ModelCache._claimSetup] old: a younger one
  /// may belong to a process that has just created it and is about to check
  /// the lock.
  Future<void> _removeOtherClaims() async {
    final separator = Platform.pathSeparator;
    final folder = partPath.substring(0, partPath.lastIndexOf(separator));
    final prefix = '${partPath.substring(folder.length + 1)}.';
    final own = '$pid.${ModelCache.processInstance}${ModelCache._claimSuffix}';
    try {
      final files = Directory(folder).list(followLinks: false);
      await for (final entity in files) {
        if (entity is! File) continue;
        final name = ModelCache._nameOf(entity.path);
        if (!name.startsWith(prefix)) continue;
        final rest = name.substring(prefix.length);
        final claimMatch = RegExp(
          r'^([0-9]+)\.([0-9]+)\.lock$',
        ).firstMatch(rest);
        if (claimMatch != null) {
          if (rest == own) continue;
          final otherPid = claimMatch.group(1)!;
          final otherInstance = claimMatch.group(2)!;
          if (otherPid != '$pid') {
            if (ModelCache._processIsAlive(otherPid, otherInstance)) continue;
            final age = DateTime.now().difference(
              (await entity.stat()).modified,
            );
            if (age.abs() < ModelCache._claimSetup) continue;
          }
          await ModelCache._deleteQuietly(entity);
          continue;
        }
        if (RegExp(r'^json\.[0-9]+\.[0-9a-f]{1,8}\.tmp$').hasMatch(rest)) {
          await ModelCache._deleteQuietly(entity);
        }
      }
    } on FileSystemException {
      // The folder cannot be listed: the claims stay for a later release.
    }
  }
}

/// The resumable part of [ModelCache.openResumablePart]: a [_FileSink] that
/// starts after the bytes the file holds, and holds the claim of the part
/// and the lock of its record until it is kept, discarded or finished.
class _ResumablePart extends _FileSink implements ModelResumablePartSink {
  _ResumablePart(
    super._file,
    super._raf,
    super._length,
    this._hold,
    this._sha256,
    this._size,
    this._origin,
  );

  final _Hold _hold;
  final String _sha256;
  final int _size;
  ({Uri uri, String? validator})? _origin;
  bool _released = false;

  @override
  ({Uri uri, String? validator})? get origin => _origin;

  @override
  Future<ModelSha256> hashHeld() async {
    final hash = ModelSha256();
    final held = _length - _buffered;
    final chunk = Uint8List(1 << 20);
    await _raf.setPosition(0);
    var at = 0;
    while (at < held) {
      final count = await _raf.readInto(
        chunk,
        0,
        held - at < chunk.length ? held - at : chunk.length,
      );
      if (count == 0) break;
      hash.add(Uint8List.sublistView(chunk, 0, count));
      at += count;
    }
    await _raf.setPosition(held);
    return hash;
  }

  @override
  Future<void> recordStart(Uri uri, String? validator) async {
    _origin = (uri: uri, validator: validator);
    await _writeRecord();
  }

  /// Writes the record: the owner while open, and the origin of the bytes.
  ///
  /// On POSIX, written through a temp file and renamed into place so an
  /// isolate reading `<part>.json` before locking `<part>.lock` never sees a
  /// truncated file.
  Future<void> _writeRecord({bool owned = true}) async {
    final origin = _origin;
    final content = jsonEncode({
      if (owned) 'owner': ModelCache._owner,
      'sha256': _sha256,
      'size': _size,
      if (origin != null) 'url': origin.uri.toString(),
      if (origin != null) 'validator': origin.validator,
    });
    if (!ModelCache._locksPerProcess) {
      final record = _hold.lockRaf;
      await record.truncate(0);
      await record.setPosition(0);
      await record.writeString(content);
      await record.flush();
      return;
    }
    final suffix = ModelCache._random.nextInt(1 << 32).toRadixString(16);
    final tmp = File('${_hold.record.path}.$pid.$suffix.tmp');
    try {
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(_hold.record.path);
    } catch (_) {
      await ModelCache._deleteQuietly(tmp);
      rethrow;
    }
  }

  @override
  Future<void> keep() async {
    try {
      await close();
    } finally {
      await _release(keep: _length > 0);
    }
  }

  @override
  Future<void> discard() async {
    // Nothing left to write for a file about to be deleted.
    _buffered = 0;
    try {
      await close();
    } on FileSystemException {
      // Closing failed (a full disk); delete it anyway.
    }
    await _release(keep: false);
  }

  @override
  Future<void> finish() async {
    await close();
    await _release(keep: false);
  }

  /// Gives the part up: kept with its record, or deleted with it.
  Future<void> _release({required bool keep}) async {
    if (_released) return;
    _released = true;
    if (keep) {
      try {
        await _writeRecord(owned: false);
      } on FileSystemException {
        // The owner stays recorded. It is this isolate's, so this isolate
        // takes the part again; see [ModelCache._recordedOwnerMayLive] for
        // the others.
      }
    }
    await _hold.release(keep: keep, part: _file);
  }
}
