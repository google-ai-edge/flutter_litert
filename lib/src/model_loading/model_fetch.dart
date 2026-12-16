/// Downloading one model file from an ordered list of hosts, with retries,
/// timeouts, progress and SHA-256 verification.
///
/// Pure Dart (no Flutter), so the runtime loader (native and web) and the
/// build-time `download_models` command share it. The HTTP GET itself is a
/// [ModelFetcher] (the platform's built-in one by default).
library;

import 'dart:async';
import 'dart:typed_data';

import 'model_errors.dart';
import 'model_http.dart';
import 'model_manifest.dart';
import 'model_sha256.dart';

export 'model_sha256.dart' show sha256Hex;

/// Thrown by [ModelDownloader.fetch] when every source failed.
class ModelFetchFailure implements Exception {
  /// Creates a failure.
  const ModelFetchFailure(this.attempts);

  /// Every attempt, in order (never empty).
  final List<ModelAttempt> attempts;

  /// The overall reason: [overallReason] of the [attempts], except that a
  /// download that lost its connection on the way is
  /// [ModelErrorReason.offline]. That is the case when every attempt is a
  /// connection cut ([isConnectionCut]) or offline, and every source that
  /// was tried after the first cut was offline at its last attempt: the
  /// connection went away and did not come back. A source that was cut at
  /// its last attempt was reachable to the end, so that stays
  /// [ModelErrorReason.httpError].
  ModelErrorReason get reason => _lostConnection(attempts)
      ? ModelErrorReason.offline
      : overallReason(attempts);

  static bool _lostConnection(List<ModelAttempt> attempts) {
    final firstCut = attempts.indexWhere(isConnectionCut);
    if (firstCut < 0) return false;
    final last = <Object, ModelAttempt>{};
    for (var i = 0; i < attempts.length; i++) {
      final attempt = attempts[i];
      if (attempt.reason != ModelErrorReason.offline &&
          !isConnectionCut(attempt)) {
        return false;
      }
      if (i > firstCut) last[attempt.uri ?? attempt.host] = attempt;
    }
    return last.isNotEmpty &&
        last.values.every((a) => a.reason == ModelErrorReason.offline);
  }

  @override
  String toString() => 'ModelFetchFailure: ${summarizeAttempts(attempts)}';
}

