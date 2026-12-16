@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_litert/src/model_loading/model_cli.dart';
import 'package:flutter_litert/src/model_loading/model_http.dart';

import 'test_manifest.dart';

/// The `download_models` command on the test manifest, in a temporary app
/// folder, with a fake network.
void main() {
  late Directory app;
  late List<Uri> requests;
  late StringBuffer out;
  late StringBuffer err;

  setUp(() async {
    app = await Directory.systemTemp.createTemp('download_models_test_');
    requests = [];
    out = StringBuffer();
    err = StringBuffer();
  });

  tearDown(() async {
    await app.delete(recursive: true);
  });

  ModelFetcher serving({int? status, Uint8List? body}) =>
      FakeFetcher((r) async {
        requests.add(r);
        if (status != null) return fakeResponse(const [], status);
        final bytes = body ?? testFiles[r.pathSegments.last];
        return bytes == null
            ? fakeResponse(const [], 404)
            : fakeResponse(bytes, 200);
      });

  Future<int> run(List<String> args, {ModelFetcher? fetcher}) => runModelCli(
    args,
    testManifest,
    fetcher: fetcher ?? serving(),
    out: out,
    err: err,
    workingDirectory: app.path,
    retryDelay: const Duration(milliseconds: 1),
  );

  String sep(String path) => path.replaceAll('/', Platform.pathSeparator);
  File modelFile(String name, [String dir = 'assets/pkg_a/models']) =>
      File(sep('${app.path}/$dir/$name'));
  File pubspec() => File(sep('${app.path}/pubspec.yaml'));
  void writeLib(String code) {
    File(sep('${app.path}/lib/main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(code);
  }

  group('arguments', () {
    test('--help and --list', () async {
      expect(await run(['--help']), cliExitOk);
      expect(out.toString(), contains('dart run pkg_a:download_models'));
      out.clear();
      expect(await run(['--list']), cliExitOk);
      expect(out.toString(), contains('gh_only.tflite'));
      expect(out.toString(), contains('from pkg_other'));
      expect(requests, isEmpty);
    });

    test('--list and --help name each file\'s folder', () async {
      expect(await run(['--list']), cliExitOk);
      final list = out.toString().split('\n');
      String folderLine(String name) {
        final at = list.indexWhere((l) => l.startsWith('$name '));
        return list.skip(at + 1).firstWhere((l) => l.contains('bundled in'));
      }

      expect(folderLine('a.tflite').trim(), 'bundled in assets/pkg_a/models/');
      expect(
        folderLine('other.tflite').trim(),
        'bundled in assets/pkg_other/models/',
      );
      out.clear();
      expect(await run(['--help']), cliExitOk);
      expect(out.toString(), contains('assets/pkg_a/models/ (pkg_a files)'));
      expect(
        out.toString(),
        contains('assets/pkg_other/models/ (pkg_other files)'),
      );
    });

    for (final args in [
      ['--bogus'],
      ['--models', 'nope.tflite'],
      ['--models'],
      ['--models='],
      ['--auto', '--all'],
      ['--all', '--models', 'a.tflite'],
      ['--host', 'ftp://x.example'],
      ['--out', '.', '--all'],
    ]) {
      test('${args.join(' ')} is a usage error', () async {
        expect(await run(args), cliExitUsage);
        expect(err.toString(), startsWith('Error: '));
        expect(err.toString(), contains('Usage:'));
        expect(requests, isEmpty);
      });
    }
  });

  group('--models and --all', () {
    test('downloads, verifies and writes atomically', () async {
      pubspec().writeAsStringSync('name: app\n');
      expect(
        await run(['--models', 'a.tflite,b.tflite', '--no-pubspec']),
        cliExitOk,
      );
      expect(modelFile('a.tflite').readAsBytesSync(), testFiles['a.tflite']);
      expect(modelFile('b.tflite').readAsBytesSync(), testFiles['b.tflite']);
      expect(requests.map((u) => '$u'), [
        '$githubA/a.tflite',
        '$githubA/b.tflite',
      ]);
      final leftovers = modelFile(
        'a.tflite',
      ).parent.listSync().where((e) => e.path.endsWith('.part'));
      expect(leftovers, isEmpty);
      expect(pubspec().readAsStringSync(), 'name: app\n');
      expect(out.toString(), contains('    - assets/pkg_a/models/'));
    });

    test(
      'a verified copy is skipped; a wrong one or --force downloads',
      () async {
        expect(await run(['--models', 'a.tflite']), cliExitOk);
        expect(requests, hasLength(1));
        expect(await run(['--models', 'a.tflite']), cliExitOk);
        expect(requests, hasLength(1));
        expect(out.toString(), contains('already present'));
        modelFile('a.tflite').writeAsBytesSync([1, 2, 3]);
        expect(await run(['--models', 'a.tflite']), cliExitOk);
        expect(requests, hasLength(2));
        expect(modelFile('a.tflite').readAsBytesSync(), testFiles['a.tflite']);
        expect(await run(['--models', 'a.tflite', '--force']), cliExitOk);
        expect(requests, hasLength(3));
      },
    );

    test('--all writes each file to its owner\'s folder', () async {
      pubspec().writeAsStringSync('name: app\n');
      expect(await run(['--all']), cliExitOk);
      for (final name in testFiles.keys) {
        final folder = name == 'other.tflite'
            ? 'assets/pkg_other/models'
            : 'assets/pkg_a/models';
        expect(
          modelFile(name, folder).readAsBytesSync(),
          testFiles[name],
          reason: name,
        );
      }
      expect(modelFile('other.tflite').existsSync(), isFalse);
      expect(requests.map((u) => '$u'), contains('$githubOther/other.tflite'));
      expect(
        out.toString(),
        contains('other.tflite: 3.0 kB written to assets/pkg_other/models/'),
      );
      expect(
        pubspec().readAsStringSync(),
        'name: app\n\nflutter:\n  assets:\n    - assets/pkg_a/models/\n'
        '    - assets/pkg_other/models/\n',
      );
      out.clear();
      expect(await run(['--all']), cliExitOk);
      expect(requests, hasLength(4));
      expect(out.toString(), contains('pubspec.yaml already lists'));
    });

    test('--no-pubspec prints every folder used', () async {
      expect(
        await run(['--models', 'a.tflite,other.tflite', '--no-pubspec']),
        cliExitOk,
      );
      expect(
        out.toString(),
        contains(
          'the folders:\n\nflutter:\n  assets:\n    - assets/pkg_a/models/\n'
          '    - assets/pkg_other/models/\n',
        ),
      );
      expect(pubspec().existsSync(), isFalse);
    });

    test('a file another package already wrote is skipped', () async {
      // As if pkg_other's own download_models had run first.
      modelFile('other.tflite', 'assets/pkg_other/models')
        ..createSync(recursive: true)
        ..writeAsBytesSync(testFiles['other.tflite']!);
      expect(await run(['--models', 'other.tflite']), cliExitOk);
      expect(requests, isEmpty);
      expect(
        out.toString(),
        contains('other.tflite: already present, SHA-256 verified, skipped.'),
      );
      // A different copy there is replaced by the verified one.
      modelFile(
        'other.tflite',
        'assets/pkg_other/models',
      ).writeAsBytesSync([1, 2, 3]);
      expect(await run(['--models', 'other.tflite']), cliExitOk);
      expect(requests, hasLength(1));
      expect(
        modelFile('other.tflite', 'assets/pkg_other/models').readAsBytesSync(),
        testFiles['other.tflite'],
      );
    });

    test('a failure exits 1 with every attempt and writes nothing', () async {
      expect(
        await run(['--models', 'a.tflite'], fetcher: serving(status: 404)),
        cliExitFailure,
      );
      expect(
        err.toString(),
        contains('a.tflite: GitHub 404; Hugging Face 404'),
      );
      expect(modelFile('a.tflite').existsSync(), isFalse);
    });

    test('wrong bytes: checksum failure, retried, nothing written', () async {
      expect(
        await run([
          '--models',
          'gh_only.tflite',
        ], fetcher: serving(body: Uint8List.fromList([9, 9]))),
        cliExitFailure,
      );
      expect(err.toString(), contains('GitHub 3x wrong SHA-256'));
      expect(requests, hasLength(3));
      expect(modelFile('gh_only.tflite').existsSync(), isFalse);
    });

    test('--host replaces the defaults; known bases keep their role', () async {
      expect(
        await run([
          '--models',
          'a.tflite,other.tflite',
          '--host',
          'https://mirror.example/m/',
          '--host=$hfA',
        ], fetcher: serving(status: 503)),
        cliExitFailure,
      );
      expect(requests.map((u) => '$u').toSet(), {
        'https://mirror.example/m/a.tflite',
        '$hfA/a.tflite',
        'https://mirror.example/m/other.tflite',
        '$hfOther/other.tflite',
      });
    });

    test('--out writes elsewhere and names the bundled() directory', () async {
      pubspec().writeAsStringSync(
        'name: app\nflutter:\n  uses-material-design: true\n',
      );
      expect(
        await run(['--models', 'b.tflite', '--out', 'assets/ml']),
        cliExitOk,
      );
      expect(
        modelFile('b.tflite', 'assets/ml').readAsBytesSync(),
        testFiles['b.tflite'],
      );
      expect(pubspec().readAsStringSync(), contains('    - assets/ml/\n'));
      expect(
        out.toString(),
        contains("TestModels.bundled(directory: 'assets/ml')"),
      );
    });

    test('--out puts other packages\' files there too', () async {
      pubspec().writeAsStringSync('name: app\n');
      expect(
        await run(['--models', 'a.tflite,other.tflite', '--out', 'assets/ml']),
        cliExitOk,
      );
      expect(
        modelFile('other.tflite', 'assets/ml').readAsBytesSync(),
        testFiles['other.tflite'],
      );
      expect(
        Directory(sep('${app.path}/assets/pkg_other')).existsSync(),
        isFalse,
      );
      expect(
        pubspec().readAsStringSync(),
        'name: app\n\nflutter:\n  assets:\n    - assets/ml/\n',
      );
    });
  });

  group('--auto (the default)', () {
    test('bundles what lib/ uses, prints why, adds the pubspec line', () async {
      pubspec().writeAsStringSync('name: app\n');
      writeLib('final d = TestDetector(variant: TestVariant.large);');
      modelFile('b.tflite').createSync(recursive: true);
      expect(await run([]), cliExitOk);
      expect(modelFile('a.tflite').existsSync(), isTrue);
      expect(modelFile('gh_only.tflite').existsSync(), isTrue);
      expect(modelFile('other.tflite').existsSync(), isFalse);
      final text = out.toString();
      expect(text, contains('lib/main.dart:1: TestDetector(...)'));
      expect(text, contains('Bundling 2 file(s): a.tflite, gh_only.tflite'));
      expect(text, contains('not needed by your code'));
      expect(
        pubspec().readAsStringSync(),
        'name: app\n\nflutter:\n  assets:\n    - assets/pkg_a/models/\n',
      );
      out.clear();
      expect(await run(['--auto']), cliExitOk);
      expect(out.toString(), contains('pubspec.yaml already lists'));
    });

    test('a file of another package goes to its folder', () async {
      pubspec().writeAsStringSync('name: app\n');
      writeLib('final d = TestDetector(); final v = d.embed(1);');
      expect(await run([]), cliExitOk);
      expect(
        modelFile('other.tflite', 'assets/pkg_other/models').readAsBytesSync(),
        testFiles['other.tflite'],
      );
      expect(modelFile('other.tflite').existsSync(), isFalse);
      expect(
        pubspec().readAsStringSync(),
        'name: app\n\nflutter:\n  assets:\n    - assets/pkg_a/models/\n'
        '    - assets/pkg_other/models/\n',
      );
    });

    test('the unused note never names another package\'s folder', () async {
      writeLib('final d = TestDetector(enableVariant: false);');
      // Files an app that also uses pkg_other keeps in pkg_other's folder.
      for (final name in ['other.tflite', 'b.tflite', 'own.tflite']) {
        modelFile(name, 'assets/pkg_other/models').createSync(recursive: true);
      }
      modelFile('b.tflite').createSync(recursive: true);
      expect(await run(['--no-pubspec']), cliExitOk);
      final text = out.toString();
      expect(text, contains('Bundling 1 file(s): a.tflite'));
      final notes = text
          .split('\n')
          .where((l) => l.startsWith('Also in'))
          .toList();
      expect(notes, hasLength(1));
      expect(notes.single, contains(sep('assets/pkg_a/models')));
      expect(notes.single, endsWith(': b.tflite'));
      expect(text, isNot(contains(sep('assets/pkg_other/models'))));
      for (final name in ['other.tflite', 'b.tflite', 'own.tflite']) {
        expect(modelFile(name, 'assets/pkg_other/models').existsSync(), isTrue);
      }
    });

    test('an old copy of another package\'s file is a second copy', () async {
      writeLib('final d = TestDetector(enableVariant: false); d.embed(1);');
      // Bundled here by an older download_models, before files moved to
      // their owner's folder.
      modelFile('other.tflite')
        ..createSync(recursive: true)
        ..writeAsBytesSync(testFiles['other.tflite']!);
      expect(await run(['--no-pubspec']), cliExitOk);
      expect(
        modelFile('other.tflite', 'assets/pkg_other/models').existsSync(),
        isTrue,
      );
      expect(
        out.toString(),
        contains(
          'second copies of files your code loads from their owner\'s folder '
          '(delete them to make the app smaller): other.tflite (bundled from '
          'assets/pkg_other/models/)',
        ),
      );
      expect(out.toString(), isNot(contains('not needed by your code')));
    });

    test('--out: the unused note skips other packages\' files', () async {
      writeLib('final d = TestDetector(enableVariant: false);');
      for (final name in ['b.tflite', 'other.tflite']) {
        modelFile(name, 'assets/ml').createSync(recursive: true);
      }
      expect(await run(['--out', 'assets/ml', '--no-pubspec']), cliExitOk);
      final note = out
          .toString()
          .split('\n')
          .singleWhere((l) => l.startsWith('Also in'));
      expect(note, endsWith(': b.tflite'));
    });

    test('no lib/ folder: exit 1', () async {
      expect(await run([]), cliExitFailure);
      expect(err.toString(), contains('no lib/ folder'));
    });

    test('no use of the package: exit 1, nothing downloaded', () async {
      writeLib('void main() {}');
      expect(await run([]), cliExitFailure);
      expect(err.toString(), contains('no use of TestDetector'));
      expect(requests, isEmpty);
    });
  });

  group('--out is compared as a path, not as text', () {
    late String project;

    setUp(() {
      project = sep('${app.path}/project');
      Directory(project).createSync();
      File(sep('$project/pubspec.yaml')).writeAsStringSync('name: app\n');
    });

    Future<int> runIn(String workingDirectory, List<String> args) =>
        runModelCli(
          args,
          testManifest,
          fetcher: serving(),
          out: out,
          err: err,
          workingDirectory: workingDirectory,
          retryDelay: const Duration(milliseconds: 1),
        );
    String projectPubspec() =>
        File(sep('$project/pubspec.yaml')).readAsStringSync();

    for (final outside in ['../sibling', '../project2', 'assets/../../x']) {
      test('--out $outside is outside the app: pubspec.yaml is not '
          'touched', () async {
        expect(
          await runIn(project, ['--models', 'a.tflite', '--out', sep(outside)]),
          cliExitOk,
        );
        final folder = outside.split('/').last;
        expect(
          File(sep('${app.path}/$folder/a.tflite')).readAsBytesSync(),
          testFiles['a.tflite'],
        );
        expect(
          out.toString(),
          contains(
            'Note: ${sep('${app.path}/$folder')} is outside the current '
            'folder',
          ),
        );
        expect(projectPubspec(), 'name: app\n');
      });
    }

    for (final root in ['x/..', './', 'assets/pkg_a/../..', 'a/b/../../.']) {
      test('--out $root is the app\'s root folder: a usage error', () async {
        expect(
          await runIn(project, ['--models', 'a.tflite', '--out', sep(root)]),
          cliExitUsage,
        );
        expect(err.toString(), contains('not the app\'s root folder'));
        expect(requests, isEmpty);
        expect(Directory(project).listSync(), hasLength(1));
        expect(projectPubspec(), 'name: app\n');
      });
    }

    test('the asset entry is the normalized folder', () async {
      expect(
        await runIn(project, [
          '--models',
          'a.tflite',
          '--out',
          sep('assets/../assets/./ml//'),
        ]),
        cliExitOk,
      );
      expect(
        File(sep('$project/assets/ml/a.tflite')).readAsBytesSync(),
        testFiles['a.tflite'],
      );
      expect(
        projectPubspec(),
        'name: app\n\nflutter:\n  assets:\n    - assets/ml/\n',
      );
      expect(
        out.toString(),
        contains("TestModels.bundled(directory: 'assets/ml')"),
      );
    });

    test('an absolute --out inside the app, and a working directory written '
        'with . and a trailing separator', () async {
      expect(
        await runIn(sep('$project/./lib/../'), [
          '--models',
          'a.tflite',
          '--out',
          sep('${app.path}/x/../project/assets/ml'),
        ]),
        cliExitOk,
      );
      expect(
        projectPubspec(),
        'name: app\n\nflutter:\n  assets:\n    - assets/ml/\n',
      );
      expect(out.toString(), isNot(contains('outside the current folder')));
    });
  });

  group('.part files of a killed run', () {
    test('are swept at the start of the next run in that folder', () async {
      final folder = modelFile('a.tflite').parent..createSync(recursive: true);
      File left(String name) =>
          File('${folder.path}${Platform.pathSeparator}$name')
            ..writeAsStringSync('left over');
      final swept = [
        left('a.tflite.999999.1f.part'),
        // A file of the manifest this run does not download.
        left('b.tflite.5.abcdef01.part'),
      ];
      final kept = [
        left('notes.txt.1.2.part'),
        left('a.tflite.x.part'),
        left('a.tflite.part'),
        left('a.tflite.1.123456789.part'),
        left('xa.tflite.1.2.part'),
      ];
      expect(await run(['--models', 'a.tflite', '--no-pubspec']), cliExitOk);
      for (final file in swept) {
        expect(file.existsSync(), isFalse, reason: file.path);
      }
      for (final file in kept) {
        expect(file.existsSync(), isTrue, reason: file.path);
      }
      expect(modelFile('a.tflite').readAsBytesSync(), testFiles['a.tflite']);
    });

    test('also when the file is already there', () async {
      expect(await run(['--models', 'a.tflite', '--no-pubspec']), cliExitOk);
      final part = File('${modelFile('a.tflite').path}.77.0a.part')
        ..writeAsStringSync('left over');
      expect(await run(['--models', 'a.tflite', '--no-pubspec']), cliExitOk);
      expect(requests, hasLength(1));
      expect(part.existsSync(), isFalse);
    });
  });

  test('an existing file that cannot be read: a message and exit 1', () async {
    final file = modelFile('a.tflite')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    if (Platform.isWindows) {
      markTestSkipped('No chmod on Windows.');
      return;
    }
    Process.runSync('chmod', ['000', file.path]);
    addTearDown(() => Process.runSync('chmod', ['644', file.path]));
    try {
      file.readAsBytesSync();
      markTestSkipped('This user reads the file whatever its mode (root).');
      return;
    } on FileSystemException {
      // As wanted.
    }
    expect(
      await run(['--models', 'a.tflite,b.tflite', '--no-pubspec']),
      cliExitFailure,
    );
    expect(
      err.toString(),
      allOf(
        contains('Error: a.tflite: cannot read ${file.path} to check it'),
        contains('--force'),
        contains('1 of 2 model file(s) failed: a.tflite'),
      ),
    );
    // The other file is still downloaded; --force replaces the first.
    expect(modelFile('b.tflite').readAsBytesSync(), testFiles['b.tflite']);
    expect(
      await run(['--models', 'a.tflite', '--no-pubspec', '--force']),
      cliExitOk,
    );
    expect(modelFile('a.tflite').readAsBytesSync(), testFiles['a.tflite']);
  });

  group('addPubspecAsset', () {
    const entry = 'assets/pkg_a/models/';

    /// What [addPubspecAsset] refuses to edit is also left alone by the
    /// command, which says what to add and still succeeds.
    Future<void> expectUntouched(String yaml, String line) async {
      expect(
        () => addPubspecAsset(yaml, entry),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('(`$line`)'),
          ),
        ),
      );
      out.clear();
      err.clear();
      pubspec().writeAsStringSync(yaml);
      expect(await run(['--models', 'a.tflite']), cliExitOk);
      expect(pubspec().readAsStringSync(), yaml);
      expect(
        err.toString(),
        allOf(
          contains('Warning: pubspec.yaml was not changed: line '),
          contains('(`$line`)'),
          contains('\nflutter:\n  assets:\n    - assets/pkg_a/models/\n'),
        ),
      );
      expect(out.toString(), isNot(contains('Added')));
    }

    test('a flow list is not edited', () async {
      await expectUntouched(
        'name: app\nflutter:\n  assets: [assets/logo.png]\n',
        'assets: [assets/logo.png]',
      );
      await expectUntouched(
        'name: app\r\nflutter:\r\n  uses-material-design: true\r\n'
            '  assets: [ a.png, "b/" ] # images\r\n',
        'assets: [ a.png, "b/" ] # images',
      );
      await expectUntouched('flutter:\n  assets: []\n', 'assets: []');
      await expectUntouched(
        'flutter:\n  assets:\n    [a.png,\n     b.png]\n',
        '[a.png,',
      );
    });

    test('a flow list that already has the entry needs no change', () {
      for (final list in [
        '[assets/pkg_a/models/]',
        '[a.png, assets/pkg_a/models]',
        '[ "assets/pkg_a/models/" , b/ ] # models',
        "['assets/pkg_a/models/']",
      ]) {
        expect(
          addPubspecAsset('flutter:\n  assets: $list\n', entry),
          isNull,
          reason: list,
        );
      }
    });

    test('an empty flow map and other one-line values of flutter: are not '
        'edited', () async {
      await expectUntouched('name: app\nflutter: {}\n', 'flutter: {}');
      await expectUntouched(
        'name: app\nflutter: {assets: [a.png]}\ndev: x\n',
        'flutter: {assets: [a.png]}',
      );
      await expectUntouched('flutter: null\n', 'flutter: null');
      await expectUntouched('flutter:\n  {}\n', '{}');
    });

    test('quoted and repeated keys are not edited', () async {
      await expectUntouched('"flutter":\n  assets:\n    - a/\n', '"flutter":');
      await expectUntouched(
        'flutter:\n  \'assets\':\n    - a/\n',
        '\'assets\':',
      );
      await expectUntouched(
        'flutter:\n  assets:\n    - a/\nname: app\nflutter:\n  fonts: []\n',
        'flutter:',
      );
      await expectUntouched(
        'flutter:\n  assets:\n    - a/\n  assets:\n    - b/\n',
        'assets:',
      );
    });

    test('flutter: with nothing under it gets the section', () {
      expect(
        addPubspecAsset('name: app\nflutter:\n', entry),
        'name: app\nflutter:\n  assets:\n    - assets/pkg_a/models/\n',
      );
      expect(
        addPubspecAsset('flutter: # the app\nname: app\n', entry),
        'flutter: # the app\n  assets:\n    - assets/pkg_a/models/\n'
        'name: app\n',
      );
    });

    test('assets: with nothing under it gets the entry', () {
      expect(
        addPubspecAsset(
          'flutter:\n  assets:\n  uses-material-design: true\n',
          entry,
        ),
        'flutter:\n  assets:\n    - assets/pkg_a/models/\n'
        '  uses-material-design: true\n',
      );
    });

    test('comments are kept, and are not taken for keys or entries', () {
      expect(
        addPubspecAsset(
          'name: app\n'
          '# flutter: {}\n'
          'flutter: # the app\n'
          '  # assets: [none]\n'
          '  uses-material-design: true # icons\n'
          '\n'
          '  assets: # bundled\n'
          '    # - assets/pkg_a/models/\n'
          '    - a.png # the logo\n'
          '\n'
          '    # more to come\n'
          'dev_dependencies: {}\n',
          entry,
        ),
        'name: app\n'
        '# flutter: {}\n'
        'flutter: # the app\n'
        '  # assets: [none]\n'
        '  uses-material-design: true # icons\n'
        '\n'
        '  assets: # bundled\n'
        '    # - assets/pkg_a/models/\n'
        '    - a.png # the logo\n'
        '    - assets/pkg_a/models/\n'
        '\n'
        '    # more to come\n'
        'dev_dependencies: {}\n',
      );
    });

    test('a list whose items are not indented under assets:', () {
      expect(
        addPubspecAsset('flutter:\n  assets:\n  - a.png\n  fonts: []\n', entry),
        'flutter:\n  assets:\n  - a.png\n  - assets/pkg_a/models/\n'
        '  fonts: []\n',
      );
    });

    test('an entry written as a path: item is already listed', () {
      expect(
        addPubspecAsset(
          'flutter:\n  assets:\n    - path: assets/pkg_a/models/\n'
          '      flavors: [a]\n',
          entry,
        ),
        isNull,
      );
    });

    test('creates flutter: and assets: when missing', () {
      expect(
        addPubspecAsset('name: app\n', entry),
        'name: app\n\nflutter:\n  assets:\n    - assets/pkg_a/models/\n',
      );
      expect(
        addPubspecAsset(
          'name: app\nflutter:\n  uses-material-design: true\n',
          entry,
        ),
        'name: app\nflutter:\n  assets:\n    - assets/pkg_a/models/\n'
        '  uses-material-design: true\n',
      );
    });

    test('appends to an existing list, keeping its indentation', () {
      expect(
        addPubspecAsset(
          'flutter:\n    assets:\n      - a.png\n      - b/\n    fonts: []\n'
          'dev: x\n',
          entry,
        ),
        'flutter:\n    assets:\n      - a.png\n      - b/\n'
        '      - assets/pkg_a/models/\n    fonts: []\ndev: x\n',
      );
    });

    test('keeps item continuations with the item', () {
      expect(
        addPubspecAsset(
          'flutter:\n  assets:\n    - path: x/\n      flavors: [a]\n',
          entry,
        ),
        'flutter:\n  assets:\n    - path: x/\n      flavors: [a]\n'
        '    - assets/pkg_a/models/\n',
      );
    });

    test('an entry already listed is left alone', () {
      for (final listed in [
        'assets/pkg_a/models/',
        'assets/pkg_a/models',
        '"assets/pkg_a/models/"',
        "'assets/pkg_a/models/' # models",
      ]) {
        expect(
          addPubspecAsset('flutter:\n  assets:\n    - $listed\n', entry),
          isNull,
          reason: listed,
        );
      }
    });

    test('a parent folder does not count (folders are not recursive)', () {
      expect(
        addPubspecAsset('flutter:\n  assets:\n    - assets/\n', entry),
        'flutter:\n  assets:\n    - assets/\n    - assets/pkg_a/models/\n',
      );
    });

    test('keeps CRLF line endings', () {
      expect(
        addPubspecAsset(
          'name: app\r\nflutter:\r\n  assets:\r\n    - a/\r\n',
          entry,
        ),
        'name: app\r\nflutter:\r\n  assets:\r\n    - a/\r\n'
        '    - assets/pkg_a/models/\r\n',
      );
    });

    test('keeps mixed LF and CRLF line endings per line', () {
      expect(
        addPubspecAsset('name: app\r\nflutter:\n  assets:\n    - a/\n', entry),
        'name: app\r\nflutter:\n  assets:\n    - a/\n'
        '    - assets/pkg_a/models/\n',
      );
      expect(
        addPubspecAsset(
          'name: app\nflutter:\r\n  assets:\r\n    - a/\r\n',
          entry,
        ),
        'name: app\nflutter:\r\n  assets:\r\n    - a/\r\n'
        '    - assets/pkg_a/models/\r\n',
      );
    });

    test('handles a UTF-8 byte order mark before a first-line flutter key', () {
      expect(
        addPubspecAsset('\uFEFFflutter:\n  assets:\n    - a/\n', entry),
        '\uFEFFflutter:\n  assets:\n    - a/\n    - assets/pkg_a/models/\n',
      );
      expect(
        addPubspecAsset(
          '\uFEFFflutter:\n  uses-material-design: true\n',
          entry,
        ),
        '\uFEFFflutter:\n  assets:\n    - assets/pkg_a/models/\n'
        '  uses-material-design: true\n',
      );
    });
  });
}
