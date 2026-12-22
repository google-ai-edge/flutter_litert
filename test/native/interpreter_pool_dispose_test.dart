@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// What [InterpreterPool.dispose] must release, and when.
///
/// The regression this guards: dispose() awaited the close of each isolate
/// before it closed the interpreter. A worker isolate that did not await
/// dispose() and was then killed never got further, so the interpreter, or the
/// copy of its model, stayed in memory until the app ended.
File get _modelFile => File(
  '${Directory.current.path}/test/assets/face_detection_short_range.tflite',
);

final Uint8List _modelBytes = _modelFile.readAsBytesSync();

List<Object> _inputs() => [Float32List(128 * 128 * 3)];

Map<int, Object> _outputs() => {0: Float32List(896 * 16), 1: Float32List(896)};

Future<InterpreterPool> _createPool({
  int poolSize = 1,
  bool useIsolateInterpreter = true,
  PerformanceConfig performanceConfig = PerformanceConfig.disabled,
  List<Delegate?>? delegates,
  List<InterpreterOptions>? options,
}) async {
  final pool = InterpreterPool(poolSize: poolSize);
  await pool.initialize(
    (slotOptions, delegate) async {
      delegates?.add(delegate);
      options?.add(slotOptions);
      return Interpreter.fromBuffer(_modelBytes, options: slotOptions)
        ..allocateTensors();
    },
    performanceConfig: performanceConfig,
    useIsolateInterpreter: useIsolateInterpreter,
  );
  return pool;
}

/// Deleted options refuse every change.
bool _isDeleted(InterpreterOptions options) {
  try {
    options.threads = 1;
    return false;
  } on StateError {
    return true;
  }
}

/// Completes when the other isolate has started the next run.
///
/// The first loading state is set by the caller, the second one is sent by the
/// other isolate just before its native call. Whoever awaits this continues
/// before the idle state that ends the run can be handled.
Future<void> _runStarted(IsolateInterpreter isolate) => isolate.stateChanges
    .where((state) => state == IsolateInterpreterState.loading)
    .elementAt(1);

/// A factory for [InterpreterPool.initialize] whose interpreter number [holdAt]
/// is created only after [resume] completes.
///
/// Fails when a delegate was released while the factory still needs it.
class _HeldFactory {
  _HeldFactory({this.holdAt = 1});

  final int holdAt;
  final started = Completer<void>();
  final resume = Completer<void>();
  final options = <InterpreterOptions>[];
  final delegates = <XNNPackDelegate>[];
  final interpreters = <Interpreter>[];

  Future<Interpreter> call(
    InterpreterOptions options,
    Delegate? delegate,
  ) async {
    this.options.add(options);
    if (delegate != null) delegates.add(delegate as XNNPackDelegate);
    if (interpreters.length + 1 == holdAt) {
      started.complete();
      await resume.future;
    }
    if (delegate != null) (delegate as XNNPackDelegate).flags;
    final interpreter = Interpreter.fromBuffer(_modelBytes, options: options)
      ..allocateTensors();
    interpreters.add(interpreter);
    return interpreter;
  }
}

Future<void> _runOnce(InterpreterPool pool) =>
    pool.withInterpreter((interpreter, isolate) async {
      if (isolate != null) {
        await isolate.runForMultipleInputs(_inputs(), _outputs());
      } else {
        interpreter.runForMultipleInputs(_inputs(), _outputs());
      }
    });

Matcher get _throwsDisposed => throwsA(
  isA<StateError>().having((e) => e.message, 'message', contains('disposed')),
);

/// Size of the model file that every pool slot below copies.
const _bigModelBytes = 16 * 1024 * 1024;

/// Opens a pool, runs it, starts dispose() and reports back without awaiting it.
Future<void> _poolWorker((SendPort, Uint8List) message) async {
  final (port, model) = message;
  final bytes = Uint8List(_bigModelBytes)
    ..fillRange(0, _bigModelBytes, 1)
    ..setAll(0, model);

  final pool = InterpreterPool(poolSize: 2);
  await pool.initialize(
    (options, _) async =>
        Interpreter.fromBuffer(bytes, options: options)..allocateTensors(),
    performanceConfig: PerformanceConfig.disabled,
  );
  final interpreters = pool.interpreters;
  for (var i = 0; i < pool.poolSize; i++) {
    await _runOnce(pool);
  }

  // Keeps the isolate alive until it is killed.
  ReceivePort();
  unawaited(pool.dispose());
  port.send(interpreters.every((i) => i.isDeleted));
}