/// Downloads single files over HTTP from ordered sources.
class ModelDownloader {
  /// Creates a downloader.
  ///
  /// Each source gets up to [attemptsPerHost] attempts. Failures that may go
  /// away (network errors, timeouts, HTTP 408, 429 and 5xx, a wrong SHA-256)
  /// are retried after [retryDelay], then twice as long, and so on (1 s,
  /// then 2 s, with the default 3 attempts; a retry after a resume that made
  /// progress waits a flat [retryDelay]). Any other HTTP status (403, 404,
  /// ...) moves to the next source at once, and so do redirects that do not
  /// end (a [ModelRedirectException] of the fetcher).
  ///
  /// [headerTimeout] (default: [timeout]) is the longest wait for the
  /// response headers of a GET, counted from the start of the request, so
  /// connecting is part of it; [timeout] is the longest silence after
  /// that, between two chunks of the body. Every GET goes through
  /// [fetcher] (default: [ModelFetcher.platform] with both timeouts, which
  /// on native platforms also gives up on a connection after [timeout]).
  ///
  /// When the connection is cut after part of a file arrived and [fetcher]
  /// is a [ModelRangeFetcher] (the built-in ones are), the next attempt asks
  /// for the rest only. Such an attempt does not use up one of
  /// [attemptsPerHost], up to [maxResumesPerHost] times per source, so a
  /// link that drops every few minutes still finishes a large file. A source
  /// that refuses the request for the rest with a client error (400, 403,
  /// ...; not 404, 408, 416 or 429) is asked for the whole file instead,
  /// at once and without using up an attempt, and never for a part again.
  ModelDownloader({
    ModelFetcher? fetcher,
    this.attemptsPerHost = 3,
    this.timeout = const Duration(seconds: 30),
    this.retryDelay = const Duration(seconds: 1),
    Duration? headerTimeout,
    this.maxResumesPerHost = 20,
  }) : headerTimeout = headerTimeout ?? timeout,
       _fetcher = fetcher {
    if (attemptsPerHost < 1) {
      throw ArgumentError.value(
        attemptsPerHost,
        'attemptsPerHost',
        'must be >= 1',
      );
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
    if (this.headerTimeout <= Duration.zero) {
      throw ArgumentError.value(
        headerTimeout,
        'headerTimeout',
        'must be positive',
      );
    }
    if (maxResumesPerHost < 0) {
      throw ArgumentError.value(
        maxResumesPerHost,
        'maxResumesPerHost',
        'must be >= 0',
      );
    }
  }

  /// Attempts per source, including the first.
  final int attemptsPerHost;

  /// Longest silence allowed between two chunks of a body. With the default
  /// fetcher on native platforms, also the longest wait for a connection.
  final Duration timeout;

  /// Longest wait for the response headers of one GET, counted from the
  /// start of the request (connecting included).
  final Duration headerTimeout;

  /// Wait before the first retry at a source; doubled for every further
  /// retry.
  final Duration retryDelay;

  /// How many attempts per source may continue a cut download without
  /// using up one of [attemptsPerHost].
  final int maxResumesPerHost;

  final ModelFetcher? _fetcher;

  /// Whether a download can continue a file from where it stopped: the
  /// fetcher (by default the platform's) is a [ModelRangeFetcher].
  bool get canResume => _fetcher == null || _fetcher is ModelRangeFetcher;

  /// Downloads [file] from [sources] in order and returns its verified
  /// bytes.
  ///
  /// [onBytes] receives the bytes received so far of the current attempt;
  /// an error it throws ends the download and is thrown from here as it is.
  /// Throws a [ModelFetchFailure] with every attempt when no source served
  /// the right bytes, or with one `notFound` attempt (host `hosts`) when
  /// [sources] is empty.
  Future<Uint8List> fetch(
    ModelFile file,
    List<ModelSource> sources, {
    void Function(int received)? onBytes,
  }) async {
    final sink = MemoryModelSink();
    await fetchInto(file, sources, sink, onBytes: onBytes);
    return sink.takeBytes();
  }

  /// Downloads [file] from [sources] into [sink] and checks its size and
  /// SHA-256 while it streams in. With a file sink the file is never held
  /// whole in memory.
  ///
  /// When an attempt is cut after part of the file arrived and the fetcher
  /// is a [ModelRangeFetcher], the next attempt at the same source asks for
  /// the rest only (`Range: bytes=<received>-`) and the hash continues. A
  /// server that answers 200 instead restarts the file from zero; so does a
  /// wrong SHA-256. A server that refuses that request with a client error
  /// other than 404, 408, 416 and 429 may be refusing the `Range` header:
  /// it is asked once more, for the whole file, and its 200 restarts the
  /// file. [onResume] receives the offset of every attempt that
  /// continued a file. [onBytes] receives the bytes held so far; an error
  /// it throws ends the download at once and is thrown from here as it
  /// is, with nothing retried and the bytes received left in [sink].
  ///
  /// With [held], [sink] already holds the first bytes of the file from an
  /// earlier run (a `.part` file left by an app that was closed or killed):
  /// the source [ModelHeldPrefix.uri] is tried first and asked for the rest
  /// only, with `If-Range` when the fetcher is a [ModelValidatingFetcher]
  /// and the prefix has a validator. Every other source, and that one once
  /// it answers with the whole file, starts from zero. When the result
  /// fails the SHA-256 check, the held bytes may be the cause: the file is
  /// downloaded once more from zero, without using up an attempt.
  ///
  /// [onStart] is called, and awaited, each time an answer starts the file
  /// from zero, with the source and its validator, before any of its bytes
  /// reach [sink].
  ///
  /// On success [sink] holds exactly the verified file. Throws a
  /// [ModelFetchFailure] as [fetch] does; [sink] then holds an unverified
  /// prefix, or nothing.
  ///
  /// A body that stalls or breaks once [sink] holds every byte of the file
  /// is not asked for again: the SHA-256 check decides, as for a body that
  /// ended.
  Future<void> fetchInto(
    ModelFile file,
    List<ModelSource> sources,
    ModelSink sink, {
    void Function(int received)? onBytes,
    void Function(int offset)? onResume,
    ModelHeldPrefix? held,
    FutureOr<void> Function(Uri uri, String? validator)? onStart,
  }) async {
    final attempts = <ModelAttempt>[];
    if (sources.isEmpty) {
      throw ModelFetchFailure([
        ModelAttempt(
          host: 'hosts',
          reason: ModelErrorReason.notFound,
          detail: 'None of the configured hosts carries ${file.name}.',
        ),
      ]);
    }
    final expected = file.sha256.toLowerCase();
    final fetcher =
        _fetcher ??
        ModelFetcher.platform(timeout: timeout, headerTimeout: headerTimeout);
    var carried =
        held != null &&
            fetcher is ModelRangeFetcher &&
            sink.length > 0 &&
            sources.any((s) => s.uri == held.uri)
        ? held
        : null;
    final ordered = carried == null
        ? sources
        : [
            for (final s in sources)
              if (s.uri == carried.uri) s,
            for (final s in sources)
              if (s.uri != carried.uri) s,
          ];
    for (final source in ordered) {
      final state = _Progress();
      if (carried != null) {
        state
          ..hash = carried.hash
          ..validator = carried.validator
          ..carried = true;
        carried = null;
        if (sink.length == file.sizeBytes) {
          // Complete already (the app stopped before moving it into place).
          if (state.hash.closeHex() == expected) return;
          state.carried = false;
          await sink.reset();
        }
      } else {
        // Bytes another source sent (or an earlier run's, held for a source
        // that is not tried first) are dropped only once this source sends
        // the file: an app that starts offline keeps them for its next try.
        state.stale = sink.length > 0;
      }
      var resumes = 0;
      var progressed = false;
      var immediate = false;
      for (var attempt = 1; attempt <= attemptsPerHost; attempt++) {
        if (immediate) {
          immediate = false;
        } else if (progressed) {
          await Future<void>.delayed(retryDelay);
        } else if (attempt > 1) {
          await Future<void>.delayed(retryDelay * (1 << (attempt - 2)));
        }
        final before = state.stale ? 0 : sink.length;
        progressed = false;
        try {
          await _attempt(
            fetcher,
            source,
            file,
            sink,
            state,
            onBytes,
            onResume,
            onStart,
          );
          final actual = state.hash.closeHex();
          state.hash = ModelSha256();
          if (actual == expected && sink.length == file.sizeBytes) return;
          if (state.carried) {
            // The bytes from the earlier run may be what is wrong: one more
            // download from zero, not counted as an attempt.
            state.carried = false;
            attempt--;
          }
          attempts.add(
            ModelAttempt(
              host: source.label,
              uri: source.uri,
              reason: ModelErrorReason.checksumMismatch,
              detail:
                  'SHA-256 mismatch: expected $expected, got $actual '
                  '(${sink.length} bytes, expected ${file.sizeBytes}).',
            ),
          );
          await sink.reset();
        } on _Failed catch (failed) {
          attempts.add(failed.attempt);
          if (failed.plainNext) {
            // The source refused the range, not yet the file: the request
            // for the whole file follows at once and is the attempt.
            attempt--;
            immediate = true;
            continue;
          }
          if (!failed.retryable) break;
          // A resume is free only when this attempt added bytes of this
          // source. A source that is still stale sent none: the bytes in
          // the sink are another source's, and count for nothing here.
          if (fetcher is ModelRangeFetcher &&
              !state.stale &&
              sink.length > before &&
              resumes < maxResumesPerHost) {
            resumes++;
            progressed = true;
            attempt--;
          }
        }
      }
    }
    throw ModelFetchFailure(List.unmodifiable(attempts));
  }

  /// One GET of [source] into [sink], continuing the hash in [state] when
  /// the fetcher resumes at `sink.length`.
  Future<void> _attempt(
    ModelFetcher fetcher,
    ModelSource source,
    ModelFile file,
    ModelSink sink,
    _Progress state,
    void Function(int received)? onBytes,
    void Function(int offset)? onResume,
    FutureOr<void> Function(Uri uri, String? validator)? onStart,
  ) async {
    final uri = source.uri;
    ModelAttempt failure(
      ModelErrorReason reason,
      String detail, [
      int? status,
    ]) => ModelAttempt(
      host: source.label,
      uri: uri,
      reason: reason,
      detail: detail,
      statusCode: status,
    );

    Future<void> restart() async {
      await sink.reset();
      state
        ..hash = ModelSha256()
        ..carried = false
        ..stale = false;
    }

    final offset = state.stale || state.plain ? 0 : sink.length;
    if (offset == 0) state.hash = ModelSha256();
    final ranged = fetcher is ModelRangeFetcher && offset > 0 ? fetcher : null;
    Future<ModelFetchResponse>? pending;
    final ModelFetchResponse response;
    try {
      pending = ranged is ModelValidatingFetcher
          ? ranged.getFromIfRange(uri, offset, state.validator)
          : ranged != null
          ? ranged.getFrom(uri, offset)
          : fetcher.get(uri);
      response = await pending.timeout(headerTimeout);
    } on TimeoutException {
      // The request is given up, but the fetcher may still be at it: an
      // answer that comes later is ended, so that its connection closes.
      unawaited(pending?.then<void>(_abandon, onError: (Object _) {}));
      throw _Failed(
        failure(
          ModelErrorReason.timeout,
          'No response within ${_seconds(headerTimeout)}.',
        ),
      );
    } on ModelRedirectException catch (e) {
      // The host answered, with redirects that never reach the file: an
      // HTTP error of that host, and the same on a retry.
      throw _Failed(
        failure(
          ModelErrorReason.httpError,
          'The redirects did not lead to the file: $e',
        ),
        retryable: false,
      );
    } on Exception catch (e) {
      throw _Failed(failure(ModelErrorReason.offline, 'Network error: $e'));
    }

    final status = response.statusCode;
    // A browser hides `Content-Range` from a cross-origin page unless the
    // host exposes it; a 206 whose length is exactly the rest of the file is
    // then taken as the continuation.
    final continues =
        ranged != null &&
        status == 206 &&
        (response.rangeStart == offset ||
            (response.rangeStart == null &&
                response.contentLength == file.sizeBytes - offset));
    if (status != 200 && !continues) {
      _abandon(response);
      // A range answer that does not continue the file (a wrong offset, or
      // 416 because the server's file changed): start the file again.
      final badRange = status == 206 || status == 416;
      if (badRange) await restart();
      // A client error to a request with a Range header may be about that
      // header (a host or proxy that forbids ranges): the whole file is
      // asked for next. Not for 404, which a plain request gets too, nor
      // for 408 and 429, which are retried as they are.
      final refusedRange =
          ranged != null &&
          !badRange &&
          status >= 400 &&
          status < 500 &&
          status != 404 &&
          status != 408 &&
          status != 429;
      if (refusedRange) state.plain = true;
      final retryable =
          status == 408 || status == 429 || status >= 500 || badRange;
      throw _Failed(
        failure(
          status == 404
              ? ModelErrorReason.notFound
              : ModelErrorReason.httpError,
          status == 404
              ? 'HTTP 404: no such file.'
              : badRange
              ? 'HTTP $status to a request for bytes $offset- (expected a '
                    '206 from $offset); starting the file again.'
              : refusedRange
              ? 'HTTP $status to a request for bytes $offset-; asking for '
                    'the whole file instead.'
              : 'HTTP $status.',
          status,
        ),
        retryable: retryable,
        plainNext: refusedRange,
      );
    }
    try {
      if (continues) {
        onResume?.call(offset);
      } else {
        if (sink.length > 0) {
          // The whole file again (no range support, or the server's file
          // changed since the bytes we hold): drop what we had.
          await restart();
        }
        state.validator = response is ModelValidatedResponse
            ? response.validator
            : null;
        if (onStart != null) await onStart(uri, state.validator);
      }
    } on Object {
      // Nothing will read this answer: end it.
      _abandon(response);
      rethrow;
    }

    final size = file.sizeBytes;
    final start = sink.length;
    try {
      await for (final chunk in response.body.timeout(timeout)) {
        if (sink.length + chunk.length > size) {
          // More bytes than the file has: wrong content. Stop here rather
          // than fill memory or the disk.
          throw const _TooLong();
        }
        try {
          final pending = sink.add(chunk);
          if (pending != null) await pending;
        } on Object catch (e, stack) {
          throw _SinkFailed(e, stack);
        }
        state.hash.add(chunk);
        if (onBytes != null) {
          try {
            onBytes(sink.length);
          } on Object catch (e, stack) {
            throw _CallbackFailed(e, stack);
          }
        }
      }
    } on _SinkFailed catch (failed) {
      // Storing failed (a full disk): not the network's fault, and not
      // something a retry fixes. The caller reports it.
      Error.throwWithStackTrace(failed.error, failed.stack);
    } on _CallbackFailed catch (failed) {
      // The caller's own callback threw: its error, not the host's.
      // Nothing is retried, and the bytes received stay in the sink.
      Error.throwWithStackTrace(failed.error, failed.stack);
    } on _TooLong {
      await restart();
      throw _Failed(
        failure(
          ModelErrorReason.checksumMismatch,
          'The host sent more than the expected $size bytes.',
        ),
      );
    } on TimeoutException {
      // With every byte of the file here there is nothing left to ask for:
      // the SHA-256 check in the caller decides.
      if (sink.length < size) {
        throw _Failed(
          failure(
            ModelErrorReason.timeout,
            'The download stalled for more than ${_seconds(timeout)}.',
          ),
        );
      }
    } on Exception catch (e) {
      // The same when the connection breaks after the last byte (a body
      // that ends when the host closes, closed with an error).
      if (sink.length < size) {
        throw _Failed(_cut(failure, sink.length, size, start, '$e'));
      }
    }
    final declared = response.contentLength;
    if (sink.length < size &&
        declared != null &&
        sink.length - start < declared) {
      // Fewer bytes than the response itself announced: cut off. A complete
      // response that is simply shorter than the file is the wrong file,
      // and fails the SHA-256 check in the caller.
      throw _Failed(
        _cut(failure, sink.length, size, start, 'the body ended early'),
      );
    }
  }

  /// Ends the request of a [response] whose body nobody will read:
  /// cancelling the body is what closes its connection. Errors of the body
  /// and of the cancelling are dropped.
  static void _abandon(ModelFetchResponse response) {
    try {
      unawaited(
        response.body
            .listen(null, onError: (Object _) {})
            .cancel()
            .catchError((Object _) {}),
      );
    } on Object {
      // A body that cannot be listened to has nothing left to end.
    }
  }

  /// A connection that broke after the host answered. The host was
  /// reachable, so this is not [ModelErrorReason.offline] (which would tell
  /// the user to check their connection or permissions): it is reported as
  /// [ModelErrorReason.httpError], the closest existing reason, and
  /// [isConnectionCut] tells it apart.
  static ModelAttempt _cut(
    ModelAttempt Function(ModelErrorReason, String, [int?]) failure,
    int received,
    int size,
    int start,
    String cause,
  ) {
    final attempt = failure(
      ModelErrorReason.httpError,
      'The connection was cut after $received of $size bytes '
      '(${received - start} in this attempt): $cause',
    );
    _cutAttempts[attempt] = true;
    return attempt;
  }

  static String _seconds(Duration d) => d.inMilliseconds % 1000 == 0
      ? '${d.inSeconds} s'
      : '${d.inMilliseconds} ms';
}

final Expando<bool> _cutAttempts = Expando<bool>('connection cut');

/// Whether [attempt] is a download whose connection was cut after the host
/// answered (reported as [ModelErrorReason.httpError]).
bool isConnectionCut(ModelAttempt attempt) => _cutAttempts[attempt] ?? false;

/// Where [ModelDownloader.fetchInto] puts the bytes.
abstract class ModelSink {
  /// Bytes held so far.
  int get length;

