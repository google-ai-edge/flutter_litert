@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_litert/src/model_loading/model_cache_io.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fault_server.dart';
import 'large_test_support.dart';

/// A download that did not finish (the app was closed, killed, or lost the
/// network) continues where it stopped the next time the app downloads the
/// same file, from a resumable `.part` file and its `.part.json` record.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ResumeServer server;
  late Directory cacheRoot;
  late String cacheDirectory;

  setUpAll(() async {
    HttpOverrides.global = null;
    ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
    server = await ResumeServer.start();
  });

  tearDownAll(() => server.close());

  setUp(() async {
    server.reset();
    cacheRoot = await Directory.systemTemp.createTemp('model_resume_test_');
    cacheDirectory = cacheRoot.path;
  });

  tearDown(() async {
    await cacheRoot.delete(recursive: true);
  });

  const size = 2 << 20;
  const half = size ~/ 2;
  final sha = syntheticSha256(size);
  final partName = '$bigName.${sha.substring(0, 16)}.part';

  String sep(String name) => '$cacheDirectory${Platform.pathSeparator}$name';

  List<String> folder() =>
      cacheRoot
          .listSync()
          .whereType<File>()
          .map(
            (f) => f.path.substring(
              f.path.lastIndexOf(Platform.pathSeparator) + 1,
            ),
          )
          .toList()
        ..sort();

  BigModels models({ModelFetcher? fetcher, int attemptsPerHost = 1}) =>
      BigModels.download(
        size,
        hosts: [server.base],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: attemptsPerHost,
        fetcher: fetcher,
      );

  /// A first run that got [cut] bytes before the host went away.
  Future<void> abandonAt(int cut) async {
    server
      ..cutAt = cut
      ..downAfterCut = true;
    await expectLater(
      models().loadFile(bigName),
      throwsA(isA<BigModelException>()),
    );
    expect(File(sep(partName)).lengthSync(), cut);
    expect(File(sep('$partName.json')).existsSync(), isTrue);
    server.reset();
  }

  /// A part and record as a killed run leaves them: [bytes] in the part.
  void leavePart(
    Uint8List bytes, {
    String? etag = '"v1"',
    String? owner,
    String? fileSha,
    String? url,
  }) {
    final name = '$bigName.${(fileSha ?? sha).substring(0, 16)}.part';
    File(sep(name)).writeAsBytesSync(bytes);
    File(sep('$name.json')).writeAsStringSync(
      jsonEncode({
        'owner': ?owner,
        'sha256': fileSha ?? sha,
        'size': size,
        'url': url ?? '${server.base}/$bigName',
        'validator': etag,
      }),
    );
  }

  Future<void> expectVerified(String path) async {
    expect(await File(path).readAsBytes(), syntheticBytes(0, size));
    expect(folder(), [bigName, '$bigName.verified']);
  }

  group('after a restart', () {
    test('a new provider continues an abandoned download', () async {
      await abandonAt(half);
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['bytes=$half- if-range="v1"']);
      expect(server.sent, size - half);
    });

    test('the bytes a killed process left are continued', () async {
      leavePart(syntheticBytes(0, half), owner: '999999999 1');
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['bytes=$half- if-range="v1"']);
      expect(server.sent, size - half);
    });

    test('Last-Modified is the validator when there is no ETag', () async {
      server.etag = null;
      await abandonAt(half);
      server.etag = null;
      await models().loadFile(bigName);
      expect(server.requests, [
        'bytes=$half- if-range=${HttpDate.format(ResumeServer.modified)}',
      ]);
      expect(server.sent, size - half);
    });

    test('progress starts at the bytes already on disk', () async {
      await abandonAt(half);
      final events = <int>[];
      await models().download([
        bigName,
      ], onProgress: (p) => events.add(p.fileBytes));
      expect(events.first, half);
      expect(events.last, size);
      for (var i = 1; i < events.length; i++) {
        expect(events[i], greaterThanOrEqualTo(events[i - 1]));
      }
    });

    // An exception used to come back as cacheWriteFailed, and either kind
    // of error left the part held for the life of the process.
    for (final Object bug in [
      const FormatException('thrown by the app'),
      StateError('thrown by the app'),
    ]) {
      test('a progress callback that throws a ${bug.runtimeType} at the '
          'start frees the part', () async {
        await abandonAt(half);
        // The first event is the bytes on disk, before any request.
        await expectLater(
          models().loadFile(bigName, onProgress: (p) => throw bug),
          throwsA(same(bug)),
        );
        expect(server.requests, isEmpty);
        expect(File(sep(partName)).lengthSync(), half);
        // Nothing holds the part any more: the next download in this
        // process continues it instead of starting a part of its own.
        final path = await models().loadFile(bigName);
        await expectVerified(path);
        expect(server.requests, ['bytes=$half- if-range="v1"']);
        expect(server.sent, size - half);
      });
    }

    test(
      'a progress callback that throws mid-download keeps the part',
      () async {
        const bug = FormatException('thrown by the app');
        await expectLater(
          models().loadFile(
            bigName,
            onProgress: (p) {
              if (p.fileBytes >= half) throw bug;
            },
          ),
          throwsA(same(bug)),
        );
        // One request, not retried; what arrived is on disk with its record.
        expect(server.requests, ['- -']);
        final kept = File(sep(partName)).lengthSync();
        expect(kept, greaterThanOrEqualTo(half));
        expect(File(sep('$partName.json')).existsSync(), isTrue);
        server.reset();
        final path = await models().loadFile(bigName);
        await expectVerified(path);
        // The rest only (nothing, had the last chunk completed the file).
        expect(
          server.requests,
          kept == size ? isEmpty : ['bytes=$kept- if-range="v1"'],
        );
        expect(server.sent, size - kept);
      },
    );

    test('a complete part is moved into place without the network', () async {
      leavePart(syntheticBytes(0, size));
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, isEmpty);
    });

    test('a file changed on the server (If-Range fails) restarts', () async {
      // The first run got half of the old version.
      server.content = (i) => syntheticByte(i) ^ 0x5a;
      await abandonAt(half);
      // Now the right version, under a new ETag: the server sends it all.
      server.etag = '"v2"';
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['bytes=$half- if-range="v1"']);
      expect(server.statuses, [200]);
      expect(server.sent, size);
    });

    test('a server that ignores Range sends the whole file (200)', () async {
      await abandonAt(half);
      server.honourRange = false;
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.statuses, [200]);
      expect(server.sent, size);
    });

    for (final status in [403, 400]) {
      test('a host that answers $status to a range sends it whole', () async {
        await abandonAt(half);
        server.rangeStatus = status;
        // attemptsPerHost: 1, so the refused request is not an attempt.
        final path = await models().loadFile(bigName);
        await expectVerified(path);
        expect(server.requests, ['bytes=$half- if-range="v1"', '- -']);
        expect(server.statuses, [status, 200]);
        expect(server.sent, size);
      });
    }

    test('a corrupt part fails the SHA-256 and downloads once more', () async {
      final bytes = syntheticBytes(0, half)..[1000] ^= 0xff;
      leavePart(bytes);
      // attemptsPerHost: 1, so the retry from zero is not an attempt.
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['bytes=$half- if-range="v1"', '- -']);
      expect(server.sent, size - half + size);
    });

    test('a corrupt part on a host that serves it wrong fails', () async {
      leavePart(syntheticBytes(0, half)..[10] ^= 1);
      server.content = (i) => syntheticByte(i) ^ 1;
      await expectLater(
        models().loadFile(bigName),
        throwsA(
          isA<BigModelException>().having(
            (e) => e.reason,
            'reason',
            ModelErrorReason.checksumMismatch,
          ),
        ),
      );
      // The resumed try, then one download from zero; nothing is kept.
      expect(server.requests, hasLength(2));
      expect(folder(), isEmpty);
    });

    test('a part longer than the file starts again', () async {
      leavePart(syntheticBytes(0, size + 10));
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['- -']);
    });

    test('a part with no record starts again', () async {
      File(sep(partName)).writeAsBytesSync(syntheticBytes(0, half));
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['- -']);
    });

    test('a record for another host starts again', () async {
      leavePart(syntheticBytes(0, half), url: 'http://127.0.0.1:9/$bigName');
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['- -']);
    });

    test('a part of an older version of the file is deleted', () async {
      final old = 'ab' * 32;
      leavePart(syntheticBytes(0, half), fileSha: old);
      final path = await models().loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['- -']);
    });

    test('a fetcher without ranges downloads from zero', () async {
      await abandonAt(half);
      final path = await models(
        fetcher: _PlainFetcher(ModelFetcher.platform()),
      ).loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['- -']);
      expect(server.sent, size);
    });

    test('a custom range fetcher continues without If-Range', () async {
      await abandonAt(half);
      final path = await models(
        fetcher: _RangeFetcher(ModelFetcher.platform()),
      ).loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, ['bytes=$half- -']);
    });

    test('a failed try keeps the part, also past a mirror', () async {
      await abandonAt(half);
      // The host fails, and a mirror does not have the file.
      server.down = true;
      final offline = BigModels.download(
        size,
        hosts: [server.base, '${server.base}/missing'],
        cacheDirectory: cacheDirectory,
        attemptsPerHost: 1,
      );
      await expectLater(
        offline.loadFile(bigName),
        throwsA(isA<BigModelException>()),
      );
      expect(File(sep(partName)).lengthSync(), half);
      server.reset();
      await models().loadFile(bigName);
      expect(server.requests, ['bytes=$half- if-range="v1"']);
    });
  });

  group('sharing', () {
    test('two providers at once: the second downloads its own part', () async {
      server.bytesPerSecond = 8 << 20;
      final first = models().loadFile(bigName);
      await server.firstBytes.future;
      final second = models().loadFile(bigName);
      final paths = await Future.wait([first, second]);
      expect(paths[0], paths[1]);
      await expectVerified(paths[0]);
      // Each from zero: the second never wrote into the first's part.
      expect(server.requests, ['- -', '- -']);
    });

    test(
      'a part another isolate of this process holds is left alone',
      () async {
        leavePart(syntheticBytes(0, half));
        final fromIsolate = ReceivePort();
        final events = StreamIterator<Object?>(fromIsolate);
        await Isolate.spawn(_holdPartInIsolate, (
          toMain: fromIsolate.sendPort,
          cacheDirectory: cacheDirectory,
          fileName: bigName,
          sha: sha,
          size: size,
        ));
        expect(await events.moveNext(), isTrue);
        final reply = events.current! as ({bool held, SendPort release});
        expect(reply.held, isTrue);
        try {
          final path = await models().loadFile(bigName);
          expect(await File(path).readAsBytes(), syntheticBytes(0, size));
          expect(server.requests, ['- -']);
          expect(File(sep(partName)).lengthSync(), half);
        } finally {
          reply.release.send('release');
          await events.moveNext();
          await events.cancel();
        }
      },
    );
  });

  group('cleanup', () {
    test('a resumable part is kept for days, then deleted', () async {
      leavePart(syntheticBytes(0, half));
      final part = File(sep(partName));
      part.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      await models().loadFile(bigName);
      expect(server.requests, ['bytes=$half- if-range="v1"']);

      await models().clearCache();
      server.reset();
      leavePart(syntheticBytes(0, half));
      part.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 8)),
      );
      await models().loadFile(bigName);
      expect(server.requests, ['- -']);
    });

    test('old unique parts still go; clearCache removes every part', () async {
      await abandonAt(half);
      final unique = File(sep('$bigName.123.abc.part'))
        ..writeAsBytesSync([1, 2, 3])
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
      final other = File(sep('other.bin.0123456789abcdef.part'))
        ..writeAsBytesSync([1]);
      final otherRecord = File('${other.path}.json')..writeAsStringSync('{}');
      expect(folder(), containsAll([partName, '$partName.json']));
      await models().clearCache();
      expect(unique.existsSync(), isFalse);
      expect(File(sep(partName)).existsSync(), isFalse);
      expect(File(sep('$partName.json')).existsSync(), isFalse);
      expect(File(sep('$partName.lock')).existsSync(), isFalse);
      // Another file's parts are not this package's to delete.
      expect(other.existsSync(), isTrue);
      expect(otherRecord.existsSync(), isTrue);
    });
  });
}

