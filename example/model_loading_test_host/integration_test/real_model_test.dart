import 'dart:async';
import 'dart:convert';

import 'package:demo_models/manifest.dart' show demoModelServer;
import 'package:flutter/foundation.dart';
import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';

import 'support/files_web.dart' if (dart.library.io) 'support/files_io.dart';

/// One large real model through the model loading core, on a device or in
/// a browser: how much memory the download takes, and how many bytes a cut
/// and resumed download sends.
///
/// The demo model server serves the model from disk at a fast home
/// connection's speed (`serve_models.dart --real FILE --real-rate 40`, see
/// README.md), and the build names it:
///
///     --dart-define=REAL_MODEL=<file name>
///     --dart-define=REAL_MODEL_SIZE=<bytes>
///     --dart-define=REAL_MODEL_SHA256=<hex>
///
/// Without any of them the test is skipped; with only some of them it
/// fails. It prints one line starting with `REAL_MODEL ` with the numbers as
/// JSON, and records them for the web driver.
const String realName = String.fromEnvironment('REAL_MODEL');
const int realSize = int.fromEnvironment('REAL_MODEL_SIZE');
const String realSha256 = String.fromEnvironment('REAL_MODEL_SHA256');

/// The most the process may grow while the model downloads to disk from a
/// paced host. Unpaced over the loopback interface (150 MB/s and more) the
/// garbage collector lets the heap grow further, by about as much again,
/// whatever the file's size: the test records that number too.
const int maxGrowthBytes = 100 << 20;

const String package = 'real_model_test';

ModelManifest get realManifest => ModelManifest(
  package: package,
  modelsClass: 'RealModels',
  bundledDirectory: 'assets/$package/models',
  files: [
    ModelFile(
      name: realName,
      sizeBytes: realSize,
      sha256: realSha256,
      description: 'The real model the check downloads.',
      package: package,
      version: 'models-real',
      nativeHosts: const [
        ModelHost(
          id: 'primary',
          label: 'Primary',
          base: '$demoModelServer/primary',
        ),
      ],
      webHosts: const [
        ModelHost(
          id: 'primary',
          label: 'Primary',
          base: '$demoModelServer/primary',
        ),
      ],
    ),
  ],
  usage: const ModelUsage(triggers: ['RealModel'], baseFiles: [realName]),
);

class RealModelException extends ModelException {
  const RealModelException({
    required super.reason,
    required super.file,
    required super.message,
    super.attempts,
  });
}

class RealModels extends ModelProvider {
  RealModels.download({super.hosts, super.fetcher, super.onCacheWriteFailed})
    : super.download(realManifest);

  @override
  RealModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  }) => RealModelException(
    reason: reason,
    file: file,
    attempts: attempts,
    message: message,
  );
}

/// A fetcher for code that must not use the network.
class _NoNetworkFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) =>
      throw StateError('Unexpected request: $uri');
}

Future<Map<String, int>> _sent() async {
  final response = await http.get(Uri.parse('$demoModelServer/sent'));
  return (jsonDecode(response.body) as Map).cast<String, int>();
}

Future<Map<String, List<String>>> _ranges() async {
  final response = await http.get(Uri.parse('$demoModelServer/ranges'));
  return {
    for (final MapEntry(:key, :value)
        in (jsonDecode(response.body) as Map).entries)
      key as String: (value as List).cast<String>(),
  };
}

Future<void> _reset() => http.get(Uri.parse('$demoModelServer/reset'));

/// Samples the resident set size every 50 ms until stopped.
class _RssSampler {
  _RssSampler() : baseline = currentRss() {
    peak = baseline;
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) => sample());
  }

  final int baseline;
  late int peak;
  late final Timer _timer;

  void sample() {
    final now = currentRss();
    if (now > peak) peak = now;
  }

  int stop() {
    sample();
    _timer.cancel();
    return peak - baseline;
  }
}