  /// Appends [chunk]. A returned future is awaited before the next chunk is
  /// read (backpressure for a file).
  Future<void>? add(List<int> chunk);

  /// Drops every byte: the download starts again from zero.
  Future<void> reset();
}

/// A [ModelSink] backed by a `.part` file (native platforms only).
abstract class ModelPartSink implements ModelSink {
  /// The `.part` file path.
  String get path;

  /// Flushes and closes the file.
  Future<void> close();

  /// Closes and deletes the file.
  Future<void> discard();
}

/// The in-memory sink of [ModelDownloader.fetch].
class MemoryModelSink implements ModelSink {
  BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  int get length => _builder.length;

  @override
  Future<void>? add(List<int> chunk) {
    _builder.add(chunk);
    return null;
  }

  @override
  Future<void> reset() async => _builder = BytesBuilder(copy: false);

  /// The bytes, once.
  Uint8List takeBytes() => _builder.takeBytes();
}

/// The first bytes of a file that a [ModelSink] already holds from an
/// earlier run, for [ModelDownloader.fetchInto] to continue.
class ModelHeldPrefix {
  /// Creates a prefix that came from [uri], whose answer carried
  /// [validator], and whose bytes [hash] has been fed.
  ModelHeldPrefix({required this.uri, required this.hash, this.validator});

