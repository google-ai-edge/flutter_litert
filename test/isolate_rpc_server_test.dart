import 'dart:async';
import 'dart:isolate';

import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// Isolate entry that serves a few ops via [serveIsolateRpc].
@pragma('vm:entry-point')
void _serverEntry(SendPort main) {
  final ReceivePort rp = ReceivePort();
  main.send(rp.sendPort);
  serveIsolateRpc(
    mainSendPort: main,
    receivePort: rp,
    handlers: {
      'echo': (msg) async => 'echo:${msg['value']}',
      'add': (msg) async => (msg['a'] as int) + (msg['b'] as int),
      'boom': (msg) async => throw StateError('boom'),
      'exact': (msg) async =>
          throw IsolateRpcExactError('exact_prefix: ${msg['detail']}'),
    },
    onDispose: () async {},
  );
}

class _Worker extends IsolateWorkerBase {
  @override
  String get workerDisposeOp => 'dispose';

  Future<void> start() => initWorker((sp) => Isolate.spawn(_serverEntry, sp));
}

/// Serves [handlers] in the test's own isolate, so that a test can hold a
/// handler open with a [Completer] and look at what else has started.
IsolateRpcClient _serveHere(
  Map<String, IsolateRpcHandler> handlers, {
  Future<void> Function()? onDispose,
  bool? sequential,
}) {
  final rpc = IsolateRpcClient();
  final ReceivePort serverPort = ReceivePort();
  if (sequential == null) {
    serveIsolateRpc(
      mainSendPort: rpc.receivePort.sendPort,
      receivePort: serverPort,
      handlers: handlers,
      onDispose: onDispose,
    );
  } else {
    serveIsolateRpc(
      mainSendPort: rpc.receivePort.sendPort,
      receivePort: serverPort,
      handlers: handlers,
      onDispose: onDispose,
      sequential: sequential,
    );
  }
  rpc.receivePort.listen(rpc.handleResponse);
  rpc.sendPort = serverPort.sendPort;
  addTearDown(() {
    serverPort.close();
    rpc.receivePort.close();
  });
  return rpc;
}

/// Completes once every message sent before this call has been delivered: an
/// isolate gets its messages in the order they were sent, whatever the port.
Future<void> _delivered() async {
  final ReceivePort marker = ReceivePort();
  marker.sendPort.send(null);
  await marker.first;
}

