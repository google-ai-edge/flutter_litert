// Serves one file for the restart test of tool/resume_kill_test.sh on
// http://127.0.0.1:47123 until stopped:
//
//     dart run tool/serve_resume.dart [--size <bytes>] [--rate <bytes/s>]
//
// The app (lib/resume_main.dart in model_loading_test_host) asks /info for
// the file it downloads, then fetches /files/resume.bin. The script kills
// the app partway through and starts it again; the second start must
// continue the file with `Range: bytes=<n>-` and `If-Range`, and /verdict
// then says whether every check held.
//
// - `/info`: the file's name, size and SHA-256, and the start number of
//   the app (1 for the first call, 2 for the next).
// - `/files/resume.bin`: the file, at most --rate bytes per second, with a
//   strong ETag. A request with `Range: bytes=n-` gets the rest (206),
//   unless its `If-Range` is not that ETag (then the whole file, 200).
// - `/sent`: the body bytes sent to the current start, as JSON.
// - `/event?...`: records what the app reports (its query parameters).
// - `/finished?launch=<n>`: `done` or `error` once start n reported its
//   result, else `none`.
// - `/report`: every file request and event, as JSON.
// - `/verdict`: the checks, one per line, `PASS` or `FAIL` first.
// - `/health`: `ok`. `/shutdown`: stops the server.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:demo_models/src/demo_model_bytes.dart';
import 'package:flutter_litert/model_loading_cli.dart' show sha256Hex;

const _name = 'resume.bin';

Future<void> main(List<String> arguments) async {
  int option(String name, int fallback) {
    final at = arguments.indexOf(name);
    return at >= 0 && at + 1 < arguments.length
        ? int.parse(arguments[at + 1])
        : fallback;
  }

  final size = option('--size', 16 << 20);
  final rate = option('--rate', 2 << 20);
  final bytes = demoModelBytes(_name, size);
  final sha = sha256Hex(bytes);
  final server = _ResumeServer(
    await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      option('--port', 47123),
    ),
    bytes,
    sha,
    rate,
  );
  stdout.writeln(
    'Serving $_name ($size bytes, SHA-256 $sha) at $rate bytes/s on '
    'port ${server.port}.',
  );
}

class _Request {
  _Request(this.launch, this.range, this.ifRange);

  final int launch;
  final String? range;
  final String? ifRange;
  int status = 0;
  int start = 0;
  int sent = 0;
  bool complete = false;
  String? error;

  Map<String, Object?> toJson() => {
    'launch': launch,
    'range': range,
    'ifRange': ifRange,
    'status': status,
    'start': start,
    'sent': sent,
    'complete': complete,
    'error': error,
  };
}

class _ResumeServer {
  _ResumeServer(this._server, this._bytes, this._sha, this._rate) {
    _server.listen((request) {
      _handle(request).catchError((Object _) {});
    });
  }

  final HttpServer _server;
  final Uint8List _bytes;
  final String _sha;
  final int _rate;
  late final String _etag = '"resume-${_sha.substring(0, 16)}"';
  int _launch = 0;
  final List<_Request> _requests = [];
  final List<Map<String, String>> _events = [];

