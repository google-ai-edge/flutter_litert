// The app of the restart test (tool/resume_kill_test.sh), on the native
// platforms only: it downloads one file from demo_models/tool/serve_resume.dart
// into the default cache and reports to that server what happened. The
// script kills it partway through the first start; the second start must
// continue the file the first one left, verify it and load it.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_litert/model_loading.dart';

const _server = 'http://127.0.0.1:47123';

final ValueNotifier<String> _status = ValueNotifier('Starting...');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _ResumeApp());
  await _run();
}

Future<String> _get(String path, [Map<String, String>? query]) async {
  final client = HttpClient();
  try {
    final uri = Uri.parse('$_server$path').replace(queryParameters: query);
    final request = await client.getUrl(uri);
    final response = await request.close();
    return await utf8.decodeStream(response);
  } finally {
    client.close(force: true);
  }
}

Future<void> _run() async {
  var launch = 0;
  Future<void> report(String kind, [Map<String, String> values = const {}]) =>
      _get('/event', {'launch': '$launch', 'kind': kind, ...values});
  try {
    final info = jsonDecode(await _get('/info')) as Map<String, Object?>;
    launch = info['launch']! as int;
    final name = info['name']! as String;
    final size = info['size']! as int;
    final sha = info['sha256']! as String;
    const host = ModelHost(id: 'local', label: 'Local', base: '$_server/files');
    final manifest = ModelManifest(
      package: 'resume_kill',
      modelsClass: 'ResumeKill',
      bundledDirectory: 'assets/resume_kill',
      files: [
        ModelFile(
          name: name,
          sizeBytes: size,
          sha256: sha,
          description: 'The file of the restart test.',
          package: 'resume_kill',
          version: 'v1',
          nativeHosts: const [host],
          webHosts: const [host],
        ),
      ],
      usage: const ModelUsage(triggers: [], baseFiles: []),
    );
    final provider = _Provider(manifest);
    // A new test starts from an empty cache; the second start keeps what
    // the first one left.
    if (launch == 1) await provider.clearCache();
    await report('start');
    _status.value = 'Start $launch: downloading $name';
    int? firstProgress;
    final path = await provider.loadFile(
      name,
      onProgress: (progress) {
        if (firstProgress != null) return;
        firstProgress = progress.fileBytes;
        report('progress', {'firstProgress': '${progress.fileBytes}'});
      },
    );
    final file = File(path);
    final length = await file.length();
    final onDisk = (await sha256.bind(file.openRead()).first).toString();
    final loaded = sha256.convert(await provider.load(name)).toString();
    await report('done', {
      'path': path,
      'length': '$length',
      'sha256': onDisk,
      'loaded': loaded,
      'firstProgress': '$firstProgress',
    });
    _status.value = 'Start $launch: done, $length bytes';
  } on Object catch (e) {
    _status.value = 'Start $launch failed: $e';
    try {
      await report('error', {'message': '$e'});
    } on Object {
      // The server is gone; the script sees no result.
    }
  }
}

/// A package's provider, as a package built on the core defines one.
class _Provider extends ModelProvider {
  _Provider(super.manifest) : super.download();

  @override
  ModelException createException({
    required ModelErrorReason reason,
    required String file,
    required List<ModelAttempt> attempts,
    required String message,
  }) => _Failure(reason: reason, file: file, message: message);
}

class _Failure extends ModelException {
  const _Failure({
    required super.reason,
    required super.file,
    required super.message,
  });
}

class _ResumeApp extends StatelessWidget {
  const _ResumeApp();

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFFFFFFFF),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ValueListenableBuilder<String>(
            valueListenable: _status,
            builder: (context, status, _) => Text(
              status,
              style: const TextStyle(color: Color(0xFF000000), fontSize: 14),
            ),
          ),
        ),
      ),
    ),
  );
}
