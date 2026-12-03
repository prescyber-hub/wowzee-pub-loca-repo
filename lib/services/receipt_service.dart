// This file used to hold the APK's own M-Pesa receipt parser, confidence
// scorer, zap eligibility check and chainz verification. All of it is gone:
// parsing and verification live on chainz2, and the APK only pastes the
// confirmation text (the same move the manifest records when it dropped
// READ_SMS/RECEIVE_SMS). What remains is the HTTP client the rest of the app
// shares, and one status poll.
//
// The imports shrank with it - dart:math, crypto, foundation, typed_data, the
// receipt model, store.dart and wallet.dart are all no longer needed here,
// which also removes a store <-> receipt_service import cycle.
import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:flutter/services.dart';
import '../config/app_config.dart';

String get hostedUrl => AppConfig.baseUrl;

// For dev-prod parity, use plain HTTP client always (mTLS optional for local testing)
// To enable mTLS locally, set USE_MTLS=true in environment or build with --dart-define=USE_MTLS=true
const bool useMTLS = false; // Default false for parity

class MpesaClient {
  static Future<http.Client> get client async {
    if (useMTLS) {
      // Optional mTLS (only if enabled)
      final context = SecurityContext();
      final certBytes = await rootBundle.load('assets/certs/cert.pem');
      final keyBytes = await rootBundle.load('assets/certs/key.pem');
      context.useCertificateChainBytes(certBytes.buffer.asUint8List());
      context.usePrivateKeyBytes(keyBytes.buffer.asUint8List());
      log('🔒 mTLS enabled: Loaded client cert and key');
      final httpClient = HttpClient(context: context);
      httpClient.connectionTimeout = const Duration(seconds: 10);
      httpClient.idleTimeout = const Duration(seconds: 10);
      httpClient.autoUncompress = false;
      httpClient.badCertificateCallback = (X509Certificate cert, String host, int port) {
        log('🔍 Bad cert callback: host=$host, port=$port');
        return true; // Accept self-signed
      };
      return IOClient(httpClient);
    } else {
      // Default: Plain HTTP for prod parity
      log('🔍 Using plain HTTP client (mTLS disabled)');
      return http.Client();
    }
  }
}

class MpesaReceiptService {
  static final MpesaReceiptService _instance = MpesaReceiptService._internal();
  factory MpesaReceiptService() => _instance;
  MpesaReceiptService._internal();

  /// Top-level getChainzStatus for polling
  Future<Map<String, dynamic>?> getChainzStatus(String peerId) async {
    try {
      final client = await MpesaClient.client;
      final response = await client.get(Uri.parse('$hostedUrl/status/$peerId'));
      log('🔍 /status response for $peerId: status=${response.statusCode}, body=${response.body}');
      if (response.statusCode == 200) {
        return json.decode(response.body);
      }
    } catch (e) {
      log('❌ Status poll failed: $e');
    }
    return null; // No local fallback for status
  }

}
