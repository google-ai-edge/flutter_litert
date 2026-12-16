@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The import rules of the model loading library, checked on the source:
///
/// - `model_loading_manifest.dart` imports neither Flutter nor `dart:io`, nor
///   any other package: a manifest is used by a package's `download_models`
///   command, which runs under `dart run` and cannot load `dart:ui`, and by
///   apps on every platform.
/// - `model_loading_cli.dart` is pure Dart: no Flutter, no `dart:ui` and no
///   other package, so a `bin/download_models.dart` runs under `dart run`.
/// - `model_loading.dart` brings in no package beyond the ones flutter_litert
///   already depends on (Flutter and `package:web`).
/// - `flutter_litert.dart` reaches none of the model loading code, so apps
///   that do not import it compile none of it.
void main() {
  final directive = RegExp(
    r'''^\s*(?:import|export)\s+((?:'[^']*'|"[^"]*"|[^;'"])*);''',
    multiLine: true,
  );
  final quoted = RegExp(r'''['"]([^'"]+)['"]''');

  /// Every URI the library at [path] imports or exports, with the targets
  /// of conditional directives.
  Set<String> urisOf(String path) {
    final source = File(path).readAsStringSync();
    return {
      for (final match in directive.allMatches(source))
        for (final uri in quoted.allMatches(match.group(1)!)) uri.group(1)!,
    };
  }

  /// The files of this package reachable from [entry], and the `dart:` and
  /// other packages' URIs they import.
  ({Set<String> files, Set<String> external}) closure(String entry) {
    final files = <String>{};
    final external = <String>{};
    final pending = [entry];
    while (pending.isNotEmpty) {
      final path = pending.removeLast();
      if (!files.add(path)) continue;
      for (final uri in urisOf(path)) {
        if (uri.startsWith('dart:')) {
          external.add(uri);
        } else if (uri.startsWith('package:flutter_litert/')) {
          pending.add('lib/${uri.substring('package:flutter_litert/'.length)}');
        } else if (uri.startsWith('package:')) {
          external.add(uri.substring(0, uri.indexOf('/')));
        } else {
          pending.add(
            File(path).parent.uri.resolve(uri).toFilePath(windows: false),
          );
        }
      }
    }
    return (files: files, external: external);
  }

  test('model_loading_manifest.dart imports nothing', () {
    final manifest = closure('lib/model_loading_manifest.dart');
    expect(
      manifest.files,
      unorderedEquals({
        'lib/model_loading_manifest.dart',
        'lib/src/model_loading/model_errors.dart',
        'lib/src/model_loading/model_manifest.dart',
        'lib/src/model_loading/model_progress.dart',
        'lib/src/model_loading/model_usage_scanner.dart',
      }),
    );
    expect(
      manifest.external,
      isEmpty,
      reason:
          'dart run cannot load dart:ui, and the web has no dart:io; a new '
          'import here must bring in neither, nor a new dependency',
    );
  });

  test('model_loading_cli.dart is pure Dart', () {
    final cli = closure('lib/model_loading_cli.dart');
    expect(
      cli.files,
      containsAll(<String>{
        'lib/model_loading_manifest.dart',
        'lib/src/model_loading/model_cli.dart',
        'lib/src/model_loading/model_fetch.dart',
        'lib/src/model_loading/model_http.dart',
        'lib/src/model_loading/model_sha256.dart',
      }),
    );
    expect(
      cli.files.where((f) => f.contains('model_provider')),
      isEmpty,
      reason: 'the provider imports Flutter',
    );
    // model_http.dart's conditional import names the web fetcher, which
    // dart run never compiles; only its own imports matter here.
    final reachedOnVm = cli.external.difference({'package:web'});
    expect(
      reachedOnVm,
      everyElement(startsWith('dart:')),
      reason: 'dart run cannot load Flutter or other packages here',
    );
    expect(reachedOnVm, isNot(contains('dart:ui')));
  });

  test('model_loading.dart needs no new dependency', () {
    final library = closure('lib/model_loading.dart');
    expect(library.external.where((u) => !u.startsWith('dart:')).toSet(), {
      'package:flutter',
      'package:web',
    });
  });

  test('flutter_litert.dart reaches no model loading code', () {
    for (final entry in [
      'lib/flutter_litert.dart',
      'lib/flutter_litert_web.dart',
      'lib/native.dart',
    ]) {
      final main = closure(entry);
      expect(
        main.files.where((f) => f.contains('model_loading')),
        isEmpty,
        reason: entry,
      );
    }
  });
}
