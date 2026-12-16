import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_litert/src/model_loading/model_fetch.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_manifest.dart';

/// The downloader's accounting: which failures use up an attempt, how long
/// it waits, what it asks a host for next and how it names what went wrong.
/// Pure Dart with a scripted fetcher; runs on the VM and in Chrome.
void main() {
  final file = testManifest.require('a.tflite');
  final bytes = testFiles['a.tflite']!;
  final a = ModelSource('A', Uri.parse('https://a.example/a.tflite'));
  final b = ModelSource('B', Uri.parse('https://b.example/a.tflite'));
  const hour = Duration(hours: 1);

  ModelDownloader downloader(
    ModelFetcher fetcher, {
    int attemptsPerHost = 3,
    Duration? headerTimeout,
    Duration timeout = const Duration(seconds: 30),
  }) => ModelDownloader(
    fetcher: fetcher,
    attemptsPerHost: attemptsPerHost,
    retryDelay: hour,
    headerTimeout: headerTimeout ?? const Duration(seconds: 30),
    timeout: timeout,
  );

  /// Runs [fetch], which must fail, and returns the failure with the retry
  /// waits it asked for.
  Future<(ModelFetchFailure, List<Duration>)> failureOf(
    Future<void> Function() fetch,
  ) async {
    late ModelFetchFailure failure;
    final waits = await retryWaitsOf(() async {
      try {
        await fetch();
        fail('expected a ModelFetchFailure');
      } on ModelFetchFailure catch (e) {
        failure = e;
      }
    });
    return (failure, waits);
  }

  /// A sink that already holds the first [length] bytes of the file, with
  /// the prefix a provider passes for bytes that came from [source].
  (MemoryModelSink, ModelHeldPrefix) heldFrom(ModelSource source, int length) {
    final prefix = bytes.sublist(0, length);
    return (
      MemoryModelSink()..add(prefix),
      ModelHeldPrefix(uri: source.uri, hash: ModelSha256()..add(prefix)),
    );
  }

  group('attempts of a host that sent no bytes', () {
    // Host A is cut after 1000 bytes and cannot be reached again; host B
    // then fails on every request.
    ScriptedFetcher cutThenDown(ModelFetchResponse Function(Uri uri) hostB) {
      var cut = false;
      return ScriptedFetcher((uri, start) {
        if (uri.host == 'b.example') return hostB(uri);
        if (cut) throw FakeNetworkException('Connection refused', uri);
        cut = true;
        return cutBody(bytes, 0, 1000);
      });
    }

    const afterTheCut = [
      'a.example 0',
      // The resume after the cut is free; the three attempts follow.
      'a.example 1000',
      'a.example 1000',
      'a.example 1000',
      'b.example 0',
      'b.example 0',
      'b.example 0',
    ];

    test('a later host that throws is asked attemptsPerHost times', () async {
      final fetcher = cutThenDown(
        (uri) => throw FakeNetworkException('Connection refused', uri),
      );
      final sink = MemoryModelSink();
      final (failure, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], sink),
      );
      expect(fetcher.requests, afterTheCut);
      // One flat wait before the free resume, then 1 and 2 units per host.
      expect(waits, [hour, hour, hour * 2, hour, hour * 2]);
      expect(failure.attempts, hasLength(7));
      // Host A's bytes stay for a later try.
      expect(sink.length, 1000);
    });

    test('a later host that answers 503 is asked as often', () async {
      final fetcher = cutThenDown((uri) => statusResponse(503));
      final sink = MemoryModelSink();
      final (failure, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], sink),
      );
      expect(fetcher.requests, afterTheCut);
      expect(waits, [hour, hour, hour * 2, hour, hour * 2]);
      expect(failure.attempts.sublist(4).map((a) => a.statusCode), [
        503,
        503,
        503,
      ]);
      expect(sink.length, 1000);
    });

    test('after a restart: the host of the kept part, then another', () async {
      final fetcher = ScriptedFetcher(
        (uri, start) => uri.host == 'a.example'
            ? statusResponse(503)
            : throw FakeNetworkException('Connection refused', uri),
      );
      final (sink, held) = heldFrom(a, 1000);
      final (failure, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], sink, held: held),
      );
      expect(fetcher.requests, [
        'a.example 1000',
        'a.example 1000',
        'a.example 1000',
        'b.example 0',
        'b.example 0',
        'b.example 0',
      ]);
      expect(waits, [hour, hour * 2, hour, hour * 2]);
      expect(failure.attempts, hasLength(6));
      expect(sink.length, 1000);
    });

    test('after a restart: a part of the second host is tried first', () async {
      final fetcher = ScriptedFetcher(
        (uri, start) => uri.host == 'a.example'
            ? statusResponse(503)
            : throw FakeNetworkException('Connection refused', uri),
      );
      final (sink, held) = heldFrom(b, 1000);
      final (_, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], sink, held: held),
      );
      expect(fetcher.requests, [
        'b.example 1000',
        'b.example 1000',
        'b.example 1000',
        'a.example 0',
        'a.example 0',
        'a.example 0',
      ]);
      expect(waits, [hour, hour * 2, hour, hour * 2]);
      expect(sink.length, 1000);
    });

    test('a resume that received bytes is still free', () async {
      // One attempt per host. Host A is cut and then down; host B starts
      // the file again, is cut once, and finishes it with a resume.
      var cutA = false;
      var cutB = false;
      final fetcher = ScriptedFetcher((uri, start) {
        if (uri.host == 'a.example') {
          if (cutA) throw FakeNetworkException('Connection refused', uri);
          cutA = true;
          return cutBody(bytes, 0, 1000);
        }
        if (start > 0) return rangeResponse(bytes, start);
        expect(cutB, isFalse, reason: 'host B was asked from zero twice');
        cutB = true;
        return cutBody(bytes, 0, 500);
      });
      final sink = MemoryModelSink();
      final waits = await retryWaitsOf(
        () => downloader(
          fetcher,
          attemptsPerHost: 1,
        ).fetchInto(file, [a, b], sink),
      );
      expect(fetcher.requests, [
        'a.example 0',
        'a.example 1000',
        'b.example 0',
        'b.example 500',
      ]);
      expect(waits, [hour, hour]);
      expect(sink.takeBytes(), bytes);
    });
  });

  group('a host that refuses requests with a Range header', () {
    for (final status in [403, 400]) {
      test('$status after a cut: the whole file is asked for', () async {
        var plain = 0;
        final fetcher = ScriptedFetcher((uri, start) {
          if (start > 0) return statusResponse(status);
          return plain++ == 0
              ? cutBody(bytes, 0, 1000)
              : fakeResponse(bytes, 200);
        });
        final sink = MemoryModelSink();
        final resumed = <int>[];
        // One attempt: the refused request must not be it.
        final waits = await retryWaitsOf(
          () => downloader(
            fetcher,
            attemptsPerHost: 1,
          ).fetchInto(file, [a], sink, onResume: resumed.add),
        );
        expect(fetcher.requests, [
          'a.example 0',
          'a.example 1000',
          'a.example 0',
        ]);
        // The wait before the resume; none before the plain request.
        expect(waits, [hour]);
        expect(resumed, isEmpty);
        expect(sink.takeBytes(), bytes);
      });

      test('$status after a restart: the whole file is asked for', () async {
        final fetcher = ScriptedFetcher(
          (uri, start) =>
              start > 0 ? statusResponse(status) : fakeResponse(bytes, 200),
        );
        final (sink, held) = heldFrom(a, 1000);
        final started = <Uri>[];
        final waits = await retryWaitsOf(
          () => downloader(fetcher, attemptsPerHost: 1).fetchInto(
            file,
            [a],
            sink,
            held: held,
            onStart: (uri, validator) => started.add(uri),
          ),
        );
        expect(fetcher.requests, ['a.example 1000', 'a.example 0']);
        expect(waits, isEmpty);
        expect(started, [a.uri]);
        expect(sink.takeBytes(), bytes);
      });
    }

    test('it is never asked for a part again', () async {
      var plain = 0;
      final fetcher = ScriptedFetcher((uri, start) {
        if (start > 0) return statusResponse(403);
        return switch (plain++) {
          0 => cutBody(bytes, 0, 1000),
          1 => cutBody(bytes, 0, 2000),
          _ => fakeResponse(bytes, 200),
        };
      });
      final sink = MemoryModelSink();
      await retryWaitsOf(
        () =>
            downloader(fetcher, attemptsPerHost: 1).fetchInto(file, [a], sink),
      );
      expect(fetcher.requests, [
        'a.example 0',
        'a.example 1000',
        'a.example 0',
        // Cut again, further on: a free retry, from zero this time.
        'a.example 0',
      ]);
      expect(sink.takeBytes(), bytes);
    });

    test('a host that refuses the whole file too keeps the part', () async {
      final fetcher = ScriptedFetcher(
        (uri, start) => uri.host == 'a.example'
            ? statusResponse(403)
            : throw FakeNetworkException('Connection refused', uri),
      );
      final (sink, held) = heldFrom(a, 1000);
      final (failure, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], sink, held: held),
      );
      expect(fetcher.requests, [
        'a.example 1000',
        'a.example 0',
        'b.example 0',
        'b.example 0',
        'b.example 0',
      ]);
      expect(waits, [hour, hour * 2]);
      expect(failure.attempts.take(2).map((a) => a.statusCode), [403, 403]);
      expect(
        failure.attempts.first.detail,
        'HTTP 403 to a request for bytes 1000-; asking for the whole file '
        'instead.',
      );
      expect(failure.attempts[1].detail, 'HTTP 403.');
      expect(sink.length, 1000);
    });

    test('404, 429 and 503 to a resume keep their meaning', () async {
      for (final (status, asked) in [(404, 1), (429, 3), (503, 3)]) {
        final fetcher = ScriptedFetcher((uri, start) => statusResponse(status));
        final (sink, held) = heldFrom(a, 1000);
        final (failure, _) = await failureOf(
          () => downloader(fetcher).fetchInto(file, [a], sink, held: held),
        );
        expect(fetcher.requests, [
          for (var i = 0; i < asked; i++) 'a.example 1000',
        ], reason: 'HTTP $status');
        expect(failure.attempts, hasLength(asked));
        expect(sink.length, 1000);
      }
    });
  });

  group("an error from the caller's progress callback", () {
    // An exception used to be taken for a cut connection and retried.
    for (final Object bug in [
      const FormatException('thrown by the app'),
      StateError('thrown by the app'),
    ]) {
      test('a ${bug.runtimeType} ends the download, unchanged', () async {
        final body = TrackedBody(chunks: [bytes.sublist(0, 1000)]);
        final fetcher = ScriptedFetcher((uri, start) => body.response(200));
        final sink = MemoryModelSink();
        Object? thrown;
        final waits = await retryWaitsOf(() async {
          try {
            await downloader(
              fetcher,
            ).fetchInto(file, [a, b], sink, onBytes: (received) => throw bug);
          } catch (e) {
            thrown = e;
          }
        });
        expect(thrown, same(bug));
        // Not retried, no other host, and the request is ended.
        expect(fetcher.requests, ['a.example 0']);
        expect(waits, isEmpty);
        expect(body.cancelled, isTrue);
        // The bytes that arrived are kept.
        expect(sink.length, 1000);
      });
    }
  });

  group('a body that fails once every byte is here', () {
    // No announced length: the body ends when the host closes.
    ModelFetchResponse thenBreaks(List<int> all, {int from = 0}) =>
        ModelFetchResponse(
          statusCode: from > 0 ? 206 : 200,
          rangeStart: from > 0 ? from : null,
          body: Stream.fromFutures([
            Future.value(all.sublist(from)),
            Future.error(const FakeNetworkException('reset', null)),
          ]),
        );

    test('a break after the last byte: the SHA-256 decides, done', () async {
      final fetcher = ScriptedFetcher((uri, start) => thenBreaks(bytes));
      final sink = MemoryModelSink();
      final waits = await retryWaitsOf(
        () =>
            downloader(fetcher, attemptsPerHost: 1).fetchInto(file, [a], sink),
      );
      // Not asked for bytes past the end.
      expect(fetcher.requests, ['a.example 0']);
      expect(waits, isEmpty);
      expect(sink.takeBytes(), bytes);
    });

    test('a break after the last byte of a resume', () async {
      final fetcher = ScriptedFetcher(
        (uri, start) => start == 0
            ? cutBody(bytes, 0, 1000)
            : thenBreaks(bytes, from: start),
      );
      final sink = MemoryModelSink();
      await retryWaitsOf(
        () =>
            downloader(fetcher, attemptsPerHost: 1).fetchInto(file, [a], sink),
      );
      expect(fetcher.requests, ['a.example 0', 'a.example 1000']);
      expect(sink.takeBytes(), bytes);
    });

    test('a body that stays open after the last byte', () async {
      final body = TrackedBody(chunks: [bytes]);
      final fetcher = ScriptedFetcher((uri, start) => body.response(200));
      final sink = MemoryModelSink();
      await retryWaitsOf(
        () => downloader(
          fetcher,
          attemptsPerHost: 1,
          timeout: const Duration(milliseconds: 20),
        ).fetchInto(file, [a], sink),
      );
      expect(fetcher.requests, ['a.example 0']);
      expect(body.cancelled, isTrue);
      expect(sink.takeBytes(), bytes);
    });

    test('wrong bytes and a break: a checksum mismatch, from zero', () async {
      final wrong = Uint8List.fromList(bytes)..[100] ^= 0xff;
      final fetcher = ScriptedFetcher((uri, start) => thenBreaks(wrong));
      final sink = MemoryModelSink();
      final (failure, waits) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a], sink),
      );
      expect(fetcher.requests, ['a.example 0', 'a.example 0', 'a.example 0']);
      expect(waits, [hour, hour * 2]);
      expect(failure.reason, ModelErrorReason.checksumMismatch);
      expect(failure.attempts.map((a) => a.reason).toSet(), {
        ModelErrorReason.checksumMismatch,
      });
      expect(sink.length, 0);
    });
  });

  group('an answer nobody reads is ended', () {
    test('one that comes after the header timeout', () async {
      final answer = Completer<ModelFetchResponse>();
      final fetcher = ScriptedFetcher((uri, start) => answer.future);
      final (failure, _) = await failureOf(
        () => downloader(
          fetcher,
          attemptsPerHost: 1,
          headerTimeout: const Duration(milliseconds: 20),
        ).fetchInto(file, [a], MemoryModelSink()),
      );
      expect(failure.attempts.single.reason, ModelErrorReason.timeout);
      final body = TrackedBody();
      expect(body.listened, isFalse);
      answer.complete(body.response(200));
      await pumpEventQueue();
      expect(body.listened, isTrue);
      expect(body.cancelled, isTrue);
    });

    test('a late answer that fails, or whose body fails, is dropped', () async {
      // An error nobody handles would fail the test.
      final answers = <Completer<ModelFetchResponse>>[];
      final fetcher = ScriptedFetcher((uri, start) {
        answers.add(Completer<ModelFetchResponse>());
        return answers.last.future;
      });
      await failureOf(
        () => downloader(
          fetcher,
          attemptsPerHost: 1,
          headerTimeout: const Duration(milliseconds: 20),
        ).fetchInto(file, [a, b], MemoryModelSink()),
      );
      expect(answers, hasLength(2));
      answers[0].completeError(const FakeNetworkException('reset', null));
      final body = TrackedBody(failOnCancel: true);
      answers[1].complete(body.response(200));
      await pumpEventQueue();
      expect(body.cancelled, isTrue);
    });

    test('a 200 whose restart of the file fails', () async {
      final body = TrackedBody();
      final fetcher = ScriptedFetcher((uri, start) => body.response(200));
      final (_, held) = heldFrom(a, 1000);
      final sink = _ResetFailsSink(1000);
      await expectLater(
        downloader(fetcher).fetchInto(file, [a], sink, held: held),
        throwsA(isA<_DiskError>()),
      );
      await pumpEventQueue();
      expect(fetcher.requests, ['a.example 1000']);
      expect(body.listened, isTrue);
      expect(body.cancelled, isTrue);
    });

    test('a 200 whose onStart fails', () async {
      final body = TrackedBody();
      final fetcher = ScriptedFetcher((uri, start) => body.response(200));
      await expectLater(
        downloader(fetcher).fetchInto(
          file,
          [a],
          MemoryModelSink(),
          onStart: (uri, validator) => throw const _DiskError(),
        ),
        throwsA(isA<_DiskError>()),
      );
      await pumpEventQueue();
      expect(body.cancelled, isTrue);
    });
  });

  group('what a failed request is called', () {
    test('redirects that do not end: httpError, next host at once', () async {
      final fetcher = ScriptedFetcher(
        (uri, start) => uri.host == 'a.example'
            ? throw ModelRedirectException('Redirect loop detected', uri)
            : throw FakeNetworkException('Connection refused', uri),
      );
      final (failure, _) = await failureOf(
        () => downloader(fetcher).fetchInto(file, [a, b], MemoryModelSink()),
      );
      expect(fetcher.requests, [
        'a.example 0',
        'b.example 0',
        'b.example 0',
        'b.example 0',
      ]);
      expect(failure.attempts.first.reason, ModelErrorReason.httpError);
      expect(
        failure.attempts.first.detail,
        'The redirects did not lead to the file: Redirect loop detected '
        '(https://a.example/a.tflite)',
      );
      expect(failure.attempts.first.outcome, 'HTTP error');
      expect(failure.attempts[1].reason, ModelErrorReason.offline);
      expect(failure.reason, ModelErrorReason.httpError);
    });

    // What each request to a host gets, in order; the last entry repeats.
    // 'cut' sends 1000 bytes first when asked from zero, and nothing when
    // asked for the rest, so only the first cut is a free resume.
    ScriptedFetcher answering(Map<String, List<Object>> script) {
      final asked = <String, int>{};
      return ScriptedFetcher((uri, start) {
        final answers = script[uri.host]!;
        final index = asked.update(uri.host, (n) => n + 1, ifAbsent: () => 0);
        final answer =
            answers[index < answers.length ? index : answers.length - 1];
        if (answer == 'cut') {
          return cutBody(bytes, start, start == 0 ? 1000 : start);
        }
        if (answer == 'offline') {
          throw FakeNetworkException('Connection refused', uri);
        }
        return statusResponse(answer as int);
      });
    }

    Future<ModelFetchFailure> failed(Map<String, List<Object>> script) async {
      final (failure, _) = await failureOf(
        () => downloader(answering(script), attemptsPerHost: 2).fetchInto(
          file,
          [a, if (script.containsKey('b.example')) b],
          MemoryModelSink(),
        ),
      );
      return failure;
    }

    List<String> outcomes(ModelFetchFailure failure) => [
      for (final attempt in failure.attempts)
        '${attempt.host} ${isConnectionCut(attempt) ? 'cut' : attempt.outcome}',
    ];

    test('a host that only cuts: httpError', () async {
      final failure = await failed({
        'a.example': ['cut'],
      });
      expect(outcomes(failure), ['A cut', 'A cut', 'A cut']);
      expect(failure.attempts.first.reason, ModelErrorReason.httpError);
      expect(failure.reason, ModelErrorReason.httpError);
    });

    test('a cut, then no connection any more: offline', () async {
      final failure = await failed({
        'a.example': ['cut', 'offline'],
      });
      expect(outcomes(failure), ['A cut', 'A offline', 'A offline']);
      expect(failure.reason, ModelErrorReason.offline);
      // The attempt itself is still a cut.
      expect(overallReason(failure.attempts), ModelErrorReason.httpError);
    });

    test('a cut, then every host out of reach: offline', () async {
      final failure = await failed({
        'a.example': ['cut', 'offline'],
        'b.example': ['offline'],
      });
      expect(outcomes(failure), [
        'A cut',
        'A offline',
        'A offline',
        'B offline',
        'B offline',
      ]);
      expect(failure.reason, ModelErrorReason.offline);
    });

    test('out of reach, then a cut and out of reach again: offline', () async {
      final failure = await failed({
        'a.example': ['offline'],
        'b.example': ['cut', 'offline'],
      });
      expect(outcomes(failure), [
        'A offline',
        'A offline',
        'B cut',
        'B offline',
        'B offline',
      ]);
      expect(failure.reason, ModelErrorReason.offline);
    });

    test('never a connection: offline', () async {
      final failure = await failed({
        'a.example': ['offline'],
        'b.example': ['offline'],
      });
      expect(outcomes(failure), [
        'A offline',
        'A offline',
        'B offline',
        'B offline',
      ]);
      expect(failure.reason, ModelErrorReason.offline);
    });

    test(
      'a host that cuts to the end, then one out of reach: httpError',
      () async {
        final failure = await failed({
          'a.example': ['cut'],
          'b.example': ['offline'],
        });
        expect(outcomes(failure), [
          'A cut',
          'A cut',
          'A cut',
          'B offline',
          'B offline',
        ]);
        expect(failure.reason, ModelErrorReason.httpError);
      },
    );

    test('a cut on one host, a 404 on the next: httpError', () async {
      for (final hostA in [
        ['cut'],
        ['cut', 'offline'],
      ]) {
        final failure = await failed({
          'a.example': hostA,
          'b.example': [404],
        });
        expect(outcomes(failure).last, 'B 404');
        expect(outcomes(failure).first, 'A cut');
        expect(failure.reason, ModelErrorReason.httpError);
      }
    });
  });
}

