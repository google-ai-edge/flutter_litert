/// The one HTTP GET the model loading core needs, as a hook.
///
/// [ModelFetcher.platform] is the built-in one: `dart:io`'s `HttpClient` on
/// Android, iOS, macOS, Linux, Windows and in the `download_models` command,
/// and the browser's `fetch` on the web. An app or a test passes its own
/// [ModelFetcher] to replace it.
library;

import 'model_http_stub.dart'
    if (dart.library.io) 'model_http_io.dart'
    if (dart.library.js_interop) 'model_http_web.dart'
    as platform;

/// The answer to one [ModelFetcher.get]: the status, the length when the
/// server sent one, and the body.
class ModelFetchResponse {
  /// Creates a response.
  const ModelFetchResponse({
    required this.statusCode,
    required this.body,
    this.contentLength,
    this.rangeStart,
  });

  /// The HTTP status code after redirects (200 when the file follows).
  final int statusCode;

  /// The body length the server announced, or null when it sent none.
  final int? contentLength;

  /// The body, chunk by chunk. It is listened to once; cancelling the
  /// subscription ends the request.
  final Stream<List<int>> body;

  /// For a 206 answer to [ModelRangeFetcher.getFrom], the offset of the
  /// first byte of [body] (from the `Content-Range` header); null for an
  /// answer that holds the whole file.
  final int? rangeStart;
}

/// Performs the HTTP GET of a model file.
///
/// Implement [get] to download through the app's own HTTP stack, proxy or
/// authentication, or to serve bytes in tests. [get] follows redirects
/// itself and returns the final response with any status; it throws an
/// [Exception] when there is no response at all (no network, DNS, TLS, a
/// refused connection). The caller retries, enforces its timeout and checks
/// the SHA-256. Two exceptions of [get] are not taken for a missing
/// connection: a `TimeoutException` is recorded as a timeout, and a
/// [ModelRedirectException], which a fetcher throws when the redirects of
/// a request do not lead to the file, as an HTTP error of that host.
abstract class ModelFetcher {
  /// Lets subclasses be constant.
  const ModelFetcher();

  /// The built-in fetcher of this platform.
  ///
  /// [headerTimeout] (default: [timeout]) is the longest wait for the
  /// response headers of a GET, counted from the start of the request, so
  /// connecting is part of it. [timeout] is the longest silence between
  /// two chunks of the body. On native platforms [timeout] is also the
  /// longest wait for a connection (name lookup, TCP and TLS), so a host
  /// that cannot be reached fails after the shorter of the two; a browser
  /// does not say when it has connected, so on the web only
  /// [headerTimeout] counts until the headers. A wait that runs out is a
  /// `TimeoutException`: thrown by [get] before the headers, and the last
  /// event of the body after them.
  ///
  /// It is a [ModelRangeFetcher], so a download that was cut resumes where
  /// it stopped.
  factory ModelFetcher.platform({
    Duration timeout = const Duration(seconds: 30),
    Duration? headerTimeout,
  }) => platform.createPlatformFetcher(timeout, headerTimeout ?? timeout);

  /// Starts a GET of [uri] and completes when the response headers arrive.
  ///
  /// A caller whose wait for the headers runs out asks again, and cancels
  /// the body of this response at once should it still arrive.
  Future<ModelFetchResponse> get(Uri uri);
}

/// A [ModelFetcher] that can also continue a file from a byte offset, with
/// an HTTP `Range: bytes=<start>-` request.
///
/// When a download is cut after part of the file arrived, the provider asks
/// a fetcher of this type for the rest only, so a large file is not sent
/// again from the start. With a plain [ModelFetcher] every retry starts
/// from zero. The built-in fetchers ([ModelFetcher.platform]) implement it.
///
/// It is a separate type, not a new method of [ModelFetcher], so fetchers
/// written for earlier versions keep compiling. To support it:
///
/// ```dart
/// class MyFetcher extends ModelFetcher implements ModelRangeFetcher {
///   @override
///   Future<ModelFetchResponse> get(Uri uri) => getFrom(uri, 0);
///
///   @override
///   Future<ModelFetchResponse> getFrom(Uri uri, int start) async {
///     final response = await myHttp.get(
///       uri,
///       headers: {if (start > 0) 'Range': 'bytes=$start-'},
///     );
///     return ModelFetchResponse(
///       statusCode: response.statusCode,
///       contentLength: response.contentLength,
///       rangeStart: parseContentRangeStart(response.headers['content-range']),
///       body: response.byteStream,
///     );
///   }
/// }
/// ```
abstract interface class ModelRangeFetcher implements ModelFetcher {
  /// Starts a GET of [uri] from byte [start] (0: the whole file) and
  /// completes when the response headers arrive.
  ///
  /// A server that honours the range answers 206: set
  /// [ModelFetchResponse.rangeStart] to the offset its `Content-Range`
  /// header gives. Any other answer is used as an answer to [get]: a 200
  /// restarts the file from zero. A client error other than 404, 408, 416
  /// and 429 may be about the `Range` header, so [get] is then called once
  /// for the whole file, and the source is not asked for a part again.
  Future<ModelFetchResponse> getFrom(Uri uri, int start);
}

