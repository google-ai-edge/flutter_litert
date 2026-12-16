@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_litert/src/model_loading/model_cache_io.dart';
import 'package:flutter_litert/model_loading.dart';

import 'test_manifest.dart';

/// File-system specifics of the native model cache.
void main() {
  late Directory directory;
  late ModelCache cache;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('model_cache_io_test_');
    cache = ModelCache(
      packageName: 'model_cache_io_test',
      releaseTag: 'models-test',
      directory: '${directory.path}${Platform.pathSeparator}nested',
    );
  });

  tearDown(() => directory.delete(recursive: true));

  List<String> names() =>
      Directory('${directory.path}${Platform.pathSeparator}nested')
          .listSync()
          .map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last)
          .toList()
        ..sort();

  test('a miss returns null and deleting a missing file is fine', () async {
    expect(await cache.read('a.tflite'), isNull);
    await cache.delete('a.tflite');
    await cache.clear(['a.tflite']);
  });

  test('write creates the directory and leaves no .part file', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    await cache.write('a.tflite', bytes);
    expect(await cache.read('a.tflite'), bytes);
    expect(names(), ['a.tflite']);
  });

  test('write replaces an existing file', () async {
    await cache.write('a.tflite', Uint8List.fromList([1]));
    await cache.write('a.tflite', Uint8List.fromList([2, 2]));
    expect(await cache.read('a.tflite'), [2, 2]);
  });

  test('concurrent writes of one file all succeed', () async {
    final bytes = Uint8List.fromList(List.filled(1 << 16, 9));
    await Future.wait([
      for (var i = 0; i < 8; i++) cache.write('a.tflite', bytes),
    ]);
    expect(await cache.read('a.tflite'), bytes);
    expect(names(), ['a.tflite']);
  });

  test('clear removes only the named files and their .part files', () async {
    await cache.write('a.tflite', Uint8List.fromList([1]));
    await cache.write('b.tflite', Uint8List.fromList([2]));
    final nested = '${directory.path}${Platform.pathSeparator}nested';
    void put(String name) =>
        File('$nested${Platform.pathSeparator}$name').writeAsBytesSync([0]);
    put('a.tflite.4242.9f3a.part'); // a crashed write of a.tflite
    put('b.tflite.1.2.part'); // b.tflite is not cleared
    put('notes.txt');
    put('a.tflite.bak');
    put('a.tflite.x.part');
    put('xa.tflite');
    Directory('$nested${Platform.pathSeparator}keep').createSync();
    await cache.clear(['a.tflite']);
    expect(names(), [
      'a.tflite.bak',
      'a.tflite.x.part',
      'b.tflite',
      'b.tflite.1.2.part',
      'keep',
      'notes.txt',
      'xa.tflite',
    ]);
    expect(await cache.read('a.tflite'), isNull);
    expect(await cache.read('b.tflite'), [2]);
  });

  group('clearCache in a folder passed as cacheDirectory', () {
    setUpAll(() {
      ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
    });

    late int requests;
    ModelFetcher serving() => FakeFetcher((uri) async {
      requests++;
      final bytes = testFiles[uri.pathSegments.last];
      return bytes == null
          ? fakeResponse(const [], 404)
          : fakeResponse(bytes, 200);
    });

    setUp(() => requests = 0);

    String inFolder(String name) =>
        '${directory.path}${Platform.pathSeparator}$name';

    test('keeps every file of the app in that folder', () async {
      // The app passed one of its own folders, as is (no sub-folder).
      File(inFolder('notes.txt')).writeAsStringSync('the app own file');
      File(inFolder('photo.jpg')).writeAsBytesSync([1, 2, 3]);
      File(inFolder('a.tflite.bak')).writeAsBytesSync([4]);
      Directory(inFolder('drafts')).createSync();
      File(
        '${inFolder('drafts')}${Platform.pathSeparator}a.tflite',
      ).writeAsBytesSync([5]);
      final models = TestModels.download(
        cacheDirectory: directory.path,
        fetcher: serving(),
      );
      await models.download(['a.tflite', 'b.tflite']);
      File(inFolder('b.tflite.77.ff.part')).writeAsBytesSync([0]);
      expect(requests, 2);

      await models.clearCache();
      expect(await models.missing(['a.tflite', 'b.tflite']), [
        'a.tflite',
        'b.tflite',
      ]);
      expect(
        File(inFolder('notes.txt')).readAsStringSync(),
        'the app own file',
      );
      expect(File(inFolder('photo.jpg')).readAsBytesSync(), [1, 2, 3]);
      expect(File(inFolder('a.tflite.bak')).existsSync(), isTrue);
      expect(
        File(
          '${inFolder('drafts')}${Platform.pathSeparator}a.tflite',
        ).readAsBytesSync(),
        [5],
      );
      expect(File(inFolder('b.tflite.77.ff.part')).existsSync(), isFalse);

      // Downloads still work after clearCache.
      expect(await models.load('a.tflite'), testFiles['a.tflite']);
      expect(requests, 3);
      expect(await models.isAvailable('a.tflite'), isTrue);
    });

    test('keeps the files of another package in a shared folder', () async {
      final mine = TestModels.download(
        cacheDirectory: directory.path,
        fetcher: serving(),
      );
      await mine.download(['a.tflite', 'other.tflite']);
      await mine.clearCache();
      expect(File(inFolder('a.tflite')).existsSync(), isFalse);
      expect(File(inFolder('other.tflite')).existsSync(), isTrue);
      final owner = OtherModels.download(
        cacheDirectory: directory.path,
        fetcher: FakeFetcher((uri) async => fail('Unexpected request $uri')),
      );
      expect(await owner.load('other.tflite'), testFiles['other.tflite']);
      await mine.download(['a.tflite']);
      await owner.clearCache();
      expect(File(inFolder('other.tflite')).existsSync(), isFalse);
      expect(File(inFolder('a.tflite')).existsSync(), isTrue);
    });
  });

  group('part names', () {
    final sep = Platform.pathSeparator;
    final sha = 'ab' * 32;
    final sha16 = sha.substring(0, 16);
    final longAgo = DateTime.now().subtract(const Duration(hours: 2));
    // The process id of some other process.
    final otherPid = pid + 1;
    late String nested;

    setUp(() {
      nested = '${directory.path}${sep}nested';
      Directory(nested).createSync();
    });

    File put(String name, {bool old = true}) {
      final file = File('$nested$sep$name')..writeAsStringSync('{}');
      if (old) file.setLastModifiedSync(longAgo);
      return file;
    }

    test('the resumable part of model.1 is never taken for a part of '
        'model', () async {
      // `model.1.<16 hex>.part` also reads as <name>.<pid>.<hex>.part.
      put('model.1.$sha16.part');
      put('model.1.$sha16.part.json');
      put('model.1.$sha16.part.lock');
      put('model.1.$sha16.part.$otherPid.5.lock');
      // What a killed write of each file leaves (as earlier cores did too).
      put('model.4242.9f3a.part');
      put('model.1.4242.9f3a0b1c.part');

      expect(
        await cache.removeStaleParts('model', const Duration(hours: 1)),
        1,
      );
      expect(names(), [
        'model.1.4242.9f3a0b1c.part',
        'model.1.$sha16.part',
        'model.1.$sha16.part.$otherPid.5.lock',
        'model.1.$sha16.part.json',
        'model.1.$sha16.part.lock',
      ]);
      put('model.4242.9f3a.part', old: false);
      await cache.clear(['model']);
      expect(names(), [
        'model.1.4242.9f3a0b1c.part',
        'model.1.$sha16.part',
        'model.1.$sha16.part.$otherPid.5.lock',
        'model.1.$sha16.part.json',
        'model.1.$sha16.part.lock',
      ]);

      // The file they belong to keeps its resumable part for its time...
      expect(
        await cache.removeStaleParts(
          'model.1',
          const Duration(hours: 1),
          sha256: sha,
          resumableAge: const Duration(days: 7),
        ),
        1,
      );
      expect(names(), [
        'model.1.$sha16.part',
        'model.1.$sha16.part.$otherPid.5.lock',
        'model.1.$sha16.part.json',
        'model.1.$sha16.part.lock',
      ]);
      // ... and clear removes it with its record, lock file and that claim.
      await cache.clear(['model.1']);
      expect(names(), isEmpty);
    });

    test('a part of another file with a longer name is left alone', () async {
      put('a.tflite.$sha16.part');
      put('a.tflite.$sha16.part.json');
      put('a.tflite.$sha16.part.lock');
      put('a.tflite.$sha16.part.$otherPid.5.lock');
      put('a.tflite.12.0f.part');
      for (final other in ['a', 'tflite', 'a.tflite.$sha16', 'a.tflite.12']) {
        expect(await cache.removeStaleParts(other, Duration.zero), 0);
        await cache.clear([other]);
      }
      expect(names(), hasLength(5));
      await cache.clear(['a.tflite']);
      expect(names(), isEmpty);
    });
  });

  group('paths', () {
    final sep = Platform.pathSeparator;

    test('canonicalPath gives one form to every way of naming a folder', () {
      String posix(String path) =>
          ModelCache.canonicalPath(path, windows: false, current: '/work/app');
      expect(posix('/data/cache'), '/data/cache');
      expect(posix('/data/cache/'), '/data/cache');
      expect(posix('/data//cache/./'), '/data/cache');
      expect(posix('/data/x/../cache/a.part'), '/data/cache/a.part');
      expect(posix('cache/a.part'), '/work/app/cache/a.part');
      expect(posix('./cache/../cache/'), '/work/app/cache');
      expect(posix('/../x'), '/x');
      expect(posix('/'), '/');
      // A backslash is an ordinary character there, and case matters.
      expect(posix(r'/data\Cache'), r'/data\Cache');

      String windows(String path) => ModelCache.canonicalPath(
        path,
        windows: true,
        current: r'C:\Work\App',
      );
      expect(windows(r'C:\Data\Cache'), r'c:\data\cache');
      expect(windows('C:/Data/Cache/'), r'c:\data\cache');
      expect(windows(r'c:\data\.\x\..\CACHE\\a.part'), r'c:\data\cache\a.part');
      expect(windows('cache/a.part'), r'c:\work\app\cache\a.part');
      expect(windows(r'\\Server\Share\Cache\'), r'\\server\share\cache');
      expect(windows('//Server/Share/x/../Cache'), r'\\server\share\cache');
      // The ways people write one folder there give one form.
      expect(windows('c:/data/cache'), windows(r'C:\DATA\Cache\'));
      // Not supported: these keep a form of their own.
      expect(windows(r'\Data\Cache'), r'\data\cache');
      expect(windows('C:cache'), r'c:\cache');
      expect(windows(r'\\?\C:\Data'), r'\\?\c:\data');
    });

    for (final (form, suffix) in [
      ('ending in a separator', sep),
      ('ending in two separators', '$sep$sep'),
      ('ending in a dot', '$sep.'),
      ('through ..', '${sep}x$sep..'),
    ]) {
      test('a folder $form: open parts are still left alone', () async {
        final nested = '${directory.path}${sep}nested';
        final odd = ModelCache(
          packageName: 'model_cache_io_test',
          releaseTag: 'models-test',
          directory: '$nested$suffix',
        );
        final sha = 'ab' * 32;
        final part = await odd.openPart('a.tflite');
        final resumable = (await odd.openResumablePart(
          'a.tflite',
          sha256: sha,
          size: 10,
        ))!;
        await part.add([1]);
        await resumable.add([2]);
        // Under either name of the folder.
        for (final clearing in [odd, cache]) {
          expect(await clearing.removeStaleParts('a.tflite', Duration.zero), 0);
          await clearing.clear(['a.tflite']);
          expect(
            await clearing.openResumablePart('a.tflite', sha256: sha, size: 10),
            isNull,
          );
        }
        // (Creating `x/..` made the folder x.)
        List<String> files() => names().where((n) => n != 'x').toList();
        // Two parts and a record, plus a lock file and a claim on POSIX.
        expect(files(), hasLength(Platform.isWindows ? 3 : 5));
        expect(File(part.path).existsSync(), isTrue);
        expect(File(resumable.path).existsSync(), isTrue);
        await part.discard();
        await resumable.discard();
        expect(files(), isEmpty);
      });
    }
  });

  group('the verification stamp', () {
    final sep = Platform.pathSeparator;
    final bytes = Uint8List.fromList(List.generate(5000, (i) => i & 0xff));
    final sha = sha256Hex(bytes);
    final longAgo = DateTime.now().subtract(const Duration(hours: 2));
    late File file;

    setUp(() async {
      await cache.write('a.tflite', bytes);
      file = File(await cache.pathOf('a.tflite'));
      file.setLastModifiedSync(longAgo);
    });

    test('describes the file hashOf read', () async {
      expect(await cache.hashOf(file.path), (bytes.length, sha));
      await cache.stamp('a.tflite', sha);
      expect(await cache.isStamped('a.tflite', sha, bytes.length), isTrue);
      expect(
        File('${file.path}.verified').readAsStringSync(),
        '$sha ${bytes.length} '
        '${file.lastModifiedSync().millisecondsSinceEpoch}',
      );
    });

    test('is not written for a file changed after it was hashed', () async {
      await cache.hashOf(file.path);
      // Same size, other content: only the modification time shows it.
      file.writeAsBytesSync(Uint8List(bytes.length));
      await cache.stamp('a.tflite', sha);
      expect(File('${file.path}.verified').existsSync(), isFalse);
      expect(await cache.isStamped('a.tflite', sha, bytes.length), isFalse);
    });

    test('is not written without a hash, or for another SHA-256', () async {
      await cache.stamp('a.tflite', sha);
      expect(File('${file.path}.verified').existsSync(), isFalse);
      await cache.hashOf(file.path);
      await cache.stamp('a.tflite', 'cd' * 32);
      expect(File('${file.path}.verified').existsSync(), isFalse);
      // One hash gives one stamp.
      await cache.stamp('a.tflite', sha);
      expect(File('${file.path}.verified').existsSync(), isFalse);
    });

    test('a file dated ahead of the clock is stamped all the same', () async {
      // The clock was set back, or the file came before the device had the
      // time: the stamp can never be newer than the file.
      final ahead = DateTime.now().add(const Duration(hours: 3));
      file.setLastModifiedSync(ahead);
      await cache.hashOf(file.path);
      await cache.stamp('a.tflite', sha);
      expect(await cache.isStamped('a.tflite', sha, bytes.length), isTrue);
      // A change still shows: it gives the file the time of the clock.
      file.writeAsBytesSync(Uint8List(bytes.length));
      expect(await cache.isStamped('a.tflite', sha, bytes.length), isFalse);
    });

    test('a file dated within a tick of the clock is hashed again', () async {
      // Same tick as the stamp, or a moment ahead of the clock: a change in
      // that tick would not show.
      for (final offset in [Duration.zero, const Duration(seconds: 1)]) {
        await cache.write('a.tflite', bytes);
        final time = DateTime.now().add(offset);
        file.setLastModifiedSync(time);
        await cache.hashOf(file.path);
        await cache.stamp('a.tflite', sha);
        final stampFile = File('${file.path}.verified');
        expect(stampFile.existsSync(), isTrue);
        if (offset == Duration.zero) {
          stampFile.setLastModifiedSync(file.lastModifiedSync());
        }
        expect(await cache.isStamped('a.tflite', sha, bytes.length), isFalse);
      }
    });

    test('a later change of size or time is detected', () async {
      await cache.hashOf(file.path);
      await cache.stamp('a.tflite', sha);
      file.setLastModifiedSync(longAgo.add(const Duration(minutes: 1)));
      expect(await cache.isStamped('a.tflite', sha, bytes.length), isFalse);
    });

    for (final keepSource in [false, true]) {
      test('commit refuses an import changed after it was hashed '
          '(keepSource: $keepSource)', () async {
        final source = File('${directory.path}${sep}import.bin')
          ..writeAsBytesSync(bytes);
        source.setLastModifiedSync(longAgo);
        await cache.delete('a.tflite');
        await cache.hashOf(source.path);
        source.writeAsBytesSync(Uint8List(bytes.length));
        await expectLater(
          cache.commit(
            'a.tflite',
            source.path,
            sha256: sha,
            keepSource: keepSource,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(source.existsSync(), isTrue);
        expect(names(), isEmpty);
      });

      test('commit stamps an import as it was hashed '
          '(keepSource: $keepSource)', () async {
        final source = File('${directory.path}${sep}import.bin')
          ..writeAsBytesSync(bytes);
        source.setLastModifiedSync(longAgo);
        await cache.delete('a.tflite');
        await cache.hashOf(source.path);
        await cache.commit(
          'a.tflite',
          source.path,
          sha256: sha,
          keepSource: keepSource,
        );
        expect(source.existsSync(), keepSource);
        expect(names(), ['a.tflite', 'a.tflite.verified']);
        expect(await cache.read('a.tflite'), bytes);
        final stamp = File('${file.path}.verified').readAsStringSync();
        expect(
          stamp,
          '$sha ${bytes.length} '
          '${file.lastModifiedSync().millisecondsSinceEpoch}',
        );
      });
    }

    test('commit removes target and throws if import changed right before '
        'rename', () async {
      addTearDown(() => ModelCache.debugBeforeCommitRename = null);
      final source = File('${directory.path}${sep}import.bin')
        ..writeAsBytesSync(bytes);
      source.setLastModifiedSync(longAgo);
      await cache.delete('a.tflite');
      await cache.hashOf(source.path);
      ModelCache.debugBeforeCommitRename = () async {
        source.writeAsBytesSync(Uint8List(bytes.length));
      };
      await expectLater(
        cache.commit('a.tflite', source.path, sha256: sha),
        throwsA(isA<FileSystemException>()),
      );
      expect(names(), isEmpty);
    });

    test('commit stamps a part a download wrote as it is', () async {
      await cache.delete('a.tflite');
      final part = await cache.openPart('a.tflite');
      await part.add(bytes);
      await part.close();
      final written = File(part.path).lastModifiedSync();
      await cache.commit('a.tflite', part.path, sha256: sha);
      expect(
        File('${file.path}.verified').readAsStringSync(),
        '$sha ${bytes.length} ${written.millisecondsSinceEpoch}',
      );
      expect(names(), ['a.tflite', 'a.tflite.verified']);
    });
  });

  test('delete removes one file', () async {
    await cache.write('a.tflite', Uint8List.fromList([1]));
    await cache.write('b.tflite', Uint8List.fromList([2]));
    await cache.delete('a.tflite');
    expect(names(), ['b.tflite']);
  });

  group('clearLegacy', () {
    late Directory root;
    final legacyFolder = ModelCache.legacyFolder;
    final sep = Platform.pathSeparator;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('model_cache_legacy_');
      ModelCache.legacyFolder = () => root.path;
    });

    tearDown(() async {
      ModelCache.legacyFolder = legacyFolder;
      await root.delete(recursive: true);
    });

    File put(String relative) =>
        File('${root.path}$sep${relative.replaceAll('/', sep)}')
          ..createSync(recursive: true)
          ..writeAsStringSync('x');

    ModelCache defaultCache() =>
        ModelCache(packageName: 'pkg', releaseTag: 'models-new');

    test('removes the named files in every release folder, then the empty '
        'folders', () async {
      put('pkg/models-old/a.tflite');
      put('pkg/models-old/a.tflite.12.0f.part');
      put('pkg/models-old/a.tflite.verified');
      put('pkg/models-older/a.tflite');
      put('pkg/models-older/b.tflite');
      final unrelated = put('pkg/models-older/notes.txt');
      final otherPackage = put('other/models-old/a.tflite');
      final appFile = put('settings.json');

      await defaultCache().clearLegacy(['a.tflite', 'b.tflite']);

      expect(
        Directory('${root.path}${sep}pkg${sep}models-old').existsSync(),
        isFalse,
      );
      expect(
        Directory(
          '${root.path}${sep}pkg${sep}models-older',
        ).listSync().map((e) => e.path).toList(),
        [unrelated.path],
      );
      expect(otherPackage.existsSync(), isTrue);
      expect(appFile.existsSync(), isTrue);
    });

    test('removes the package folder once nothing is left', () async {
      put('pkg/models-old/a.tflite');
      await defaultCache().clearLegacy(['a.tflite']);
      expect(Directory('${root.path}${sep}pkg').existsSync(), isFalse);
      expect(root.existsSync(), isTrue);
    });

    test('nothing there, or no legacy folder: no error', () async {
      await defaultCache().clearLegacy(['a.tflite']);
      ModelCache.legacyFolder = () => null;
      await defaultCache().clearLegacy(['a.tflite']);
    });

    test(
      'a cache in a folder passed as cacheDirectory leaves it alone',
      () async {
        final file = put('pkg/models-old/a.tflite');
        await ModelCache(
          packageName: 'pkg',
          releaseTag: 'models-new',
          directory: directory.path,
        ).clearLegacy(['a.tflite']);
        expect(file.existsSync(), isTrue);
      },
    );
  });
}