/// Disposes a pool while its IsolateInterpreter is being created, then uses
/// the pool again. Reports what happened, or nothing if it cannot finish.
///
/// This isolate then ends by itself, but only if no IsolateInterpreter is left
/// open: the port of an open one keeps it alive.
Future<void> _disposeDuringIsolateCreation(
  (SendPort, Uint8List) message,
) async {
  final (port, model) = message;
  final interpreters = <Interpreter>[];
  final factoryEnded = Completer<void>();
  Future<Interpreter> factory(InterpreterOptions options, Delegate? _) async {
    final interpreter = Interpreter.fromBuffer(model, options: options)
      ..allocateTensors();
    interpreters.add(interpreter);
    if (!factoryEnded.isCompleted) factoryEnded.complete();
    return interpreter;
  }

  final pool = InterpreterPool();
  var error = 'none';
  final initialized = pool
      .initialize(factory, performanceConfig: PerformanceConfig.disabled)
      .then<void>(
        (_) {},
        onError: (Object e) {
          error = '$e';
        },
      );
  await factoryEnded.future;
  // Microtasks only: initialize goes on to create the isolate, and no message
  // from that isolate can be handled yet.
  for (var i = 0; i < 50; i++) {
    await null;
  }
  final aliveAtDispose = !interpreters.single.isDeleted;
  await pool.dispose();
  final released = interpreters.single.isDeleted;
  await initialized;
  final empty = !pool.isInitialized && pool.interpreters.isEmpty;

  await pool.initialize(factory, performanceConfig: PerformanceConfig.disabled);
  await _runOnce(pool);
  await pool.dispose();
  port.send((
    error: error,
    aliveAtDispose: aliveAtDispose,
    released: released,
    empty: empty,
  ));
}

/// Runs [_poolWorker] and kills its isolate as soon as it has answered.
Future<bool> _runAndKillWorker() async {
  final answer = ReceivePort();
  final exit = ReceivePort();
  final isolate = await Isolate.spawn(_poolWorker, (
    answer.sendPort,
    _modelBytes,
  ), onExit: exit.sendPort);
  final released = await answer.first as bool;
  isolate.kill(priority: Isolate.immediate);
  await exit.first;
  return released;
}

/// The result of `mallinfo2()`, ten counters of type size_t.
final class _MallInfo2 extends Struct {
  @Array(10)
  external Array<Size> counters;
}

/// Bytes in the C heap that are allocated and not yet freed.
///
/// Unlike the resident memory of the process, this does not count freed memory
/// that the allocator keeps for later.
int _liveHeapBytes() {
  final process = DynamicLibrary.process;
  if (Platform.isLinux) {
    final info = process()
        .lookupFunction<_MallInfo2 Function(), _MallInfo2 Function()>(
          'mallinfo2',
        )();
    // uordblks, in use in the arenas, and hblkhd, in blocks of their own.
    return info.counters[7] + info.counters[4];
  }
  final summary = calloc<Uint64>(5);
  try {
    if (Platform.isMacOS) {
      // malloc_statistics_t of all zones, size_in_use comes second.
      process().lookupFunction<
        Void Function(Pointer<Void>, Pointer<Uint64>),
        void Function(Pointer<Void>, Pointer<Uint64>)
      >('malloc_zone_statistics')(nullptr, summary);
      return summary[1];
    }
    // HEAP_SUMMARY: its size in bytes, then cbAllocated as the second field.
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final heap = kernel32.lookupFunction<IntPtr Function(), int Function()>(
      'GetProcessHeap',
    )();
    summary.cast<Uint32>().value = 5 * sizeOf<Uint64>();
    final succeeded = kernel32
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, Pointer<Uint64>),
          int Function(int, int, Pointer<Uint64>)
        >('HeapSummary')(heap, 0, summary);
    if (succeeded == 0) fail('HeapSummary failed');
    return summary[1];
  } finally {
    calloc.free(summary);
  }
}

