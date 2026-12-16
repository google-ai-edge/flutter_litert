import 'dart:async';
import 'dart:io';

import 'model_http.dart';

/// The built-in fetcher with `dart:io` (native platforms and the command
/// line).
ModelFetcher createPlatformFetcher(Duration timeout, Duration headerTimeout) =>
    _IoFetcher(timeout, headerTimeout);

/// A GET with `dart:io`'s [HttpClient]: one client per request, closed when
/// the body ends or is cancelled. The default proxy settings and User-Agent
/// are kept. Redirects are followed, up to 10; more, or a redirect loop,
/// is a [ModelRedirectException]. [getFrom] sends a `Range` header, which
/// redirects keep, and [getFromIfRange] also `If-Range`.
///
/// A wait that runs out is a [TimeoutException]: thrown before the
/// response headers, and the last event of the body after them (the
/// request is then ended).
class _IoFetcher extends ModelFetcher implements ModelValidatingFetcher {
  const _IoFetcher(this.timeout, this.headerTimeout);

  /// The longest wait for a connection (name lookup, TCP and TLS), and
  /// the longest silence between two chunks of the body.
  final Duration timeout;

  /// The longest wait for the response headers, counted from the start of
  /// the request, so with connecting and every redirect.
  final Duration headerTimeout;

  static const int _maxRedirects = 10;

  @override
  Future<ModelFetchResponse> get(Uri uri) => getFromIfRange(uri, 0, null);

  @override
  Future<ModelFetchResponse> getFrom(Uri uri, int start) =>
      getFromIfRange(uri, start, null);

  @override
  Future<ModelFetchResponse> getFromIfRange(
    Uri uri,
    int start,
    String? ifRange,
  ) async {
    // A connection may take [timeout], but never longer than the whole
    // wait for the headers.
    final connect = timeout < headerTimeout ? timeout : headerTimeout;
    final client = HttpClient()..connectionTimeout = connect;
    final clock = Stopwatch()..start();
    final HttpClientResponse response;
    try {
      // The client's own limit does not cover the name lookup.
      final request = await client.getUrl(uri).timeout(connect);
      request
        ..followRedirects = true
        ..maxRedirects = _maxRedirects;
      if (start > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-');
        if (ifRange != null) request.headers.set('If-Range', ifRange);
      }
      final left = headerTimeout - clock.elapsed;
      response = await request.close().timeout(
        left > Duration.zero ? left : Duration.zero,
      );
    } on SocketException catch (e) {
      client.close(force: true);
      // The connection timeout is a timeout, as when the server is silent.
      if (clock.elapsed >= connect) {
        throw TimeoutException('$uri: ${e.message}', connect);
      }
      rethrow;
    } on RedirectException catch (e) {
      client.close(force: true);
      throw ModelRedirectException(e.message, uri);
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
    final length = response.contentLength;
    final headers = response.headers;
    return ModelValidatedResponse(
      statusCode: response.statusCode,
      contentLength: length < 0 ? null : length,
      rangeStart: response.statusCode == 206
          ? parseContentRangeStart(
              headers.value(HttpHeaders.contentRangeHeader),
            )
          : null,
      validator: ifRangeValidator(
        headers.value(HttpHeaders.etagHeader),
        headers.value(HttpHeaders.lastModifiedHeader),
      ),
      // A body that stays silent for [timeout] ends with a timeout; ending
      // it cancels the response and closes the client. The clock stops
      // while the reader has the body paused.
      body: _body(response, client).timeout(
        timeout,
        onTimeout: (sink) {
          sink
            ..addError(TimeoutException('$uri: the body stalled', timeout))
            ..close();
        },
      ),
    );
  }

  static Stream<List<int>> _body(
    HttpClientResponse response,
    HttpClient client,
  ) {
    StreamSubscription<List<int>>? subscription;
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        subscription = response.listen(
          controller.add,
          onError: controller.addError,
          onDone: () {
            client.close();
            controller.close();
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        client.close(force: true);
        return subscription?.cancel();
      },
    );
    return controller.stream;
  }
}
