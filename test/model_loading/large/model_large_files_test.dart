@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_litert/src/model_loading/model_cache.dart';
import 'package:flutter_litert/src/model_loading/model_fetch.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fault_server.dart';
import 'large_test_support.dart';

/// Core v3.3: large files stream to disk, resume with HTTP ranges, keep a
/// verification stamp, and report cut connections, timeouts and storage
/// failures with the right reason. Runs a real HTTP server in the test, so
/// the platform fetcher (`dart:io`) is under test too.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FaultServer server;
  late Directory cacheRoot;
  late String cacheDirectory;

  setUpAll(() async {
    // The test binding answers every real HTTP request with 400; these
    // tests talk to a real local server.
    HttpOverrides.global = null;
    ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
    server = await FaultServer.start();
  });

  tearDownAll(() => server.close());

  setUp(() async {
    server.reset();
    cacheRoot = await Directory.systemTemp.createTemp('model_large_test_');
    cacheDirectory = cacheRoot.path;
  });

  tearDown(() async {
    await cacheRoot.delete(recursive: true);
  });

  String sep(String a, String b) => '$a${Platform.pathSeparator}$b';

  /// Bytes sent for [mode] and [size].
  int sent(String mode, int size) => server.bytesSent['$mode/$size/$bigName']!;

  List<String> folder() =>
      cacheRoot
          .listSync(recursive: true)
          .whereType<File>()
          .map(
            (f) => f.path.substring(
              f.path.lastIndexOf(Platform.pathSeparator) + 1,
            ),
          )
          .toList()
        ..sort();

  Matcher failsWith(ModelErrorReason reason, {String? message}) => throwsA(
    isA<BigModelException>()
        .having((e) => e.reason, 'reason', reason)
        .having((e) => e.message, 'message', contains(message ?? '')),
  );

  group('streaming to disk', () {
    test(
      'loadFile streams into a .part, verifies, renames and stamps',
      () async {
        const size = 3 << 20;
        final models = BigModels.download(
          size,
          hosts: [server.host('ok', size)],
          cacheDirectory: cacheDirectory,
        );
        final path = await models.loadFile(bigName);
        expect(File(path).lengthSync(), size);
        expect(await File(path).readAsBytes(), syntheticBytes(0, size));
        final files = folder();
        expect(files.where((f) => f.endsWith('.part')), isEmpty);
        expect(files, containsAll([bigName, '$bigName.verified']));
        final stamp = File('$path.verified').readAsStringSync().split(' ');
        expect(stamp[0], syntheticSha256(size));
        expect(stamp[1], '$size');
        // Served from the cache: no second request, and no re-hash needed.
        server.reset();
        expect(await models.loadFile(bigName), path);
        expect(await models.load(bigName), syntheticBytes(0, size));
        expect(server.requests, isEmpty);
        expect(await models.isAvailable(bigName), isTrue);
      },
    );

    test('two loadFile calls at once share one download', () async {
      const size = 1 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      final first = models.loadFile(bigName);
      final second = models.loadFile(bigName);
      final third = models.download([bigName]);
      expect(await first, await second);
      await third;
      expect(server.requests, hasLength(1));
    });

    test('a 256 MiB download never holds the file in memory', () async {
      const size = 256 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      var peak = ProcessInfo.currentRss;
      final baseline = peak;
      final timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
        final rss = ProcessInfo.currentRss;
        if (rss > peak) peak = rss;
      });
      try {
        await models.download([bigName]);
      } finally {
        timer.cancel();
      }
      final grew = (peak - baseline) / (1 << 20);
      // ignore: avoid_print
      print('256 MiB download: peak RSS +${grew.toStringAsFixed(1)} MiB');
      // Holding the file would add 256 MiB. The rest is chunk garbage not
      // yet collected, and the in-process server's buffers.
      expect(grew, lessThan(128));
      expect(File(sep(cacheDirectory, bigName)).lengthSync(), size);
      expect(sent('ok', size), size);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('an unstamped cached copy is hashed once and stamped', () async {
      const size = 1 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      final path = await models.loadFile(bigName);
      File('$path.verified').deleteSync();
      expect(await models.isAvailable(bigName), isTrue);
      expect(File('$path.verified').existsSync(), isTrue);
      expect(server.requests, hasLength(1));
    });

    test('a changed cached copy is deleted and downloaded again', () async {
      const size = 1 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      final path = await models.loadFile(bigName);
      final bytes = syntheticBytes(0, size)..[100] ^= 0xff;
      File(path).writeAsBytesSync(bytes);
      expect(await models.isAvailable(bigName), isFalse);
      expect(File(path).existsSync(), isFalse);
      expect(File('$path.verified').existsSync(), isFalse);
      expect(await models.load(bigName), syntheticBytes(0, size));
      expect(server.requests, hasLength(2));
    });

    test('a change in the same clock tick as the stamp is caught', () async {
      // HFS+ and FAT keep whole seconds: a same-size change right after the
      // stamp keeps the stamped modification time.
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      final path = await models.loadFile(bigName);
      final stampFile = File('$path.verified');
      final tick = DateTime.fromMillisecondsSinceEpoch(
        (DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5) * 1000,
      );
      File(path).writeAsBytesSync(syntheticBytes(0, size)..[7] ^= 0xff);
      File(path).setLastModifiedSync(tick);
      final fields = stampFile.readAsStringSync().split(' ');
      stampFile.writeAsStringSync(
        '${fields[0]} ${fields[1]} ${tick.millisecondsSinceEpoch}',
      );
      stampFile.setLastModifiedSync(tick);
      expect(await models.isAvailable(bigName), isFalse);
      expect(File(path).existsSync(), isFalse);
      expect(await models.load(bigName), syntheticBytes(0, size));
      expect(server.requests, hasLength(2));
    });

    test('remove and clearCache delete the stamp as well', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      await models.loadFile(bigName);
      await models.remove(bigName);
      expect(folder(), isEmpty);
      await models.loadFile(bigName);
      await models.clearCache();
      expect(folder(), isEmpty);
    });
  });

  group('resume', () {
    test('a cut download resumes with a Range: 1.0x the file sent', () async {
      const size = 8 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('drop50once', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(sent('drop50once', size), size);
      expect(server.requests, [
        'drop50once/$size/$bigName -',
        'drop50once/$size/$bigName bytes=${size ~/ 2}-',
      ]);
    });

    test('a link that drops every 1/10 still finishes, 1.0x sent', () async {
      const size = 4 << 20;
      final mode = 'dropevery${size ~/ 10}';
      final models = BigModels.download(
        size,
        hosts: [server.host(mode, size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      await models.loadFile(bigName);
      expect(sent(mode, size), size);
      expect(server.requests, hasLength(11));
    });

    test('resumes are bounded: a cut is httpError, not offline', () async {
      const size = 4 << 20;
      const step = size ~/ 40;
      final mode = 'dropevery$step';
      final models = BigModels.download(
        size,
        hosts: [server.host(mode, size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      try {
        await models.loadFile(bigName);
        fail('expected httpError');
      } on BigModelException catch (e) {
        expect(e.reason, ModelErrorReason.httpError);
        expect(
          e.message,
          contains('the connection was cut before the file was complete'),
        );
        // 20 resumes for free, then the one attempt is used up.
        expect(e.attempts, hasLength(21));
        expect(e.attempts.every(isConnectionCut), isTrue);
        expect(e.attempts.last.statusCode, isNull);
        expect(e.attempts.last.detail, contains('The connection was cut'));
      }
      expect(server.requests, hasLength(21));
      // What arrived stays in the resumable part.
      final parts = folder().where((f) => f.endsWith('.part')).toList();
      expect(parts, [matches(RegExp(r'^big\.bin\.[0-9a-f]{16}\.part$'))]);
      expect(File(sep(cacheDirectory, parts.single)).lengthSync(), 21 * step);
      // The next try continues it, with 20 free resumes of its own: the
      // 20 requests the rest of the file needs.
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(server.requests, hasLength(41));
      expect(server.requests[21], endsWith(' bytes=${21 * step}-'));
      expect(sent(mode, size), size);
      expect(folder().where((f) => f.contains('.part')), isEmpty);
    });

    test('a server that ignores Range restarts the file (200)', () async {
      const size = 4 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('norangedrop50once', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(sent('norangedrop50once', size), size + size ~/ 2);
    });

    test('a 206 from the wrong offset restarts the file', () async {
      const size = 2 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('badrange', size)],
        cacheDirectory: cacheDirectory,
      );
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(server.requests, [
        'badrange/$size/$bigName -',
        'badrange/$size/$bigName bytes=${size ~/ 2}-',
        'badrange/$size/$bigName -',
      ]);
    });

    test('a 416 to a resume restarts the file', () async {
      const size = 2 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('range416', size)],
        cacheDirectory: cacheDirectory,
      );
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(server.requests, hasLength(3));
    });

    for (final status in [403, 400]) {
      test('a $status to a resume asks for the whole file instead', () async {
        const size = 2 << 20;
        final mode = 'refuserange$status';
        final models = BigModels.download(
          size,
          hosts: [server.host(mode, size)],
          cacheDirectory: cacheDirectory,
          // The refused request is not the attempt: the one after it is.
          attemptsPerHost: 1,
        );
        final path = await models.loadFile(bigName);
        expect(await File(path).readAsBytes(), syntheticBytes(0, size));
        expect(server.requests, [
          '$mode/$size/$bigName -',
          '$mode/$size/$bigName bytes=${size ~/ 2}-',
          '$mode/$size/$bigName -',
        ]);
        expect(sent(mode, size), size + size ~/ 2);
        expect(folder().where((f) => f.contains('.part')), isEmpty);
      });
    }

    test(
      'a body that breaks after its last byte is not asked for again',
      () async {
        const size = 1 << 20;
        final models = BigModels.download(
          size,
          hosts: [server.host('noend', size)],
          cacheDirectory: cacheDirectory,
          attemptsPerHost: 1,
        );
        // Every byte, then "Connection closed while receiving data": the
        // SHA-256 decides, not a request for bytes past the end.
        final path = await models.loadFile(bigName);
        expect(await File(path).readAsBytes(), syntheticBytes(0, size));
        expect(server.requests, ['noend/$size/$bigName -']);
        expect(sent('noend', size), size);
      },
    );

    test('the CLI downloader resumes too (1.0x)', () async {
      const size = 2 << 20;
      final file = bigManifest(size).require(bigName);
      final target = File(sep(cacheDirectory, bigName));
      final sink = _FileSink(await target.open(mode: FileMode.write));
      final resumes = <int>[];
      await ModelDownloader(
        attemptsPerHost: 1,
        retryDelay: Duration.zero,
      ).fetchInto(
        file,
        [
          ModelSource(
            'test',
            Uri.parse('${server.host('drop50once', size)}/$bigName'),
          ),
        ],
        sink,
        onResume: resumes.add,
      );
      await sink.close();
      expect(resumes, [size ~/ 2]);
      expect(sent('drop50once', size), size);
      expect(await target.readAsBytes(), syntheticBytes(0, size));
    });
  });

  group('timeouts and wrong content', () {
    test('headerTimeout limits the wait for headers', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('slowheaders1500', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
        timeout: const Duration(seconds: 20),
        headerTimeout: const Duration(milliseconds: 300),
      );
      await expectLater(
        models.loadFile(bigName),
        failsWith(ModelErrorReason.timeout),
      );
    });

    test('headerTimeout may be longer than the chunk timeout', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('slowheaders800', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
        timeout: const Duration(milliseconds: 300),
        headerTimeout: const Duration(seconds: 20),
      );
      expect(File(await models.loadFile(bigName)).lengthSync(), size);
    });

    test('a stalled body is a timeout, then resumes', () async {
      const size = 1 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('stallbody1500', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
        timeout: const Duration(milliseconds: 300),
        headerTimeout: const Duration(seconds: 20),
      );
      final path = await models.loadFile(bigName);
      expect(await File(path).readAsBytes(), syntheticBytes(0, size));
      expect(server.requests.last, endsWith('bytes=${size ~/ 10}-'));
    });

    test('a stalled body with no resume left is a timeout', () async {
      const size = 1 << 20;
      final downloader = ModelDownloader(
        attemptsPerHost: 1,
        timeout: const Duration(milliseconds: 300),
        headerTimeout: const Duration(seconds: 20),
        retryDelay: Duration.zero,
        maxResumesPerHost: 0,
      );
      await expectLater(
        downloader.fetch(bigManifest(size).require(bigName), [
          ModelSource(
            'test',
            Uri.parse('${server.host('stallbody1500', size)}/$bigName'),
          ),
        ]),
        throwsA(
          isA<ModelFetchFailure>()
              .having((f) => f.reason, 'reason', ModelErrorReason.timeout)
              .having(
                (f) => '${f.attempts.single}',
                'attempt',
                contains('stalled'),
              ),
        ),
      );
    });

    test(
      'more bytes than the file has stop at once: checksumMismatch',
      () async {
        const size = 1 << 20;
        final models = BigModels.download(
          size,
          hosts: [server.host('long', size)],
          cacheDirectory: cacheDirectory,
          attemptsPerHost: 1,
        );
        await expectLater(
          models.loadFile(bigName),
          failsWith(ModelErrorReason.checksumMismatch),
        );
        expect(sent('long', size), lessThanOrEqualTo(size + (1 << 16)));
        expect(folder().where((f) => f.endsWith('.part')), isEmpty);
      },
    );

    test('a complete but shorter response is the wrong file', () async {
      const size = 1 << 20;
      final models = BigModels.download(
        size,
        hosts: [server.host('short', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 2,
      );
      await expectLater(
        models.loadFile(bigName),
        failsWith(
          ModelErrorReason.checksumMismatch,
          message: '2x wrong SHA-256',
        ),
      );
    });

    test('a refused connection is still offline', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: ['http://127.0.0.1:9/m'],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      await expectLater(
        models.loadFile(bigName),
        failsWith(ModelErrorReason.offline),
      );
    });

    test('too many redirects are httpError, and not retried', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('redirectchain', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 3,
      );
      try {
        await models.loadFile(bigName);
        fail('expected httpError');
      } on BigModelException catch (e) {
        expect(e.reason, ModelErrorReason.httpError);
        expect(e.attempts.single.reason, ModelErrorReason.httpError);
        expect(e.attempts.single.statusCode, isNull);
        expect(
          e.attempts.single.detail,
          startsWith(
            'The redirects did not lead to the file: Redirect limit exceeded',
          ),
        );
        expect(e.message, contains('The hosts answered with errors'));
      }
      // The request and the 10 redirects the fetcher follows, once.
      expect(server.requests, hasLength(11));
    });

    test('a redirect loop moves to the next host at once', () async {
      const size = 1 << 16;
      final models = BigModels.download(
        size,
        hosts: [server.host('redirectloop', size), server.host('ok', size)],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 3,
      );
      final path = await models.loadFile(bigName);
      expect(File(path).lengthSync(), size);
      expect(server.requests.last, 'ok/$size/$bigName -');
      // The loop is found within the redirects of one request: no retry.
      expect(server.requests.length, lessThanOrEqualTo(12));

      final loop = BigModels.download(
        size,
        hosts: [server.host('redirectloop', size)],
        cacheDirectory: '$cacheDirectory${Platform.pathSeparator}loop',
        attemptsPerHost: 1,
      );
      await expectLater(
        loop.loadFile(bigName),
        failsWith(ModelErrorReason.httpError),
      );
    });
  });

  group('storage failures', () {
    test('a failing sink is a storage error, not a network one', () async {
      const size = 1 << 20;
      final downloader = ModelDownloader(attemptsPerHost: 3);
      final sink = _FailingSink();
      await expectLater(
        downloader.fetchInto(bigManifest(size).require(bigName), [
          ModelSource('test', Uri.parse('${server.host('ok', size)}/$bigName')),
        ], sink),
        throwsA(isA<FileSystemException>()),
      );
      expect(server.requests, hasLength(1));
    });

    test('an unwritable cache folder is cacheWriteFailed', () async {
      const size = 1 << 16;
      final file = File(sep(cacheDirectory, 'file'))..writeAsStringSync('x');
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: sep(file.path, 'cache'),
      );
      await expectLater(
        models.loadFile(bigName),
        failsWith(ModelErrorReason.cacheWriteFailed),
      );
      expect(server.requests, isEmpty);
    });
  });

  group('stale .part files', () {
    test('old parts are removed before a download; live ones stay', () async {
      const size = 1 << 16;
      final old = File(sep(cacheDirectory, '$bigName.123.abc.part'))
        ..writeAsStringSync('old');
      old.setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      final recent = File(sep(cacheDirectory, '$bigName.124.abd.part'))
        ..writeAsStringSync('another process, still writing');
      final unrelated = File(sep(cacheDirectory, 'other.bin.125.abe.part'))
        ..writeAsStringSync('another file');
      unrelated.setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      final models = BigModels.download(
        size,
        hosts: [server.host('ok', size)],
        cacheDirectory: cacheDirectory,
      );
      await models.loadFile(bigName);
      expect(old.existsSync(), isFalse);
      expect(recent.existsSync(), isTrue);
      expect(unrelated.existsSync(), isTrue);
    });

    test('a part this process is writing is never removed', () async {
      final cache = ModelCache(
        packageName: 'pkg_big',
        releaseTag: 'models-test',
        directory: cacheDirectory,
      );
      final part = await cache.openPart(bigName);
      await part.add([1, 2, 3]);
      expect(await cache.removeStaleParts(bigName, Duration.zero), 0);
      await cache.clear([bigName]);
      expect(File(part.path).existsSync(), isTrue);
      await part.close();
      expect(await cache.removeStaleParts(bigName, Duration.zero), 1);
      expect(File(part.path).existsSync(), isFalse);
    });
  });

  group('loadFile and importFile', () {
    test('loadFile is for the download modes', () async {
      const size = 1 << 10;
      expect(
        () => BigModels.bundled(size).loadFile(bigName),
        throwsUnsupportedError,
      );
      expect(
        () =>
            BigModels.custom(size, (_) async => Uint8List(0)).loadFile(bigName),
        throwsUnsupportedError,
      );
      final bundled = BigModels.bundledThenDownload(
        size,
        bundle: _MapBundle({
          'assets/pkg_big/models/$bigName': syntheticBytes(0, size),
        }),
        cacheDirectory: cacheDirectory,
      );
      expect(() => bundled.loadFile(bigName), throwsUnsupportedError);
      final excluded = BigModels.download(
        size,
        allowedModels: const {},
        cacheDirectory: cacheDirectory,
      );
      await expectLater(
        excluded.loadFile(bigName),
        failsWith(ModelErrorReason.notAllowed),
      );
      expect(() => excluded.loadFile('nope.bin'), throwsArgumentError);
    });

    test('loadFile progress is throttled and ends at 1.0', () async {
      const size = 32 << 20;
      final events = <ModelDownloadProgress>[];
      final models = BigModels.download(
        size,
        fetcher: _ChunkedFetcher(size, 16 << 10),
        cacheDirectory: cacheDirectory,
      );
      await models.loadFile(bigName, onProgress: events.add);
      // 2048 chunks arrive; at most one event per 0.5 % or 100 ms passes.
      expect(events.length, lessThan(400));
      expect(events.last.fraction, 1.0);
      expect(events.last.fileBytes, size);
      for (var i = 1; i < events.length; i++) {
        expect(events[i].bytes, greaterThanOrEqualTo(events[i - 1].bytes));
      }
    });

    test('download() progress is throttled and ends at 1.0', () async {
      const size = 32 << 20;
      final events = <ModelDownloadProgress>[];
      final models = BigModels.download(
        size,
        fetcher: _ChunkedFetcher(size, 16 << 10),
        cacheDirectory: cacheDirectory,
      );
      await models.download([bigName], onProgress: events.add);
      expect(events.length, lessThan(400));
      expect(events.last.fraction, 1.0);
    });

    test('importFile moves a verified file into the cache', () async {
      const size = 1 << 20;
      final source = File(sep(cacheDirectory, 'downloaded.bin'))
        ..writeAsBytesSync(syntheticBytes(0, size));
      final models = BigModels.download(
        size,
        fetcher: _ThrowingFetcher(),
        cacheDirectory: sep(cacheDirectory, 'cache'),
      );
      final path = await models.importFile(bigName, source.path);
      expect(source.existsSync(), isFalse);
      expect(File('$path.verified').existsSync(), isTrue);
      expect(await models.load(bigName), syntheticBytes(0, size));
      expect(await models.loadFile(bigName), path);
    });

    test('importFile with keepSource copies', () async {
      const size = 1 << 16;
      final source = File(sep(cacheDirectory, 'downloaded.bin'))
        ..writeAsBytesSync(syntheticBytes(0, size));
      final models = BigModels.download(
        size,
        fetcher: _ThrowingFetcher(),
        cacheDirectory: sep(cacheDirectory, 'cache'),
      );
      final path = await models.importFile(
        bigName,
        source.path,
        keepSource: true,
      );
      expect(source.existsSync(), isTrue);
      expect(File(path).readAsBytesSync(), syntheticBytes(0, size));
    });

    test('importFile refuses a file that is not in allowedModels', () async {
      const size = 1 << 16;
      final source = File(sep(cacheDirectory, 'downloaded.bin'))
        ..writeAsBytesSync(syntheticBytes(0, size));
      final cache = sep(cacheDirectory, 'cache');
      final excluded = BigModels.download(
        size,
        allowedModels: const {},
        fetcher: _ThrowingFetcher(),
        cacheDirectory: cache,
      );
      await expectLater(
        excluded.importFile(bigName, source.path),
        failsWith(ModelErrorReason.notAllowed, message: 'allowedModels'),
      );
      // Left in place, and not in the cache of a provider that allows it.
      expect(source.existsSync(), isTrue);
      final all = BigModels.download(
        size,
        fetcher: _ThrowingFetcher(),
        cacheDirectory: cache,
      );
      expect(await all.isAvailable(bigName), isFalse);
      // Imported there, it is still refused where it is not allowed.
      final path = await all.importFile(bigName, source.path);
      expect(await all.isAvailable(bigName), isTrue);
      expect(await excluded.isAvailable(bigName), isFalse);
      expect(await excluded.missing([bigName]), [bigName]);
      await expectLater(
        excluded.download([bigName]),
        failsWith(ModelErrorReason.notAllowed),
      );
      expect(File(path).existsSync(), isTrue);
    });

    test('importFile refuses the wrong file and leaves it in place', () async {
      const size = 1 << 16;
      final source = File(sep(cacheDirectory, 'downloaded.bin'))
        ..writeAsBytesSync(syntheticBytes(1, size + 1));
      final models = BigModels.download(
        size,
        fetcher: _ThrowingFetcher(),
        cacheDirectory: sep(cacheDirectory, 'cache'),
      );
      await expectLater(
        models.importFile(bigName, source.path),
        failsWith(
          ModelErrorReason.checksumMismatch,
          message: 'It was left in place',
        ),
      );
      expect(source.existsSync(), isTrue);
      expect(await models.isAvailable(bigName), isFalse);
      await expectLater(
        models.importFile(bigName, sep(cacheDirectory, 'missing.bin')),
        throwsArgumentError,
      );
      expect(
        () => BigModels.bundled(size).importFile(bigName, source.path),
        throwsUnsupportedError,
      );
    });
  });

  group('HTTP helpers', () {
    test('parseContentRangeStart', () {
      expect(parseContentRangeStart('bytes 100-199/200'), 100);
      expect(parseContentRangeStart('Bytes 0-9/*'), 0);
      expect(parseContentRangeStart(' bytes 5-9/10 '), 5);
      expect(parseContentRangeStart('bytes */200'), isNull);
      expect(parseContentRangeStart('items 1-2/3'), isNull);
      expect(parseContentRangeStart(null), isNull);
    });

    test('the platform fetcher is a range fetcher', () {
      expect(ModelFetcher.platform(), isA<ModelRangeFetcher>());
      expect(
        ModelFetcher.platform(headerTimeout: const Duration(minutes: 2)),
        isA<ModelRangeFetcher>(),
      );
    });

    test('headerTimeout is validated', () {
      expect(
        () => ModelDownloader(headerTimeout: Duration.zero),
        throwsArgumentError,
      );
      expect(() => ModelDownloader(maxResumesPerHost: -1), throwsArgumentError);
    });
  });
}