void main() {
  for (final poolSize in [1, 3]) {
    test('an idle pool of $poolSize is released without an await', () async {
      final options = <InterpreterOptions>[];
      final pool = await _createPool(poolSize: poolSize, options: options);
      final interpreters = pool.interpreters;
      expect(interpreters, hasLength(poolSize));
      expect(options.map(_isDeleted), List.filled(poolSize, false));

      final disposed = pool.dispose();

      expect(interpreters.map((i) => i.isDeleted), everyElement(isTrue));
      expect(options.map(_isDeleted), List.filled(poolSize, true));
      expect(pool.isInitialized, isFalse);
      expect(pool.interpreters, isEmpty);
      await disposed;
    });
  }

  test('a killed worker isolate leaks nothing', () async {
    const warmUp = 4;
    const rounds = 16;
    for (var i = 0; i < warmUp; i++) {
      await _runAndKillWorker();
    }
    final before = _liveHeapBytes();

    final released = <bool>[
      for (var i = 0; i < rounds; i++) await _runAndKillWorker(),
    ];

    final grownMb = (_liveHeapBytes() - before) / (1024 * 1024);
    printOnFailure('grown by ${grownMb.toStringAsFixed(1)} MB');
    expect(released, everyElement(isTrue));
    // Two model copies of 16 MB per round make 512 MB when both leak. Without a
    // leak the live heap of the test process still moves by up to 5 MB.
    expect(grownMb, lessThan(16));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('dispose deletes the options, custom ops included', () async {
    final options = <InterpreterOptions>[];
    final registration = calloc<Uint8>(256);
    addTearDown(() => calloc.free(registration));

    for (var i = 0; i < 20; i++) {
      final pool = InterpreterPool(poolSize: 10);
      await pool.initialize(
        (slotOptions, _) async {
          options.add(slotOptions);
          return Interpreter.fromBuffer(
            _modelBytes,
            options: slotOptions
              ..addCustomOp(name: 'TestOp', registration: registration),
          );
        },
        performanceConfig: PerformanceConfig.disabled,
        useIsolateInterpreter: false,
      );
      await pool.dispose();
    }

    // Counted, not weighed: the live heap of the test process moves by up to
    // 5 MB for other reasons.
    expect(options, hasLength(200));
    expect(options.where((o) => !_isDeleted(o)), isEmpty);
  });

  test('a factory may delete its options itself', () async {
    final delegates = <Delegate?>[];
    final pool = InterpreterPool(poolSize: 2);
    await pool.initialize((options, delegate) async {
      delegates.add(delegate);
      final interpreter = Interpreter.fromBuffer(_modelBytes, options: options)
        ..allocateTensors();
      options.delete();
      return interpreter;
    }, performanceConfig: const PerformanceConfig.xnnpack());
    final interpreters = pool.interpreters;
    await _runOnce(pool);

    await pool.dispose();

    expect(interpreters.map((i) => i.isDeleted), everyElement(isTrue));
    for (final delegate in delegates) {
      expect(() => (delegate! as XNNPackDelegate).flags, throwsStateError);
    }
  });

  test('dispose waits for a callback that uses an interpreter', () async {
    final delegates = <Delegate?>[];
    final options = <InterpreterOptions>[];
    final pool = await _createPool(
      useIsolateInterpreter: false,
      performanceConfig: const PerformanceConfig.xnnpack(),
      delegates: delegates,
      options: options,
    );
    final interpreter = pool.interpreters.single;
    final delegate = delegates.single! as XNNPackDelegate;
    final started = Completer<void>();
    final resume = Completer<void>();

    final call = pool.withInterpreter((interpreter, _) async {
      started.complete();
      await resume.future;
      interpreter.runForMultipleInputs(_inputs(), _outputs());
      return 'ran';
    });
    await started.future;

    var disposeEnded = false;
    final disposed = pool.dispose().then((_) => disposeEnded = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(disposeEnded, isFalse);
    expect(interpreter.isDeleted, isFalse);
    expect(_isDeleted(options.single), isFalse);
    expect(() => delegate.flags, returnsNormally);

    resume.complete();
    expect(await call, 'ran');
    await disposed;
    expect(interpreter.isDeleted, isTrue);
    expect(_isDeleted(options.single), isTrue);
    expect(() => delegate.flags, throwsStateError);
  });

  test('dispose during an isolate run ends the run, then releases', () async {
    for (var round = 0; round < 10; round++) {
      final pool = await _createPool();
      final interpreter = pool.interpreters.single;
      final started = Completer<void>();
      late IsolateInterpreter isolateInterpreter;
      var deletedDuringCall = false;

      final call = pool.withInterpreter((interpreter, isolate) async {
        isolateInterpreter = isolate!;
        started.complete(_runStarted(isolate));
        final run = isolate.runForMultipleInputs(_inputs(), _outputs());
        try {
          await run;
        } finally {
          deletedDuringCall = interpreter.isDeleted;
        }
      });
      final callEnds = expectLater(call, throwsStateError);
      await started.future;

      await pool.dispose();

      await callEnds;
      expect(deletedDuringCall, isFalse);
      expect(interpreter.isDeleted, isTrue);
      expect(isolateInterpreter.state, IsolateInterpreterState.idle);
    }
  }, skip: Platform.isMacOS ? 'the pool makes no isolate on macOS' : false);

  test('a queued caller gets a StateError, not a closed interpreter', () async {
    final pool = await _createPool(useIsolateInterpreter: false);
    final started = Completer<void>();
    final resume = Completer<void>();
    var queuedRan = false;

    final first = pool.withInterpreter((_, _) async {
      started.complete();
      await resume.future;
    });
    await started.future;
    final queued = pool.withInterpreter((_, _) async => queuedRan = true);
    final queuedEnds = expectLater(queued, _throwsDisposed);

    final disposed = pool.dispose();
    resume.complete();

    await first;
    await queuedEnds;
    await disposed;
    expect(queuedRan, isFalse);
  });

  test('a call made just before dispose gets a StateError', () async {
    final pool = await _createPool();
    final call = pool.withInterpreter((_, _) async => 'ran');
    final callEnds = expectLater(call, _throwsDisposed);
    await pool.dispose();
    await callEnds;
  });

  test('withInterpreter throws once dispose has started', () async {
    final pool = await _createPool();
    final disposed = pool.dispose();
    await expectLater(
      pool.withInterpreter((_, _) async => 'ran'),
      throwsStateError,
    );
    await disposed;
    await expectLater(
      pool.withInterpreter((_, _) async => 'ran'),
      throwsStateError,
    );
  });

  test('dispose can be called again, and overlapping calls wait', () async {
    final pool = await _createPool(poolSize: 2, useIsolateInterpreter: false);
    final interpreters = pool.interpreters;
    final started = Completer<void>();
    final resume = Completer<void>();
    final call = pool.withInterpreter((_, _) async {
      started.complete();
      await resume.future;
    });
    await started.future;

    final first = pool.dispose();
    var secondEnded = false;
    final second = pool.dispose().then((_) => secondEnded = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(interpreters.map((i) => i.isDeleted), [false, true]);
    expect(secondEnded, isFalse);

    resume.complete();
    await Future.wait([call, first, second]);
    expect(interpreters.map((i) => i.isDeleted), everyElement(isTrue));
    await pool.dispose();
  });

  test('a callback that throws does not stop dispose', () async {
    final pool = await _createPool(useIsolateInterpreter: false);
    final interpreter = pool.interpreters.single;
    final started = Completer<void>();
    final resume = Completer<void>();
    final call = pool.withInterpreter<void>((_, _) async {
      started.complete();
      await resume.future;
      throw const FormatException('callback failed');
    });
    final callEnds = expectLater(call, throwsFormatException);
    await started.future;

    final disposed = pool.dispose();
    resume.complete();

    await callEnds;
    await disposed;
    expect(interpreter.isDeleted, isTrue);
  });

  test('an interpreter closed by the caller does not stop dispose', () async {
    final pool = await _createPool(poolSize: 3);
    final interpreters = pool.interpreters;
    interpreters.first.close();
    await pool.dispose();
    expect(interpreters.map((i) => i.isDeleted), everyElement(isTrue));
  });

  test('initialize on an initialized pool releases the old one', () async {
    final pool = await _createPool(poolSize: 2);
    final old = pool.interpreters;

    await pool.initialize(
      (options, _) async =>
          Interpreter.fromBuffer(_modelBytes, options: options)
            ..allocateTensors(),
      performanceConfig: PerformanceConfig.disabled,
    );

    expect(old.map((i) => i.isDeleted), everyElement(isTrue));
    expect(pool.interpreters, hasLength(2));
    await _runOnce(pool);
    await pool.dispose();
  });

  test('each delegate is released with its interpreter', () async {
    final delegates = <Delegate?>[];
    final pool = await _createPool(
      poolSize: 3,
      performanceConfig: const PerformanceConfig.xnnpack(),
      delegates: delegates,
    );
    final interpreters = pool.interpreters;
    expect(delegates.nonNulls, hasLength(3));

    final disposed = pool.dispose();

    expect(interpreters.map((i) => i.isDeleted), everyElement(isTrue));
    for (final delegate in delegates) {
      expect(() => (delegate! as XNNPackDelegate).flags, throwsStateError);
    }
    await disposed;
  });

  test('a failed initialize releases its delegates and interpreters', () async {
    final delegates = <Delegate?>[];
    final allOptions = <InterpreterOptions>[];
    final built = <Interpreter>[];
    final pool = InterpreterPool(poolSize: 3);

    await expectLater(
      pool.initialize((options, delegate) async {
        delegates.add(delegate);
        allOptions.add(options);
        if (built.length == 2) throw const FormatException('slot failed');
        final interpreter = Interpreter.fromBuffer(
          _modelBytes,
          options: options,
        );
        built.add(interpreter);
        return interpreter;
      }, performanceConfig: const PerformanceConfig.xnnpack()),
      throwsFormatException,
    );

    expect(pool.isInitialized, isFalse);
    expect(built.map((i) => i.isDeleted), [true, true]);
    expect(allOptions.map(_isDeleted), [true, true, true]);
    expect(delegates, hasLength(3));
    for (final delegate in delegates) {
      expect(() => (delegate! as XNNPackDelegate).flags, throwsStateError);
    }
  });

  group('dispose during initialize', () {
    for (final (poolSize, holdAt) in [(1, 1), (3, 1), (3, 2)]) {
      test('waits for factory $holdAt of $poolSize, then releases', () async {
        final factory = _HeldFactory(holdAt: holdAt);
        final pool = InterpreterPool(poolSize: poolSize);
        final initialized = pool.initialize(
          factory.call,
          performanceConfig: const PerformanceConfig.xnnpack(),
        );
        final initializeEnds = expectLater(initialized, _throwsDisposed);
        await factory.started.future;

        var disposeEnded = false;
        final disposed = pool.dispose().then((_) => disposeEnded = true);
        expect(pool.isInitialized, isFalse);
        expect(pool.interpreters, isEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(disposeEnded, isFalse);
        expect(factory.delegates, hasLength(holdAt));
        expect(() => factory.delegates.last.flags, returnsNormally);
        expect(factory.options.map(_isDeleted), [
          for (var i = 1; i <= holdAt; i++) i < holdAt,
        ]);
        expect(factory.interpreters.map((i) => i.isDeleted), [
          for (var i = 1; i < holdAt; i++) true,
        ]);

        factory.resume.complete();
        await disposed;

        // No further slot was built, and nothing is left of these.
        expect(factory.interpreters, hasLength(holdAt));
        expect(
          factory.interpreters.map((i) => i.isDeleted),
          everyElement(isTrue),
        );
        expect(factory.options.map(_isDeleted), List.filled(holdAt, true));
        expect(factory.delegates, hasLength(holdAt));
        for (final delegate in factory.delegates) {
          expect(() => delegate.flags, throwsStateError);
        }
        await initializeEnds;
        expect(pool.isInitialized, isFalse);
        expect(pool.interpreters, isEmpty);

        await pool.initialize(
          _HeldFactory(holdAt: 0).call,
          performanceConfig: const PerformanceConfig.xnnpack(),
        );
        expect(pool.interpreters, hasLength(poolSize));
        await _runOnce(pool);
        await pool.dispose();
      });
    }

    test('closes an IsolateInterpreter that was being created', () async {
      final answer = ReceivePort();
      final exit = ReceivePort();
      final isolate = await Isolate.spawn(_disposeDuringIsolateCreation, (
        answer.sendPort,
        _modelBytes,
      ), onExit: exit.sendPort);
      addTearDown(() {
        isolate.kill(priority: Isolate.immediate);
        answer.close();
        exit.close();
      });

      expect(await answer.first.timeout(const Duration(seconds: 30)), (
        error: 'Bad state: InterpreterPool was disposed during initialize().',
        aliveAtDispose: true,
        released: true,
        empty: true,
      ));
      await exit.first.timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('an IsolateInterpreter is still open'),
      );
    }, skip: Platform.isMacOS ? 'the pool makes no isolate on macOS' : false);

    test('without an await leaves no unhandled error', () async {
      final errors = <Object>[];
      final factory = _HeldFactory(holdAt: 2);
      final pool = InterpreterPool(poolSize: 3);
      Object? thrown;
      await runZonedGuarded(() async {
        final initialized = pool
            .initialize(
              factory.call,
              performanceConfig: const PerformanceConfig.xnnpack(),
            )
            .then<void>(
              (_) {},
              onError: (Object e) {
                thrown = e;
              },
            );
        await factory.started.future;
        unawaited(pool.dispose());
        factory.resume.complete();
        await initialized;
        await pumpEventQueue();
      }, (error, _) => errors.add(error));

      expect(errors, isEmpty);
      expect('$thrown', contains('disposed during initialize'));
      expect(
        factory.interpreters.map((i) => i.isDeleted),
        everyElement(isTrue),
      );
    });

    test('does not undo an initialize started after it', () async {
      final factory = _HeldFactory();
      final pool = InterpreterPool();
      final first = pool.initialize(
        factory.call,
        performanceConfig: PerformanceConfig.disabled,
        useIsolateInterpreter: false,
      );
      final firstEnds = expectLater(first, _throwsDisposed);
      await factory.started.future;
      final disposed = pool.dispose();

      final second = _HeldFactory(holdAt: 0);
      await pool.initialize(
        second.call,
        performanceConfig: PerformanceConfig.disabled,
        useIsolateInterpreter: false,
      );
      factory.resume.complete();
      await firstEnds;
      await disposed;

      expect(factory.interpreters.single.isDeleted, isTrue);
      expect(pool.interpreters, second.interpreters);
      expect(pool.isInitialized, isTrue);
      await _runOnce(pool);
      await pool.dispose();
      expect(second.interpreters.single.isDeleted, isTrue);
    });

    test('also ends an initialize that is releasing the old pool', () async {
      final pool = await _createPool(useIsolateInterpreter: false);
      final started = Completer<void>();
      final resume = Completer<void>();
      final call = pool.withInterpreter((_, _) async {
        started.complete();
        await resume.future;
      });
      await started.future;

      final factory = _HeldFactory(holdAt: 0);
      final initialized = pool.initialize(factory.call);
      final initializeEnds = expectLater(initialized, _throwsDisposed);
      final disposed = pool.dispose();
      resume.complete();

      await Future.wait([call, disposed]);
      await initializeEnds;
      expect(factory.interpreters, isEmpty);
      expect(pool.isInitialized, isFalse);
    });
  });

  test('overlapping initialize calls do not share slots', () async {
    final slow = _HeldFactory();
    final fast = _HeldFactory(holdAt: 0);
    final pool = InterpreterPool();
    final slowEnds = pool.initialize(
      slow.call,
      performanceConfig: PerformanceConfig.disabled,
      useIsolateInterpreter: false,
    );
    await slow.started.future;
    await pool.initialize(
      fast.call,
      performanceConfig: PerformanceConfig.disabled,
      useIsolateInterpreter: false,
    );
    for (var i = 0; i < 2; i++) {
      await _runOnce(pool);
    }
    slow.resume.complete();
    await slowEnds;
    await _runOnce(pool);

    await pool.dispose();
    expect(slow.interpreters.single.isDeleted, isTrue);
    expect(fast.interpreters.single.isDeleted, isTrue);
  });
}
