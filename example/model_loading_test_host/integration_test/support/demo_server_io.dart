import 'package:demo_models/testing.dart';
import 'package:http/http.dart' as http;

/// Makes sure the demo model server answers, and returns what stops it.
///
/// Uses the server that already runs on the port (a desktop or simulator
/// test started after `dart run tool/serve_models.dart`), and otherwise
/// starts one inside the app: on an Android emulator or a phone, 127.0.0.1 is
/// the device itself.
Future<Future<void> Function()> ensureDemoServer() async {
  try {
    final response = await http
        .get(Uri.parse('$demoModelServer/health'))
        .timeout(const Duration(seconds: 2));
    if (response.statusCode == 200 && response.body == 'ok') {
      return () async {};
    }
  } on Exception {
    // Nothing answers: start it here.
  }
  final server = await DemoModelServer.start();
  return server.close;
}
