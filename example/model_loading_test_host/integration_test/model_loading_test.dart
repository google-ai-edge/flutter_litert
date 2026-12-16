import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:demo_models/demo_models.dart';
import 'package:demo_models/manifest.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_litert/model_loading.dart'
    show ModelFetchResponse, ModelFetcher, ModelProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';

import 'support/demo_server_web.dart'
    if (dart.library.io) 'support/demo_server_io.dart';
import 'support/files_web.dart' if (dart.library.io) 'support/files_io.dart';

/// flutter_litert's model loading core, end to end on a device or in a
/// browser: the four modes, the custom loader, the error reasons, the
/// fallback from one host to the next, the large-model paths of core 3.3
/// (resuming a cut download, loadFile and importFile), hosts that redirect
/// or hide `Content-Range`, and the two timeouts.
///
/// The model files are the generated demo files of the `demo_models`
/// package, served by its local server (see README.md). Before the app is
/// built, `dart run demo_models:download_models` bundles some of them;
/// `--dart-define=BUNDLED=...` says which:
/// - `auto` (the default): what the command chose by scanning lib/ (mode A).
/// - `chosen`: `--models demo_base.bin` (mode B).
const String bundledBy = String.fromEnvironment(
  'BUNDLED',
  defaultValue: 'auto',
);

const String base = 'demo_base.bin';
const String extra = 'demo_extra.bin';
const String large = 'demo_large.bin';
const String small = 'demo_small.bin';
const String unused = 'demo_unused.bin';

const String primary = '$demoModelServer/primary';
const String mirror = '$demoModelServer/mirror';

/// A local port nothing listens on (browsers refuse it outright).
const String unreachable = 'http://127.0.0.1:9/models';

List<String> get bundledFiles =>
    bundledBy == 'chosen' ? const [base] : const [base, extra, small];

List<String> get unbundledFiles => [
  for (final file in DemoModels.files)
    if (!bundledFiles.contains(file.name)) file.name,
];

int sizeOf(String file) =>
    DemoModels.files.singleWhere((f) => f.name == file).sizeBytes;

String sha256Of(String file) =>
    DemoModels.files.singleWhere((f) => f.name == file).sha256;

void expectModelBytes(String file, Uint8List bytes) {
  expect(bytes.length, sizeOf(file), reason: file);
  expect(sha256.convert(bytes).toString(), sha256Of(file), reason: file);
}

/// The file requests the server has seen since the last reset, per path,
/// and the preflight requests of a browser under `OPTIONS <path>`.
Future<Map<String, int>> serverRequests() async {
  final response = await http.get(Uri.parse('$demoModelServer/requests'));
  return (jsonDecode(response.body) as Map).cast<String, int>();
}

Future<void> resetServer() => http.get(Uri.parse('$demoModelServer/reset'));

/// Lets go of the requests the server's slowheaders and stall hosts hold.
Future<void> releaseServer() => http.get(Uri.parse('$demoModelServer/release'));

/// The `Range` header of every file request since the last reset, per path.
Future<Map<String, List<String>>> serverRanges() async {
  final response = await http.get(Uri.parse('$demoModelServer/ranges'));
  return {
    for (final MapEntry(:key, :value)
        in (jsonDecode(response.body) as Map).entries)
      key as String: (value as List).cast<String>(),
  };
}

/// The `If-Range` header of every file request since the last reset, per
/// path.
Future<Map<String, List<String>>> serverIfRanges() async {
  final response = await http.get(Uri.parse('$demoModelServer/ifranges'));
  return {
    for (final MapEntry(:key, :value)
        in (jsonDecode(response.body) as Map).entries)
      key as String: (value as List).cast<String>(),
  };
}

/// The `If-Range` header the built-in fetcher of this platform sends with a
/// request for the rest of [file]: the `ETag` of the first answer on the
/// native platforms, none in a browser (`-`).
String ifRangeOf(String file) =>
    kIsWeb ? '-' : demoModelEtag(file, sizeOf(file));

/// The body bytes the server sent since the last reset, per path.
Future<Map<String, int>> serverSent() async {
  final response = await http.get(Uri.parse('$demoModelServer/sent'));
  return (jsonDecode(response.body) as Map).cast<String, int>();
}

