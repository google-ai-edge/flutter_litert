import 'package:flutter_litert/model_loading_manifest.dart';

const githubA = 'https://github.example/pkg_a/releases/download/models-test';
const rawA = 'https://raw.example/pkg_a/models-test/assets/models';
const hfA = 'https://hf.example/pkg_a-models/resolve/abc123';
const githubOther =
    'https://github.example/pkg_other/releases/download/models-test';
const rawOther = 'https://raw.example/pkg_other/models-test/assets/models';
const hfOther = 'https://hf.example/pkg_other-models/resolve/def456';

/// The size in bytes of every test model file.
const Map<String, int> testFileSizes = {
  'a.tflite': 4096,
  'b.tflite': 2048,
  'gh_only.tflite': 1024,
  'other.tflite': 3000,
};

/// A made-up checksum per file. Nothing in these tests downloads or verifies
/// a file, so the digits only have to look like a SHA-256.
String _fakeSha256(String name) =>
    name.length.toRadixString(16).padLeft(64, '0');

ModelFile _file(
  String name,
  String package,
  List<ModelHost> native,
  List<ModelHost> web,
) => ModelFile(
  name: name,
  sizeBytes: testFileSizes[name]!,
  sha256: _fakeSha256(name),
  description: 'Test file $name.',
  package: package,
  version: 'models-test',
  nativeHosts: native,
  webHosts: web,
);

const _ghA = ModelHost(id: 'github', label: 'GitHub', base: githubA);
const _rawA = ModelHost(id: 'github', label: 'GitHub', base: rawA);
const _hfA = ModelHost(id: 'huggingface', label: 'Hugging Face', base: hfA);
const _ghO = ModelHost(id: 'github', label: 'GitHub', base: githubOther);
const _rawO = ModelHost(id: 'github', label: 'GitHub', base: rawOther);
const _hfO = ModelHost(id: 'huggingface', label: 'Hugging Face', base: hfOther);

/// A manifest of package `pkg_a` with three own files (gh_only.tflite is
/// not on Hugging Face) and one file included from `pkg_other`.
final ModelManifest testManifest = ModelManifest(
  package: 'pkg_a',
  modelsClass: 'TestModels',
  bundledDirectory: 'assets/pkg_a/models',
  files: [
    _file('a.tflite', 'pkg_a', [_ghA, _hfA], [_rawA, _hfA]),
    _file('b.tflite', 'pkg_a', [_ghA, _hfA], [_rawA, _hfA]),
    _file('gh_only.tflite', 'pkg_a', [_ghA], [_rawA]),
    _file('other.tflite', 'pkg_other', [_ghO, _hfO], [_rawO, _hfO]),
  ],
  usage: const ModelUsage(
    triggers: ['TestDetector'],
    baseFiles: ['a.tflite'],
    options: [
      ModelOption(
        parameter: 'enableVariant',
        defaultValue: 'true',
        values: {'true': [], 'false': []},
      ),
      ModelOption(
        parameter: 'variant',
        enumType: 'TestVariant',
        defaultValue: 'standard',
        values: {
          'standard': ['b.tflite'],
          'large': ['gh_only.tflite'],
        },
        enabledBy: 'enableVariant',
      ),
    ],
    tokens: {
      'embed': ['other.tflite'],
      'TestVariant.large': ['gh_only.tflite'],
      'TestVariant.values': ['b.tflite', 'gh_only.tflite'],
    },
  ),
);