/// What a sink or a record throws when storage fails.
class _DiskError implements Exception {
  const _DiskError();
}

/// A sink that holds [length] bytes and cannot be emptied.
class _ResetFailsSink implements ModelSink {
  _ResetFailsSink(this.length);

  @override
  int length;

  @override
  Future<void>? add(List<int> chunk) {
    length += chunk.length;
    return null;
  }

  @override
  Future<void> reset() async => throw const _DiskError();
}

/// The body of one answer, which sends [chunks] and then stays open, and
/// records whether it was listened to and cancelled. With [failOnCancel],
/// cancelling it fails.
class TrackedBody {
  TrackedBody({this.failOnCancel = false, this.chunks = const []});

  final bool failOnCancel;
  final List<List<int>> chunks;
  bool listened = false;
  bool cancelled = false;

  ModelFetchResponse response(int status) {
    final controller = StreamController<List<int>>(
      onListen: () => listened = true,
      onCancel: () {
        cancelled = true;
        if (failOnCancel) throw const FakeNetworkException('abort', null);
      },
    );
    chunks.forEach(controller.add);
    return ModelFetchResponse(statusCode: status, body: controller.stream);
  }
}

/// A [ModelRangeFetcher] whose every GET is answered by [handler], which
/// receives the URL and the offset asked for (0 for a plain GET).
class ScriptedFetcher extends ModelFetcher implements ModelRangeFetcher {
  ScriptedFetcher(this.handler);

