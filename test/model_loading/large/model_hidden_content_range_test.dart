import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_litert/src/model_loading/model_fetch.dart';
import 'package:flutter_test/flutter_test.dart';

/// A cut download continued from a host that hides `Content-Range`.
///
/// A browser shows a cross-origin page the `Content-Range` header only when
/// the host lists it in `Access-Control-Expose-Headers`. The web fetcher
/// then reports a 206 with no range start, and the download takes it as the
/// rest of the file when its length is exactly what is missing.
void main() {
  const size = 40000;
  const half = size ~/ 2;
  final bytes = Uint8List.fromList(
    List.generate(size, (i) => (i * 7 + (i >> 8)) & 0xff),
  );
  final file = ModelFile(
    name: 'hidden.bin',
    sizeBytes: size,
    sha256: sha256Hex(bytes),
    description: 'A test file.',
    package: 'pkg_hidden',
    version: 'models-test',
    nativeHosts: const [],
    webHosts: const [],
  );
  final source = ModelSource('Host', Uri.parse('https://host.example/f.bin'));

  ModelDownloader downloader(ModelFetcher fetcher, {int attemptsPerHost = 1}) =>
      ModelDownloader(
        fetcher: fetcher,
        attemptsPerHost: attemptsPerHost,
        retryDelay: const Duration(milliseconds: 1),
      );

  test('a 206 without a range start of the missing length continues', () async {
    final fetcher = _HidingFetcher(
      bytes,
      cutAt: half,
      resumed: (start) => ModelFetchResponse(
        statusCode: 206,
        contentLength: size - start,
        body: Stream.value(Uint8List.sublistView(bytes, start)),
      ),
    );
    final resumes = <int>[];
    final sink = MemoryModelSink();
    await downloader(
      fetcher,
    ).fetchInto(file, [source], sink, onResume: resumes.add);
    expect(sink.takeBytes(), bytes);
    // The rest only, and the continued try used up no attempt.
    expect(fetcher.starts, [0, half]);
    expect(resumes, [half]);
  });

  test('a 206 without a range start or a length starts again', () async {
    // Nothing says where the body starts (a chunked answer): it cannot be
    // trusted to be the rest of the file.
    final fetcher = _HidingFetcher(
      bytes,
      cutAt: half,
      resumed: (start) => ModelFetchResponse(
        statusCode: 206,
        body: Stream.value(Uint8List.sublistView(bytes, start)),
      ),
    );
    final resumes = <int>[];
    final sink = MemoryModelSink();
    await downloader(
      fetcher,
      attemptsPerHost: 2,
    ).fetchInto(file, [source], sink, onResume: resumes.add);
    expect(sink.takeBytes(), bytes);
    expect(fetcher.starts, [0, half, 0]);
    expect(resumes, isEmpty);
  });

  test('a 206 without a range start of another length starts again', () async {
    // The whole file under a 206: appended to the held half it would give a
    // file that is too long.
    final fetcher = _HidingFetcher(
      bytes,
      cutAt: half,
      resumed: (start) => ModelFetchResponse(
        statusCode: 206,
        contentLength: size,
        body: Stream.value(bytes),
      ),
    );
    final sink = MemoryModelSink();
    await downloader(
      fetcher,
      attemptsPerHost: 2,
    ).fetchInto(file, [source], sink);
    expect(sink.takeBytes(), bytes);
    expect(fetcher.starts, [0, half, 0]);
  });

  test('with one attempt, the refused 206 is the reported failure', () async {
    final fetcher = _HidingFetcher(
      bytes,
      cutAt: half,
      resumed: (start) => ModelFetchResponse(
        statusCode: 206,
        body: Stream.value(Uint8List.sublistView(bytes, start)),
      ),
    );
    final sink = MemoryModelSink();
    Object? error;
    try {
      await downloader(fetcher).fetchInto(file, [source], sink);
    } on ModelFetchFailure catch (e) {
      error = e;
    }
    final failure = error! as ModelFetchFailure;
    expect(failure.attempts, hasLength(2));
    expect(isConnectionCut(failure.attempts.first), isTrue);
    expect(failure.attempts.last.reason, ModelErrorReason.httpError);
    expect(failure.attempts.last.statusCode, 206);
    expect(
      failure.attempts.last.detail,
      contains('HTTP 206 to a request for bytes $half-'),
    );
    // The half that could not be continued is dropped.
    expect(sink.length, 0);
    expect(fetcher.starts, [0, half]);
  });
}

/// A range fetcher as the web fetcher is for a host that hides
/// `Content-Range`: the first answer is the whole file cut after [cutAt]
/// bytes, and [resumed] answers a request from an offset. A later request
/// from zero gets the whole file.
class _HidingFetcher extends ModelFetcher implements ModelRangeFetcher {
  _HidingFetcher(this.bytes, {required this.cutAt, required this.resumed});

  final Uint8List bytes;
  final int cutAt;
  final ModelFetchResponse Function(int start) resumed;

  /// The offset of every request.
  final List<int> starts = [];

  @override
  Future<ModelFetchResponse> get(Uri uri) => getFrom(uri, 0);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
    starts.add(start);
    if (start > 0) return resumed(start);
    if (starts.length > 1) {
      return ModelFetchResponse(
        statusCode: 200,
        contentLength: bytes.length,
        body: Stream.value(bytes),
      );
    }
    return ModelFetchResponse(
      statusCode: 200,
      contentLength: bytes.length,
      body: () async* {
        yield Uint8List.sublistView(bytes, 0, cutAt);
        throw const _Cut();
      }(),
    );
  }
}

class _Cut implements Exception {
  const _Cut();

  @override
  String toString() => 'the connection broke';
}
