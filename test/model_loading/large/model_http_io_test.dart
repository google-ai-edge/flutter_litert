@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fault_server.dart';
import 'large_test_support.dart';

/// The timeouts of the built-in native fetcher, used on its own:
/// `ModelFetcher.platform(timeout:, headerTimeout:)`.
void main() {
  const short = Duration(milliseconds: 50);
  const long = Duration(minutes: 1);
  final uri = Uri.parse('http://models.example/$bigName');

  /// The error of a GET through a [client] that never answers.
  Future<TimeoutException> timeoutOf(
    _SilentClient client, {
    required Duration timeout,
    required Duration headerTimeout,
  }) => HttpOverrides.runZoned(() async {
    final fetcher = ModelFetcher.platform(
      timeout: timeout,
      headerTimeout: headerTimeout,
    );
    final pending = fetcher.get(uri);
    final error = pending.then<Object?>((_) => null, onError: (Object e) => e);
    // Set before the first wait, so a wrong limit fails here, at once.
    expect(
      client.connectionTimeout,
      timeout < headerTimeout ? timeout : headerTimeout,
    );
    return await error as TimeoutException;
  }, createHttpClient: (_) => client);

  group('before the headers', () {
    test('timeout is the limit for a connection', () async {
      final client = _SilentClient();
      final error = await timeoutOf(
        client,
        timeout: short,
        headerTimeout: long,
      );
      expect(client.connectionTimeout, short);
      expect(error.duration, short);
      expect(client.closed, isTrue);
    });

    test('headerTimeout counts from the start, connecting included', () async {
      // A connection may not take longer than the whole wait.
      final client = _SilentClient();
      final error = await timeoutOf(
        client,
        timeout: long,
        headerTimeout: short,
      );
      expect(client.connectionTimeout, short);
      expect(error.duration, short);
      expect(client.closed, isTrue);
    });

    test('headerTimeout is the limit once connected', () async {
      final client = _SilentClient(connects: true);
      final error = await timeoutOf(
        client,
        timeout: long,
        headerTimeout: short,
      );
      expect(error.duration, lessThanOrEqualTo(short));
      expect(client.closed, isTrue);
    });
  });

  group('after the headers', () {
    late FaultServer server;

    setUpAll(() async {
      HttpOverrides.global = null;
      server = await FaultServer.start();
    });

    tearDownAll(() => server.close());

    test('a body silent for timeout ends with a TimeoutException', () async {
      const size = 1 << 20;
      final fetcher = ModelFetcher.platform(
        timeout: const Duration(milliseconds: 300),
        headerTimeout: const Duration(seconds: 20),
      );
      // A tenth of the file, then 1500 ms of silence, then the rest.
      final response = await fetcher.get(
        Uri.parse('${server.host('stallbody1500', size)}/$bigName'),
      );
      expect(response.statusCode, 200);
      var received = 0;
      final errors = <Object>[];
      final done = Completer<void>();
      response.body.listen(
        (chunk) => received += chunk.length,
        onError: errors.add,
        onDone: done.complete,
      );
      await done.future;
      expect(errors.single, isA<TimeoutException>());
      expect(
        (errors.single as TimeoutException).duration,
        const Duration(milliseconds: 300),
      );
      // The body ended at the silence, not with the rest of the file.
      expect(received, lessThanOrEqualTo(size ~/ 10));
    });

    test('a body that keeps coming is read to the end', () async {
      const size = 1 << 20;
      final fetcher = ModelFetcher.platform(
        timeout: const Duration(seconds: 20),
      );
      final response = await fetcher.get(
        Uri.parse('${server.host('ok', size)}/$bigName'),
      );
      var received = 0;
      await for (final chunk in response.body) {
        received += chunk.length;
      }
      expect(received, size);
    });
  });
}

/// An [HttpClient] whose connection never opens, or with [connects] one
/// whose request is never answered.
class _SilentClient implements HttpClient {
  _SilentClient({this.connects = false});

  final bool connects;
  bool closed = false;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) => connects
      ? Future.value(_SilentRequest())
      : Completer<HttpClientRequest>().future;

  @override
  void close({bool force = false}) => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentRequest implements HttpClientRequest {
  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() => Completer<HttpClientResponse>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
