import 'dart:convert';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';
import 'package:integration_test/common.dart';

/// The driver of `flutter drive` (the web run of the integration test).
///
/// Unlike `integrationDriver`, it writes the data the test recorded
/// (`build/integration_response_data.json`) whether the tests passed or
/// not, and prints the errors the test caught: a profile build reports
/// failure details as empty strings, and a drive prints no test names.
Future<void> main() async {
  final driver = await FlutterDriver.connect();
  final response = Response.fromJson(
    await driver.requestData(null, timeout: const Duration(minutes: 20)),
  );
  await driver.close();

  final data = response.data ?? const <String, dynamic>{};
  File('build/integration_response_data.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));

  final results = (data['results'] as Map?) ?? const {};
  final errors = (data['errors'] as Map?) ?? const {};
  stdout.writeln('${results.length} tests ran.');
  for (final MapEntry(:key, :value) in errors.entries) {
    stdout.writeln('FAILED: $key\n$value\n');
  }
  if (response.allTestsPassed) {
    stdout.writeln('All tests passed.');
  } else {
    stdout.writeln('Failure Details:\n${response.formattedFailureDetails}');
    exitCode = 1;
  }
}