/// A plain [ModelFetcher] (no ranges) over [_inner].
class _PlainFetcher extends ModelFetcher {
  _PlainFetcher(this._inner);

  final ModelFetcher _inner;

  @override
  Future<ModelFetchResponse> get(Uri uri) => _inner.get(uri);
}

/// A custom [ModelRangeFetcher]: ranges, but no `If-Range`.
class _RangeFetcher extends ModelFetcher implements ModelRangeFetcher {
  _RangeFetcher(this._inner);

  final ModelFetcher _inner;

  @override
  Future<ModelFetchResponse> get(Uri uri) => _inner.get(uri);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
    final response = await (_inner as ModelRangeFetcher).getFrom(uri, start);
    // Drop the validator: a custom fetcher reports none.
    return ModelFetchResponse(
      statusCode: response.statusCode,
      body: response.body,
      contentLength: response.contentLength,
      rangeStart: response.rangeStart,
    );
  }
}

/// A server of the synthetic file `/big.bin` with an `ETag` and
/// `Last-Modified`, honouring `Range` with `If-Range`.
class ResumeServer {
  ResumeServer._(this._server) {
    _server.autoCompress = false;
    _server.listen((request) {
      unawaited(_handle(request).catchError((Object _) {}));
    });
  }

  static Future<ResumeServer> start() async =>
      ResumeServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  static final DateTime modified = DateTime.utc(2026, 12, 1, 10);

