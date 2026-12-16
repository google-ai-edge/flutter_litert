/// The `download_models` command: bundles model files into an app.
///
/// Pure Dart with `dart:io` (no Flutter), so it runs with `dart run`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'model_errors.dart';
import 'model_fetch.dart';
import 'model_http.dart';
import 'model_manifest.dart';
import 'model_sha256.dart';
import 'model_usage_scanner.dart';

/// Exit code: every requested file is in place. Also when pubspec.yaml
/// could not be changed (a warning then shows the lines to add): the files
/// were downloaded, which is what the command is for.
const int cliExitOk = 0;

/// Exit code: a file failed, there is no `lib/` folder, an output folder
/// could not be created, or `--auto` found no use of the package.
const int cliExitFailure = 1;

/// Exit code: invalid arguments.
const int cliExitUsage = 64;

/// Runs `dart run <package>:download_models` with [arguments].
///
/// [workingDirectory] is the app's root folder (default: the current
/// folder). [fetcher] performs every HTTP GET (default:
/// [ModelFetcher.platform], `dart:io`). Returns the exit code.
///
/// Each file downloads into a `.part` file next to its place. While the
/// files download, this function listens for SIGINT (Ctrl-C) and, except on
/// Windows, SIGTERM. On either it deletes the `.part` files being written
/// and ends the process itself, by calling `exit` with 130 (143 for
/// SIGTERM): it then does not return, and nothing after it in the caller
/// runs. The listeners are removed before it returns or throws, so nothing
/// of it is left in a process that goes on. The `.part` files a killed run
/// left behind are deleted at the start of the next run that writes to that
/// folder.
Future<int> runModelCli(
  List<String> arguments,
  ModelManifest manifest, {
  ModelFetcher? fetcher,
  StringSink? out,
  StringSink? err,
  String? workingDirectory,
  Duration retryDelay = const Duration(seconds: 1),
}) async {
  final stdOut = out ?? stdout;
  final stdErr = err ?? stderr;
  final _Options options;
  try {
    options = _Options.parse(arguments, manifest);
  } on _UsageError catch (e) {
    stdErr
      ..writeln('Error: ${e.message}')
      ..writeln()
      ..writeln(_usage(manifest));
    return cliExitUsage;
  }
  if (options.help) {
    stdOut.writeln(_usage(manifest));
    return cliExitOk;
  }
  if (options.list) {
    _list(manifest, stdOut);
    return cliExitOk;
  }

  final current = Directory.current.path;
  final cwd = _absolute(current, workingDirectory ?? current);
  // With --out every file goes there; without it, each file goes to its
  // default folder (a file of another package to that package's folder).
  final outOption = options.out;
  final outDir = outOption == null ? null : _absolute(cwd, outOption);
  String folderOf(String name) =>
      outDir ?? _absolute(cwd, manifest.bundledDirectoryOf(name));
  // Output names the folder of each file only when files go to several.
  final severalFolders =
      outDir == null && manifest.bundledDirectories.length > 1;
  if (outDir != null && _assetPath(cwd, outDir).isEmpty) {
    stdErr
      ..writeln(
        'Error: --out must name a folder inside the app, such as '
        '${manifest.bundledDirectory}, not the app\'s root folder.',
      )
      ..writeln()
      ..writeln(_usage(manifest));
    return cliExitUsage;
  }

  List<String> models;
  if (options.auto) {
    final scan = await _scanApp(manifest, cwd);
    if (scan == null) {
      stdErr.writeln(
        'Error: no lib/ folder in $cwd. Run this command in your app\'s root '
        'folder, or choose the files with --models or --all (see --list).',
      );
      return cliExitFailure;
    }
    if (!scan.used) {
      stdErr.writeln(
        'Error: no use of ${manifest.usage.triggers.join(' or ')} found in '
        'lib/. Run this command in the root folder of the app that uses '
        '${manifest.package}, or choose the files with --models or --all '
        '(see --list).',
      );
      return cliExitFailure;
    }
    stdOut.writeln('Scanned lib/ for ${manifest.package} API uses (--auto):');
    for (final reason in scan.reasons) {
      stdOut.writeln('  $reason');
    }
    models = scan.files;
    stdOut
      ..writeln('Bundling ${models.length} file(s): ${models.join(', ')}')
      ..writeln('(To choose yourself: --models <file>[,<file>...] or --all.)')
      ..writeln();
  } else {
    models = options.models;
  }

  final downloader = ModelDownloader(fetcher: fetcher, retryDelay: retryDelay);
  final folders = <String>{for (final name in models) folderOf(name)};
  if (outDir != null) folders.add(outDir);
  for (final folder in folders) {
    try {
      await Directory(folder).create(recursive: true);
    } on FileSystemException catch (e) {
      stdErr.writeln('Error: cannot create $folder: ${e.message}');
      return cliExitFailure;
    }
  }
  // What a killed run left in these folders would be bundled into the app.
  final own = {for (final file in manifest.files) file.name};
  for (final folder in folders) {
    await _sweepParts(folder, own);
  }

  final ready = <String>[];
  final failed = <String>[];
  final interrupts = _deletePartsWhenInterrupted();
  try {
    for (final name in models) {
      final entry = manifest.require(name);
      final target = File('${folderOf(name)}${Platform.pathSeparator}$name');
      if (!options.force && await target.exists()) {
        final String present;
        try {
          present = await _sha256Of(target);
        } on FileSystemException catch (e) {
          stdErr.writeln(
            'Error: $name: cannot read ${target.path} to check it: '
            '${e.message}. Make it readable, or replace it with --force.',
          );
          failed.add(name);
          continue;
        }
        if (present == entry.sha256.toLowerCase()) {
          // Another package's command may have put it there: same bytes.
          stdOut.writeln('$name: already present, SHA-256 verified, skipped.');
          ready.add(name);
          continue;
        }
        stdOut.writeln('$name: present but its SHA-256 differs, downloading.');
      }
      final sources = manifest.sources(
        name,
        web: false,
        hosts: options.hosts.isEmpty ? null : options.hosts,
      );
      stdOut.writeln(
        '$name: downloading ${_size(entry.sizeBytes)} from '
        '${sources.isEmpty ? '(no host carries it)' : sources.first.uri}',
      );
      try {
        final written = await _downloadAtomically(
          downloader,
          entry,
          sources,
          target,
        );
        final where = severalFolders
            ? ' to ${_assetPath(cwd, folderOf(name))}/'
            : '';
        stdOut.writeln(
          '$name: ${_size(written)} written$where, SHA-256 verified.',
        );
        ready.add(name);
      } on ModelFetchFailure catch (e) {
        stdErr.writeln('Error: $name: ${summarizeAttempts(e.attempts)}.');
        for (final attempt in e.attempts) {
          stdErr.writeln('  $attempt');
        }
        failed.add(name);
      } on FileSystemException catch (e) {
        stdErr.writeln(
          'Error: $name: cannot write ${target.path}: ${e.message}',
        );
        failed.add(name);
      }
    }
  } finally {
    for (final interrupt in interrupts) {
      await interrupt.cancel();
    }
  }

  if (options.auto) {
    _noteUnused(manifest, cwd, outDir, models, stdOut);
  }

  if (ready.isNotEmpty) {
    stdOut.writeln();
    // Every folder a ready file is in, in the order of first use.
    final used = <String>{for (final name in ready) folderOf(name)}.toList();
    if (outDir != null && !_isInside(cwd, outDir)) {
      stdOut.writeln(
        'Note: $outDir is outside the current folder; Flutter asset paths '
        'are relative to the app\'s root folder, so run this command there.',
      );
    } else if (options.pubspec) {
      for (final folder in used) {
        _ensurePubspecAsset(cwd, _assetPath(cwd, folder), stdOut, stdErr);
      }
    } else {
      stdOut
        ..writeln(
          used.length == 1
              ? 'Make sure pubspec.yaml lists the folder:'
              : 'Make sure pubspec.yaml lists the folders:',
        )
        ..writeln()
        ..writeln('flutter:')
        ..writeln('  assets:');
      for (final folder in used) {
        stdOut.writeln('    - ${_assetPath(cwd, folder)}/');
      }
    }
    final assetDir = outDir == null ? null : _assetPath(cwd, outDir);
    if (assetDir != null && assetDir != manifest.bundledDirectory) {
      stdOut
        ..writeln()
        ..writeln(
          'Load them with: '
          "${manifest.modelsClass}.bundled(directory: '$assetDir')",
        );
    }
  }
  if (failed.isNotEmpty) {
    stdErr.writeln(
      '\n${failed.length} of ${models.length} model file(s) failed: '
      '${failed.join(', ')}',
    );
    return cliExitFailure;
  }
  return cliExitOk;
}

