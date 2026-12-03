import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:http/http.dart' as http;
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'dart:convert';

class QRScannerPage extends StatefulWidget {
  const QRScannerPage({super.key});

  @override
  State<QRScannerPage> createState() => _QRScannerPageState();
}

class _QRScannerPageState extends State<QRScannerPage> {
  MobileScannerController cameraController = MobileScannerController();
  bool _isProcessing = false;
  String _statusMessage = 'Point camera at QR code to scan';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8EEE4),
      appBar: AppBar(
        backgroundColor: const Color(0xFFEC5D10),
        title: const Text('Scan QR Code', style: TextStyle(color: Colors.white)),
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.flashlight_on, color: Colors.white),
            onPressed: () => cameraController.toggleTorch(),
          ),
          IconButton(
            icon: const Icon(Icons.cameraswitch, color: Colors.white),
            onPressed: () => cameraController.switchCamera(),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: cameraController,
            onDetect: _onDetect,
          ),

          // Overlay with instructions
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withOpacity(0.6),
                  Colors.transparent,
                  Colors.transparent,
                  Colors.black.withOpacity(0.6),
                ],
              ),
            ),
          ),

          // Top instructions
          Positioned(
            top: 100,
            left: 20,
            right: 20,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.9),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  const Icon(
                    Icons.qr_code_scanner,
                    size: 48,
                    color: Color(0xFFEC5D10),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Scan APK Download QR Code',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: const Color(0xFFEC5D10),
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Point your camera at the QR code displayed on the sharing device',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Colors.black87,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),

          // Status message at bottom
          Positioned(
            bottom: 100,
            left: 20,
            right: 20,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _isProcessing ? Colors.orange.withOpacity(0.9) : Colors.white.withOpacity(0.9),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _statusMessage,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: _isProcessing ? Colors.white : Colors.black87,
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),

          // Processing overlay
          if (_isProcessing)
            Container(
              color: Colors.black.withOpacity(0.5),
              child: const Center(
                child: CircularProgressIndicator(
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _onDetect(BarcodeCapture capture) {
    if (_isProcessing) return;

    final List<Barcode> barcodes = capture.barcodes;
    if (barcodes.isEmpty) return;

    final Barcode barcode = barcodes.first;
    if (barcode.rawValue == null) return;

    final String code = barcode.rawValue!;
    debugPrint('QR Code detected: $code');

    // Check if it's a valid APK download URL
    if (code.contains('/download-apk') || code.contains('loca') || code.contains('apk')) {
      _processScannedCode(code);
    } else {
      setState(() {
        _statusMessage = 'Invalid QR code. Please scan the APK download QR code.';
      });
    }
  }

  Future<void> _processScannedCode(String url) async {
    setState(() {
      _isProcessing = true;
      _statusMessage = 'Connecting to server...';
    });

    try {
      // Extract base URL from the scanned code
      final uri = Uri.parse(url);
      final baseUrl = '${uri.scheme}://${uri.host}:${uri.port}';

      // Test connection to server
      final testResponse = await http.get(Uri.parse('$baseUrl/handshake')).timeout(
        const Duration(seconds: 10),
      );

      if (testResponse.statusCode == 200) {
        setState(() {
          _statusMessage = 'Server connected! Downloading APK...';
        });

        // Download the APK
        await _downloadAPK(baseUrl);
      } else {
        setState(() {
          _statusMessage = 'Server not responding. Make sure you\'re on the same network.';
          _isProcessing = false;
        });
      }
    } catch (e) {
      debugPrint('Error processing QR code: $e');
      setState(() {
        _statusMessage = 'Connection failed. Check your network connection and try again.';
        _isProcessing = false;
      });
    }
  }

  Future<void> _downloadAPK(String baseUrl) async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/download-apk'));

      if (response.statusCode == 200) {
        // Get downloads directory
        final directory = await getExternalStorageDirectory();
        if (directory == null) {
          setState(() {
            _statusMessage = 'Unable to access storage. Please check permissions.';
            _isProcessing = false;
          });
          return;
        }

        final downloadsPath = '${directory.path}/Download';
        final downloadsDir = Directory(downloadsPath);

        // Create downloads directory if it doesn't exist
        if (!await downloadsDir.exists()) {
          await downloadsDir.create(recursive: true);
        }

        // Save APK file
        final fileName = 'loca_v6_${DateTime.now().millisecondsSinceEpoch}.apk';
        final filePath = '$downloadsPath/$fileName';
        final file = File(filePath);

        await file.writeAsBytes(response.bodyBytes);

        setState(() {
          _statusMessage = 'APK downloaded successfully! Installing...';
        });

        // Try to open/install the APK
        final result = await OpenFile.open(filePath);

        if (result.type == ResultType.done) {
          setState(() {
            _statusMessage = 'APK installed successfully!';
          });
        } else {
          setState(() {
            _statusMessage = 'APK downloaded to: $filePath\nTap to install manually.';
          });
        }

        // Show success dialog
        _showSuccessDialog(filePath);

      } else {
        setState(() {
          _statusMessage = 'Failed to download APK. Please try again.';
          _isProcessing = false;
        });
      }
    } catch (e) {
      debugPrint('Error downloading APK: $e');
      setState(() {
        _statusMessage = 'Download failed. Please check your connection and try again.';
        _isProcessing = false;
      });
    }
  }

  void _showSuccessDialog(String filePath) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFFF8EEE4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        title: const Text(
          'Download Complete!',
          style: TextStyle(
            color: Color(0xFFEC5D10),
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.check_circle,
              color: Colors.green,
              size: 64,
            ),
            const SizedBox(height: 16),
            const Text(
              'Loca V6 APK has been downloaded successfully!',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'File saved to:\n$filePath',
              style: const TextStyle(
                fontSize: 12,
                color: Colors.black54,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              Navigator.of(context).pop(); // Go back to previous screen
            },
            child: const Text(
              'Done',
              style: TextStyle(
                color: Color(0xFFEC5D10),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    cameraController.dispose();
    super.dispose();
  }
}