/// Serves the synthetic file in [chunk]-byte pieces from memory.
class _ChunkedFetcher extends ModelFetcher {
  _ChunkedFetcher(this.size, this.chunk);

  final int size;
  final int chunk;

  @override
  Future<ModelFetchResponse> get(Uri uri) async => ModelFetchResponse(
    statusCode: 200,
    contentLength: size,
    body: () async* {
      for (var at = 0; at < size; at += chunk) {
        yield syntheticBytes(at, at + chunk < size ? at + chunk : size);
      }
    }(),
  );
}

class _ThrowingFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) =>
      throw StateError('no network expected: $uri');
}

class _FailingSink implements ModelSink {
  int _length = 0;

  @override
  int get length => _length;

  @override
  Future<void>? add(List<int> chunk) async {
    // The disk fills at 100000 bytes, however the body is split into chunks
    // (a runner's loopback may deliver the whole file in one).
    if (_length + chunk.length > 100000) {
      throw const FileSystemException('No space left on device');
    }
    _length += chunk.length;
  }

  @override
  Future<void> reset() async => _length = 0;
}

class _FileSink implements ModelSink {
  _FileSink(this._raf);

  final RandomAccessFile _raf;
  int _length = 0;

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

  Future<void> close() => _raf.close();
}

class _MapBundle extends CachingAssetBundle {
  _MapBundle(this.assets);

  final Map<String, Uint8List> assets;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage(<String, Object>{
        for (final asset in assets.keys)
          asset: [
            {'asset': asset},
          ],
      })!;
    }
    final bytes = assets[key];
    if (bytes == null) throw FlutterError('Unable to load asset: "$key".');
    return ByteData.sublistView(bytes);
  }
}