Future<ModelUsageScan?> _scanApp(ModelManifest manifest, String cwd) async {
  final lib = Directory('$cwd${Platform.pathSeparator}lib');
  if (!await lib.exists()) return null;
  final sources = <String, String>{};
  await for (final entity in lib.list(recursive: true, followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final relative = entity.path
        .substring(cwd.length + 1)
        .replaceAll(r'\', '/');
    try {
      sources[relative] = await entity.readAsString();
    } on FileSystemException {
      // Unreadable files are skipped.
    }
  }
  return scanModelUsage(manifest, sources);
}

/// Names the files in the package's own folder (or the --out folder) that
/// the app does not need, so it can delete them.
///
/// Only that one folder is looked at, never another package's folder: an
/// app that also uses that package may need its files there. In an --out
/// folder, which another package's command may share, only the package's
/// own files are named.
void _noteUnused(
  ModelManifest manifest,
  String cwd,
  String? outDir,
  List<String> models,
  StringSink out,
) {
  final folder = outDir ?? _absolute(cwd, manifest.bundledDirectory);
  bool present(String name) =>
      File('$folder${Platform.pathSeparator}$name').existsSync();
  final extra = <String>[];
  final moved = <String>[];
  for (final file in manifest.files) {
    final own = file.package == manifest.package;
    if (outDir != null && !own) continue;
    if (!present(file.name)) continue;
    if (!models.contains(file.name)) {
      extra.add(file.name);
    } else if (outDir == null &&
        manifest.bundledDirectoryOf(file.name) != manifest.bundledDirectory &&
        File(
          '${_absolute(cwd, manifest.bundledDirectoryOf(file.name))}'
          '${Platform.pathSeparator}${file.name}',
        ).existsSync()) {
      // Needed, and also in its owner's folder, which the app loads it
      // from: this copy is a second one.
      moved.add(file.name);
    }
  }
  if (extra.isNotEmpty) {
    out
      ..writeln()
      ..writeln(
        'Also in $folder but not needed by your code (delete them to make '
        'the app smaller): ${extra.join(', ')}',
      );
  }
  if (moved.isNotEmpty) {
    final copies = [
      for (final name in moved)
        '$name (bundled from ${manifest.bundledDirectoryOf(name)}/)',
    ];
    out
      ..writeln()
      ..writeln(
        'Also in $folder, second copies of files your code loads from '
        'their owner\'s folder (delete them to make the app smaller): '
        '${copies.join(', ')}',
      );
  }
}

/// Adds `- <assetDir>/` under `flutter: assets:` in the app's pubspec.yaml
/// unless the folder is already listed. A pubspec.yaml that
/// [addPubspecAsset] cannot edit is left as it is, with a warning that
/// shows the lines to add.
void _ensurePubspecAsset(
  String cwd,
  String assetDir,
  StringSink out,
  StringSink err,
) {
  final file = File('$cwd${Platform.pathSeparator}pubspec.yaml');
  final entry = '$assetDir/';
  if (!file.existsSync()) {
    out
      ..writeln('No pubspec.yaml here; add this to your app\'s pubspec.yaml:')
      ..writeln()
      ..writeln('flutter:')
      ..writeln('  assets:')
      ..writeln('    - $entry');
    return;
  }
  // As bytes: a byte order mark at the start is kept as it is (the decoder
  // would drop it).
  final bytes = file.readAsBytesSync();
  final marked =
      bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  final String? edited;
  try {
    edited = addPubspecAsset(
      utf8.decode(marked ? bytes.sublist(3) : bytes),
      entry,
    );
  } on FormatException catch (e) {
    err
      ..writeln('Warning: pubspec.yaml was not changed: ${e.message}')
      ..writeln('Add the folder to the assets of its flutter: section:')
      ..writeln()
      ..writeln('flutter:')
      ..writeln('  assets:')
      ..writeln('    - $entry');
    return;
  }
  if (edited == null) {
    out.writeln('pubspec.yaml already lists $entry');
    return;
  }
  try {
    file.writeAsBytesSync([
      if (marked) ...bytes.take(3),
      ...utf8.encode(edited),
    ]);
    out.writeln('Added `- $entry` to flutter: assets: in pubspec.yaml.');
  } on FileSystemException catch (e) {
    err.writeln(
      'Warning: could not update pubspec.yaml (${e.message}); add '
      '`- $entry` under flutter: assets: yourself.',
    );
  }
}

/// [pubspec] with `- <entry>` added under `flutter:` `assets:`, or null when
/// the entry is already there. Keeps every other line as it is, with its
/// own line ending (a file may mix `\n` and `\r\n`); an added line ends as
/// the line it follows. A byte order mark at the start stays there.
///
/// Only the block style is edited: a top-level `flutter:` alone on its line
/// (or none, which adds the section at the end) and under it `assets:`
/// alone on its line (or none) with one `- item` per line. Throws a
/// [FormatException] that names the line when the pubspec writes either key
/// another way (`flutter: {}`, `assets: [a.png, b/]`, `assets: []`, a quoted
/// or repeated key, a list in brackets on the next line): lines added there
/// would give a second key or change what the file means, so nothing is
/// changed. A one-line `assets: [...]` that already lists the entry returns
/// null like any other.
String? addPubspecAsset(String pubspec, String entry) {
  // Not part of the first line: it would count as its indentation.
  final mark = pubspec.startsWith('\uFEFF') ? '\uFEFF' : '';
  final text = pubspec.substring(mark.length);
  // Every line, and how it ends (the last one with nothing).
  final lines = <String>[];
  final endings = <String>[];
  var at = 0;
  for (final ending in RegExp(r'\r?\n').allMatches(text)) {
    lines.add(text.substring(at, ending.start));
    endings.add(ending.group(0)!);
    at = ending.end;
  }
  lines.add(text.substring(at));
  endings.add('');
  // For a line added where no line ends: as the first line does.
  final newline = endings.first.isEmpty ? '\n' : endings.first;

  /// The file with [added] after line [index], each ending as that line
  /// does. A last line without a line break gets one, and the last added
  /// line then has none.
  String insertedAfter(int index, List<String> added) {
    final ending = endings[index].isEmpty ? newline : endings[index];
    final buffer = StringBuffer(mark);
    for (var i = 0; i < lines.length; i++) {
      buffer.write(lines[i]);
      if (i != index) {
        buffer.write(endings[i]);
        continue;
      }
      for (final line in added) {
        buffer
          ..write(ending)
          ..write(line);
      }
      buffer.write(endings[i]);
    }
    return buffer.toString();
  }

  final wanted = entry.replaceFirst(RegExp(r'/+$'), '');

  int indentOf(String line) => line.length - line.trimLeft().length;
  bool blankOrComment(String line) {
    final t = line.trim();
    return t.isEmpty || t.startsWith('#');
  }

  Never unsupported(int index, String why) => throw FormatException(
    'line ${index + 1} (`${lines[index].trim()}`) $why, which this command '
    'does not edit.',
  );
  String unquoted(String value) => value
      .trim()
      .replaceAll(RegExp('^["\']|["\']\$'), '')
      .replaceFirst(RegExp(r'/+$'), '');
  // A key at the start of a line, plain or quoted.
  RegExp key(String name) => RegExp('^\\s*(["\']?)$name\\1\\s*:');

  final flutterKeys = [
    for (var i = 0; i < lines.length; i++)
      if (indentOf(lines[i]) == 0 && key('flutter').hasMatch(lines[i])) i,
  ];
  if (flutterKeys.isEmpty) {
    // After the last line that is not blank; the blank ones after it go.
    var last = lines.length - 1;
    while (last >= 0 && lines[last].trim().isEmpty) {
      last--;
    }
    final buffer = StringBuffer(mark);
    for (var i = 0; i <= last; i++) {
      buffer
        ..write(lines[i])
        ..write(i < last || endings[i].isNotEmpty ? endings[i] : newline);
    }
    final ending = last >= 0 && endings[last].isNotEmpty
        ? endings[last]
        : newline;
    for (final line in ['', 'flutter:', '  assets:', '    - $entry']) {
      buffer
        ..write(line)
        ..write(ending);
    }
    return buffer.toString();
  }
  final flutterIndex = flutterKeys.first;
  if (flutterKeys.length > 1) {
    unsupported(flutterKeys[1], 'is a second flutter: key');
  }
  if (!RegExp(r'^flutter:\s*(#.*)?$').hasMatch(lines[flutterIndex])) {
    unsupported(flutterIndex, 'does not have flutter: alone on the line');
  }
  // The flutter: block runs until the next top-level key.
  var blockEnd = lines.length;
  for (var i = flutterIndex + 1; i < lines.length; i++) {
    if (!blankOrComment(lines[i]) && indentOf(lines[i]) == 0) {
      blockEnd = i;
      break;
    }
  }
  var childIndent = 2;
  for (var i = flutterIndex + 1; i < blockEnd; i++) {
    if (!blankOrComment(lines[i])) {
      if (RegExp(r'^\s*[\[{&*!|>-]').hasMatch(lines[i])) {
        unsupported(i, 'is not a `key:` line under flutter:');
      }
      childIndent = indentOf(lines[i]);
      break;
    }
  }
  final assetsKeys = [
    for (var i = flutterIndex + 1; i < blockEnd; i++)
      if (indentOf(lines[i]) == childIndent && key('assets').hasMatch(lines[i]))
        i,
  ];
  if (assetsKeys.isEmpty) {
    final pad = ' ' * childIndent;
    return insertedAfter(flutterIndex, ['${pad}assets:', '$pad  - $entry']);
  }
  final assetsIndex = assetsKeys.first;
  if (assetsKeys.length > 1) {
    unsupported(assetsKeys[1], 'is a second assets: key');
  }
  if (!RegExp(r'^\s*assets:\s*(#.*)?$').hasMatch(lines[assetsIndex])) {
    final flow = RegExp(
      r'^\s*assets:\s*\[(.*)\]\s*(#.*)?$',
    ).firstMatch(lines[assetsIndex]);
    if (flow != null &&
        flow.group(1)!.split(',').map(unquoted).contains(wanted)) {
      return null;
    }
    unsupported(assetsIndex, 'does not have assets: alone on the line');
  }
  var lastItem = assetsIndex;
  int? itemIndent;
  for (var i = assetsIndex + 1; i < blockEnd; i++) {
    final line = lines[i];
    if (blankOrComment(line)) continue;
    final indent = indentOf(line);
    if (indent <= childIndent && !line.trimLeft().startsWith('-')) break;
    if (line.trimLeft().startsWith('-')) {
      itemIndent ??= indent;
      final value = unquoted(
        line
            .trimLeft()
            .substring(1)
            .split(' #')
            .first
            .trim()
            .replaceFirst(RegExp(r'^path:\s*'), ''),
      );
      // Flutter folder entries are not recursive, so only the folder
      // itself counts.
      if (value == wanted) return null;
      lastItem = i;
    } else if (itemIndent == null) {
      // The value of assets: is not a list of `- item` lines.
      unsupported(i, 'is not a `- item` line under assets:');
    } else if (indent > itemIndent) {
      // A continuation of the previous item (flavors:, path: ...).
      lastItem = i;
    } else {
      break;
    }
  }
  final pad = ' ' * (itemIndent ?? childIndent + 2);
  return insertedAfter(lastItem, ['$pad- $entry']);
}

final Random _random = Random();

/// The shape of the `.part` files of this command: `.<pid>.<hex>.part`,
/// with at most 8 hex digits (a 32-bit number).
final RegExp _partSuffix = RegExp(r'\.[0-9]+\.[0-9a-f]{1,8}\.part$');

/// Where the lock of a `.part` file sits while it is written: one byte far
/// past the end of any model file, so that the file itself stays writable
/// on Windows, where a lock is mandatory. It tells a later run that the
/// file's writer is still running.
const int _partLockAt = 1 << 40;

/// The `.part` files this isolate is writing, by path.
final Map<String, RandomAccessFile> _writing = {};

/// Downloads [entry] into a uniquely named `.part` file next to [target],
/// verified as it streams in (never held whole in memory), then renames it
/// into place. Returns its size.
Future<int> _downloadAtomically(
  ModelDownloader downloader,
  ModelFile entry,
  List<ModelSource> sources,
  File target,
) async {
  late File part;
  late RandomAccessFile raf;
  for (var attempt = 1; ; attempt++) {
    final suffix = _random.nextInt(1 << 32).toRadixString(16);
    part = File('${target.path}.$pid.$suffix.part');
    raf = await part.open(mode: FileMode.write);
    _writing[part.path] = raf;
    var locked = false;
    try {
      await raf.lock(FileLock.exclusive, _partLockAt, _partLockAt + 1);
      locked = true;
    } on FileSystemException {
      // Locked by a sweep (below), or no locks on this file system.
    }
    // The file exists a moment before it is locked. A run that started at
    // that moment may have swept it: it then has the lock, or has deleted
    // the file already. Such a part is given up for a new one. After three
    // tries the file system has no locks, and the download goes on without.
    if ((locked && await part.exists()) || attempt == 3) break;
    _writing.remove(part.path);
    await raf.close();
    try {
      await part.delete();
    } on FileSystemException {
      // Deleted by the sweep.
    }
  }
  final sink = _CliFileSink(raf);
  try {
    await downloader.fetchInto(entry, sources, sink);
    await sink.close();
    await part.rename(target.path);
    return sink.length;
  } finally {
    await sink.close();
    if (await part.exists()) await part.delete();
    _writing.remove(part.path);
  }
}

/// Deletes the `.part` files in [folder] that a run of this command for
/// one of the files named [names] left behind when it was killed: the ones
/// named `<name>.<pid>.<hex>.part` whose writer no longer holds their lock.
/// One that another running command is writing is left alone.
Future<void> _sweepParts(String folder, Set<String> names) async {
  try {
    await for (final entity in Directory(folder).list(followLinks: false)) {
      if (entity is! File || _writing.containsKey(entity.path)) continue;
      final name = entity.path.substring(
        entity.path.lastIndexOf(Platform.pathSeparator) + 1,
      );
      final match = _partSuffix.firstMatch(name);
      if (match == null || !names.contains(name.substring(0, match.start))) {
        continue;
      }
      RandomAccessFile? raf;
      try {
        raf = await entity.open(mode: FileMode.append);
        await raf.lock(FileLock.exclusive, _partLockAt, _partLockAt + 1);
        // Closed before it is deleted: Windows cannot delete an open file.
        await raf.close();
        raf = null;
        await entity.delete();
      } on FileSystemException {
        // Locked (its writer is running), or gone meanwhile.
        try {
          await raf?.close();
        } on FileSystemException {
          // Closed already.
        }
      }
    }
  } on FileSystemException {
    // The folder cannot be listed: nothing to sweep.
  }
}

/// Deletes the `.part` files being written and ends the process when it is
/// interrupted: SIGINT (Ctrl-C) with exit code 130 and, except on Windows
/// (which has no such signal), SIGTERM with 143. Without this the process
/// would end at once and leave them in a folder the app bundles.
///
/// A file that is in the middle of a write cannot be closed here, and
/// Windows cannot delete an open file: there it is left for the sweep of
/// the next run. Returns the subscriptions, to cancel when the downloads
/// are over.
List<StreamSubscription<ProcessSignal>> _deletePartsWhenInterrupted() {
  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  for (final (signal, code) in [
    (ProcessSignal.sigint, 130),
    if (!Platform.isWindows) (ProcessSignal.sigterm, 143),
  ]) {
    try {
      subscriptions.add(
        signal.watch().listen((_) {
          for (final MapEntry(key: path, value: raf) in _writing.entries) {
            try {
              raf.closeSync();
            } on FileSystemException {
              // A write is pending.
            }
            try {
              File(path).deleteSync();
            } on FileSystemException {
              // Still open (Windows), or gone.
            }
          }
          exit(code);
        }),
      );
    } on Exception {
      // This signal cannot be watched here.
    }
  }
  return subscriptions;
}

/// The SHA-256 of [file], read in chunks.
Future<String> _sha256Of(File file) async {
  final hash = ModelSha256();
  await for (final chunk in file.openRead()) {
    hash.add(chunk);
  }
  return hash.closeHex();
}

class _CliFileSink implements ModelSink {
  _CliFileSink(this._raf);

  final RandomAccessFile _raf;
  int _length = 0;
  bool _closed = false;

  @override
  int get length => _length;

  @override
  Future<void>? add(List<int> chunk) async {
    await _raf.writeFrom(chunk);
    _length += chunk.length;
  }

  @override
  Future<void> reset() async {
    await _raf.truncate(0);
    await _raf.setPosition(0);
    _length = 0;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _raf.close();
  }
}

void _list(ModelManifest manifest, StringSink out) {
  final names = [for (final f in manifest.files) f.name];
  final width = names.fold<int>(0, (w, n) => max(w, n.length));
  out
    ..writeln('Model files of ${manifest.package}:')
    ..writeln();
  for (final file in manifest.files) {
    out.writeln(
      '${file.name.padRight(width)}  ${_size(file.sizeBytes).padLeft(8)}  '
      '${file.description}',
    );
    final hosts = file.nativeHosts.map((h) => h.label).join(', ');
    final owner = file.package == manifest.package
        ? ''
        : ', from ${file.package}';
    out.writeln('${''.padRight(width)}  sha256 ${file.sha256} ($hosts$owner)');
    if (manifest.bundledDirectories.length > 1) {
      out.writeln(
        '${''.padRight(width)}  bundled in '
        '${manifest.bundledDirectoryOf(file.name)}/',
      );
    }
  }
  out
    ..writeln()
    ..writeln(
      'Bundle what your code uses: dart run ${manifest.package}:download_models',
    )
    ..writeln(
      'Bundle some: dart run ${manifest.package}:download_models --models '
      '${names.take(2).join(',')}',
    );
}

String _size(int bytes) {
  if (bytes >= 1000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  if (bytes >= 1000) return '${(bytes / 1000).toStringAsFixed(1)} kB';
  return '$bytes B';
}

String _usage(ModelManifest manifest) {
  final p = manifest.package;
  final hosts = manifest.defaultHosts(web: false);
  return '''
Downloads the model files of $p into your app's assets, so the app bundles
them and works offline. Run it in your app's root folder.

Usage:
  dart run $p:download_models            (same as --auto)
  dart run $p:download_models --auto     the files your lib/ code uses
  dart run $p:download_models --models <file>[,<file>...]
  dart run $p:download_models --all
  dart run $p:download_models --list

Options:
  --auto            Scan lib/**/*.dart for $p API uses and bundle only the
                    files they need (prints what it chose and why).
  --models <files>  Comma-separated model files to bundle.
  --all             Bundle every model file.
  --list            List every model file with its size, SHA-256 and use.
  --out <dir>       ${_outHelp(manifest)}
  --host <url>      Download from this host (repeatable, tried in order;
                    replaces the defaults: ${hosts.join(' , ')}).
  --force           Download again even if a verified copy is present.
  --no-pubspec      Do not add the folder to pubspec.yaml.
  -h, --help        Show this help.

Files already present with the right SHA-256 are skipped and every download
is checked against its SHA-256. Each host gets 3 attempts (1 s, 2 s waits);
a 403 or 404 moves to the next host at once. Exit code: 0 on success, 1 when
a file failed or --auto found no use, 64 for invalid arguments.''';
}

String _outHelp(ModelManifest manifest) {
  final folders = manifest.bundledDirectories;
  if (folders.length == 1) {
    return 'Destination folder (default: ${manifest.bundledDirectory}).';
  }
  const pad = '                    ';
  final help = StringBuffer(
    'Put every file in this one folder. Default: each file\n'
    '${pad}in its own folder:',
  );
  for (final folder in folders) {
    final owners = <String>{
      for (final file in manifest.files)
        if (manifest.bundledDirectoryOf(file.name) == folder) file.package,
    };
    help.write('\n$pad  $folder/ (${owners.join(', ')} files)');
  }
  help.write(
    '\n${pad}Another package\'s folder is shared with that package, so\n'
    '${pad}an app that uses both bundles each file once.',
  );
  return help.toString();
}

/// The absolute form of [path] (taken from [base] when it is relative)
/// with `.` and `..` segments resolved, no doubled or trailing separator
/// and, on Windows, `\` for `/` (a manifest folder is written with `/`), so
/// that every path this command compares or prints is in one form. Links
/// are not resolved.
///
/// On Windows this is for paths written with a drive (`C:\app`, `c:/App`)
/// or as a share (`\\server\share\app`). A path that starts with one
/// separator (no drive), `C:app` (relative to that drive's current folder,
/// read here as `C:\app`) and a `\\?\` path are not given their full form,
/// so [_below] may take such an `--out` inside the app for one outside it;
/// the command then prints its note about a folder outside the app and
/// leaves pubspec.yaml alone.
String _absolute(String base, String path) {
  final windows = Platform.isWindows;
  final separator = Platform.pathSeparator;
  String native(String p) => windows ? p.replaceAll('/', r'\') : p;
  var full = native(path);
  final rooted = windows
      ? RegExp(r'^(\\|[A-Za-z]:)').hasMatch(full)
      : full.startsWith('/');
  if (!rooted) full = '${native(base)}$separator$full';
  // The drive or the share of a Windows path is kept as it is.
  final root = windows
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
  return '$root$separator${segments.join(separator)}';
}

/// The segments of [path] below [cwd] (none when they are the same folder),
/// or null when [path] is not in [cwd]. Both are [_absolute] paths; they
/// are compared segment by segment (ignoring case on Windows), so
/// `/work/app2` is not inside `/work/app`.
List<String>? _below(String cwd, String path) {
  List<String> split(String p) => [
    for (final segment in p.split(Platform.pathSeparator))
      if (segment.isNotEmpty) segment,
  ];
  String folded(String segment) =>
      Platform.isWindows ? segment.toLowerCase() : segment;
  final base = split(cwd);
  final full = split(path);
  if (full.length < base.length) return null;
  for (var i = 0; i < base.length; i++) {
    if (folded(full[i]) != folded(base[i])) return null;
  }
  return full.sublist(base.length);
}

bool _isInside(String cwd, String path) => _below(cwd, path) != null;

/// [outDir] as an asset path: relative to [cwd], with `/`, when it is
/// inside it (empty for [cwd] itself); otherwise as it is, with `/`.
String _assetPath(String cwd, String outDir) =>
    _below(cwd, outDir)?.join('/') ?? outDir.replaceAll(r'\', '/');

class _UsageError implements Exception {
  const _UsageError(this.message);

  final String message;
}

class _Options {
  _Options({
    required this.models,
    required this.auto,
    required this.list,
    required this.help,
    required this.force,
    required this.pubspec,
    required this.hosts,
    this.out,
  });

  final List<String> models;
  final bool auto;
  final bool list;
  final bool help;
  final bool force;
  final bool pubspec;
  final List<String> hosts;
  final String? out;

  static _Options parse(List<String> arguments, ModelManifest manifest) {
    final requested = <String>[];
    final hosts = <String>[];
    var all = false;
    var auto = false;
    var list = false;
    var help = false;
    var force = false;
    var pubspec = true;
    var sawModels = false;
    String? out;

    for (var i = 0; i < arguments.length; i++) {
      final argument = arguments[i];
      final equals = argument.indexOf('=');
      final name = argument.startsWith('--') && equals > 0
          ? argument.substring(0, equals)
          : argument;
      String value() {
        if (argument.startsWith('--') && equals > 0) {
          return argument.substring(equals + 1);
        }
        if (i + 1 >= arguments.length || arguments[i + 1].startsWith('-')) {
          throw _UsageError('$name needs a value.');
        }
        return arguments[++i];
      }

      switch (name) {
        case '--models':
          sawModels = true;
          requested.addAll(
            value().split(',').map((s) => s.trim()).where((s) => s.isNotEmpty),
          );
        case '--all':
          all = true;
        case '--auto':
          auto = true;
        case '--list':
          list = true;
        case '--force':
          force = true;
        case '--no-pubspec':
          pubspec = false;
        case '--out':
          out = value();
          if (out.isEmpty) throw const _UsageError('--out needs a value.');
        case '--host':
          final host = value().trim();
          final uri = Uri.tryParse(host);
          if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
            throw _UsageError('--host needs an http(s) URL, got "$host".');
          }
          hosts.add(host);
        case '-h' || '--help':
          help = true;
        default:
          throw _UsageError('Unknown argument "$argument".');
      }
    }

    if (help || list) {
      return _Options(
        models: const [],
        auto: false,
        list: list,
        help: help,
        force: force,
        pubspec: pubspec,
        hosts: hosts,
      );
    }
    final modes = [all, auto, sawModels].where((m) => m).length;
    if (modes > 1) {
      throw const _UsageError('Pass only one of --auto, --models and --all.');
    }
    if (sawModels && requested.isEmpty) {
      throw const _UsageError('--models needs at least one file name.');
    }
    final unknown = [
      for (final name in requested)
        if (manifest.file(name) == null) name,
    ];
    if (unknown.isNotEmpty) {
      throw _UsageError(
        'Not a model file of ${manifest.package}: ${unknown.join(', ')}. '
        'Known files: ${manifest.files.map((f) => f.name).join(', ')}.',
      );
    }
    final models = all
        ? [for (final f in manifest.files) f.name]
        : <String>{...requested}.toList(growable: false);
    return _Options(
      models: models,
      auto: !all && !sawModels,
      list: false,
      help: false,
      force: force,
      pubspec: pubspec,
      hosts: hosts,
      out: out,
    );
  }
}
