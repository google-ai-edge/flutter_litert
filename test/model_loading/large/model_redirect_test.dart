@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_litert/src/model_loading/model_http.dart'
    show ModelValidatedResponse, ModelValidatingFetcher;
import 'package:flutter_test/flutter_test.dart';

import 'fault_server.dart';
import 'large_test_support.dart';

/// Downloads through HTTP redirects, as from the hosts that answer every
/// download with one (GitHub release assets, Hugging Face `resolve/` URLs):
/// the built-in native fetcher alone, and a provider that downloads, is cut
/// and continues, in one run and after a restart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RedirectServer server;
  late RedirectServer other;
  late Directory cacheRoot;

  setUpAll(() async {
    HttpOverrides.global = null;
    ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
    server = await RedirectServer.start();
    other = await RedirectServer.start();
  });

  tearDownAll(() async {
    await server.close();
    await other.close();
  });

  setUp(() async {
    server.reset();
    other.reset();
    cacheRoot = await Directory.systemTemp.createTemp('model_redirect_test_');
  });

  tearDown(() async {
    await cacheRoot.delete(recursive: true);
  });

  const size = 1 << 20;
  const half = size ~/ 2;
  const file = '/file/$bigName';
  const redirect = '/redirect/$bigName';

  /// A provider whose only host is [host] (default: the redirecting path of
  /// [server]), as a new start of the app with the same cache folder.
  BigModels models({String? host, int attemptsPerHost = 1}) =>
      BigModels.download(
        size,
        hosts: [host ?? '${server.base}/redirect'],
        cacheDirectory: cacheRoot.path,
        attemptsPerHost: attemptsPerHost,
      );

  Future<void> expectVerified(String path) async {
    expect(await File(path).readAsBytes(), syntheticBytes(0, size));
  }

  Future<Uint8List> bodyOf(ModelFetchResponse response) async {
    final bytes = BytesBuilder(copy: false);
    await response.body.forEach(bytes.add);
    return bytes.takeBytes();
  }

  /// A first run that got [half] bytes before the host went away.
  Future<void> abandonAtHalf(RedirectServer host) async {
    host
      ..cutAt = half
      ..downAfterCut = true;
    await expectLater(
      models().loadFile(bigName),
      throwsA(isA<BigModelException>()),
    );
    expect(host.sent, half);
    for (final s in [server, other]) {
      s
        ..requests.clear()
        ..statuses.clear()
        ..sent = 0
        ..down = false;
    }
  }

  group('the built-in fetcher', () {
    test('follows a redirect and answers with the final response', () async {
      server.hopEtag = '"hop"';
      final response = await ModelFetcher.platform().get(
        Uri.parse('${server.base}$redirect'),
      );
      expect(response.statusCode, 200);
      expect(response.contentLength, size);
      expect(response.rangeStart, isNull);
      // The validator is the file's, not the redirect's.
      expect((response as ModelValidatedResponse).validator, '"v1"');
      expect(await bodyOf(response), syntheticBytes(0, size));
      expect(server.requests, ['$redirect - -', '$file - -']);
    });

    test('a redirect keeps the Range header', () async {
      final fetcher = ModelFetcher.platform() as ModelRangeFetcher;
      final response = await fetcher.getFrom(
        Uri.parse('${server.base}$redirect'),
        half,
      );
      expect(response.statusCode, 206);
      expect(response.rangeStart, half);
      expect(response.contentLength, size - half);
      expect(await bodyOf(response), syntheticBytes(half, size));
      expect(server.requests, [
        '$redirect bytes=$half- -',
        '$file bytes=$half- -',
      ]);
    });

    test('a redirect keeps the If-Range header', () async {
      final fetcher = ModelFetcher.platform() as ModelValidatingFetcher;
      final response = await fetcher.getFromIfRange(
        Uri.parse('${server.base}$redirect'),
        half,
        '"v1"',
      );
      expect(response.statusCode, 206);
      expect(await bodyOf(response), syntheticBytes(half, size));
      expect(server.requests, [
        '$redirect bytes=$half- "v1"',
        '$file bytes=$half- "v1"',
      ]);
    });

    test('a redirect to another origin keeps both headers', () async {
      server.target = '${other.base}$file';
      final fetcher = ModelFetcher.platform() as ModelValidatingFetcher;
      final response = await fetcher.getFromIfRange(
        Uri.parse('${server.base}$redirect'),
        half,
        '"v1"',
      );
      expect(response.statusCode, 206);
      expect(response.rangeStart, half);
      expect(await bodyOf(response), syntheticBytes(half, size));
      expect(server.requests, ['$redirect bytes=$half- "v1"']);
      expect(other.requests, ['$file bytes=$half- "v1"']);
    });
  });

  group('a provider', () {
    test('downloads through a redirect', () async {
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, ['$redirect - -', '$file - -']);
      expect(server.sent, size);
    });

    test('continues a cut download through the redirect', () async {
      server.cutAt = half;
      final offsets = <int>[];
      final path = await models().loadFile(
        bigName,
        onProgress: (p) => offsets.add(p.fileBytes),
      );
      await expectVerified(path);
      // The request for the rest goes to the same URL; the redirect passes
      // its Range on, with the ETag of the first answer as If-Range.
      expect(server.requests, [
        '$redirect - -',
        '$file - -',
        '$redirect bytes=$half- "v1"',
        '$file bytes=$half- "v1"',
      ]);
      expect(server.statuses, [302, 200, 302, 206]);
      // Every byte crossed the network once.
      expect(server.sent, size);
      for (var i = 1; i < offsets.length; i++) {
        expect(offsets[i], greaterThanOrEqualTo(offsets[i - 1]));
      }
    });

    test(
      'continues after a restart, with If-Range, through the redirect',
      () async {
        await abandonAtHalf(server);
        await expectVerified(await models().loadFile(bigName));
        expect(server.requests, [
          '$redirect bytes=$half- "v1"',
          '$file bytes=$half- "v1"',
        ]);
        expect(server.statuses, [302, 206]);
        expect(server.sent, size - half);
      },
    );

    test('takes the validator from the final answer only', () async {
      // The redirect carries an ETag of its own; the file's is the one that
      // names the bytes.
      server.hopEtag = '"hop"';
      await abandonAtHalf(server);
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, [
        '$redirect bytes=$half- "v1"',
        '$file bytes=$half- "v1"',
      ]);
      expect(server.sent, size - half);
    });

    test('starts again when the file behind the redirect changed', () async {
      // The first run got half of an older version.
      server.content = (i) => syntheticByte(i) ^ 0x5a;
      await abandonAtHalf(server);
      server
        ..content = syntheticByte
        ..etag = '"v2"';
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, [
        '$redirect bytes=$half- "v1"',
        '$file bytes=$half- "v1"',
      ]);
      expect(server.statuses, [302, 200]);
      expect(server.sent, size);
    });

    test('downloads through a redirect to another origin', () async {
      server.target = '${other.base}$file';
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, ['$redirect - -']);
      expect(other.requests, ['$file - -']);
      expect(other.sent, size);
    });

    test('continues a cut download on another origin, in one run', () async {
      server.target = '${other.base}$file';
      other.cutAt = half;
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, ['$redirect - -', '$redirect bytes=$half- "v1"']);
      expect(other.requests, ['$file - -', '$file bytes=$half- "v1"']);
      expect(other.statuses, [200, 206]);
      expect(other.sent, size);
    });

    test('continues on another origin after a restart', () async {
      server.target = '${other.base}$file';
      await abandonAtHalf(other);
      await expectVerified(await models().loadFile(bigName));
      expect(server.requests, ['$redirect bytes=$half- "v1"']);
      expect(other.requests, ['$file bytes=$half- "v1"']);
      expect(other.sent, size - half);
    });

    test('follows a chain of redirects, also when it resumes', () async {
      server.cutAt = half;
      final path = await models(
        host: '${server.base}/chain/2',
      ).loadFile(bigName);
      await expectVerified(path);
      expect(server.requests, [
        '/chain/2/$bigName - -',
        '/chain/1/$bigName - -',
        '/chain/0/$bigName - -',
        '$file - -',
        '/chain/2/$bigName bytes=$half- "v1"',
        '/chain/1/$bigName bytes=$half- "v1"',
        '/chain/0/$bigName bytes=$half- "v1"',
        '$file bytes=$half- "v1"',
      ]);
      expect(server.sent, size);
    });

    test('follows 10 redirects', () async {
      final path = await models(
        host: '${server.base}/chain/9',
      ).loadFile(bigName);
      await expectVerified(path);
      expect(server.statuses, [...List.filled(10, 302), 200]);
    });

    // Redirects that do not lead to the file: dart:io gives up with a
    // RedirectException. The host answered, so the download reports
    // httpError, not offline, and does not ask that host again.
    test('11 redirects are httpError and are not retried', () async {
      final error = await _modelErrorOf(
        models(
          host: '${server.base}/chain/10',
          attemptsPerHost: 2,
        ).loadFile(bigName),
      );
      expect(error.reason, ModelErrorReason.httpError);
      expect(error.attempts, hasLength(1));
      expect(error.attempts.single.reason, ModelErrorReason.httpError);
      expect(
        error.attempts.single.detail,
        allOf(
          contains('The redirects did not lead to the file'),
          contains('Redirect limit exceeded'),
        ),
      );
      // The one attempt followed 10 redirects and stopped at the 11th.
      expect(server.statuses, List.filled(11, 302));
      expect(server.sent, 0);
    });

    test('a redirect loop is httpError and is not retried', () async {
      final error = await _modelErrorOf(
        models(
          host: '${server.base}/loop',
          attemptsPerHost: 2,
        ).loadFile(bigName),
      );
      expect(error.reason, ModelErrorReason.httpError);
      expect(error.attempts, hasLength(1));
      expect(
        error.attempts.single.detail,
        allOf(
          contains('The redirects did not lead to the file'),
          contains('Redirect loop detected'),
        ),
      );
      // /loop sends to /back, which sends back: dart:io notices on the
      // third answer.
      expect(server.requests, [
        '/loop/$bigName - -',
        '/back/$bigName - -',
        '/loop/$bigName - -',
      ]);
    });
  });
}

