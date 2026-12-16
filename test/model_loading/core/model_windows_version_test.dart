@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_litert/src/model_loading/model_windows_version.dart';
import 'package:flutter_test/flutter_test.dart';

/// The version resource reader behind the pre-4.5.0 Windows cache folder.
void main() {
  test('reads the names of a system file', () {
    final system = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final (company, product) = readWindowsVersionNames(
      '$system\\System32\\kernel32.dll',
    );
    expect(company, 'Microsoft Corporation');
    expect(product, contains('Windows'));
  });

  test('a missing file gives no names', () {
    expect(readWindowsVersionNames(r'C:\no\such\file.exe'), (null, null));
  });

  test('the running executable does not throw', () {
    readWindowsVersionNames(Platform.resolvedExecutable);
  });
}
