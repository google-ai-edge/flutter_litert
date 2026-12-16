import 'package:demo_models/demo_models.dart';
import 'package:flutter/widgets.dart';

void main() => runApp(const ModelLoadingTestHost());

/// The detector this app uses. `download_models` (no flags) scans this call
/// and bundles what it needs: the base model, the small variant and the
/// extra model.
DemoDetector createDetector() =>
    DemoDetector(variant: DemoVariant.small, enableExtra: true);

/// Loads the bundled demo models and lists them.
class ModelLoadingTestHost extends StatefulWidget {
  /// Creates the app.
  const ModelLoadingTestHost({super.key});

  @override
  State<ModelLoadingTestHost> createState() => _ModelLoadingTestHostState();
}

class _ModelLoadingTestHostState extends State<ModelLoadingTestHost> {
  String _status = 'Loading the bundled models...';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final detector = createDetector();
    String status;
    try {
      await detector.initialize();
      status = [
        'Loaded from the app bundle:',
        for (final MapEntry(:key, :value) in detector.loadedDigests.entries)
          '$key ${value.substring(0, 12)}',
      ].join('\n');
    } on DemoModelException catch (e) {
      status = e.message;
    }
    if (mounted) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFFFFFFFF),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _status,
            key: const Key('status'),
            style: const TextStyle(color: Color(0xFF000000), fontSize: 14),
          ),
        ),
      ),
    ),
  );
}
