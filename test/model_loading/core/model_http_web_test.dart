@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

/// The built-in web fetcher (`ModelFetcher.platform()` in a browser) on its
/// own. It reads `blob:` URLs made in the page, so nothing here needs a
/// server or the network.
void main() {
  const size = 8 << 20;
  late Uint8List bytes;
  late Uri uri;

  setUpAll(() {
    bytes = Uint8List(size);
    for (var i = 0; i < size; i++) {
      bytes[i] = (i * 7 + (i >> 13)) & 0xff;
    }
    final blob = web.Blob([bytes.toJS].toJS);
    uri = Uri.parse(web.URL.createObjectURL(blob));
  });

  tearDownAll(() => web.URL.revokeObjectURL(uri.toString()));

  /// Reads [response] to the end and returns its chunks.
  Future<List<List<int>>> chunksOf(ModelFetchResponse response) =>
      response.body.toList();

  Uint8List joined(List<List<int>> chunks) {
    final all = BytesBuilder(copy: false);
    chunks.forEach(all.add);
    return all.takeBytes();
  }

  test('get reads the whole body, chunk by chunk', () async {
    final response = await ModelFetcher.platform().get(uri);
    expect(response.statusCode, 200);
    expect(response.contentLength, size);
    expect(response.rangeStart, isNull);
    final chunks = await chunksOf(response);
    // The tests below need a body that comes in several chunks.
    expect(chunks.length, greaterThan(1));
    expect(joined(chunks), bytes);
  });

  test('getFrom sends a Range header and reads the 206', () async {
    const start = size - 100000;
    final fetcher = ModelFetcher.platform() as ModelRangeFetcher;
    final response = await fetcher.getFrom(uri, start);
    expect(response.statusCode, 206);
    expect(response.rangeStart, start);
    expect(response.contentLength, size - start);
    expect(
      joined(await chunksOf(response)),
      Uint8List.sublistView(bytes, start),
    );
  });

  test('a paused reader is not taken for a silent network', () async {
    const timeout = Duration(milliseconds: 300);
    final response = await ModelFetcher.platform(timeout: timeout).get(uri);
    var received = 0;
    var paused = false;
    final errors = <Object>[];
    final done = Completer<void>();
    late final StreamSubscription<List<int>> subscription;
    subscription = response.body.listen(
      (chunk) {
        received += chunk.length;
        if (paused) return;
        // The reader stops for three times the timeout while most of the
        // body is still to come. The host is not silent: nobody is asking.
        paused = true;
        subscription.pause(Future<void>.delayed(timeout * 3));
      },
      onError: errors.add,
      onDone: done.complete,
    );
    await done.future;
    expect(paused, isTrue);
    expect(errors, isEmpty);
    expect(received, size);
  });

  test('cancelling the body ends the request quietly', () async {
    final response = await ModelFetcher.platform().get(uri);
    final first = Completer<void>();
    final errors = <Object>[];
    var chunks = 0;
    final subscription = response.body.listen((chunk) {
      chunks++;
      if (!first.isCompleted) first.complete();
    }, onError: errors.add);
    await first.future;
    await subscription.cancel();
    final seen = chunks;
    await pumpEventQueue();
    expect(chunks, seen);
    expect(errors, isEmpty);
  });

  test('a URL that cannot be fetched is a ModelNetworkException', () async {
    final gone = web.URL.createObjectURL(web.Blob([bytes.toJS].toJS));
    web.URL.revokeObjectURL(gone);
    await expectLater(
      ModelFetcher.platform().get(Uri.parse(gone)),
      throwsA(isA<ModelNetworkException>()),
    );
  });
}