void main() {
  test('serveIsolateRpc routes ops and returns results', () async {
    final w = _Worker();
    await w.start();
    expect(await w.sendRequest<String>('echo', {'value': 'hi'}), 'echo:hi');
    expect(await w.sendRequest<int>('add', {'a': 2, 'b': 3}), 5);
    await w.disposeGracefully();
  });

  test('serveIsolateRpc reports handler errors as error responses', () async {
    final w = _Worker();
    await w.start();
    await expectLater(
      w.sendRequest<dynamic>('boom', const {}),
      throwsA(isA<StateError>()),
    );
    await w.disposeGracefully();
  });

  test(
    'serveIsolateRpc sends IsolateRpcExactError verbatim (no wrapping)',
    () async {
      final w = _Worker();
      await w.start();
      // The wire error must be exactly the prefix string, without "Bad state:"
      // or a stack, so a main-side startsWith() contract survives.
      await expectLater(
        w.sendRequest<dynamic>('exact', const {'detail': 'hi'}),
        throwsA(
          predicate((e) => e is StateError && e.message == 'exact_prefix: hi'),
        ),
      );
      await w.disposeGracefully();
    },
  );

  test('serveIsolateRpc rejects unknown ops', () async {
    final w = _Worker();
    await w.start();
    await expectLater(
      w.sendRequest<dynamic>('nope', const {}),
      throwsA(isA<StateError>()),
    );
    await w.disposeGracefully();
  });

  test('serveIsolateRpc dispose acks so disposeGracefully resolves', () async {
    final w = _Worker();
    await w.start();
    await w.disposeGracefully().timeout(const Duration(seconds: 5));
    expect(w.isReady, isFalse);
  });

  group('serveIsolateRpc handles one request at a time', () {
    test('a request waits for the one before it, in order', () async {
      final log = <String>[];
      final gates = List.generate(3, (_) => Completer<void>());
      final rpc = _serveHere({
        'work': (msg) async {
          final int n = msg['n'] as int;
          log.add('start $n');
          await gates[n].future;
          log.add('end $n');
          return n;
        },
      });

      final results = [
        for (int n = 0; n < 3; n++) rpc.sendRequest<int>('work', {'n': n}),
      ];
      // The later requests could finish at once, but must not start.
      gates[2].complete();
      gates[1].complete();
      await _delivered();
      expect(log, ['start 0']);

      gates[0].complete();
      expect(await Future.wait(results), [0, 1, 2]);
      expect(log, ['start 0', 'end 0', 'start 1', 'end 1', 'start 2', 'end 2']);
    });

    test('handlers that share a buffer never overlap', () async {
      int inside = 0;
      int mostInside = 0;
      int buffer = -1;
      Future<Object?> handler(Map<dynamic, dynamic> msg) async {
        inside++;
        if (inside > mostInside) mostInside = inside;
        buffer = msg['n'] as int;
        // Several turns of the event loop, as an inference would take.
        for (int i = 0; i < 3; i++) {
          await _delivered();
        }
        inside--;
        return buffer;
      }

      final rpc = _serveHere({'a': handler, 'b': handler});
      final results = await Future.wait([
        for (int n = 0; n < 20; n++)
          rpc.sendRequest<int>(n.isEven ? 'a' : 'b', {'n': n}),
      ]);
      expect(results, [for (int n = 0; n < 20; n++) n]);
      expect(mostInside, 1);
    });

    test('an error does not block the next request', () async {
      final rpc = _serveHere({
        'throws later': (msg) async {
          await _delivered();
          throw StateError('later');
        },
        'throws at once': (msg) => throw IsolateRpcExactError('at once'),
        'echo': (msg) async => msg['value'],
      });
      Matcher failsWith(String text) => throwsA(
        isA<StateError>().having((e) => e.message, 'message', contains(text)),
      );

      final checks = [
        expectLater(
          rpc.sendRequest<Object?>('throws later', const {}),
          failsWith('later'),
        ),
        expectLater(
          rpc.sendRequest<Object?>('throws at once', const {}),
          failsWith('at once'),
        ),
        expectLater(
          rpc.sendRequest<Object?>('unknown', const {}),
          failsWith('Unknown isolate op: unknown'),
        ),
      ];
      // Messages that are not requests are skipped.
      rpc.sendPort!.send('not a map');
      rpc.sendPort!.send({'op': 'echo'});
      expect(await rpc.sendRequest<String>('echo', {'value': 'hi'}), 'hi');
      await Future.wait(checks);
    });

    test('dispose runs after the requests before it, then acks', () async {
      final log = <String>[];
      final gate = Completer<void>();
      final rpc = _serveHere(
        {
          'work': (msg) async {
            log.add('start ${msg['n']}');
            await gate.future;
            log.add('end ${msg['n']}');
            return msg['n'];
          },
        },
        onDispose: () async {
          log.add('dispose');
          await _delivered();
          log.add('disposed');
        },
      );

      final before = [
        for (int n = 0; n < 2; n++) rpc.sendRequest<int>('work', {'n': n}),
      ];
      final Future<Object?> ack = rpc
          .sendRequest<Object?>('dispose', const {})
          .whenComplete(() => log.add('ack'));
      // Arrives behind dispose: it must not run on disposed resources.
      rpc.sendPort!.send({'id': 99, 'op': 'work', 'n': 2});
      await _delivered();
      expect(log, ['start 0']);

      gate.complete();
      expect(await Future.wait(before), [0, 1]);
      expect(await ack, isNull);
      // The port is closed: nothing sent now arrives either.
      rpc.sendPort!.send({'id': 100, 'op': 'work', 'n': 3});
      await _delivered();
      expect(log, [
        'start 0',
        'end 0',
        'start 1',
        'end 1',
        'dispose',
        'disposed',
        'ack',
      ]);
    });

    test('a dispose that throws reports it and keeps serving', () async {
      final rpc = _serveHere({
        'echo': (msg) async => msg['value'],
      }, onDispose: () async => throw StateError('dispose failed'));
      final failed = expectLater(
        rpc.sendRequest<Object?>('dispose', const {}),
        throwsA(isA<StateError>()),
      );
      expect(await rpc.sendRequest<String>('echo', {'value': 'hi'}), 'hi');
      await failed;
    });

    test('sequential: false starts requests while others run', () async {
      final log = <String>[];
      final gates = List.generate(2, (_) => Completer<void>());
      final rpc = _serveHere(
        {
          'work': (msg) async {
            final int n = msg['n'] as int;
            log.add('start $n');
            await gates[n].future;
            return n;
          },
        },
        onDispose: () async => log.add('dispose'),
        sequential: false,
      );

      final first = rpc.sendRequest<int>('work', {'n': 0});
      final second = rpc.sendRequest<int>('work', {'n': 1});
      await _delivered();
      expect(log, ['start 0', 'start 1']);

      gates[1].complete();
      expect(await second, 1);
      // Dispose does not wait for the first request, which still replies.
      expect(await rpc.sendRequest<Object?>('dispose', const {}), isNull);
      expect(log.last, 'dispose');
      gates[0].complete();
      expect(await first, 0);
    });
  });
}