/// The model exception [action] throws.
Future<DemoModelException> modelErrorOf(
  Future<Object?> Function() action,
) async {
  try {
    await action();
  } on DemoModelException catch (e) {
    return e;
  }
  fail('Expected a DemoModelException');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> Function()? stopServer;

  // The error of every failed test, for the recorded data: a profile build
  // on the web reports failure details as empty strings.
  final errors = <String, String>{};
  final previousRetryDelay = ModelProvider.debugRetryDelay;

  // Runs at the start of every test body, not in setUpAll or setUp: the web
  // driver only sees a failure that happens inside a test body, and would
  // report "All tests passed" for a suite whose setup threw.
  Future<void> prepare() async {
    stopServer ??= await ensureDemoServer();
    ModelProvider.debugRetryDelay = Duration.zero;
    await DemoModels.download().clearCache();
    await resetServer();
  }

  void modelTest(
    String description,
    Future<void> Function() body, {
    bool skip = false,
  }) {
    testWidgets(description, (tester) async {
      try {
        await prepare();
        await body();
      } on Object catch (error, stack) {
        errors[description] = '$error\n$stack';
        rethrow;
      }
    }, skip: skip);
  }

  // After every test: the tests that ran so far and their results. The web
  // driver writes this to build/integration_response_data.json, where the
  // workflow counts them (a drive prints no test names).
  tearDown(() {
    binding.reportData = {
      'bundled': bundledBy,
      'errors': errors,
      'results': {
        for (final MapEntry(:key, :value) in binding.results.entries)
          key: value is String ? value : value.toString(),
      },
    };
  });

  tearDownAll(() async {
    ModelProvider.debugRetryDelay = previousRetryDelay;
    try {
      await DemoModels.download().clearCache();
      await stopServer?.call();
    } on Object {
      // Leftovers of a failed run must not hide its real failure.
    }
  });

  group('bundled (modes A and B)', () {
    modelTest('bundled files load from the app, without the network', () async {
      final models = DemoModels.bundled();
      expect(await models.missing(bundledFiles), isEmpty);
      for (final file in bundledFiles) {
        expect(await models.isAvailable(file), isTrue, reason: file);
        expectModelBytes(file, await models.load(file));
      }
      for (final file in unbundledFiles) {
        expect(await models.isAvailable(file), isFalse, reason: file);
      }
      expect(await models.missing(DemoModels.files.map((f) => f.name)), [
        for (final file in DemoModels.files)
          if (unbundledFiles.contains(file.name)) file.name,
      ]);
      expect(await serverRequests(), isEmpty);
    });

    modelTest(
      'mode A: download_models bundled exactly what the app code uses',
      () async {
        // lib/main.dart: DemoDetector(variant: small, enableExtra: true).
        final detector = DemoDetector(enableExtra: true);
        expect(
          DemoDetector.modelFilesFor(enableExtra: true),
          unorderedEquals(bundledFiles),
        );
        // No models argument: the default is the bundled mode.
        await detector.initialize();
        expect(detector.loadedDigests, {
          for (final file in bundledFiles) file: sha256Of(file),
        });
        expect(await serverRequests(), isEmpty);
      },
      skip: bundledBy != 'auto',
    );

    modelTest('mode B: only the chosen file is bundled', () async {
      expect(bundledFiles, [base]);
      final detector = DemoDetector();
      final error = await modelErrorOf(detector.initialize);
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.file, small);
      expect(detector.loadedDigests.keys, [base]);
    }, skip: bundledBy != 'chosen');

    modelTest(
      'mode B: a bundle with a subset serves only that subset',
      () async {
        final bundle = _SubsetBundle({base});
        final models = DemoModels.bundled(bundle: bundle);
        expectModelBytes(base, await models.load(base));
        expect(await models.isAvailable(base), isTrue);
        for (final file in [extra, small, large, unused]) {
          expect(await models.isAvailable(file), isFalse, reason: file);
          final error = await modelErrorOf(() => models.load(file));
          expect(error.reason, ModelErrorReason.notBundled, reason: file);
        }
        expect(await serverRequests(), isEmpty);
      },
    );

    modelTest(
      'notBundled names the file and the command that bundles it',
      () async {
        final models = DemoModels.bundled();
        final error = await modelErrorOf(() => models.load(unused));
        expect(error.reason, ModelErrorReason.notBundled);
        expect(error.file, unused);
        expect(error.attempts, hasLength(1));
        expect(error.attempts.single.host, 'bundle');
        expect(
          error.toString(),
          startsWith('DemoModelException: $unused: no bundled copy'),
        );
        expect(
          error.message,
          contains('dart run demo_models:download_models --models $unused'),
        );
        expect(error.message, contains('- assets/demo_models/models/'));
        // download() checks before it fetches anything.
        final again = await modelErrorOf(() => models.download([base, unused]));
        expect(again.reason, ModelErrorReason.notBundled);
        expect(await serverRequests(), isEmpty);
      },
    );
  });

  group('download (mode C)', () {
    modelTest('progress, cache, remove and clearCache', () async {
      final models = DemoModels.download();
      final files = [base, large];
      expect(await models.missing(files), files);

      final events = <ModelDownloadProgress>[];
      await models.download(files, onProgress: events.add);

      final total = sizeOf(base) + sizeOf(large);
      expect(events, isNotEmpty);
      expect(events.last.fraction, 1.0);
      expect(events.last.bytes, total);
      var previous = 0.0;
      for (final event in events) {
        expect(event.totalBytes, total);
        expect(event.fileCount, 2);
        expect(event.fraction, greaterThanOrEqualTo(previous));
        previous = event.fraction;
      }
      expect(events.map((e) => e.file).toSet(), {base, large});
      expect(await serverRequests(), {
        '/primary/$base': 1,
        '/primary/$large': 1,
      });
      expect(await models.missing(files), isEmpty);

      // Another provider finds them in the cache and never asks a host.
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
      expectModelBytes(base, await offline.load(base));

      // Nothing left to do: one last event, fraction 1.0, no request.
      final none = <ModelDownloadProgress>[];
      await models.download(files, onProgress: none.add);
      expect(none.single.fraction, 1.0);
      expect(none.single.fileCount, 0);
      expect(await serverRequests(), {
        '/primary/$base': 1,
        '/primary/$large': 1,
      });

      await models.remove(large);
      expect(await offline.isAvailable(large), isFalse);
      expect(await offline.isAvailable(base), isTrue);
      await models.clearCache();
      expect(await models.missing(files), files);
    });

    modelTest('a detector downloads only the files its options need', () async {
      final detector = DemoDetector(
        variant: DemoVariant.large,
        mode: DemoMode.baseOnly,
        enableExtra: true,
      );
      await detector.initialize(models: DemoModels.download());
      expect(detector.loadedDigests, {
        base: sha256Of(base),
        large: sha256Of(large),
      });
      expect(await serverRequests(), {
        '/primary/$base': 1,
        '/primary/$large': 1,
      });
    });

    modelTest('concurrent loads of one file share one download', () async {
      final models = DemoModels.download();
      final loaded = await Future.wait([
        models.load(small),
        models.load(small),
        models.load(small),
      ]);
      for (final bytes in loaded) {
        expectModelBytes(small, bytes);
      }
      expect(await serverRequests(), {'/primary/$small': 1});
    });

    modelTest('the default hosts are the manifest hosts, in order', () async {
      expect(DemoModels.defaultHosts, [primary, mirror]);
      final models = DemoModels.download();
      expect(models.sourcesFor(base).map((s) => s.uri.toString()), [
        '$primary/$base',
        '$mirror/$base',
      ]);
      expect(models.sourcesFor(unused).map((s) => s.uri.toString()), [
        '$primary/$unused',
      ]);
    });
  });

  group('bundled, then download (mode D)', () {
    modelTest('one bundled, one downloaded, one excluded', () async {
      final models = DemoModels.bundledThenDownload(allowedModels: {large});

      expectModelBytes(base, await models.load(base));
      expect(await serverRequests(), isEmpty, reason: 'base is bundled');

      expectModelBytes(large, await models.load(large));
      expect(await serverRequests(), {'/primary/$large': 1});

      final error = await modelErrorOf(() => models.load(unused));
      expect(error.reason, ModelErrorReason.notAllowed);
      expect(error.attempts.map((a) => a.host), ['bundle', 'allowedModels']);
      expect(error.message, contains('allowedModels'));
      expect(await serverRequests(), {'/primary/$large': 1});

      expect(await models.missing([base, large, unused]), [unused]);
    });
  });

  group('custom loader', () {
    modelTest('the loader supplies every file, unchecked, lazily', () async {
      final asked = <String>[];
      final models = DemoModels.custom((file) async {
        asked.add(file);
        return Uint8List.fromList(utf8.encode(file));
      });
      expect(await models.isAvailable(unused), isTrue);
      expect(await models.missing([base, unused]), isEmpty);

      final detector = DemoDetector(variant: DemoVariant.large);
      await detector.initialize(models: models);
      expect(asked, [base, large]);
      expect(detector.loadedDigests, {
        base: sha256.convert(utf8.encode(base)).toString(),
        large: sha256.convert(utf8.encode(large)).toString(),
      });
      expect(await serverRequests(), isEmpty);
    });

    modelTest('an error of the loader reaches the caller as it is', () async {
      final models = DemoModels.custom(
        (file) async => throw StateError('no $file in my store'),
      );
      await expectLater(models.load(base), throwsStateError);
    });
  });

  group('errors', () {
    modelTest('notAllowed: an excluded file never reaches a host', () async {
      final models = DemoModels.download(allowedModels: {base});
      final error = await modelErrorOf(() => models.load(small));
      expect(error.reason, ModelErrorReason.notAllowed);
      expect(error.file, small);
      expect(error.attempts.single.host, 'allowedModels');
      final again = await modelErrorOf(() => models.download([base, small]));
      expect(again.reason, ModelErrorReason.notAllowed);
      expect(await serverRequests(), isEmpty);
      expect(await models.isAvailable(base), isFalse);
    });

    modelTest(
      'checksumMismatch: wrong bytes are retried, never cached',
      () async {
        final models = DemoModels.download(
          hosts: ['$demoModelServer/corrupt'],
          attemptsPerHost: 2,
        );
        final error = await modelErrorOf(() => models.load(small));
        expect(error.reason, ModelErrorReason.checksumMismatch);
        expect(error.attempts, hasLength(2));
        for (final attempt in error.attempts) {
          expect(attempt.reason, ModelErrorReason.checksumMismatch);
          expect(attempt.uri.toString(), '$demoModelServer/corrupt/$small');
        }
        expect(error.message, contains('2x wrong SHA-256'));
        expect(await serverRequests(), {'/corrupt/$small': 2});
        expect(await models.isAvailable(small), isFalse);
      },
    );

    modelTest('notFound: a 404 is not retried', () async {
      final models = DemoModels.download(hosts: ['$demoModelServer/missing']);
      final error = await modelErrorOf(() => models.load(small));
      expect(error.reason, ModelErrorReason.notFound);
      expect(error.attempts.single.statusCode, 404);
      expect(await serverRequests(), {'/missing/$small': 1});
    });

    modelTest('notFound: no configured host carries the file', () async {
      // The mirror is a default host, so it stands for "the mirror of each
      // file"; the unused file has none.
      final models = DemoModels.download(hosts: [mirror]);
      expect(models.sourcesFor(unused), isEmpty);
      final error = await modelErrorOf(() => models.load(unused));
      expect(error.reason, ModelErrorReason.notFound);
      expect(error.attempts.single.host, 'hosts');
      expect(await serverRequests(), isEmpty);
    });

    modelTest('offline: no host can be reached', () async {
      final models = DemoModels.download(
        hosts: [unreachable],
        attemptsPerHost: 2,
      );
      final error = await modelErrorOf(() => models.load(small));
      expect(error.reason, ModelErrorReason.offline);
      expect(error.attempts, hasLength(2));
      expect(error.message, contains(kIsWeb ? 'CORS' : 'INTERNET'));
      expect(await serverRequests(), isEmpty);
    });

    modelTest('offline on the web: a host without CORS headers', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/nocors'],
        attemptsPerHost: 1,
      );
      final error = await modelErrorOf(() => models.load(small));
      expect(error.reason, ModelErrorReason.offline);
      expect(error.message, contains('CORS'));
      expect(await models.isAvailable(small), isFalse);
    }, skip: !kIsWeb);
  });

  group('host fallback', () {
    modelTest('an unreachable first host falls back to the next', () async {
      final models = DemoModels.download(
        hosts: [unreachable, mirror],
        attemptsPerHost: 2,
      );
      expectModelBytes(small, await models.load(small));
      expect(await serverRequests(), {'/mirror/$small': 1});
    });

    modelTest('a 404 on the first host moves on at once', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/missing', mirror],
      );
      expectModelBytes(small, await models.load(small));
      expect(await serverRequests(), {
        '/missing/$small': 1,
        '/mirror/$small': 1,
      });
    });

    modelTest('a 503 is retried at the same host', () async {
      final models = DemoModels.download(hosts: ['$demoModelServer/flaky']);
      expectModelBytes(small, await models.load(small));
      expect(await serverRequests(), {'/flaky/$small': 3});
    });

    modelTest('wrong bytes on the first host fall back to the next', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/corrupt', mirror],
        attemptsPerHost: 2,
      );
      expectModelBytes(small, await models.load(small));
      expect(await serverRequests(), {
        '/corrupt/$small': 2,
        '/mirror/$small': 1,
      });
      expect(await models.isAvailable(small), isTrue);
    });

    modelTest('app hosts with the defaults spread after them', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/missing', ...DemoModels.defaultHosts],
      );
      expectModelBytes(unused, await models.load(unused));
      expect(await serverRequests(), {
        '/missing/$unused': 1,
        '/primary/$unused': 1,
      });
    });
  });
  group('large models (core 3.3)', () {
    modelTest('a cut download resumes where it stopped', () async {
      final models = DemoModels.download(hosts: ['$demoModelServer/cutonce']);
      final events = <ModelDownloadProgress>[];
      await models.download([large], onProgress: events.add);
      final path = '/cutonce/$large';
      expect(await serverRanges(), {
        path: ['-', 'bytes=${sizeOf(large) ~/ 2}-'],
      });
      // Every byte crossed the network once: the resume asked only for the
      // rest.
      expect(await serverSent(), {path: sizeOf(large)});
      expect(await serverIfRanges(), {
        path: ['-', ifRangeOf(large)],
      });
      // Two requests and nothing else: a browser sends no preflight, neither
      // for the plain request nor for the one with a Range header.
      expect(await serverRequests(), {path: 2});
      expect(events.last.fraction, 1.0);
      var previous = 0;
      for (final event in events) {
        expect(event.bytes, greaterThanOrEqualTo(previous));
        previous = event.bytes;
      }
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
    });

    modelTest('a connection that drops resumes from what arrived', () async {
      // The host sends a quarter, waits, sends a second quarter and drops
      // the connection at once, so the last bytes may be lost on the way.
      final models = DemoModels.download(hosts: ['$demoModelServer/cutnow']);
      final events = <ModelDownloadProgress>[];
      await models.download([large], onProgress: events.add);
      final path = '/cutnow/$large';
      final size = sizeOf(large);
      final ranges = (await serverRanges())[path]!;
      expect(ranges, hasLength(2));
      expect(ranges.first, '-');
      final match = RegExp(r'^bytes=(\d+)-$').firstMatch(ranges.last);
      expect(match, isNotNull, reason: 'the second request: ${ranges.last}');
      final offset = int.parse(match!.group(1)!);
      // Something arrived (the first quarter had time to), and never more
      // than the half that was sent.
      expect(offset, greaterThan(0));
      expect(offset, lessThanOrEqualTo(size ~/ 2));
      // The half that was sent, then exactly what was still missing.
      expect(await serverSent(), {path: size ~/ 2 + size - offset});
      expect(events.last.fraction, 1.0);
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
    });

    modelTest('a connection that is always cut is an HTTP error', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/cutalways'],
        attemptsPerHost: 2,
      );
      final error = await modelErrorOf(() => models.load(small));
      expect(error.reason, ModelErrorReason.httpError);
      expect(error.message, contains('connection was cut'));
      expect(error.message, contains('importFile'));
      expect(error.attempts, hasLength(2));
      expect((await serverRequests())['/cutalways/$small'], 2);
    });

    modelTest('loadFile returns a verified path in the app folder', () async {
      final models = DemoModels.download();
      final events = <ModelDownloadProgress>[];
      final path = await models.loadFile(large, onProgress: events.add);
      expect(events.last.fraction, 1.0);
      expectModelBytes(large, await readFileBytes(path));
      if (isMobile) {
        // The core finds path_provider's folder without the plugin.
        expect(path, startsWith('${await applicationSupportPath()}/'));
      }
      // Later calls use the file on disk without the network.
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expect(await offline.loadFile(large), path);
      expect(await serverRequests(), {'/primary/$large': 1});

      // A bundled file has no path.
      final bundled = DemoModels.bundledThenDownload();
      await expectLater(bundled.loadFile(base), throwsUnsupportedError);
    }, skip: !filesOnDisk);

    modelTest('importFile puts an app download into the cache', () async {
      final models = DemoModels.download(fetcher: _NoNetworkFetcher());
      final wrong = await writeDemoFile(large, sizeOf(large), corrupt: true);
      final error = await modelErrorOf(() => models.importFile(large, wrong));
      expect(error.reason, ModelErrorReason.checksumMismatch);
      expect(fileExists(wrong), isTrue, reason: 'a bad file is left alone');
      expect(await models.isAvailable(large), isFalse);

      final source = await writeDemoFile(large, sizeOf(large));
      final path = await models.importFile(large, source);
      expect(fileExists(source), isFalse, reason: 'moved, not copied');
      expect(await models.loadFile(large), path);
      expectModelBytes(large, await models.load(large));
      expect(await serverRequests(), isEmpty);
    }, skip: !filesOnDisk);

    modelTest('the web has no file paths', () async {
      final models = DemoModels.download();
      await expectLater(models.loadFile(large), throwsUnsupportedError);
      await expectLater(
        models.importFile(large, 'model.bin'),
        throwsUnsupportedError,
      );
    }, skip: filesOnDisk);
  });

  // What the hosts the README names do: GitHub release assets and Hugging
  // Face `resolve/` URLs answer every download with a redirect, and a host
  // need not show a page its `Content-Range`.
  group('redirects and hidden headers', () {
    modelTest('a download follows a redirect', () async {
      final models = DemoModels.download(hosts: ['$demoModelServer/redirect']);
      expectModelBytes(small, await models.load(small));
      expect(await serverRequests(), {
        '/redirect/$small': 1,
        '/primary/$small': 1,
      });
      expect(await models.isAvailable(small), isTrue);
    });

    modelTest('a cut download resumes through a redirect', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/redirect/cutonce'],
      );
      await models.download([large]);
      final first = '/redirect/cutonce/$large';
      final last = '/cutonce/$large';
      // The request for the rest goes to the same URL again, and the
      // redirect passes its Range (and If-Range) on.
      final rest = 'bytes=${sizeOf(large) ~/ 2}-';
      expect(await serverRanges(), {
        first: ['-', rest],
        last: ['-', rest],
      });
      expect(await serverIfRanges(), {
        first: ['-', ifRangeOf(large)],
        last: ['-', ifRangeOf(large)],
      });
      expect(await serverSent(), {last: sizeOf(large)});
      expect(await serverRequests(), {first: 2, last: 2});
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
    });

    // From 127.0.0.1 to localhost on the same port: another origin for a
    // browser, which then checks the CORS headers of both answers. The
    // native fetcher's redirect to another origin is a unit test
    // (test/model_loading/large/model_redirect_test.dart).
    modelTest('a cut download resumes through a redirect to another '
        'origin', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/redirectcross/cutonce'],
      );
      await models.download([large]);
      final first = '/redirectcross/cutonce/$large';
      final last = '/cutonce/$large';
      final rest = 'bytes=${sizeOf(large) ~/ 2}-';
      expect(await serverRanges(), {
        first: ['-', rest],
        last: ['-', rest],
      });
      expect(await serverSent(), {last: sizeOf(large)});
      expect(await serverRequests(), {first: 2, last: 2});
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
    }, skip: !kIsWeb);

    // Without Access-Control-Expose-Headers a page cannot read
    // Content-Range: the 206 is taken as the rest of the file by its
    // length. A native fetcher reads every header, so this is the web's.
    modelTest('a cut download resumes on a host that hides '
        'Content-Range', () async {
      final models = DemoModels.download(hosts: ['$demoModelServer/noexpose']);
      await models.download([large]);
      final path = '/noexpose/$large';
      expect(await serverRanges(), {
        path: ['-', 'bytes=${sizeOf(large) ~/ 2}-'],
      });
      expect(await serverSent(), {path: sizeOf(large)});
      expect(await serverRequests(), {path: 2});
      final offline = DemoModels.download(fetcher: _NoNetworkFetcher());
      expectModelBytes(large, await offline.load(large));
    }, skip: !kIsWeb);
  });

  // The host never answers in time in these tests: it holds each request
  // until it is told to let go, so the timeouts below only have to be
  // shorter than a test and longer than a request takes to arrive.
  group('timeouts', () {
    modelTest('a host that sends no headers is a timeout', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/slowheaders'],
        attemptsPerHost: 1,
        headerTimeout: const Duration(seconds: 3),
        timeout: const Duration(seconds: 30),
      );
      try {
        final error = await modelErrorOf(() => models.load(small));
        expect(error.reason, ModelErrorReason.timeout);
        expect(error.attempts, hasLength(1));
        final attempt = error.attempts.single;
        expect(attempt.reason, ModelErrorReason.timeout);
        expect(attempt.uri.toString(), '$demoModelServer/slowheaders/$small');
        // The wait for the headers, not the 30 seconds between two chunks.
        expect(attempt.detail, 'No response within 3 s.');
        expect(await models.isAvailable(small), isFalse);
      } finally {
        await releaseServer();
      }
    });

    modelTest('a body that stalls is a timeout', () async {
      final models = DemoModels.download(
        hosts: ['$demoModelServer/stall'],
        attemptsPerHost: 1,
        headerTimeout: const Duration(seconds: 30),
        timeout: const Duration(seconds: 3),
      );
      final path = '/stall/$large';
      final quarter = sizeOf(large) ~/ 4;
      try {
        final error = await modelErrorOf(() => models.load(large));
        expect(error.reason, ModelErrorReason.timeout);
        // The first answer stalled after a quarter of the file. The request
        // for the rest, which uses up no attempt, got headers and no byte.
        expect(error.attempts, hasLength(2));
        for (final attempt in error.attempts) {
          expect(attempt.reason, ModelErrorReason.timeout);
          expect(attempt.uri.toString(), '$demoModelServer$path');
          // The silence between two chunks, not the 30 seconds for headers.
          expect(attempt.detail, 'The download stalled for more than 3 s.');
        }
        expect(await serverRanges(), {
          path: ['-', 'bytes=$quarter-'],
        });
        expect(await serverSent(), {path: quarter});
        expect(await models.isAvailable(large), isFalse);
      } finally {
        await releaseServer();
        // The quarter that arrived must not be continued by a later test.
        await models.clearCache();
      }
    });
  });
}

/// An asset bundle that has only [models] of the demo model folder and
/// nothing else, as an app that bundled a subset would.
class _SubsetBundle extends CachingAssetBundle {
  _SubsetBundle(this.models);

  static const String _folder = 'assets/demo_models/models/';

  final Set<String> models;

  @override
  Future<ByteData> load(String key) async {
    if (key.startsWith(_folder) &&
        models.contains(key.substring(_folder.length))) {
      return rootBundle.load(key);
    }
    throw FlutterError('Unable to load asset: "$key".');
  }
}

/// A fetcher for code that must not use the network.
class _NoNetworkFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) =>
      throw StateError('Unexpected request: $uri');
}
