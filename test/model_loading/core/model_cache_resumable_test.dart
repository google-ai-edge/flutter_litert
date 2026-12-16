@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_litert/src/model_loading/model_cache_io.dart';
import 'package:flutter_litert/src/model_loading/model_fetch.dart'
    show ModelResumablePartSink;
import 'package:flutter_test/flutter_test.dart';

const _name = 'm.bin';
final _sha = 'ab' * 32;
const _size = 4 << 20;
final _partName = '$_name.${_sha.substring(0, 16)}.part';

ModelCache _cache(String directory) =>
    ModelCache(packageName: 'p', releaseTag: 't', directory: directory);

Future<ModelResumablePartSink?> _open(String directory) =>
    _cache(directory).openResumablePart(_name, sha256: _sha, size: _size);

/// An isolate that opens the resumable part of the folder it is sent, says
/// whether it got it (or the error), gives it up when sent `release`, and
/// answers `instance` with its [ModelCache.processInstance].
Future<void> _worker(SendPort toMain) async {
  final inbox = ReceivePort();
  toMain.send(inbox.sendPort);
  ModelResumablePartSink? held;
  await for (final message in inbox) {
    final command = message as String;
    if (command == 'release') {
      await held?.discard();
      held = null;
      toMain.send(true);
    } else if (command == 'instance') {
      toMain.send(ModelCache.processInstance);
    } else if (command == 'stop') {
      inbox.close();
    } else {
      try {
        held = await _open(command);
        toMain.send(held != null);
      } on Object catch (e) {
        toMain.send('$e');
      }
    }
  }
}

class _Worker {
  _Worker(this._isolate, this._toWorker, this._answers);

  static Future<_Worker> start() async {
    final port = ReceivePort();
    final answers = StreamIterator<Object?>(port);
    final isolate = await Isolate.spawn(_worker, port.sendPort);
    await answers.moveNext();
    return _Worker(isolate, answers.current! as SendPort, answers);
  }

  final Isolate _isolate;
  final SendPort _toWorker;
  final StreamIterator<Object?> _answers;

  Future<Object?> ask(String command) async {
    _toWorker.send(command);
    await _answers.moveNext();
    return _answers.current;
  }

  /// Ends the isolate at once, whatever it holds.
  Future<void> kill() async {
    final exited = ReceivePort();
    _isolate.addOnExitListener(exited.sendPort);
    _isolate.kill(priority: Isolate.immediate);
    await exited.first;
  }

  Future<void> stop() async {
    _toWorker.send('stop');
    await _answers.cancel();
  }
}

