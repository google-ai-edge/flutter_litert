import 'package:demo_models/manifest.dart';
import 'package:http/http.dart' as http;

/// Checks that the demo model server answers; a browser cannot start it.
///
/// Start it before the test with `dart run tool/serve_models.dart` in
/// `demo_models/`.
Future<Future<void> Function()> ensureDemoServer() async {
  String problem;
  try {
    final response = await http
        .get(Uri.parse('$demoModelServer/health'))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200 && response.body == 'ok') {
      return () async {};
    }
    problem = 'HTTP ${response.statusCode} "${response.body}"';
  } on Exception catch (e) {
    problem = '$e';
  }
  throw StateError(
    'The demo model server does not answer on $demoModelServer ($problem). '
    'Start it with `dart run tool/serve_models.dart` in demo_models/.',
  );
}
