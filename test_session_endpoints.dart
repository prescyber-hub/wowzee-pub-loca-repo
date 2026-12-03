import 'dart:io';
import 'dart:convert';
import 'package:http/http.dart' as http;

Future<void> testSessionEndpoints() async {
  print('🧪 Testing Session Management Endpoints...');
  print('=' * 50);

  // Test configuration
  final baseUrl = 'http://localhost:8440';
  final testDeviceId = 'test_device_123';
  final testSenderId = 'sender_device_456';

  try {
    // Test 1: Check if micro-server is running
    print('🔍 Test 1: Checking if micro-server is running...');
    final statusResponse = await http.get(Uri.parse('$baseUrl/api/status'));
    if (statusResponse.statusCode == 200) {
      print('✅ Micro-server is running');
      final statusData = jsonDecode(statusResponse.body);
      print('   Status: ${statusData['status']}');
      print('   Port: ${statusData['port']}');
    } else {
      print('❌ Micro-server not responding: ${statusResponse.statusCode}');
      return;
    }

    // Test 2: Check session status (should be pending/expired initially)
    print('\n🔍 Test 2: Checking session status...');
    final statusResponse2 = await http.get(Uri.parse('$baseUrl/api/session/status/$testDeviceId'));
    if (statusResponse2.statusCode == 200) {
      final sessionStatus = jsonDecode(statusResponse2.body);
      print('✅ Session status endpoint working');
      print('   Device: ${sessionStatus['device_id']}');
      print('   Status: ${sessionStatus['session_status']}');
      print('   Days remaining: ${sessionStatus['days_remaining']}');
    } else {
      print('❌ Session status endpoint failed: ${statusResponse2.statusCode}');
      print('   Response: ${statusResponse2.body}');
    }

    // Test 3: Activate session (first_time)
    print('\n🔍 Test 3: Activating session (first_time)...');
    final activationPayload = {
      'device_id': testDeviceId,
      'activation_type': 'first_time'
    };

    final activationResponse = await http.post(
      Uri.parse('$baseUrl/api/session/activate'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(activationPayload),
    );

    if (activationResponse.statusCode == 200) {
      final activationResult = jsonDecode(activationResponse.body);
      print('✅ Session activation successful');
      print('   Activation type: ${activationResult['activation_type']}');
      print('   Days granted: ${activationResult['days_granted']}');
    } else {
      print('❌ Session activation failed: ${activationResponse.statusCode}');
      print('   Response: ${activationResponse.body}');
    }

    // Test 4: Check session status after activation
    print('\n🔍 Test 4: Checking session status after activation...');
    final statusResponse3 = await http.get(Uri.parse('$baseUrl/api/session/status/$testDeviceId'));
    if (statusResponse3.statusCode == 200) {
      final sessionStatus = jsonDecode(statusResponse3.body);
      print('✅ Session status after activation');
      print('   Status: ${sessionStatus['session_status']}');
      print('   Days remaining: ${sessionStatus['days_remaining']}');
    } else {
      print('❌ Session status check failed: ${statusResponse3.statusCode}');
    }

    // Test 5: Log a transaction
    print('\n🔍 Test 5: Logging a transaction...');
    final transactionPayload = {
      'device_id': testDeviceId,
      'transaction_type': 'token_purchase',
      'transaction_amount': 108.0,
      'token_amount': 12
    };

    final transactionResponse = await http.post(
      Uri.parse('$baseUrl/api/transaction/log'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(transactionPayload),
    );

    if (transactionResponse.statusCode == 200) {
      final transactionResult = jsonDecode(transactionResponse.body);
      print('✅ Transaction logged successfully');
      print('   Transaction type: ${transactionResult['transaction_type']}');
      print('   Days extended: ${transactionResult['days_extended']}');
    } else {
      print('❌ Transaction logging failed: ${transactionResponse.statusCode}');
      print('   Response: ${transactionResponse.body}');
    }

    // Test 6: P2P Activation
    print('\n🔍 Test 6: Testing P2P activation...');
    final p2pPayload = {
      'target_device_id': testDeviceId,
      'sender_device_id': testSenderId,
      'activation_type': 're_activation'
    };

    final p2pResponse = await http.post(
      Uri.parse('$baseUrl/api/session/p2p-activate'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(p2pPayload),
    );

    if (p2pResponse.statusCode == 200) {
      final p2pResult = jsonDecode(p2pResponse.body);
      print('✅ P2P activation successful');
      print('   Activation type: ${p2pResult['activation_type']}');
      print('   Days granted: ${p2pResult['days_granted']}');
    } else {
      print('❌ P2P activation failed: ${p2pResponse.statusCode}');
      print('   Response: ${p2pResponse.body}');
    }

    print('\n🎉 All session management tests completed!');
    print('=' * 50);

  } catch (e) {
    print('❌ Test failed with exception: $e');
  }
}

void main() async {
  await testSessionEndpoints();
}