double _mb(int bytes) => (bytes / (1 << 20) * 10).round() / 10;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final numbers = <String, Object?>{};
  String? failure;

  tearDown(() {
    binding.reportData = {'real': numbers, 'error': failure};
  });

  testWidgets(
    'a real model downloads in bounded memory and resumes',
    (tester) async {
      try {
        await _check(numbers);
      } on Object catch (error, stack) {
        failure = '$error\n$stack';
        rethrow;
      } finally {
        // ignore: avoid_print
        print('REAL_MODEL ${jsonEncode(numbers)}');
      }
    },
    skip: realName.isEmpty && realSize == 0 && realSha256.isEmpty,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

Future<void> _check(Map<String, Object?> numbers) async {
  expect(
    realName.isNotEmpty && realSize > 0 && realSha256.isNotEmpty,
    isTrue,
    reason:
        'REAL_MODEL, REAL_MODEL_SIZE and REAL_MODEL_SHA256 must all be '
        'given: "$realName", $realSize, "$realSha256"',
  );
  ModelProvider.debugRetryDelay = const Duration(milliseconds: 100);
  numbers['platform'] = kIsWeb ? 'web' : defaultTargetPlatform.name;
  numbers['file'] = realName;
  numbers['sizeBytes'] = realSize;

  // The server has the file: one byte from its end.
  final probe = await http.get(
    Uri.parse('$demoModelServer/primary/$realName'),
    headers: {'Range': 'bytes=${realSize - 1}-'},
  );
  expect(probe.statusCode, 206, reason: 'the server does not serve $realName');
  await _reset();

  final writeFailures = <String>[];
  final models = RealModels.download(
    onCacheWriteFailed: (file, error) => writeFailures.add('$file: $error'),
  );
  await models.clearCache();

  if (filesOnDisk) {
    // 1. The whole download, streamed to disk.
    var events = 0;
    final timeline = <double>[0];
    final sampler = _RssSampler();
    final clock = Stopwatch()..start();
    final path = await models.loadFile(
      realName,
      onProgress: (event) {
        events++;
        sampler.sample();
        // The RSS at every tenth of the file: growth that follows the
        // file's size would show here.
        final tenth = (event.fraction * 10).floor();
        if (tenth > timeline.length - 1) {
          timeline.add(_mb(currentRss() - sampler.baseline));
        }
      },
    );
    final downloadMs = clock.elapsedMilliseconds;
    final growth = sampler.stop();
    numbers['downloadMs'] = downloadMs;
    numbers['baselineRssMB'] = _mb(sampler.baseline);
    numbers['peakRssMB'] = _mb(sampler.peak);
    numbers['growthMB'] = _mb(growth);
    numbers['progressEvents'] = events;
    numbers['growthByTenthMB'] = timeline;
    expect(growth, lessThan(maxGrowthBytes), reason: 'RSS growth');
    // At most one event per 0.5 % or per 100 ms, plus the last.
    expect(events, lessThanOrEqualTo(200 + downloadMs ~/ 100 + 5));
    if (isMobile) {
      expect(path, startsWith('${await applicationSupportPath()}/'));
    }
    numbers['path'] = path;

    // 2. A verified file is not hashed again.
    clock.reset();
    final offline = RealModels.download(fetcher: _NoNetworkFetcher());
    expect(await offline.loadFile(realName), path);
    numbers['stampedReloadMs'] = clock.elapsedMilliseconds;

    // 3. Cut at half, then resumed.
    await models.clearCache();
    await _reset();
    final cut = RealModels.download(hosts: ['$demoModelServer/cutonce']);
    final cutSampler = _RssSampler();
    clock.reset();
    expect(await cut.loadFile(realName), path);
    numbers['resumeMs'] = clock.elapsedMilliseconds;
    numbers['resumeGrowthMB'] = _mb(cutSampler.stop());
    final resumeSent = (await _sent())['/cutonce/$realName'] ?? 0;
    final resumeRanges = (await _ranges())['/cutonce/$realName'];

    // 4. As fast as the loopback interface goes: recorded, not checked.
    await models.clearCache();
    final unpaced = RealModels.download(hosts: ['$demoModelServer/unpaced']);
    final unpacedSampler = _RssSampler();
    clock.reset();
    await unpaced.loadFile(
      realName,
      onProgress: (_) => unpacedSampler.sample(),
    );
    numbers['unpacedMs'] = clock.elapsedMilliseconds;
    numbers['unpacedGrowthMB'] = _mb(unpacedSampler.stop());
    _checkResume(numbers, resumeSent, resumeRanges);
  } else {
    // The web keeps the file in memory and in Cache Storage (128 MiB
    // parts). Cut at half, then resumed.
    final cut = RealModels.download(
      hosts: ['$demoModelServer/cutonce'],
      onCacheWriteFailed: (file, error) => writeFailures.add('$file: $error'),
    );
    final clock = Stopwatch()..start();
    var events = 0;
    await cut.download([realName], onProgress: (_) => events++);
    numbers['resumeMs'] = clock.elapsedMilliseconds;
    numbers['progressEvents'] = events;
    numbers['cacheWriteFailures'] = writeFailures;
    expect(writeFailures, isEmpty, reason: 'Cache Storage write');

    // From Cache Storage, without the network.
    clock.reset();
    final offline = RealModels.download(fetcher: _NoNetworkFetcher());
    final bytes = await offline.load(realName);
    expect(bytes.length, realSize);
    numbers['cachedLoadMs'] = clock.elapsedMilliseconds;
    final path = '/cutonce/$realName';
    _checkResume(numbers, (await _sent())[path] ?? 0, (await _ranges())[path]);
  }
  await models.clearCache();
}

/// Checks that the cut download was resumed once, with every byte sent once.
void _checkResume(
  Map<String, Object?> numbers,
  int sent,
  List<String>? ranges,
) {
  numbers['resumeRanges'] = ranges;
  numbers['resumeSentRatio'] = (sent / realSize * 1000).round() / 1000;
  expect(ranges, ['-', 'bytes=${realSize ~/ 2}-']);
  expect(sent, realSize, reason: 'every byte sent once');
}