  final HttpServer _server;

  String get base => 'http://127.0.0.1:${_server.port}';

  /// Every request as `<Range or -> if-range=<If-Range or ->`.
  final List<String> requests = [];

  /// The status of every answer.
  final List<int> statuses = [];

  /// Body bytes sent.
  int sent = 0;

  String? etag;
  bool honourRange = true;

  /// The status of the answer to every request with a `Range` header, or
  /// null to serve it.
  int? rangeStatus;
  int? cutAt;
  bool downAfterCut = false;
  bool down = false;
  int? bytesPerSecond;
  int Function(int i) content = syntheticByte;
  Completer<void> firstBytes = Completer<void>();

  void reset() {
    requests.clear();
    statuses.clear();
    sent = 0;
    etag = '"v1"';
    honourRange = true;
    rangeStatus = null;
    cutAt = null;
    downAfterCut = false;
    down = false;
    bytesPerSecond = null;
    content = syntheticByte;
    firstBytes = Completer<void>();
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final r = request.response;
    final segments = request.uri.pathSegments;
    if (segments.length != 1 || segments.single != bigName) {
      r.statusCode = 404;
      await r.close();
      return;
    }
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final ifRange = request.headers.value('if-range');
    if (range != null || ifRange != null) {
      requests.add('$range ${ifRange == null ? '-' : 'if-range=$ifRange'}');
    } else {
      requests.add('- -');
    }
    if (down) {
      statuses.add(503);
      r.statusCode = 503;
      await r.close();
      return;
    }
    final refused = rangeStatus;
    if (range != null && refused != null) {
      statuses.add(refused);
      r.statusCode = refused;
      await r.close();
      return;
    }
    const size = 2 << 20;
    final match = range == null
        ? null
        : RegExp(r'^bytes=(\d+)-$').firstMatch(range);
    final validator = etag ?? HttpDate.format(modified);
    var start = match != null && honourRange ? int.parse(match.group(1)!) : 0;
    if (ifRange != null && ifRange != validator) start = 0;
    if (start >= size) start = 0;
    r.headers.contentType = ContentType.binary;
    if (etag != null) r.headers.set(HttpHeaders.etagHeader, etag!);
    r.headers.set(HttpHeaders.lastModifiedHeader, HttpDate.format(modified));
    if (start > 0) {
      r.statusCode = 206;
      r.headers.set('Content-Range', 'bytes $start-${size - 1}/$size');
    }
    statuses.add(r.statusCode);
    r.contentLength = size - start;
    final cut = cutAt;
    cutAt = null;
    final socket = await r.detachSocket(writeHeaders: true);
    final watch = Stopwatch()..start();
    var at = start;
    try {
      while (at < size) {
        var stop = at + (1 << 16) < size ? at + (1 << 16) : size;
        if (cut != null && stop > cut) stop = cut;
        final chunk = Uint8List(stop - at);
        for (var i = at; i < stop; i++) {
          chunk[i - at] = content(i);
        }
        socket.add(chunk);
        await socket.flush();
        sent += stop - at;
        at = stop;
        if (!firstBytes.isCompleted) firstBytes.complete();
        if (cut != null && at >= cut) {
          if (downAfterCut) down = true;
          socket.destroy();
          return;
        }
        final bps = bytesPerSecond;
        if (bps != null) {
          final due = ((at - start) * 1000 / bps).round();
          final now = watch.elapsedMilliseconds;
          if (due > now) {
            await Future<void>.delayed(Duration(milliseconds: due - now));
          }
        }
      }
      await socket.flush();
      await socket.close();
    } on Object {
      socket.destroy();
    }
  }
}

Future<void> _holdPartInIsolate(
  ({
    SendPort toMain,
    String cacheDirectory,
    String fileName,
    String sha,
    int size,
  })
  args,
) async {
  final inbox = ReceivePort();
  final cache = ModelCache(
    packageName: 'big_pkg',
    releaseTag: 'models-big',
    directory: args.cacheDirectory,
  );
  final held = await cache.openResumablePart(
    args.fileName,
    sha256: args.sha,
    size: args.size,
  );
  args.toMain.send((held: held != null, release: inbox.sendPort));
  await inbox.first;
  await held?.keep();
  args.toMain.send('released');
  inbox.close();
}