  final FutureOr<ModelFetchResponse> Function(Uri uri, int start) handler;

  /// Every request, as `<host> <offset>`.
  final List<String> requests = [];

  @override
  Future<ModelFetchResponse> get(Uri uri) => getFrom(uri, 0);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
    requests.add('${uri.host} $start');
    return handler(uri, start);
  }
}

/// A response with [status] and an empty body.
ModelFetchResponse statusResponse(int status) => ModelFetchResponse(
  statusCode: status,
  contentLength: 0,
  body: const Stream.empty(),
);

/// A 206 with [bytes] from [start] to the end.
ModelFetchResponse rangeResponse(Uint8List bytes, int start) =>
    ModelFetchResponse(
      statusCode: 206,
      contentLength: bytes.length - start,
      rangeStart: start,
      body: Stream.value(bytes.sublist(start)),
    );

/// An answer that promises [bytes] from [start] to the end (200, or 206 when
/// [start] is above 0) and whose connection breaks at offset [end].
ModelFetchResponse cutBody(Uint8List bytes, int start, int end) =>
    ModelFetchResponse(
      statusCode: start > 0 ? 206 : 200,
      contentLength: bytes.length - start,
      rangeStart: start > 0 ? start : null,
      body: Stream.fromFutures([
        Future.value(bytes.sublist(start, end)),
        Future.error(const FakeNetworkException('reset', null)),
      ]),
    );

/// Runs [body] in a zone where every timer of an hour or more fires at
/// once, and returns the durations of those timers in order. The test
/// downloaders wait an hour (then two, then four) before a retry, and
/// nothing else in them waits that long, so these are the retry waits.
Future<List<Duration>> retryWaitsOf(Future<void> Function() body) async {
  final waits = <Duration>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        if (duration < const Duration(hours: 1)) {
          return parent.createTimer(zone, duration, callback);
        }
        waits.add(duration);
        return parent.createTimer(zone, Duration.zero, callback);
      },
    ),
  );
  return waits;
}
