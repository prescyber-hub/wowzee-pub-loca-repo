import 'dart:async';
import 'package:http/http.dart' as http;
import 'lib/micro-server.dart';

void main() async {
  print('Testing micro-server startup...');

  try {
    await startMicroServer(port: 8440, enableHttps: false);
    print('✅ Micro-server started successfully');

    // Test the status endpoint
    await Future.delayed(Duration(seconds: 1));
    try {
      final response = await http.get(Uri.parse('http://localhost:8440/api/status'));
      print('✅ Status endpoint works: ${response.statusCode}');
      print('Response: ${response.body}');
    } catch (e) {
      print('❌ Status endpoint failed: $e');
    }

    // Keep running for a bit
    await Future.delayed(Duration(seconds: 5));

    await stopMicroServer();
    print('✅ Micro-server stopped successfully');

  } catch (e, stackTrace) {
    print('❌ Micro-server startup failed: $e');
    print('Stack trace: $stackTrace');
  }
}
