@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_manifest.dart';

/// Two providers (the documented pattern makes one per call) that start the
/// same download in the same turn of the event loop: one gets the resumable
/// `.part` file, the other a part of its own, and both end with the file.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late int requests;

  setUpAll(() {
    ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('model_same_turn_');
    requests = 0;
  });

  tearDown(() => directory.delete(recursive: true));

  TestModels models(String cacheDirectory) => TestModels.download(
    cacheDirectory: cacheDirectory,
    fetcher: FakeFetcher((uri) async {
      requests++;
      return fakeResponse(testFiles[uri.pathSegments.last]!, 200);
    }),
  );

  List<String> folder(Directory directory) =>
      directory
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList()
        ..sort();

  test('loadFile from two providers at once: both get the file', () async {
    for (var round = 0; round < 20; round++) {
      final cache = Directory(
        '${directory.path}${Platform.pathSeparator}$round',
      );
      requests = 0;
      final paths = await Future.wait([
        models(cache.path).loadFile('a.tflite'),
        models(cache.path).loadFile('a.tflite'),
      ]);
      expect(paths[0], paths[1], reason: 'round $round');
      expect(File(paths[0]).readAsBytesSync(), testFiles['a.tflite']);
      // At most the one duplicate download; no part, record or claim left.
      expect(requests, inInclusiveRange(1, 2), reason: 'round $round');
      expect(folder(cache), ['a.tflite', 'a.tflite.verified']);
    }
  });

  test('load and download from several providers at once', () async {
    final results = await Future.wait<Object?>([
      models(directory.path).load('b.tflite'),
      models(directory.path).download(['b.tflite', 'a.tflite']),
      models(directory.path).loadFile('b.tflite'),
      models(directory.path).load('a.tflite'),
    ]);
    expect(results[0], testFiles['b.tflite']);
    expect(results[3], testFiles['a.tflite']);
    expect(
      File(results[2]! as String).readAsBytesSync(),
      testFiles['b.tflite'],
    );
    // Each provider downloads a file at most once.
    expect(requests, inInclusiveRange(2, 5));
    expect(folder(directory), [
      'a.tflite',
      'a.tflite.verified',
      'b.tflite',
      'b.tflite.verified',
    ]);
  });
}
