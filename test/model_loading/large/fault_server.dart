import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Byte [i] of every synthetic file: cheap to compute at any offset, and
/// not periodic within a chunk, so a misplaced range fails the SHA-256.
int syntheticByte(int i) => (i * 7 + (i >> 13)) & 0xff;

/// The synthetic bytes [start] to [end] (exclusive).
Uint8List syntheticBytes(int start, int end) {
  final out = Uint8List(end - start);
  for (var i = start; i < end; i++) {
    out[i - start] = syntheticByte(i);
  }
  return out;
}

/// An in-process HTTP server that serves synthetic files of any size with
/// injected faults, for the large-file tests. Its URLs are
/// `<base>/<mode>/<size>/<name>`; [handle] lists the modes.
class FaultServer {
  FaultServer._(this._server) {
    _server.autoCompress = false;
    _server.listen((request) {
      unawaited(handle(request).catchError((Object _) {}));
    });
  }

  /// Starts a server on the loopback interface.
  static Future<FaultServer> start() async =>
      FaultServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;

  /// `http://127.0.0.1:<port>`.
  String get base => 'http://127.0.0.1:${_server.port}';

  /// The host to pass as `hosts:` for [mode] and a file of [size] bytes.
  String host(String mode, int size) => '$base/$mode/$size';

  /// Bytes of body sent per `<mode>/<size>/<name>` path.
  final Map<String, int> bytesSent = {};

  /// Every request, as `<path> <Range header or ->`.
  final List<String> requests = [];

  final Set<String> _seen = {};

  /// Forgets what was sent and which paths were seen.
  void reset() {
    bytesSent.clear();
    requests.clear();
    _seen.clear();
  }

  Future<void> close() => _server.close(force: true);

  /// Modes:
  /// - `ok`: the file, honouring `Range` (206).
  /// - `norange`: the file, ignoring `Range` (200).
  /// - `drop50once`: the first request per path is cut at half the file.
  /// - `norangedrop50once`: `drop50once` on a server ignoring `Range`.
  /// - `dropevery<n>`: every request is cut n bytes after where it started.
  /// - `badrange`: the first request is cut at half; a resumed request gets
  ///   a 206 whose `Content-Range` starts at 0.
  /// - `range416`: the first request is cut at half; a resumed request gets
  ///   416.
  /// - `refuserange<status>`: the first request is cut at half; a request
  ///   with a `Range` header gets that status (403, 400, ...).
  /// - `slowheaders<ms>`: the headers come after ms milliseconds.
  /// - `stallbody<ms>`: a tenth of the file, then ms milliseconds of
  ///   silence, then the rest (first request only).
  /// - `long`: the file plus 1000 extra bytes (announced).
  /// - `short`: the first half of the file, complete (announced as such).
  /// - `slow<bps>`: the file at bps bytes per second.
  /// - `redirectloop`: a 302 to the same URL.
  /// - `redirectchain`: a 302 to the same path with a new query, for ever.
  /// - `noend`: the whole file as a chunked body whose last, empty chunk
  ///   never comes: the connection closes instead, so the client has every
  ///   byte and then an error.
  Future<void> handle(HttpRequest request) async {
    final r = request.response;
    final segments = request.uri.pathSegments;
    if (segments.length != 3) {
      r.statusCode = 404;
      await r.close();
      return;
    }
    final mode = segments[0];
    final size = int.parse(segments[1]);
    final key = segments.join('/');
    final first = _seen.add(key);
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    requests.add('$key ${rangeHeader ?? '-'}');
    final match = rangeHeader == null
        ? null
        : RegExp(r'^bytes=(\d+)-$').firstMatch(rangeHeader);
    final honoursRange = !mode.startsWith('norange');
    var start = match != null && honoursRange ? int.parse(match.group(1)!) : 0;

    if (mode == 'redirectloop' || mode == 'redirectchain') {
      final hop = int.parse(request.uri.queryParameters['hop'] ?? '0');
      r.statusCode = HttpStatus.found;
      r.headers.set(
        HttpHeaders.locationHeader,
        mode == 'redirectloop'
            ? request.uri.path
            : '${request.uri.path}?hop=${hop + 1}',
      );
      await r.close();
      return;
    }
    if (mode.startsWith('slowheaders')) {
      await Future<void>.delayed(
        Duration(milliseconds: int.parse(mode.substring(11))),
      );
    }
    if (start > 0 && mode == 'range416') {
      r.statusCode = 416;
      r.headers.set('Content-Range', 'bytes */$size');
      await r.close();
      return;
    }
    if (start > 0 && mode.startsWith('refuserange')) {
      r.statusCode = int.parse(mode.substring(11));
      await r.close();
      return;
    }
    if (start >= size && start > 0) {
      r.statusCode = 416;
      r.headers.set('Content-Range', 'bytes */$size');
      await r.close();
      return;
    }
    var end = size;
    if (mode == 'long') end = size + 1000;
    if (mode == 'short') end = size ~/ 2;
    r.headers.contentType = ContentType.binary;
    if (start > 0) {
      r.statusCode = 206;
      final shown = mode == 'badrange' ? 0 : start;
      r.headers.set('Content-Range', 'bytes $shown-${size - 1}/$size');
    }
    final chunked = mode == 'noend';
    if (chunked) {
      r.headers.chunkedTransferEncoding = true;
    } else {
      r.contentLength = end - start;
    }
    r.bufferOutput = false;

    int? cutAt;
    if ((mode == 'drop50once' ||
            mode == 'norangedrop50once' ||
            mode == 'badrange' ||
            mode == 'range416' ||
            mode.startsWith('refuserange')) &&
        first) {
      cutAt = size ~/ 2;
    }
    if (mode.startsWith('dropevery')) {
      final chunk = int.parse(mode.substring(9));
      if (start + chunk < size) cutAt = start + chunk;
    }
    final stallMs = mode.startsWith('stallbody') && first
        ? int.parse(mode.substring(9))
        : null;
    final bps = mode.startsWith('slow') && !mode.startsWith('slowheaders')
        ? int.parse(mode.substring(4))
        : null;

    final socket = await r.detachSocket(writeHeaders: true);
    final watch = Stopwatch()..start();
    var at = start;
    try {
      const chunk = 1 << 16;
      while (at < end) {
        var stop = at + chunk < end ? at + chunk : end;
        if (cutAt != null && stop > cutAt) stop = cutAt;
        if (stallMs != null && at < size ~/ 10 && stop > size ~/ 10) {
          stop = size ~/ 10;
        }
        if (stop > at) {
          final data = syntheticBytes(at, stop);
          if (chunked) {
            socket.add('${data.length.toRadixString(16)}\r\n'.codeUnits);
            socket.add(data);
            socket.add('\r\n'.codeUnits);
          } else {
            socket.add(data);
          }
          await socket.flush();
          bytesSent[key] = (bytesSent[key] ?? 0) + (stop - at);
          at = stop;
        }
        if (cutAt != null && at >= cutAt) {
          socket.destroy();
          return;
        }
        if (stallMs != null && at == size ~/ 10) {
          await Future<void>.delayed(Duration(milliseconds: stallMs));
        }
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