/// A [ModelRangeFetcher] that also sends `If-Range` with a continued
/// request and reports the validator of every answer
/// ([ModelValidatedResponse]). The built-in native fetcher is one.
///
/// A download continued after an app restart asks for the rest with the
/// validator the first answer carried, so a server whose file changed
/// meanwhile sends the whole new file (200) instead of the rest of it.
/// Not exported: a custom fetcher continues without `If-Range`, and the
/// SHA-256 check still rejects a file put together from two versions.
abstract interface class ModelValidatingFetcher implements ModelRangeFetcher {
  /// Starts a GET of [uri] from byte [start], with `If-Range: [ifRange]`
  /// when [start] is above 0 and [ifRange] is not null.
  Future<ModelFetchResponse> getFromIfRange(
    Uri uri,
    int start,
    String? ifRange,
  );
}

/// A [ModelFetchResponse] of a [ModelValidatingFetcher], with the
/// response's validator.
class ModelValidatedResponse extends ModelFetchResponse {
  /// Creates a response.
  const ModelValidatedResponse({
    required super.statusCode,
    required super.body,
    super.contentLength,
    super.rangeStart,
    this.validator,
  });

  /// The strong `ETag` of the answer, else its `Last-Modified` date, else
  /// null: what a later `If-Range` sends.
  final String? validator;
}

/// The `If-Range` validator of an answer with the headers [etag] and
/// [lastModified]: a strong entity tag, else the date, else null. A weak
/// tag (`W/"..."`) never matches in `If-Range`, so it is not used.
String? ifRangeValidator(String? etag, String? lastModified) {
  final tag = etag?.trim();
  if (tag != null && tag.startsWith('"') && tag.length > 1) return tag;
  final date = lastModified?.trim();
  return date == null || date.isEmpty ? null : date;
}

/// The first byte offset in an HTTP `Content-Range: bytes <first>-<last>/<size>`
/// header, or null when [header] is null or not of that form.
int? parseContentRangeStart(String? header) {
  if (header == null) return null;
  final match = RegExp(
    r'^\s*bytes\s+(\d+)-\d+/(?:\d+|\*)\s*$',
    caseSensitive: false,
  ).firstMatch(header);
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// A network failure reported by a built-in [ModelFetcher].
class ModelNetworkException implements Exception {
  /// Creates an exception.
  const ModelNetworkException(this.message, this.uri);

  /// What failed.
  final String message;

  /// The URL that was requested.
  final Uri uri;

  @override
  String toString() => '$message (${uri.toString()})';
}

/// Thrown by a [ModelFetcher] whose redirects did not lead to an answer:
/// too many of them, or a loop.
///
/// A custom fetcher throws it from [ModelFetcher.get] and
/// [ModelRangeFetcher.getFrom] when its HTTP stack gives up on the
/// redirects of a request, in place of that stack's own exception:
///
/// ```dart
/// @override
/// Future<ModelFetchResponse> get(Uri uri) async {
///   try {
///     return await myGet(uri);
///   } on MyTooManyRedirects catch (e) {
///     throw ModelRedirectException('$e', uri);
///   }
/// }
/// ```
///
/// A download takes any other exception of a fetcher for a host that could
/// not be reached: `ModelErrorReason.offline`, tried again, with the advice
/// to check the connection. This one says that the host answered. The
/// attempt is recorded as `ModelErrorReason.httpError` with the detail
/// `The redirects did not lead to the file: <message> (<uri>)`, the host
/// is not asked again for that file, and the next host is tried at once.
///
/// The built-in native fetcher throws it after more than 10 redirects and
/// for a redirect loop. A browser reports such a failure like any other
/// failed `fetch`, so the built-in web fetcher never throws it.
class ModelRedirectException implements Exception {
  /// Creates an exception.
  const ModelRedirectException(this.message, this.uri);

  /// What failed, such as `Redirect limit exceeded`. It is part of the
  /// attempt's detail.
  final String message;

  /// The URL that was asked for (the first one, before any redirect).
  final Uri uri;

  @override
  String toString() => '$message (${uri.toString()})';
}
