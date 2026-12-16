/// A local HTTP server for the demo model files (`dart:io`, pure Dart).
///
/// `dart run tool/serve_models.dart` runs it for `download_models` and for
/// the web integration test; the native integration test starts it inside
/// the app. The first path segment chooses how a host behaves:
///
/// - `/primary/<file>`, `/mirror/<file>`: the right bytes. A request with
///   `Range: bytes=n-` gets the rest of the file (206).
/// - `/redirect/<file>`: a 302 to `/primary/<file>`;
///   `/redirect/<behaviour>/<file>`: a 302 to `/<behaviour>/<file>`. The
///   `Location` is a path, so the redirect stays on the same origin.
/// - `/redirectcross/<file>`, `/redirectcross/<behaviour>/<file>`: the same
///   redirects, to another origin: the host name `localhost` when the
///   request named `127.0.0.1`, and `127.0.0.1` otherwise, on the same port.
/// - `/missing/<file>`: 404.
/// - `/corrupt/<file>`: wrong bytes of the right length.
/// - `/flaky/<file>`: 503 for the first two requests of a file, then the
///   right bytes.
/// - `/nocors/<file>`: the right bytes without CORS headers (a browser
///   refuses them).
/// - `/cutonce/<file>`: like primary, but the first request of a file is
///   cut halfway through the body, [DemoModelServer.cutDelay] after its
///   last bytes.
/// - `/cutnow/<file>`: like primary, but the first request of a file gets
///   a quarter of the body, [DemoModelServer.cutDelay] later a second
///   quarter, and is cut right after it, as a connection that drops: the
///   client may not have kept all of the last bytes.
/// - `/noexpose/<file>`: like cutonce, without
///   `Access-Control-Expose-Headers`, as a host that hides `Content-Range`
///   from a browser page.
/// - `/cutalways/<file>`: every request is cut right after its headers.
/// - `/slowheaders/<file>`: like primary, but the request gets no answer at
///   all, not even headers, until `/release` or `/reset` (or
///   [DemoModelServer.holdLimit]).
/// - `/stall/<file>`: the headers and, on the first request of a file, a
///   quarter of the body; then silence, with the connection left open until
///   `/release` or `/reset` (or [DemoModelServer.holdLimit]), when it is
///   closed.
/// - `/unpaced/<file>`: like primary, but never slowed down to
///   [DemoModelServer.realBytesPerSecond].
/// - `/requests`: the number of file requests per path, and of preflight
///   (`OPTIONS`) requests under `OPTIONS <path>`, as JSON.
/// - `/ranges`: the `Range` header of every file request per path, `-` for
///   none, as JSON.
/// - `/ifranges`: the same for the `If-Range` header.
/// - `/sent`: the body bytes sent per path, as JSON.
/// - `/release`: lets go of every request the slowheaders and stall hosts
///   hold.
/// - `/reset`: forgets the counts and the flaky and cut state, and releases
///   the held requests.
/// - `/health`: `ok`.
/// - `/shutdown`: stops the server (how a script ends the one it started).
///
/// Besides the manifest's files, every host serves `synthetic_<size>.bin`
/// ([syntheticModelBytes]) and, when the server was given a
/// [DemoModelServer.realModel], that file under its own name, read from
/// disk in chunks, at most [DemoModelServer.realBytesPerSecond] when set.
///
/// Every answer with the bytes of a file carries a strong `ETag`
/// ([demoModelEtag]). A `Range` request whose `If-Range` is not that tag
/// gets the whole file (200), as from a host whose file changed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'demo_model_bytes.dart';
import 'demo_model_manifest.dart';

/// The bytes of `synthetic_<size>.bin`: [demoModelBytes] of that name.
Uint8List syntheticModelBytes(int size) =>
    demoModelBytes('synthetic_$size.bin', size);

/// The size of a `synthetic_<size>.bin` name, or null.
int? syntheticModelSize(String name) {
  final match = RegExp(r'^synthetic_(\d+)\.bin$').firstMatch(name);
  return match == null ? null : int.parse(match.group(1)!);
}

/// The demo model server.
class DemoModelServer {
  DemoModelServer._(this._server, this.realModel, this.realBytesPerSecond) {
    _server.listen((request) {
      _handle(request).catchError((Object _) {});
    });
  }