  /// The source the bytes came from.
  final Uri uri;

  /// The `ETag` or `Last-Modified` of that answer, for `If-Range`.
  final String? validator;

  /// A digest fed with exactly the held bytes.
  final ModelSha256 hash;
}

/// A [ModelPartSink] whose bytes outlive the app: a `.part` file with a
/// name tied to the file's SHA-256, which a later run continues.
///
/// [close] only flushes and closes it: the download still holds it until
/// [keep], [discard] or [finish].
abstract class ModelResumablePartSink implements ModelPartSink {
  /// The source of the bytes already in the file and its validator, as
  /// recorded by [recordStart]; null when nothing usable was recorded.
  ({Uri uri, String? validator})? get origin;

  /// A digest fed with the bytes already in the file, read in chunks.
  Future<ModelSha256> hashHeld();

  /// Records that the file now starts afresh from [uri], whose answer
  /// carried [validator]. Written before any of that answer's bytes.
  Future<void> recordStart(Uri uri, String? validator);

  /// Closes the file and keeps it, with the record of its origin, for a
  /// later run to continue, and lets other downloads take it. An empty
  /// file is deleted instead.
  Future<void> keep();

  /// Releases the file once it has been moved into place (or copied
  /// elsewhere), deleting the record of its origin and anything left at
  /// [path].
  Future<void> finish();
}

class _Progress {
  ModelSha256 hash = ModelSha256();

  /// The `If-Range` validator of the answer the held bytes came from.
  String? validator;

  /// Whether the held bytes began in an earlier run.
  bool carried = false;

  /// Whether the held bytes are not this source's: the next answer starts
  /// the file from zero.
  bool stale = false;

  /// Whether this source refused a request with a `Range` header: it is
  /// asked for the whole file from then on.
  bool plain = false;
}

class _SinkFailed implements Exception {
  const _SinkFailed(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

class _CallbackFailed implements Exception {
  const _CallbackFailed(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

class _TooLong implements Exception {
  const _TooLong();
}

class _Failed implements Exception {
  const _Failed(this.attempt, {this.retryable = true, this.plainNext = false});

  final ModelAttempt attempt;
  final bool retryable;

  /// Whether the same source is to be asked for the whole file at once,
  /// without this failure using up an attempt.
  final bool plainNext;
}
