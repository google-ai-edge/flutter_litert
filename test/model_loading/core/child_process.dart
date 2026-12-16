import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A second process for a test: the Dart SDK's `dart` running a script of
/// this folder, started from the package's root folder.
///
/// The root is looked for from the folder the tests run in upwards (the
/// first folder whose pubspec.yaml is flutter_litert's), so the tests may be
/// run from the root, as CI does, or from any folder inside the package.
class ChildProcess {
  ChildProcess._(this._process, this._errors);

  /// Starts [script] (a file name in test/model_loading/core) with
  /// [arguments], or returns null, with the test marked as skipped, when the
  /// SDK's `dart` or the package's root is not found.
  static Future<ChildProcess?> start(
    String script,
    List<String> arguments,
  ) async {
    final dart = _findDart();
    final root = _findPackageRoot();
    if (dart == null || root == null) {
      markTestSkipped(
        dart == null
            ? 'No dart-sdk above ${Platform.resolvedExecutable}.'
            : 'No flutter_litert pubspec.yaml at or above '
                  '${Directory.current.path}.',
      );
      return null;
    }
    final sep = Platform.pathSeparator;
    final process = await Process.start(dart, [
      '$root${sep}test${sep}model_loading${sep}core$sep$script',
      ...arguments,
    ], workingDirectory: root);
    final errors = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(errors.write);
    final child = ChildProcess._(process, errors);
    child.exitCode = process.exitCode.then((code) {
      child._exited = true;
      return code;
    });
    addTearDown(child.kill);
    return child;
  }

  final Process _process;
  final StringBuffer _errors;
  bool _exited = false;

  /// The id the script has for itself, once [firstLine] has read it: where
  /// `dart` starts the VM as a child process, it is not the id of the
  /// process started here.
  int? pid;

  /// The exit code of the process started here.
  late final Future<int> exitCode;

  /// What the script wrote to its standard error so far.
  String get errors => '$_errors';

  /// The first line of the script's output that starts with [start], whose
  /// second word is the script's process id. `ended` when the output ends
  /// first, `nothing` after 90 seconds.
  Future<String> firstLine(String start) async {
    final line = await _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((line) => line.startsWith(start), orElse: () => 'ended')
        .timeout(const Duration(seconds: 90), onTimeout: () => 'nothing');
    final words = line.split(' ');
    if (words.length > 1) pid = int.tryParse(words[1]);
    return line;
  }

  /// Sends [signal] to the script, unless its process has been seen to end:
  /// its id may by then be another process's.
  void kill([ProcessSignal signal = ProcessSignal.sigkill]) {
    if (_exited) return;
    final id = pid;
    if (id != null) Process.killPid(id, signal);
    if (id == null || signal == ProcessSignal.sigkill) _process.kill(signal);
  }

  /// The `dart` of the Flutter SDK whose `flutter_tester` runs this test.
  static String? _findDart() {
    final sep = Platform.pathSeparator;
    final name = Platform.isWindows ? 'dart.exe' : 'dart';
    var folder = File(Platform.resolvedExecutable).parent;
    while (true) {
      final dart = File('${folder.path}${sep}dart-sdk${sep}bin$sep$name');
      if (dart.existsSync()) return dart.path;
      if (folder.parent.path == folder.path) return null;
      folder = folder.parent;
    }
  }

  static String? _findPackageRoot() {
    var folder = Directory.current.absolute;
    while (true) {
      final pubspec = File(
        '${folder.path}${Platform.pathSeparator}pubspec.yaml',
      );
      if (pubspec.existsSync() &&
          RegExp(
            r'^name:\s*flutter_litert\s*$',
            multiLine: true,
          ).hasMatch(pubspec.readAsStringSync())) {
        return folder.path;
      }
      if (folder.parent.path == folder.path) return null;
      folder = folder.parent;
    }
  }
}