  int get port => _server.port;
  int get _size => _bytes.length;

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    var shutDown = false;
    try {
      switch (path) {
        case '/health':
          response.write('ok');
        case '/info':
          _launch++;
          _json(response, {
            'name': _name,
            'size': _size,
            'sha256': _sha,
            'launch': _launch,
          });
        case '/sent':
          _json(response, {
            'launch': _launch,
            'sent': _requests
                .where((r) => r.launch == _launch)
                .fold<int>(0, (sum, r) => sum + r.sent),
          });
        case '/event':
          _events.add({...request.uri.queryParameters});
          stdout.writeln('event ${request.uri.queryParameters}');
          response.write('ok');
        case '/finished':
          // `done` or `error` once that start reported its result, or
          // `none`.
          final launch = request.uri.queryParameters['launch'];
          final last = _events.lastWhere(
            (e) =>
                e['launch'] == launch &&
                (e['kind'] == 'done' || e['kind'] == 'error'),
            orElse: () => const {'kind': 'none'},
          );
          response.write(last['kind']);
        case '/report':
          _json(response, {
            'size': _size,
            'sha256': _sha,
            'etag': _etag,
            'requests': [for (final r in _requests) r.toJson()],
            'events': _events,
          });
        case '/verdict':
          response.write(_verdict().join('\n'));
        case '/shutdown':
          response.write('ok');
          shutDown = true;
        case '/files/$_name' when request.method == 'GET':
          await _serve(request);
          return;
        default:
          response.statusCode = HttpStatus.notFound;
      }
    } finally {
      try {
        await response.close();
      } on Object {
        // Closed already.
      }
      if (shutDown) await _server.close(force: true);
    }
  }

  void _json(HttpResponse response, Object value) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(value));
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final ifRange = request.headers.value('if-range');
    final entry = _Request(_launch, range, ifRange);
    _requests.add(entry);
    stdout.writeln('request $_launch range=$range if-range=$ifRange');
    final match = range == null
        ? null
        : RegExp(r'^bytes=(\d+)-$').firstMatch(range);
    var start = match == null ? 0 : int.parse(match.group(1)!);
    if (ifRange != null && ifRange != _etag) start = 0;
    response.headers
      ..set(HttpHeaders.etagHeader, _etag)
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..contentType = ContentType.binary;
    if (start >= _size && start > 0) {
      entry.status = response.statusCode =
          HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */$_size');
      await response.close();
      return;
    }
    entry
      ..start = start
      ..status = start > 0 ? HttpStatus.partialContent : HttpStatus.ok;
    response.statusCode = entry.status;
    if (start > 0) {
      response.headers.set('Content-Range', 'bytes $start-${_size - 1}/$_size');
    }
    response.contentLength = _size - start;
    response.bufferOutput = false;
    final clock = Stopwatch()..start();
    const chunk = 64 << 10;
    try {
      for (var at = start; at < _size; at += chunk) {
        final stop = at + chunk < _size ? at + chunk : _size;
        response.add(Uint8List.sublistView(_bytes, at, stop));
        await response.flush();
        entry.sent += stop - at;
        final due = entry.sent * 1000 ~/ _rate - clock.elapsedMilliseconds;
        if (due > 0) await Future<void>.delayed(Duration(milliseconds: due));
      }
      await response.close();
      entry.complete = true;
    } on Object catch (e) {
      entry.error = '$e'.split('\n').first;
    }
    stdout.writeln(
      'request ${entry.launch} done: sent ${entry.sent}, complete ${entry.complete}'
      '${entry.error == null ? '' : ', ${entry.error}'}',
    );
  }

  /// The checks of a kill after the first start and a second start.
  List<String> _verdict() {
    final lines = <String>[];
    var ok = true;
    void check(bool holds, String what) {
      ok &= holds;
      lines.add('${holds ? 'ok  ' : 'FAIL'} $what');
    }

    final first = _requests.where((r) => r.launch == 1).toList();
    final second = _requests.where((r) => r.launch == 2).toList();
    final events1 = _events.where((e) => e['launch'] == '1').toList();
    final events2 = _events.where((e) => e['launch'] == '2').toList();
    check(_launch == 2, 'the app started twice (starts: $_launch)');
    check(
      first.length == 1 && first.single.range == null,
      'the first start sent one request, without Range '
      '(${[for (final r in first) r.range ?? '-']})',
    );
    // What the server wrote to the first start's connection. On Windows a
    // killed app's loopback connection can take the rest of the file
    // without an error, so the bytes kept on disk (the offset below) tell
    // how far the first start got, and the script checks that it is dead.
    final cut = first.isEmpty ? 0 : first.first.sent;
    check(
      !events1.any((e) => e['kind'] == 'done' || e['kind'] == 'error'),
      'the first start never finished',
    );
    check(
      second.length == 1,
      'the second start sent one request '
      '(${[for (final r in second) '${r.range ?? '-'} if-range=${r.ifRange}']})',
    );
    final resumed = second.isEmpty ? null : second.first;
    final offset = resumed?.range == null
        ? 0
        : int.tryParse(
                RegExp(
                      r'^bytes=(\d+)-$',
                    ).firstMatch(resumed!.range!)?.group(1) ??
                    '',
              ) ??
              0;
    check(
      offset > 0 && offset <= cut && offset < _size,
      'it asked for Range: bytes=$offset- (0 < $offset < $_size, and at most '
      'the $cut bytes written to the first start)',
    );
    check(
      resumed?.ifRange == _etag,
      'with If-Range: $_etag (${resumed?.ifRange})',
    );
    check(
      resumed?.status == HttpStatus.partialContent && resumed!.complete,
      'and got a whole 206 (status ${resumed?.status}, '
      'complete ${resumed?.complete})',
    );
    final served = offset + (resumed?.sent ?? 0);
    check(
      served == _size,
      'the bytes kept plus the bytes of the second start are the file: '
      '$offset + ${resumed?.sent} = $served of $_size '
      '(${cut - offset} written to the first start were not kept)',
    );
    final done = events2.where((e) => e['kind'] == 'done').toList();
    final errors = events2.where((e) => e['kind'] == 'error').toList();
    check(
      done.length == 1 && errors.isEmpty,
      'the second start finished (${errors.map((e) => e['message'])})',
    );
    final result = done.isEmpty ? const <String, String>{} : done.single;
    check(
      result['sha256'] == _sha && result['length'] == '$_size',
      'its file is the file: ${result['length']} bytes, SHA-256 '
      '${result['sha256']}',
    );
    check(
      result['loaded'] == _sha,
      'and load() returns it (${result['loaded']})',
    );
    check(
      result['firstProgress'] == '$offset',
      'its progress started at the bytes on disk '
      '(${result['firstProgress']}, expected $offset)',
    );
    return [ok ? 'PASS' : 'FAIL', ...lines];
  }
}