  /// Starts the server on the loopback interface, also serving
  /// [realModel] when given, at most [realBytesPerSecond] per request.
  static Future<DemoModelServer> start({
    int port = demoModelPort,
    File? realModel,
    int? realBytesPerSecond,
  }) async => DemoModelServer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, port),
    realModel,
    realBytesPerSecond,
  );

  final HttpServer _server;

  /// A file on disk the hosts also serve, under its own name.
  final File? realModel;

  /// The most bytes per second one request of [realModel] gets, or null
  /// for as fast as the connection goes.
  final int? realBytesPerSecond;

  /// How long a cutonce or noexpose connection stays open after its last
  /// bytes, and how long a cutnow connection waits before its last quarter.
  static const Duration cutDelay = Duration(seconds: 1);

  /// The longest a slowheaders or stall request is held when nothing
  /// releases it.
  static const Duration holdLimit = Duration(minutes: 1);

  final Map<String, int> _requests = {};
  final Map<String, List<String>> _ranges = {};
  final Map<String, List<String>> _ifRanges = {};
  final Map<String, int> _sent = {};
  final Set<String> _cut = {};
  final List<Completer<void>> _held = [];
  final Map<int, Uint8List> _synthetic = {};

  /// The port the server listens on.
  int get port => _server.port;

  /// Stops the server, and lets go of the requests it holds.
  Future<void> close() {
    _release();
    return _server.close(force: true);
  }

  /// Completes on the next [_release], or after [holdLimit].
  Future<void> _hold() {
    final held = Completer<void>();
    _held.add(held);
    return held.future.timeout(holdLimit, onTimeout: () {});
  }

  /// Lets every held request go on.
  void _release() {
    for (final held in _held) {
      if (!held.isCompleted) held.complete();
    }
    _held.clear();
  }

  Future<void> _handle(HttpRequest request) async {
    var shutDown = false;
    final response = request.response;
    final segments = request.uri.pathSegments;
    final behaviour = segments.isEmpty ? '' : segments.first;
    if (behaviour != 'nocors') {
      response.headers.set('Access-Control-Allow-Origin', '*');
      if (behaviour != 'noexpose') {
        response.headers.set(
          'Access-Control-Expose-Headers',
          'Content-Length, Content-Range',
        );
      }
    }
    response.headers.set('Cache-Control', 'no-store');
    try {
      if (request.method == 'OPTIONS') {
        final key = 'OPTIONS ${request.uri.path}';
        _requests[key] = (_requests[key] ?? 0) + 1;
        response.headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS');
        response.headers.set('Access-Control-Allow-Headers', 'Range');
        response.statusCode = HttpStatus.noContent;
      } else if ((behaviour == 'redirect' || behaviour == 'redirectcross') &&
          (segments.length == 2 || segments.length == 3)) {
        _redirect(request, cross: behaviour == 'redirectcross');
      } else if (segments.length == 1) {
        switch (behaviour) {
          case 'health':
            response.write('ok');
          case 'requests':
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(_requests));
          case 'ranges':
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(_ranges));
          case 'ifranges':
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(_ifRanges));
          case 'sent':
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode(_sent));
          case 'release':
            _release();
            response.write('ok');
          case 'reset':
            _release();
            _requests.clear();
            _ranges.clear();
            _ifRanges.clear();
            _sent.clear();
            _cut.clear();
            response.write('ok');
          case 'shutdown':
            response.write('ok');
            shutDown = true;
          default:
            response.statusCode = HttpStatus.notFound;
        }
      } else if (segments.length == 2) {
        // Answers and closes the response itself.
        if (await _serveFile(request, behaviour, segments[1])) return;
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } finally {
      try {
        await response.close();
      } on Object {
        // Already detached or closed by _serveFile.
      }
      // Once the answer is sent, so the caller sees it.
      if (shutDown) await close();
    }
  }

  /// Counts a request for [path] and records its `Range` and `If-Range`
  /// headers; returns the count.
  int _record(HttpRequest request, String path) {
    final headers = request.headers;
    (_ranges[path] ??= []).add(headers.value(HttpHeaders.rangeHeader) ?? '-');
    (_ifRanges[path] ??= []).add(
      headers.value(HttpHeaders.ifRangeHeader) ?? '-',
    );
    return _requests[path] = (_requests[path] ?? 0) + 1;
  }

  /// Answers `/redirect/[<behaviour>/]<file>` with a 302 to the same file
  /// under that behaviour (primary when it names none), on another origin
  /// when [cross].
  void _redirect(HttpRequest request, {required bool cross}) {
    final path = request.uri.path;
    _record(request, path);
    final rest = path.substring(path.indexOf('/', 1));
    final target = request.uri.pathSegments.length == 3
        ? rest
        : '/primary$rest';
    final host = request.headers.host == 'localhost'
        ? '127.0.0.1'
        : 'localhost';
    request.response
      ..statusCode = HttpStatus.found
      ..headers.set(
        HttpHeaders.locationHeader,
        cross ? 'http://$host:${request.headers.port ?? port}$target' : target,
      );
  }

  /// Serves a file request; true when it wrote the whole answer itself.
  Future<bool> _serveFile(
    HttpRequest request,
    String behaviour,
    String name,
  ) async {
    final response = request.response;
    final path = request.uri.path;
    final count = _record(request, path);
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final ifRange = request.headers.value(HttpHeaders.ifRangeHeader);
    const serving = {
      'primary',
      'mirror',
      'corrupt',
      'flaky',
      'nocors',
      'cutonce',
      'cutnow',
      'noexpose',
      'cutalways',
      'slowheaders',
      'stall',
      'unpaced',
    };
    final real = realModel;
    final isReal = real != null && name == real.uri.pathSegments.last;
    final synthetic = syntheticModelSize(name);
    final file = demoModelManifest.file(name);
    final size = isReal ? await real.length() : synthetic ?? file?.sizeBytes;
    if (size == null || !serving.contains(behaviour)) {
      response.statusCode = HttpStatus.notFound;
      return false;
    }
    if (behaviour == 'flaky' && count <= 2) {
      response.statusCode = HttpStatus.serviceUnavailable;
      return false;
    }
    // Nothing of the answer has been sent yet, not even its headers.
    if (behaviour == 'slowheaders') await _hold();
    final etag = demoModelEtag(name, size, corrupt: behaviour == 'corrupt');
    // A range of another version of the file (an `If-Range` that is not this
    // file's tag) gets the whole file.
    final match = rangeHeader == null || (ifRange != null && ifRange != etag)
        ? null
        : RegExp(r'^bytes=(\d+)-$').firstMatch(rangeHeader);
    final start = match == null ? 0 : int.parse(match.group(1)!);
    if (start >= size && start > 0) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */$size');
      return false;
    }
    response.headers.contentType = ContentType.binary;
    response.headers.set(HttpHeaders.etagHeader, etag);
    if (start > 0) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set('Content-Range', 'bytes $start-${size - 1}/$size');
    }
    response.contentLength = size - start;

    var end = size;
    // Where a cut request waits for [cutDelay] before it goes on.
    int? pauseAt;
    if (behaviour == 'cutalways') end = start;
    const cutOnce = {'cutonce', 'cutnow', 'noexpose'};
    if (cutOnce.contains(behaviour) && _cut.add(path)) {
      end = size ~/ 2;
      pauseAt = behaviour == 'cutnow' ? size ~/ 4 : end;
    }
    if (behaviour == 'stall') {
      // A quarter on the first request of a file, no byte on later ones.
      final quarter = size ~/ 4;
      end = _cut.add(path) && start < quarter ? quarter : start;
    }

    Future<Uint8List> read(int from, int to) async {
      if (isReal) {
        final raf = await real.open();
        try {
          await raf.setPosition(from);
          return await raf.read(to - from);
        } finally {
          await raf.close();
        }
      }
      final bytes = synthetic != null
          ? _synthetic[synthetic] ??= syntheticModelBytes(synthetic)
          : demoModelBytes(name, size);
      final out = Uint8List.sublistView(bytes, from, to);
      if (behaviour == 'corrupt') {
        final copy = Uint8List.fromList(out);
        for (var i = 0; i < copy.length; i++) {
          copy[i] ^= 0xff;
        }
        return copy;
      }
      return out;
    }

    final rate = isReal && behaviour != 'unpaced' ? realBytesPerSecond : null;
    final clock = Stopwatch()..start();
    Future<void> pace(int sent) async {
      if (rate == null) return;
      final due = sent * 1000 ~/ rate - clock.elapsedMilliseconds;
      if (due > 0) await Future<void>.delayed(Duration(milliseconds: due));
    }

    if (end == size) {
      response.bufferOutput = false;
      const chunk = 1 << 20;
      for (var at = start; at < size; at += chunk) {
        final stop = at + chunk < size ? at + chunk : size;
        response.add(await read(at, stop));
        _sent[path] = (_sent[path] ?? 0) + (stop - at);
        await response.flush();
        await pace(stop - start);
      }
      return false;
    }
    // A cut: the announced length, part of the body, then the connection
    // closes (stall: once it is released).
    final socket = await response.detachSocket(writeHeaders: true);
    try {
      const chunk = 1 << 20;
      var at = start;
      while (at < end) {
        var stop = at + chunk < end ? at + chunk : end;
        if (pauseAt != null && at < pauseAt && stop > pauseAt) stop = pauseAt;
        socket.add(await read(at, stop));
        _sent[path] = (_sent[path] ?? 0) + (stop - at);
        await socket.flush();
        await pace(stop - start);
        at = stop;
        // cutonce and noexpose wait here after the last bytes: a connection
        // drops some time after they arrived. Chrome discards body bytes it
        // has received but not yet given to the page when the connection
        // breaks right after them (in CI the retry then asked for the whole
        // file again), so the page gets time to read them. cutnow waits
        // after its first quarter only, and what follows may be lost.
        if (at == pauseAt) await Future<void>.delayed(cutDelay);
      }
      if (behaviour == 'stall') await _hold();
    } finally {
      socket.destroy();
    }
    return true;
  }
}