/// The model exception [action] ends with.
Future<BigModelException> _modelErrorOf(Future<Object?> action) async {
  try {
    await action;
  } on BigModelException catch (e) {
    return e;
  }
  fail('Expected a BigModelException');
}

/// A loopback server of the synthetic file [bigName] and of redirects to
/// it. Paths:
/// - `/file/big.bin`: the file, with an `ETag`, honouring `Range` with
///   `If-Range`.
/// - `/redirect/big.bin`: 302 to [target] (default: `/file/big.bin`).
/// - `/chain/<n>/big.bin`: 302 to `/chain/<n-1>/big.bin`, and from 0 to
///   `/file/big.bin`: n + 1 redirects.
/// - `/loop/big.bin` and `/back/big.bin`: 302 to each other.
class RedirectServer {
  RedirectServer._(this._server) {
    _server.autoCompress = false;
    _server.listen((request) {
      unawaited(_handle(request).catchError((Object _) {}));
    });
  }

  static Future<RedirectServer> start() async =>
      RedirectServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  static const int _size = 1 << 20;

  final HttpServer _server;

  String get base => 'http://127.0.0.1:${_server.port}';

  /// Every request as `<path> <Range or -> <If-Range or ->`.
  final List<String> requests = [];

  /// The status of every answer.
  final List<int> statuses = [];

