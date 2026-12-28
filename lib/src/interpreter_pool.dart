import 'dart:async';

import 'native/interpreter.dart';
import 'native/interpreter_options.dart';
import 'native/delegate.dart';
import 'native/isolate_interpreter.dart';
import 'interpreter_factory.dart';
import 'isolate_interpreter_state.dart';
import 'performance_config.dart';
import 'round_robin_pool.dart';

/// Factory function to create and configure an [Interpreter] for one pool slot.
///
/// Receives [InterpreterOptions] (with delegate pre-embedded) and the raw
/// [Delegate] (nullable, for informational use). The pool deletes both once the
/// interpreter is closed, and creates the [IsolateInterpreter] itself.
typedef InterpreterCreator =
    Future<Interpreter> Function(
      InterpreterOptions options,
      Delegate? delegate,
    );

/// A round-robin pool of [Interpreter] instances with per-slot serialization locks.
///
/// Supports Android, iOS, macOS, Windows, and Linux only. Import
/// `package:flutter_litert/native.dart` from native-only code to use this API.
///
/// Each slot has its own [Future]-chain lock so concurrent callers are
/// serialized per-interpreter rather than globally, enabling parallel inference
/// across multiple pool slots while preventing XNNPACK thread contention.
///
/// Usage:
/// ```dart
/// import 'package:flutter_litert/native.dart';
///
/// final pool = InterpreterPool(poolSize: 3);
/// await pool.initialize(
///   (options, _) async {
///     final interp = await Interpreter.fromAsset('model.tflite', options: options);
///     interp.resizeInputTensor(0, [1, 224, 224, 3]);
///     interp.allocateTensors();
///     return interp;
///   },
///   performanceConfig: PerformanceConfig(),
/// );
///
/// final result = await pool.withInterpreter((interp, iso) async {
///   // run inference ...
/// });
///
/// await pool.dispose();
/// ```
class InterpreterPool {
  final int poolSize;

  RoundRobinPool<_Slot>? _pool;
  final List<_Slot> _slots = [];
  bool _isInitialized = false;

  /// How often [dispose] was called, so [initialize] can tell that it was.
  int _disposals = 0;

  /// Ends when every dispose so far has ended. Never fails.
  Future<void> _disposed = Future.value();

  InterpreterPool({int poolSize = 1}) : poolSize = poolSize.clamp(1, 10);

  bool get isInitialized => _isInitialized;

  /// All interpreters in the pool, in creation order.
  ///
  /// Useful for consumers that need to associate per-slot state (e.g.,
  /// pre-allocated buffers) with each interpreter via a map.
  List<Interpreter> get interpreters =>
      List.unmodifiable(_slots.map((slot) => slot.interpreter).nonNulls);

  /// Initializes the pool by calling [factory] once per slot.
  ///
  /// If already initialized, disposes all resources first.
  /// [IsolateInterpreter] is created automatically when no delegate is used,
  /// except on macOS where shared-interpreter isolate execution is disabled.
  ///
  /// All-or-nothing: if any slot fails, every interpreter, isolate and delegate
  /// already built by this call is released before the error propagates, so a
  /// failed [initialize] leaves the pool as empty as it started. Without that,
  /// retrying (the natural response to a transient failure) would accumulate
  /// the earlier attempt's interpreters, because the dispose-first branch above
  /// is keyed on [_isInitialized], which a failed call never sets.
  ///
  /// Throws a [StateError] if [dispose] is called before this has ended.
  Future<void> initialize(
    InterpreterCreator factory, {
    PerformanceConfig? performanceConfig,
    bool useIsolateInterpreter = true,
  }) async {
    final oldDisposed = _isInitialized ? dispose() : null;
    final disposals = _disposals;
    void checkNotDisposed() {
      if (_disposals != disposals) {
        throw StateError('InterpreterPool was disposed during initialize().');
      }
    }

    if (oldDisposed != null) {
      await oldDisposed;
      checkNotDisposed();
    }

    // Only what this call builds. _slots can also hold those of another call.
    final slots = <_Slot>[];
    try {
      for (int i = 0; i < poolSize; i++) {
        final (options, delegate) = InterpreterFactory.create(
          performanceConfig,
        );
        final slot = _Slot(options, delegate);
        slots.add(slot);
        _slots.add(slot);
        await slot.build(factory, useIsolateInterpreter: useIsolateInterpreter);
        checkNotDisposed();
      }
    } catch (_) {
      // Releases whatever each slot holds, including the failing slot's
      // options and delegate (created before its interpreter).
      _slots.removeWhere(slots.contains);
      await _release(slots);
      rethrow;
    }

    _pool = RoundRobinPool(slots);
    _isInitialized = true;
  }

