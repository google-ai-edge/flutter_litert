import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'model_http.dart';

/// The built-in fetcher on the web: the browser's `fetch`.
ModelFetcher createPlatformFetcher(Duration timeout, Duration headerTimeout) =>
    _WebFetcher(timeout, headerTimeout);

/// A GET with the browser's `fetch`. The body is read chunk by chunk with a
/// stream reader, so progress updates while it arrives. An AbortController
/// ends the request when the response headers have not come [headerTimeout]
/// after it started (the browser does not say when it has connected, so
/// connecting is part of that wait), when the body is silent for longer
/// than [timeout] while its reader waits for data (time during which the
/// reader has the body paused does not count), or when the body
/// subscription is cancelled.
/// The browser follows redirects. [getFrom] sends a `Range` header; the
/// browser allows it on a cross-origin request without a preflight (it is a
/// CORS-safelisted header for a single `bytes=<start>-` range).
///
/// A request the browser refuses (offline, DNS, TLS, a host without CORS
/// headers) fails with a [ModelNetworkException]: the browser does not say
/// which, by design.
class _WebFetcher extends ModelFetcher implements ModelRangeFetcher {
  const _WebFetcher(this.timeout, this.headerTimeout);

  final Duration timeout;
  final Duration headerTimeout;

  @override
  Future<ModelFetchResponse> get(Uri uri) => getFrom(uri, 0);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
    final abort = web.AbortController();
    var timedOut = false;
    Timer? timer;
    void arm([Duration? wait]) {
      timer?.cancel();
      timer = Timer(wait ?? timeout, () {
        timedOut = true;
        abort.abort();
      });
    }

    arm(headerTimeout);
    final web.Response response;
    try {
      final init = start > 0
          ? web.RequestInit(
              signal: abort.signal,
              headers: {'Range': 'bytes=$start-'}.jsify()! as web.HeadersInit,
            )
          : web.RequestInit(signal: abort.signal);
      response = await web.window.fetch(uri.toString().toJS, init).toDart;
    } catch (e) {
      timer?.cancel();
      if (timedOut) {
        throw TimeoutException('$uri: no response', headerTimeout);
      }
      throw ModelNetworkException('fetch failed: $e', uri);
    }
    timer?.cancel();
    final length = int.tryParse(response.headers.get('content-length') ?? '');
    final body = response.body;

    late final StreamController<List<int>> controller;
    var cancelled = false;
    // Whether the pump waits for the network (a read is pending).
    var reading = false;
    Completer<void>? resumed;

    Future<void> pump(web.ReadableStreamDefaultReader reader) async {
      try {
        while (true) {
          // The clock measures the silence of the network only: it runs
          // while a read is pending and the reader of the body wants data,
          // not while that reader has the body paused.
          reading = true;
          if (!controller.isPaused) arm();
          final result = await reader.read().toDart;
          reading = false;
          timer?.cancel();
          if (cancelled) return;
          if (result.done) break;
          final value = result.value;
          if (value != null) {
            final Uint8List chunk = (value as JSUint8Array).toDart;
            controller.add(chunk);
          }
          if (controller.isPaused) {
            await (resumed = Completer<void>()).future;
            if (cancelled) return;
          }
        }
        timer?.cancel();
        await controller.close();
      } catch (e) {
        timer?.cancel();
        if (cancelled) return;
        controller.addError(
          timedOut
              ? TimeoutException('$uri: the body stalled', timeout)
              : ModelNetworkException('fetch body failed: $e', uri),
        );
        await controller.close();
      }
    }

    controller = StreamController<List<int>>(
      onListen: () {
        if (body == null) {
          controller.close();
          return;
        }
        pump(web.ReadableStreamDefaultReader(body));
      },
      onPause: () => timer?.cancel(),
      onResume: () {
        if (reading && !cancelled) arm();
        final waiting = resumed;
        resumed = null;
        if (waiting != null && !waiting.isCompleted) waiting.complete();
      },
      onCancel: () {
        cancelled = true;
        timer?.cancel();
        abort.abort();
        final waiting = resumed;
        if (waiting != null && !waiting.isCompleted) waiting.complete();
      },
    );
    return ModelFetchResponse(
      statusCode: response.status,
      contentLength: length,
      rangeStart: response.status == 206
          ? parseContentRangeStart(response.headers.get('content-range'))
          : null,
      body: controller.stream,
    );
  }
}
