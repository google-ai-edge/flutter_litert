import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_litert/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// On-device coverage for [InterpreterOptions.errorReporter]
/// (`TfLiteInterpreterOptionsSetErrorReporter`).
///
/// The reporter goes through flutter_litert's native helper library
/// (tflite_custom_ops), which the app bundles, so these run in a real app
/// process. Each test makes the runtime report an error with a format
/// argument: a SignatureRunner lookup of an input name the signature does not
/// have, which signature_runner.cc reports as "Input name %s was not found".
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Uint8List modelBytes;

  setUpAll(() async {
    // simple_model.tflite has one signature, serving_default.
    modelBytes = (await rootBundle.load(
      'assets/simple_model.tflite',
    )).buffer.asUint8List();
  });

  /// Makes [interpreter] report "Input name [name] was not found".
  void reportMissingInput(Interpreter interpreter, String name) {
    final runner = interpreter.getSignatureRunner('serving_default');
    try {
      expect(() => runner.getInputTensor(name), throwsArgumentError);
    } finally {
      runner.close();
    }
  }

  /// Waits until [messages] holds [count] messages; delivery is asynchronous.
  Future<void> waitForMessages(List<String> messages, int count) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (messages.length < count && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(messages, hasLength(count));
  }

  test('defaults to null', () {
    final options = InterpreterOptions();
    addTearDown(options.delete);
    expect(options.errorReporter, isNull);
  });

  test('receives the formatted runtime error', () async {
    final messages = <String>[];
    void reporter(String message) => messages.add(message);
    final options = InterpreterOptions()..errorReporter = reporter;
    expect(options.errorReporter, same(reporter));
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    addTearDown(() {
      interpreter.close();
      options.delete();
    });

    reportMissingInput(interpreter, 'no_such_input');
    await waitForMessages(messages, 1);
    expect(messages.single, 'Input name no_such_input was not found');
  });

  test('delivers messages in order', () async {
    final messages = <String>[];
    final options = InterpreterOptions()..errorReporter = messages.add;
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    addTearDown(() {
      interpreter.close();
      options.delete();
    });

    for (var i = 0; i < 20; i++) {
      reportMissingInput(interpreter, 'missing_$i');
    }
    await waitForMessages(messages, 20);
    expect(messages, [
      for (var i = 0; i < 20; i++) 'Input name missing_$i was not found',
    ]);
  });

  test('keeps working after the options are deleted', () async {
    final messages = <String>[];
    final options = InterpreterOptions()..errorReporter = messages.add;
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    addTearDown(interpreter.close);
    options.delete();

    reportMissingInput(interpreter, 'after_delete');
    await waitForMessages(messages, 1);
    expect(messages.single, 'Input name after_delete was not found');
  });

  test('reaches the setting isolate from another isolate', () async {
    final messages = <String>[];
    final options = InterpreterOptions()..errorReporter = messages.add;
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    addTearDown(() {
      interpreter.close();
      options.delete();
    });

    await _reportFromIsolate(interpreter.address, 'from_isolate');
    await waitForMessages(messages, 1);
    expect(messages.single, 'Input name from_isolate was not found');
  });

  test('setting null restores the default reporter', () async {
    final messages = <String>[];
    final options = InterpreterOptions()
      ..errorReporter = messages.add
      ..errorReporter = null;
    expect(options.errorReporter, isNull);
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    addTearDown(() {
      interpreter.close();
      options.delete();
    });

    reportMissingInput(interpreter, 'unreported');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(messages, isEmpty);
  });

  test('copyWithoutDelegates keeps the reporter', () async {
    final messages = <String>[];
    final options = InterpreterOptions()..errorReporter = messages.add;
    final copy = options.copyWithoutDelegates();
    options.delete();
    expect(copy.errorReporter, isNotNull);
    final interpreter = Interpreter.fromBuffer(modelBytes, options: copy);
    addTearDown(() {
      interpreter.close();
      copy.delete();
    });

    reportMissingInput(interpreter, 'copied');
    await waitForMessages(messages, 1);
    expect(messages.single, 'Input name copied was not found');
  });
}

/// Makes the interpreter at [address] report a missing input [name] from a
/// new isolate. Top level, so the isolate's closure captures only its
/// arguments.
Future<void> _reportFromIsolate(int address, String name) => Isolate.run(() {
  final remote = Interpreter.fromAddress(address);
  final runner = remote.getSignatureRunner('serving_default');
  try {
    runner.getInputTensor(name);
  } on ArgumentError {
    // Expected: the signature has no such input.
  } finally {
    runner.close();
  }
});