  /// Runs [fn] with exclusive access to one interpreter, selected round-robin.
  ///
  /// Callers are serialized per slot, different slots can run concurrently.
  /// A caller still waiting for its turn when [dispose] is called gets a
  /// [StateError].
  Future<T> withInterpreter<T>(
    Future<T> Function(Interpreter, IsolateInterpreter?) fn,
  ) async {
    final pool = _pool;
    if (pool == null || pool.isEmpty) {
      throw StateError('InterpreterPool is empty. Call initialize() first.');
    }
    return pool.withItem((slot) => slot.use(fn));
  }

  /// Disposes all interpreters, isolates, and delegates.
  ///
  /// Idle interpreters are released before this returns, so nothing leaks when
  /// a caller cannot await it, such as a synchronous dispose() in a worker
  /// isolate that is about to end.
  ///
  /// An interpreter in use by [withInterpreter] is released when its callback
  /// ends. Its [IsolateInterpreter], if any, is closed at once, so a run in
  /// progress throws a [StateError]. An interpreter that [initialize] is still
  /// creating is released when its factory ends, and [initialize] throws a
  /// [StateError].
  ///
  /// Do not await this inside such a callback or factory: each would wait for
  /// the other.
  Future<void> dispose() {
    final slots = List.of(_slots);
    _slots.clear();
    _pool = null;
    _isInitialized = false;
    _disposals++;
    return _release(slots);
  }

  /// Releases [slots], and waits for every release that started earlier.
  Future<void> _release(List<_Slot> slots) {
    final released = Future.wait([
      _disposed,
      for (final slot in slots) slot.release(),
    ]);
    _disposed = released.then((_) {}, onError: (_) {});
    return released;
  }
}

/// One interpreter of the pool with everything that belongs to it.
class _Slot {
  _Slot(this.options, this.delegate);

  final InterpreterOptions options;
  final Delegate? delegate;
  Interpreter? interpreter;
  IsolateInterpreter? isolate;

  /// Set when [release] was called.
  Future<void>? _releasing;

  /// Completes when the factory or callback now using this slot ends, null
  /// when idle.
  Completer<void>? _use;

  /// Creates the interpreter and its isolate, or stops early when released.
  Future<void> build(
    InterpreterCreator factory, {
    required bool useIsolateInterpreter,
  }) => _hold(() async {
    final built = interpreter = await factory(options, delegate);
    if (_releasing != null) return;
    isolate = await InterpreterFactory.createIsolateIfNeeded(
      built,
      delegate,
      useIsolateInterpreter: useIsolateInterpreter,
    );
  });

  Future<T> use<T>(
    Future<T> Function(Interpreter, IsolateInterpreter?) fn,
  ) async {
    if (_releasing != null) {
      throw StateError('InterpreterPool was disposed while a call was queued.');
    }
    return _hold(() => fn(interpreter!, isolate));
  }

  /// Runs [fn], and keeps [release] from freeing anything until it ends.
  Future<T> _hold<T>(Future<T> Function() fn) async {
    final use = _use = Completer<void>();
    try {
      return await fn();
    } finally {
      _use = null;
      use.complete();
    }
  }

  Future<void> release() => _releasing ??= _release();

  /// Releases the slot, with no await before the native memory is freed unless
  /// the slot is in use.
  ///
  /// An isolate can be killed as soon as it awaits, and a killed isolate never
  /// runs the rest of this method.
  Future<void> _release() async {
    if (_use != null || isolate?.state == IsolateInterpreterState.loading) {
      // Closing the isolate comes first: it ends a run the callback waits for.
      await isolate?.close();
      await _use?.future;
      // One that build() was still creating.
      await isolate?.close();
    }
    final isolateClosed = isolate?.close();
    // The factory's caller may have closed its interpreter already.
    if (interpreter?.isDeleted == false) interpreter!.close();
    _deleteOptions();
    delegate?.delete();
    await isolateClosed;
  }

  /// Only once the interpreter is closed: it uses the names of the custom ops
  /// that the factory added to the options, and those are freed with them.
  void _deleteOptions() {
    try {
      options.delete();
    } on StateError {
      // The factory has already deleted them.
    }
  }
}
