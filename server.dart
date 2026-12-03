import 'lib/micro-server.dart' show startMicroServer;

void main() async {
  await startMicroServer(port: 8440, enableHttps: false);
  // Keep the server running
  print('Micro-server started on port 8440');
  // Wait indefinitely
  await Future.delayed(Duration(days: 365*10)); // 10 years
}
