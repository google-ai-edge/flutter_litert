import 'dart:async';
import 'dart:isolate';

import 'isolate_rpc_error.dart';

/// Handler for a single RPC operation running inside the isolate.
///
/// Receives the raw request [message] map and returns the value to send back as
/// the response `result`, or throws to send an `error`.
typedef IsolateRpcHandler =
    Future<Object?> Function(Map<dynamic, dynamic> message);

/// Serves the standard `{id, op, ...}` request / `{id, result|error}` response
/// RPC protocol on [receivePort], the isolate-side counterpart to
/// `IsolateRpcClient`.
///
/// For each incoming message it extracts `id` and `op`, dispatches to the
/// matching entry in [handlers], and replies `{id, result}` with the handler's
/// return value, or `{id, error}` with the stringified error and stack if the
/// handler throws. Messages that are not maps, or that lack `id`/`op`, are
/// ignored (matching the existing detector isolates).
///
/// [disposeOp] (default `'dispose'`) is handled specially: [onDispose] is
/// awaited (to free native resources), an ack `{id, result: null}` is sent so
/// the main side's `IsolateWorkerBase.disposeGracefully` can proceed, and
/// [receivePort] is closed. An unknown op replies with an error.
///
/// Requests are handled one at a time, in the order they arrive: the next one
/// starts when the handler of the one before it has finished or thrown.
/// Without this, a handler that awaits lets the next request start in the
/// middle of it. Handlers usually share state, such as the input buffer of a
/// model, so one request could then get the result of another.
///
/// * [disposeOp] waits its turn too. It runs after the requests that arrived
///   before it, and that wait counts towards the timeout of
///   `disposeGracefully`. Requests that arrived after it get no reply, as when
///   the port is already closed.
/// * A handler must not wait for a later request: that request cannot start
///   until the handler ends.
///
/// Pass `sequential: false` to start every request as soon as it arrives, even
/// while others are running. Use it only when the handlers share nothing that
/// another request changes, or do their own locking.
///
/// Call this from an `@pragma('vm:entry-point')` isolate entry after the initial
/// handshake (`mainSendPort.send(receivePort.sendPort)`):
///
/// ```dart
/// serveIsolateRpc(
///   mainSendPort: mainSendPort,
///   receivePort: receivePort,
///   handlers: {
///     'detect': (msg) async => (await core.detect(msg)).toMap(),
///   },
///   onDispose: () async => core.dispose(),
/// );
/// ```
void serveIsolateRpc({
  required SendPort mainSendPort,
  required ReceivePort receivePort,
  required Map<String, IsolateRpcHandler> handlers,
  String disposeOp = 'dispose',
  Future<void> Function()? onDispose,
  bool sequential = true,
}) {
  late final StreamSubscription<dynamic> requests;

  Future<void> handle(dynamic message) async {
    if (message is! Map) return;
    final int? id = message['id'] as int?;
    final String? op = message['op'] as String?;
    if (id == null || op == null) return;

    try {
      if (op == disposeOp) {
        if (onDispose != null) await onDispose();
        // Ack so the main side's disposeGracefully() can await teardown before
        // force-killing the isolate.
        mainSendPort.send({'id': id, 'result': null});
        receivePort.close();
        // Drop the requests that are still waiting behind this one.
        requests.cancel();
        return;
      }

      final IsolateRpcHandler? handler = handlers[op];
      if (handler == null) {
        mainSendPort.send({'id': id, 'error': 'Unknown isolate op: $op'});
        return;
      }

      final Object? result = await handler(message);
      mainSendPort.send({'id': id, 'result': result});
    } catch (e, st) {
      final String error = e is IsolateRpcExactError ? e.message : '$e\n$st';
      mainSendPort.send({'id': id, 'error': error});
    }
  }

  requests = receivePort.listen((message) {
    final Future<void> handled = handle(message);
    // A paused subscription keeps the messages that arrive, in order, until
    // this request has been handled.
    if (sequential) requests.pause(handled);
  });
}