/// Only one download at a time holds the resumable `.part` file of a file:
/// in one isolate, between the isolates of a process, and after an owner
/// died.
void main() {
  late Directory directory;
  final sep = Platform.pathSeparator;

  /// Windows needs no claim files: a lock belongs to a handle there.
  final claims = !Platform.isWindows;
  final instance = ModelCache.processInstance!;

  /// A process instance that is not this run's.
  final earlier = instance == '5' ? '6' : '5';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('model_cache_hold_');
  });

  tearDown(() => directory.delete(recursive: true));

  File inFolder(String name) => File('${directory.path}$sep$name');
  File part() => inFolder(_partName);
  File record() => inFolder('$_partName.json');
  File lockFile() => inFolder('$_partName.lock');

  /// The claim of process [owner] (default: this one) in its run [run]
  /// (default: this run).
  File claim({int? owner, String? run}) =>
      inFolder('$_partName.${owner ?? pid}.${run ?? instance}.lock');

  List<String> folder() =>
      directory.listSync().map((e) => e.path.split(sep).last).toList()..sort();

  /// The folder while this run holds the part.
  List<String> held() => [
    _partName,
    if (claims) '$_partName.$pid.$instance.lock',
    '$_partName.json',
    if (claims) '$_partName.lock',
  ];

  /// The folder after a part has been kept.
  List<String> kept() => [
    _partName,
    '$_partName.json',
    if (claims) '$_partName.lock',
  ];

  final longAgo = DateTime.now().subtract(const Duration(hours: 2));

  /// A part and its record as a killed download leaves them.
  void leave({
    String? owner,
    List<int> bytes = const [1, 2, 3],
    bool old = false,
  }) {
    part().writeAsBytesSync(bytes);
    record().writeAsStringSync(
      jsonEncode({
        'owner': ?owner,
        'sha256': _sha,
        'size': _size,
        'url': 'https://x.example/$_name',
        'validator': '"v1"',
      }),
    );
    if (old) {
      part().setLastModifiedSync(longAgo);
      record().setLastModifiedSync(longAgo);
    }
  }

  group('in one isolate', () {
    test(
      'two opens started in the same turn: only one gets the part',
      () async {
        final both = await Future.wait([
          _open(directory.path),
          _open(directory.path),
        ]);
        expect(both.where((p) => p != null), hasLength(1));
        expect(folder(), held());
        // The other download is told at once; it takes a part of its own.
        expect(await _open(directory.path), isNull);
        await both.firstWhere((p) => p != null)!.discard();
        expect(folder(), isEmpty);
      },
    );

    test('many opens at once, again and again: one holder each time', () async {
      for (var round = 0; round < 20; round++) {
        final all = await Future.wait([
          for (var i = 0; i < 8; i++) _open(directory.path),
        ]);
        final got = all.whereType<ModelResumablePartSink>().toList();
        expect(got, hasLength(1), reason: 'round $round');
        await got.single.add([round]);
        round.isEven ? await got.single.keep() : await got.single.discard();
      }
    });

    test('kept, discarded or finished: the part is free again', () async {
      final first = (await _open(directory.path))!;
      await first.recordStart(Uri.parse('https://x.example/$_name'), null);
      await first.add([1, 2, 3]);
      await first.keep();
      expect(folder(), kept());

      final second = (await _open(directory.path))!;
      expect(second.length, 3);
      await second.discard();
      expect(folder(), isEmpty);

      final third = (await _open(directory.path))!;
      await third.close();
      await third.finish();
      expect(folder(), isEmpty);
      await (await _open(directory.path))!.discard();
    });

    test('an open that fails gives the part up', () async {
      // The part cannot be opened: a folder is in its place.
      Directory(part().path).createSync();
      await expectLater(
        _open(directory.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(claim().existsSync(), isFalse);
      Directory(part().path).deleteSync();
      final again = await _open(directory.path);
      expect(again, isNotNull);
      await again!.discard();
    });

    test(
      'a clean-up running at the same time never takes a held part',
      () async {
        leave(old: true);
        final cache = _cache(directory.path);
        final results = await Future.wait<Object?>([
          _open(directory.path),
          cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
          cache.clear([_name]),
        ]);
        final got = results[0] as ModelResumablePartSink?;
        if (got != null) {
          // The open won: its part, record and claim are all still there.
          expect(folder(), held());
          await got.add([4]);
          await got.keep();
          expect(part().existsSync(), isTrue);
        } else {
          expect(folder(), isEmpty);
        }
      },
    );

    test('a claim this isolate itself left behind is its own again', () async {
      if (!claims) {
        markTestSkipped('No claim files on this platform.');
        return;
      }
      final first = (await _open(directory.path))!;
      await first.recordStart(Uri.parse('https://x.example/$_name'), null);
      await first.add([1]);
      final own = claim().readAsStringSync();
      expect(own, startsWith('$pid $instance '));
      await first.keep();
      // As if the release had not been able to delete it.
      claim().writeAsStringSync(own);
      final again = (await _open(directory.path))!;
      expect(again.length, 1);
      await again.discard();
      expect(folder(), isEmpty);
    });
  });

  group('between isolates', () {
    late _Worker a;
    late _Worker b;

    setUp(() async {
      a = await _Worker.start();
      b = await _Worker.start();
    });

    tearDown(() async {
      await a.stop();
      await b.stop();
    });

    test(
      'two isolates open at once, 100 times: one holder each time',
      () async {
        for (var round = 0; round < 100; round++) {
          final got = await Future.wait([
            a.ask(directory.path),
            b.ask(directory.path),
          ]);
          expect(got, unorderedEquals([true, false]), reason: 'round $round');
          // This isolate is refused too while one of them holds it.
          expect(await _open(directory.path), isNull, reason: 'round $round');
          await Future.wait([a.ask('release'), b.ask('release')]);
          expect(folder(), isEmpty, reason: 'round $round');
        }
      },
    );

    test('two isolates find what an earlier run with this process id left, '
        '50 times: one takes the part, and that run\'s claim goes', () async {
      for (var round = 0; round < 50; round++) {
        leave(owner: '$pid $earlier 1', old: true);
        if (claims) claim(run: earlier).writeAsStringSync('$pid $earlier 1');
        final got = await Future.wait([
          a.ask(directory.path),
          b.ask(directory.path),
        ]);
        expect(got, unorderedEquals([true, false]), reason: 'round $round');
        await Future.wait([a.ask('release'), b.ask('release')]);
        expect(folder(), isEmpty, reason: 'round $round');
      }
    });

    test('a part another isolate holds is not cleaned up', () async {
      expect(await a.ask(directory.path), isTrue);
      final cache = _cache(directory.path);
      expect(
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
        0,
      );
      await cache.clear([_name]);
      expect(folder(), held());
      await a.ask('release');
      expect(folder(), isEmpty);
    });

    test(
      'an isolate that was killed while it held the part: its claim is '
      'never taken, whatever its age',
      () async {
        expect(await a.ask(directory.path), isTrue);
        await a.kill();
        expect(folder(), held());
        // As if hours had passed.
        for (final name in held()) {
          inFolder(name).setLastModifiedSync(longAgo);
        }
        expect(await b.ask(directory.path), isFalse);
        expect(await _open(directory.path), isNull);
        final cache = _cache(directory.path);
        await cache.clear([_name]);
        expect(
          await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
          0,
        );
        expect(folder(), held());
      },
      // The dead isolate's file handles stay open until a garbage
      // collection, and Windows cannot delete the test's folder until then.
      // There the record's lock, which that handle still has, refuses the
      // others.
      skip: claims ? null : 'cannot clean up after itself on Windows',
    );

    test('every isolate of a process has the same process instance', () async {
      expect(await a.ask('instance'), instance);
      expect(await b.ask('instance'), instance);
    });
  });

  group('after an owner died', () {
    test('a killed process (another id) does not block the next run, and '
        'its claim goes when the part is released', () async {
      leave(owner: '999999999 5 5');
      if (claims) claim(owner: 999999999, run: '5').writeAsStringSync('x');
      final first = (await _open(directory.path))!;
      expect(first.length, 3);
      expect(first.origin?.validator, '"v1"');
      await first.keep();
      if (claims) {
        // Written a moment ago: its process may be about to lock the record.
        expect(claim(owner: 999999999, run: '5').existsSync(), isTrue);
        claim(owner: 999999999, run: '5').setLastModifiedSync(longAgo);
      }
      final second = (await _open(directory.path))!;
      expect(second.length, 3);
      await second.keep();
      expect(folder(), kept());
    });

    test('clear removes a killed process\'s part with its claim, and a claim '
        'that is all that is left', () async {
      final cache = _cache(directory.path);
      leave(owner: '999999999 5 5');
      final left = claim(owner: 999999999, run: '5')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(longAgo);
      await cache.clear([_name]);
      expect(folder(), isEmpty);
      left
        ..writeAsStringSync('x')
        ..setLastModifiedSync(longAgo);
      await cache.clear([_name]);
      expect(folder(), isEmpty);
      left
        ..writeAsStringSync('x')
        ..setLastModifiedSync(longAgo);
      expect(
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
        1,
      );
      expect(folder(), isEmpty);
    }, skip: claims ? null : 'no claim files on this platform');

    test('a record that names this process id without a process instance: '
        'live while the part is written, dead an hour later', () async {
      leave(owner: '$pid 77');
      expect(await _open(directory.path), isNull);
      final cache = _cache(directory.path);
      await cache.clear([_name]);
      expect(
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
        0,
      );
      expect(folder(), [_partName, '$_partName.json']);
      expect(part().readAsBytesSync(), [1, 2, 3]);

      part().setLastModifiedSync(longAgo);
      record().setLastModifiedSync(longAgo);
      final got = (await _open(directory.path))!;
      expect(got.length, 3);
      await got.keep();
      expect(record().readAsStringSync(), isNot(contains('owner')));
    }, skip: claims ? null : 'locks are per handle on Windows');

    test('a record that names this run of the process: live while the part '
        'is written', () async {
      leave(owner: '$pid $instance 77');
      expect(await _open(directory.path), isNull);
      expect(part().readAsBytesSync(), [1, 2, 3]);
    }, skip: claims ? null : 'locks are per handle on Windows');

    test(
      'on Windows an unlocked record naming this process id is taken at once',
      () async {
        leave(owner: '$pid $instance 77');
        final got = (await _open(directory.path))!;
        expect(got.length, 3);
        await got.discard();
        expect(folder(), isEmpty);
      },
      skip: claims ? 'locks are per process on this platform' : null,
    );

    test('a record that names an earlier run with this process id: taken at '
        'once', () async {
      if (instance == '0') {
        markTestSkipped('No process instance is known on this platform.');
        return;
      }
      leave(owner: '$pid $earlier 77');
      final got = (await _open(directory.path))!;
      expect(got.length, 3);
      await got.discard();
      expect(folder(), isEmpty);
    });

    test('a claim of an earlier run with this process id: the part is taken '
        'at once and that claim goes with it', () async {
      leave();
      claim(run: earlier).writeAsStringSync('$pid $earlier 77');
      final got = (await _open(directory.path))!;
      expect(got.length, 3);
      await got.discard();
      expect(folder(), isEmpty);
    }, skip: claims ? null : 'no claim files on this platform');

    test('a claim of this run of the process that is another isolate\'s is '
        'never taken, whatever its age', () async {
      leave(old: true);
      claim()
        ..writeAsStringSync('$pid $instance 77')
        ..setLastModifiedSync(longAgo);
      expect(await _open(directory.path), isNull);
      final cache = _cache(directory.path);
      await cache.clear([_name]);
      expect(
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
        0,
      );
      expect(folder(), [
        _partName,
        '$_partName.$pid.$instance.lock',
        '$_partName.json',
      ]);
      expect(part().readAsBytesSync(), [1, 2, 3]);
    }, skip: claims ? null : 'no claim files on this platform');

    test('a replaced claim is not deleted when locking fails', () async {
      addTearDown(() => ModelCache.debugBeforeLock = null);
      // A directory at the lock file's path makes _lockFile return null.
      Directory(lockFile().path).createSync();
      ModelCache.debugBeforeLock = () async {
        claim().writeAsStringSync('$pid $instance 999999');
      };
      expect(await _open(directory.path), isNull);
      expect(claim().existsSync(), isTrue);
      expect(claim().readAsStringSync(), '$pid $instance 999999');
    }, skip: claims ? null : 'no claim files on this platform');

    test(
      'a replaced claim is not deleted when post-lock ownership check fails',
      () async {
        addTearDown(() => ModelCache.debugBeforeLock = null);
        ModelCache.debugBeforeLock = () async {
          claim().writeAsStringSync('$pid $instance 999999');
        };
        expect(await _open(directory.path), isNull);
        expect(claim().existsSync(), isTrue);
        expect(claim().readAsStringSync(), '$pid $instance 999999');
      },
      skip: claims ? null : 'no claim files on this platform',
    );

    test(
      'releasing a hold does not delete a claim owned by another isolate',
      () async {
        final first = (await _open(directory.path))!;
        claim().writeAsStringSync('$pid $instance 999999');
        await first.discard();
        expect(claim().existsSync(), isTrue);
        expect(claim().readAsStringSync(), '$pid $instance 999999');
      },
      skip: claims ? null : 'no claim files on this platform',
    );

    test('orphaned lock and temp record files are cleaned up', () async {
      final cache = _cache(directory.path);
      lockFile()
        ..writeAsStringSync('')
        ..setLastModifiedSync(longAgo);
      inFolder('$_partName.json.999999999.abcd.tmp')
        ..writeAsStringSync('{}')
        ..setLastModifiedSync(longAgo);
      await cache.clear([_name]);
      expect(folder(), isEmpty);

      lockFile()
        ..writeAsStringSync('')
        ..setLastModifiedSync(longAgo);
      inFolder('$_partName.json.999999999.abcd.tmp')
        ..writeAsStringSync('{}')
        ..setLastModifiedSync(longAgo);
      expect(
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32),
        1,
      );
      expect(folder(), isEmpty);
    }, skip: claims ? null : 'no separate lock file on this platform');
  });

  group('the process instance', () {
    test('is the start time on Linux and Android, 0 elsewhere', () {
      if (Platform.isLinux || Platform.isAndroid) {
        expect(instance, matches(RegExp(r'^[1-9][0-9]*$')));
        expect(
          instance,
          ModelCache.startTimeOf(File('/proc/self/stat').readAsStringSync()),
        );
      } else {
        expect(instance, '0');
      }
    });

    test('startTimeOf reads field 22, whatever the command name holds', () {
      const rest =
          'S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 4242 20 21 22';
      expect(ModelCache.startTimeOf('77 (cat) $rest'), '4242');
      expect(ModelCache.startTimeOf('77 (my app) $rest'), '4242');
      expect(ModelCache.startTimeOf('77 (a) b (c d) $rest\n'), '4242');
      expect(ModelCache.startTimeOf('1 (()) R) (x) $rest'), '4242');
      // Not a stat line, or cut short.
      expect(ModelCache.startTimeOf(''), isNull);
      expect(ModelCache.startTimeOf('77 cat S 1 2'), isNull);
      expect(ModelCache.startTimeOf('77 (cat) S 1 2 3'), isNull);
      expect(
        ModelCache.startTimeOf('77 (cat) ${rest.replaceFirst('4242', 'x')}'),
        isNull,
      );
    });
  });

  group('links', () {
    late File victim;

    /// Puts a link to [victim] at [path]; false where links need a right
    /// the test does not have (Windows).
    bool link(String path) {
      victim = File('${directory.path}${sep}victim')
        ..writeAsStringSync('precious');
      try {
        Link(path).createSync(victim.path);
        return true;
      } on FileSystemException {
        markTestSkipped('This platform does not let the test create a link.');
        return false;
      }
    }

    for (final what in [
      'part',
      'record',
      if (claims) 'lock',
      if (claims) 'claim',
    ]) {
      test('a link at the name of the $what: no resumable part', () async {
        final path = switch (what) {
          'part' => part().path,
          'record' => record().path,
          'lock' => lockFile().path,
          _ => claim().path,
        };
        if (!link(path)) return;
        expect(await _open(directory.path), isNull);
        expect(victim.readAsStringSync(), 'precious');
        final cache = _cache(directory.path);
        await cache.removeStaleParts(_name, Duration.zero, sha256: 'cd' * 32);
        await cache.clear([_name]);
        expect(victim.readAsStringSync(), 'precious');
      });
    }

    test('a link at the name of the stamp: no stamp', () async {
      final cache = _cache(directory.path);
      final target = inFolder(_name)..writeAsBytesSync([1, 2, 3]);
      target.setLastModifiedSync(longAgo);
      if (!link('${target.path}.verified')) return;
      final hashed = (await cache.hashOf(target.path))!;
      await cache.stamp(_name, hashed.$2);
      expect(victim.readAsStringSync(), 'precious');
      expect(await cache.isStamped(_name, hashed.$2, 3), isFalse);
    });
  });
}