  /// Body bytes sent.
  int sent = 0;

  /// The `ETag` of the file.
  String etag = '"v1"';

  /// An `ETag` on the redirect answers, when not null.
  String? hopEtag;

  /// Where `/redirect/big.bin` sends to; null for `/file/big.bin`.
  String? target;

  /// The next file answer stops after this many bytes of the file.
  int? cutAt;

  /// Whether file requests get 503 once an answer was cut.
  bool downAfterCut = false;

  /// Whether file requests get 503.
  bool down = false;

  int Function(int i) content = syntheticByte;

  void reset() {
    requests.clear();
    statuses.clear();
    sent = 0;
    etag = '"v1"';
    hopEtag = null;
    target = null;
    cutAt = null;
    downAfterCut = false;
    down = false;
    content = syntheticByte;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final r = request.response;
    final segments = request.uri.pathSegments;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final ifRange = request.headers.value(HttpHeaders.ifRangeHeader);
    requests.add('${request.uri.path} ${range ?? '-'} ${ifRange ?? '-'}');

    String? location;
    if (segments.last != bigName) {
      location = null;
    } else if (segments.length == 2 && segments.first == 'redirect') {
      location = target ?? '/file/$bigName';
    } else if (segments.length == 3 && segments.first == 'chain') {
      final n = int.parse(segments[1]);
      location = n == 0 ? '/file/$bigName' : '/chain/${n - 1}/$bigName';
    } else if (segments.length == 2 && segments.first == 'loop') {
      location = '/back/$bigName';
    } else if (segments.length == 2 && segments.first == 'back') {
      location = '/loop/$bigName';
    }
    if (location != null) {
      statuses.add(302);
      r.statusCode = 302;
      r.headers.set(HttpHeaders.locationHeader, location);
      if (hopEtag != null) r.headers.set(HttpHeaders.etagHeader, hopEtag!);
      await r.close();
      return;
    }
    if (segments.length != 2 || segments.first != 'file') {
      statuses.add(404);
      r.statusCode = 404;
      await r.close();
      return;
    }
    if (down) {
      statuses.add(503);
      r.statusCode = 503;
      await r.close();
      return;
    }
    final match = range == null
        ? null
        : RegExp(r'^bytes=(\d+)-$').firstMatch(range);
    var start = match == null ? 0 : int.parse(match.group(1)!);
    if (ifRange != null && ifRange != etag) start = 0;
    if (start >= _size) start = 0;
    r.headers.contentType = ContentType.binary;
    r.headers.set(HttpHeaders.etagHeader, etag);
    if (start > 0) {
      r.statusCode = 206;
      r.headers.set('Content-Range', 'bytes $start-${_size - 1}/$_size');
    }
    statuses.add(r.statusCode);
    r.contentLength = _size - start;
    final cut = cutAt;
    cutAt = null;
    final socket = await r.detachSocket(writeHeaders: true);
    var at = start;
    try {
      while (at < _size) {
        var stop = at + (1 << 16) < _size ? at + (1 << 16) : _size;
        if (cut != null && stop > cut) stop = cut;
        final chunk = Uint8List(stop - at);
        for (var i = at; i < stop; i++) {
          chunk[i - at] = content(i);
        }
        socket.add(chunk);
        await socket.flush();
        sent += stop - at;
        at = stop;
        if (cut != null && at >= cut) {
          if (downAfterCut) down = true;
          socket.destroy();
          return;
        }
      }
      await socket.flush();
      await socket.close();
    } on Object {
      socket.destroy();
    }
  }
}
