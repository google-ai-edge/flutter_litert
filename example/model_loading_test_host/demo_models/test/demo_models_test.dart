@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:demo_models/demo_models.dart';
import 'package:demo_models/testing.dart';
import 'package:flutter_litert/model_loading_manifest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// The demo package the model loading host tests with: its manifest matches
/// its generated files, its usage map matches its detector, and its server
/// behaves as the integration test assumes.
void main() {
  test('the manifest has the size and SHA-256 of every generated file', () {
    expect(demoModelManifest.files, hasLength(5));
    for (final file in demoModelManifest.files) {
      final bytes = demoModelBytes(file.name, file.sizeBytes);
      expect(bytes, hasLength(file.sizeBytes));
      expect(sha256.convert(bytes).toString(), file.sha256, reason: file.name);
    }
  });

  test('the usage map agrees with DemoDetector.modelFilesFor', () {
    for (final variant in DemoVariant.values) {
      for (final mode in DemoMode.values) {
        for (final enableExtra in [true, false]) {
          final call =
              'DemoDetector(variant: DemoVariant.${variant.name}, '
              'mode: DemoMode.${mode.name}, enableExtra: $enableExtra)';
          final scan = scanModelUsage(demoModelManifest, {
            'lib/main.dart': 'final detector = $call;',
          });
          expect(scan.used, isTrue);
          expect(
            scan.files,
            unorderedEquals(
              DemoDetector.modelFilesFor(
                variant: variant,
                mode: mode,
                enableExtra: enableExtra,
              ),
            ),
            reason: call,
          );
        }
      }
    }
  });

  test('a bare DemoDetector() needs the base and the small model', () {
    final scan = scanModelUsage(demoModelManifest, {
      'lib/main.dart': 'final detector = DemoDetector();',
    });
    expect(scan.files, ['demo_base.bin', 'demo_small.bin']);
    expect(DemoDetector.modelFilesFor(), ['demo_base.bin', 'demo_small.bin']);
  });

  group('server', () {
    late DemoModelServer server;
    late String origin;

    setUp(() async {
      server = await DemoModelServer.start(port: 0);
      origin = 'http://127.0.0.1:${server.port}';
    });
    tearDown(() => server.close());

    Future<http.Response> get(String path) =>
        http.get(Uri.parse('$origin$path'));

    test(
      'primary and mirror serve the right bytes with CORS headers',
      () async {
        final file = demoModelManifest.require('demo_small.bin');
        for (final host in ['primary', 'mirror']) {
          final response = await get('/$host/${file.name}');
          expect(response.statusCode, 200);
          expect(response.headers['access-control-allow-origin'], '*');
          expect(sha256.convert(response.bodyBytes).toString(), file.sha256);
        }
      },
    );

    test('corrupt serves wrong bytes of the right length', () async {
      final file = demoModelManifest.require('demo_small.bin');
      final response = await get('/corrupt/${file.name}');
      expect(response.statusCode, 200);
      expect(response.bodyBytes, hasLength(file.sizeBytes));
      expect(sha256.convert(response.bodyBytes).toString(), isNot(file.sha256));
    });

    test('missing and unknown files are 404', () async {
      expect((await get('/missing/demo_small.bin')).statusCode, 404);
      expect((await get('/primary/nope.bin')).statusCode, 404);
      expect((await get('/elsewhere/demo_small.bin')).statusCode, 404);
    });

    test('flaky answers 503 twice per file, then serves it', () async {
      final statuses = [
        for (var i = 0; i < 3; i++)
          (await get('/flaky/demo_small.bin')).statusCode,
      ];
      expect(statuses, [503, 503, 200]);
    });

    test('nocors serves the bytes without the CORS header', () async {
      final response = await get('/nocors/demo_small.bin');
      expect(response.statusCode, 200);
      expect(
        response.headers.containsKey('access-control-allow-origin'),
        isFalse,
      );
    });

    test('requests counts file requests per path until reset', () async {
      await get('/primary/demo_small.bin');
      await get('/primary/demo_small.bin');
      await get('/missing/demo_base.bin');
      expect((await get('/health')).body, 'ok');
      expect(jsonDecode((await get('/requests')).body), {
        '/primary/demo_small.bin': 2,
        '/missing/demo_base.bin': 1,
      });
      await get('/reset');
      expect(jsonDecode((await get('/requests')).body), isEmpty);
    });

    test('a Range request gets the rest of the file', () async {
      final file = demoModelManifest.require('demo_large.bin');
      final whole = (await get('/primary/${file.name}')).bodyBytes;
      final response = await http.get(
        Uri.parse('$origin/primary/${file.name}'),
        headers: {'Range': 'bytes=1000-'},
      );
      expect(response.statusCode, 206);
      expect(
        response.headers['content-range'],
        'bytes 1000-${file.sizeBytes - 1}/${file.sizeBytes}',
      );
      expect(response.bodyBytes, whole.sublist(1000));
      expect(
        (await http.get(
          Uri.parse('$origin/primary/${file.name}'),
          headers: {'Range': 'bytes=${file.sizeBytes}-'},
        )).statusCode,
        416,
      );
    });

    test('cutonce cuts the first request halfway, then serves', () async {
      const name = 'synthetic_100000.bin';
      final client = HttpClient();
      addTearDown(client.close);
      Future<(int, int, bool)> fetch() async {
        final request = await client.getUrl(Uri.parse('$origin/cutonce/$name'));
        final response = await request.close();
        var received = 0;
        var cut = false;
        try {
          await for (final chunk in response) {
            received += chunk.length;
          }
        } on HttpException {
          cut = true;
        }
        return (response.contentLength, received, cut);
      }

      expect(await fetch(), (100000, 50000, true));
      expect(await fetch(), (100000, 100000, false));
      expect(jsonDecode((await get('/sent')).body), {'/cutonce/$name': 150000});
      expect(
        (await get('/primary/$name')).bodyBytes,
        syntheticModelBytes(100000),
      );
    });

    test('cutnow cuts after a quarter, a wait and a second quarter', () async {
      const name = 'synthetic_100000.bin';
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(Uri.parse('$origin/cutnow/$name'));
      final response = await request.close();
      // The bytes received after each chunk.
      final received = <int>[0];
      await expectLater(() async {
        await for (final chunk in response) {
          received.add(received.last + chunk.length);
        }
      }(), throwsA(isA<HttpException>()));
      expect(received.last, 50000);
      // The first quarter arrived on its own, cutDelay before the second.
      expect(received, contains(25000));
      final rest = await http.get(
        Uri.parse('$origin/cutnow/$name'),
        headers: {'Range': 'bytes=50000-'},
      );
      expect(rest.statusCode, 206);
      expect(rest.bodyBytes, syntheticModelBytes(100000).sublist(50000));
      expect(jsonDecode((await get('/sent')).body), {'/cutnow/$name': 100000});
    });

    test('noexpose cuts once and exposes no header to a page', () async {
      const name = 'synthetic_100000.bin';
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(Uri.parse('$origin/noexpose/$name'));
      final response = await request.close();
      expect(response.headers.value('access-control-allow-origin'), '*');
      expect(response.headers.value('access-control-expose-headers'), isNull);
      await expectLater(response.drain<void>(), throwsA(isA<HttpException>()));
      final rest = await http.get(
        Uri.parse('$origin/noexpose/$name'),
        headers: {'Range': 'bytes=50000-'},
      );
      expect(rest.statusCode, 206);
      expect(rest.headers['content-range'], 'bytes 50000-99999/100000');
      expect(
        rest.headers.containsKey('access-control-expose-headers'),
        isFalse,
      );
      expect(rest.bodyBytes, hasLength(50000));
      // The other hosts expose the two headers the web fetcher reads.
      expect(
        (await get('/primary/$name')).headers['access-control-expose-headers'],
        'Content-Length, Content-Range',
      );
    });

    /// The status and `Location` of [path], without following a redirect.
    Future<(int, String?)> redirectOf(
      String path, {
      String? host,
      String? range,
    }) async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(Uri.parse('$origin$path'));
        request.followRedirects = false;
        if (host != null) request.headers.host = host;
        if (range != null) request.headers.set('Range', range);
        final response = await request.close();
        await response.drain<void>();
        return (response.statusCode, response.headers.value('location'));
      } finally {
        client.close();
      }
    }

    test('redirect answers 302 to the same file on the same origin', () async {
      const name = 'demo_small.bin';
      expect(await redirectOf('/redirect/$name'), (302, '/primary/$name'));
      expect(await redirectOf('/redirect/cutonce/$name', range: 'bytes=5-'), (
        302,
        '/cutonce/$name',
      ));
      expect(jsonDecode((await get('/requests')).body), {
        '/redirect/$name': 1,
        '/redirect/cutonce/$name': 1,
      });
      expect(jsonDecode((await get('/ranges')).body), {
        '/redirect/$name': ['-'],
        '/redirect/cutonce/$name': ['bytes=5-'],
      });
      // A client that follows it gets the file, with the CORS header on
      // both answers.
      final file = demoModelManifest.require(name);
      final response = await get('/redirect/$name');
      expect(response.statusCode, 200);
      expect(sha256.convert(response.bodyBytes).toString(), file.sha256);
      expect((await get('/redirect')).statusCode, 404);
      expect((await get('/redirect/a/b/$name')).statusCode, 404);
    });

    test('redirectcross names the other loopback host name', () async {
      const name = 'demo_small.bin';
      final port = server.port;
      expect(await redirectOf('/redirectcross/$name'), (
        302,
        'http://localhost:$port/primary/$name',
      ));
      expect(await redirectOf('/redirectcross/cutonce/$name'), (
        302,
        'http://localhost:$port/cutonce/$name',
      ));
      expect(await redirectOf('/redirectcross/$name', host: 'localhost'), (
        302,
        'http://127.0.0.1:$port/primary/$name',
      ));
    });

    test('preflight requests are counted under OPTIONS <path>', () async {
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.openUrl(
        'OPTIONS',
        Uri.parse('$origin/primary/demo_small.bin'),
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 204);
      expect(response.headers.value('access-control-allow-headers'), 'Range');
      await get('/primary/demo_small.bin');
      expect(jsonDecode((await get('/requests')).body), {
        'OPTIONS /primary/demo_small.bin': 1,
        '/primary/demo_small.bin': 1,
      });
      // A preflight is not a file request.
      expect(jsonDecode((await get('/ranges')).body), {
        '/primary/demo_small.bin': ['-'],
      });
    });

    test('a file has a strong ETag, and If-Range must name it', () async {
      final file = demoModelManifest.require('demo_large.bin');
      final uri = Uri.parse('$origin/primary/${file.name}');
      final etag = demoModelEtag(file.name, file.sizeBytes);
      expect(etag, startsWith('"'));
      final whole = await http.get(uri);
      expect(whole.headers['etag'], etag);

      final rest = await http.get(
        uri,
        headers: {'Range': 'bytes=1000-', 'If-Range': etag},
      );
      expect(rest.statusCode, 206);
      expect(rest.headers['etag'], etag);
      expect(rest.bodyBytes, whole.bodyBytes.sublist(1000));

      // Another version of the file: the whole file, not the rest of it.
      final changed = await http.get(
        uri,
        headers: {'Range': 'bytes=1000-', 'If-Range': '"another"'},
      );
      expect(changed.statusCode, 200);
      expect(changed.headers.containsKey('content-range'), isFalse);
      expect(changed.bodyBytes, whole.bodyBytes);

      expect(
        (await get('/corrupt/${file.name}')).headers['etag'],
        demoModelEtag(file.name, file.sizeBytes, corrupt: true),
      );
      expect(jsonDecode((await get('/ifranges')).body), {
        '/primary/${file.name}': ['-', etag, '"another"'],
        '/corrupt/${file.name}': ['-'],
      });
      await get('/reset');
      expect(jsonDecode((await get('/ifranges')).body), isEmpty);
    });

    /// Waits until the server's [counter] (`/requests` or `/sent`) has
    /// [value] for [path]: the server has got that far.
    Future<void> serverHas(String counter, String path, int value) async {
      while ((jsonDecode((await get(counter)).body) as Map)[path] != value) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('slowheaders sends nothing until it is released', () async {
      const path = '/slowheaders/demo_small.bin';
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(Uri.parse('$origin$path'));
      var answered = false;
      final pending = request.close().then((response) {
        answered = true;
        return response;
      });
      // The server has counted the request, and holds it.
      await serverHas('/requests', path, 1);
      expect(answered, isFalse);
      expect((await get('/release')).body, 'ok');
      final response = await pending;
      expect(response.statusCode, 200);
      final bytes = await response.fold<List<int>>(
        [],
        (all, chunk) => all..addAll(chunk),
      );
      expect(
        sha256.convert(bytes).toString(),
        demoModelManifest.require('demo_small.bin').sha256,
      );
    });

    test('reset releases a held request', () async {
      const path = '/slowheaders/demo_small.bin';
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(Uri.parse('$origin$path'));
      final pending = request.close();
      await serverHas('/requests', path, 1);
      await get('/reset');
      final response = await pending;
      expect(response.statusCode, 200);
      await response.drain<void>();
    });

    test('stall sends a quarter once, then nothing until released', () async {
      const name = 'synthetic_100000.bin';
      const path = '/stall/$name';
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<HttpClientResponse> open([int start = 0]) async {
        final request = await client.getUrl(Uri.parse('$origin$path'));
        if (start > 0) request.headers.set('Range', 'bytes=$start-');
        return request.close();
      }

      // The bytes a response delivers, and how it ends.
      ({List<int> received, Completer<Object?> ended}) follow(
        HttpClientResponse response,
      ) {
        final received = <int>[0];
        final ended = Completer<Object?>();
        response.listen(
          (chunk) => received[0] += chunk.length,
          onError: (Object error) {
            if (!ended.isCompleted) ended.complete(error);
          },
          onDone: () {
            if (!ended.isCompleted) ended.complete(null);
          },
        );
        return (received: received, ended: ended);
      }

      final first = await open();
      expect(first.statusCode, 200);
      expect(first.contentLength, 100000);
      final one = follow(first);
      await serverHas('/sent', path, 25000);
      while (one.received[0] < 25000) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(one.ended.isCompleted, isFalse);

      // A request for the rest gets its headers and no byte.
      final second = await open(25000);
      expect(second.statusCode, 206);
      expect(second.headers.value('content-range'), 'bytes 25000-99999/100000');
      final two = follow(second);
      await serverHas('/requests', path, 2);
      expect(two.ended.isCompleted, isFalse);

      // Released, both connections are closed before the announced length.
      expect((await get('/release')).body, 'ok');
      expect(await one.ended.future, isA<HttpException>());
      expect(await two.ended.future, isA<HttpException>());
      expect(one.received[0], 25000);
      expect(two.received[0], 0);
      expect(jsonDecode((await get('/sent')).body), {path: 25000});
      expect(jsonDecode((await get('/ranges')).body), {
        path: ['-', 'bytes=25000-'],
      });
    });

    test('cutalways sends no body', () async {
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('$origin/cutalways/demo_small.bin'),
      );
      final response = await request.close();
      await expectLater(response.drain<void>(), throwsA(isA<HttpException>()));
      expect(jsonDecode((await get('/ranges')).body), {
        '/cutalways/demo_small.bin': ['-'],
      });
    });

    test('a real model file is served from disk', () async {
      final dir = await Directory.systemTemp.createTemp('demo_real');
      addTearDown(() => dir.delete(recursive: true));
      final real = File('${dir.path}/real.tflite')
        ..writeAsBytesSync(List.generate(3000000, (i) => i * 13 & 0xff));
      final withReal = await DemoModelServer.start(port: 0, realModel: real);
      addTearDown(withReal.close);
      final response = await http.get(
        Uri.parse('http://127.0.0.1:${withReal.port}/primary/real.tflite'),
      );
      expect(response.bodyBytes, real.readAsBytesSync());
    });

    test('shutdown stops the server', () async {
      expect((await get('/shutdown')).body, 'ok');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await expectLater(get('/health'), throwsA(isA<http.ClientException>()));
    });
  });
}
