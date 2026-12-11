import 'package:flutter_litert/model_loading_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

/// What flutter_litert's core adds to core 3.0: the version constants and
/// an option gated on an enum value (`ModelOption.enabledValues`).
void main() {
  group('core version', () {
    test('is major.minor', () {
      expect(
        modelLoadingCoreVersion,
        '$modelLoadingCoreMajor.$modelLoadingCoreMinor',
      );
      expect(modelLoadingCoreMajor, 3);
      expect(modelLoadingCoreMinor, greaterThanOrEqualTo(1));
    });

    test('code generated for this core or an older minor is compatible', () {
      expect(
        isModelLoadingCoreCompatible(
          major: modelLoadingCoreMajor,
          minor: modelLoadingCoreMinor,
        ),
        isTrue,
      );
      expect(
        isModelLoadingCoreCompatible(major: modelLoadingCoreMajor, minor: 0),
        isTrue,
      );
    });

    test('code generated for a newer minor or another major is not', () {
      expect(
        isModelLoadingCoreCompatible(
          major: modelLoadingCoreMajor,
          minor: modelLoadingCoreMinor + 1,
        ),
        isFalse,
      );
      expect(
        isModelLoadingCoreCompatible(
          major: modelLoadingCoreMajor + 1,
          minor: 0,
        ),
        isFalse,
      );
      expect(
        isModelLoadingCoreCompatible(
          major: modelLoadingCoreMajor - 1,
          minor: 0,
        ),
        isFalse,
      );
    });
  });

  group('ModelOption.isEnabledFor', () {
    const plain = ModelOption(
      parameter: 'size',
      enumType: 'Size',
      defaultValue: 'small',
      values: {'small': [], 'large': []},
    );
    const boolGated = ModelOption(
      parameter: 'size',
      enumType: 'Size',
      defaultValue: 'small',
      values: {'small': [], 'large': []},
      enabledBy: 'enableExtra',
    );
    const enumGated = ModelOption(
      parameter: 'size',
      enumType: 'Size',
      defaultValue: 'small',
      values: {'small': [], 'large': []},
      enabledBy: 'mode',
      enabledValues: ['full', 'extraOnly'],
    );

    test('an option without a gate is always enabled', () {
      expect(plain.isEnabledFor(null), isTrue);
      expect(plain.isEnabledFor(const ['false']), isTrue);
    });

    test('a bool gate enables on true, as in core 3.0', () {
      expect(boolGated.enabledValues, isNull);
      expect(boolGated.isEnabledFor(const ['true']), isTrue);
      expect(boolGated.isEnabledFor(const ['false']), isFalse);
      expect(boolGated.isEnabledFor(const ['true', 'false']), isTrue);
      expect(boolGated.isEnabledFor(null), isTrue);
    });

    test('an enum gate enables on any of its enabling values', () {
      expect(enumGated.isEnabledFor(const ['full']), isTrue);
      expect(enumGated.isEnabledFor(const ['extraOnly']), isTrue);
      expect(enumGated.isEnabledFor(const ['baseOnly']), isFalse);
      expect(enumGated.isEnabledFor(const ['baseOnly', 'full']), isTrue);
      expect(enumGated.isEnabledFor(null), isTrue);
    });
  });

  group('scanModelUsage with an enum gate', () {
    const manifest = ModelManifest(
      package: 'gated_package',
      modelsClass: 'GatedModels',
      bundledDirectory: 'assets/gated_package/models',
      files: [
        ModelFile(
          name: 'base.bin',
          sizeBytes: 1,
          sha256: '',
          description: 'Base.',
          package: 'gated_package',
          version: 'v1',
          nativeHosts: [],
          webHosts: [],
        ),
        ModelFile(
          name: 'extra_small.bin',
          sizeBytes: 1,
          sha256: '',
          description: 'Small extra.',
          package: 'gated_package',
          version: 'v1',
          nativeHosts: [],
          webHosts: [],
        ),
        ModelFile(
          name: 'extra_large.bin',
          sizeBytes: 1,
          sha256: '',
          description: 'Large extra.',
          package: 'gated_package',
          version: 'v1',
          nativeHosts: [],
          webHosts: [],
        ),
      ],
      usage: ModelUsage(
        triggers: ['GatedDetector'],
        baseFiles: [],
        options: [
          ModelOption(
            parameter: 'mode',
            enumType: 'GatedMode',
            defaultValue: 'full',
            values: {
              'full': ['base.bin'],
              'extraOnly': [],
              'baseOnly': ['base.bin'],
            },
          ),
          ModelOption(
            parameter: 'extraModel',
            enumType: 'ExtraModel',
            defaultValue: 'small',
            values: {
              'small': ['extra_small.bin'],
              'large': ['extra_large.bin'],
            },
            enabledBy: 'mode',
            enabledValues: ['full', 'extraOnly'],
          ),
        ],
        tokens: {
          'ExtraModel.large': ['extra_large.bin'],
        },
      ),
    );

    List<String> scan(String call) =>
        scanModelUsage(manifest, {'lib/main.dart': 'final d = $call;'}).files;

    test('the defaults enable the gated option', () {
      expect(scan('GatedDetector()'), ['base.bin', 'extra_small.bin']);
    });

    test('an enabling gate value keeps the gated option', () {
      expect(
        scan(
          'GatedDetector(mode: GatedMode.extraOnly, '
          'extraModel: ExtraModel.large)',
        ),
        ['extra_large.bin'],
      );
    });

    test('a gate value that is not enabling drops the gated option', () {
      expect(scan('GatedDetector(mode: GatedMode.baseOnly)'), ['base.bin']);
      expect(
        scan(
          'GatedDetector(mode: GatedMode.baseOnly, '
          'extraModel: ExtraModel.large)',
        ),
        ['base.bin'],
        reason:
            'the option argument is consumed, so the ExtraModel.large '
            'token does not count either',
      );
    });

    test('a gate that is not a constant keeps the gated option', () {
      expect(
        scan('GatedDetector(mode: chosenMode, extraModel: ExtraModel.large)'),
        ['base.bin', 'extra_large.bin'],
      );
    });
  });
}
