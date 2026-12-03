import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'theme/app_text_styles.dart';
import 'widgets/flow_instructions.dart';

enum ShareState {
  initializing,      // App starting up
  waitingForClient,  // Sender ready, waiting for browser to open /share
  clientConnected,   // Browser has opened /share
  preparing,         // Sender is preparing APK for sharing
  readyToPermit,     // APK ready, waiting for sender to permit download
  permitted,         // Sender has permitted, client can download
}

class ShareHandler extends StatefulWidget {
  const ShareHandler({super.key});

  @override
  State<ShareHandler> createState() => _ShareHandlerState();
}

class _ShareHandlerState extends State<ShareHandler> with TickerProviderStateMixin {
  String? _deviceId;
  String? _serverUrl;
  ShareState _shareState = ShareState.initializing;
  String? _sessionToken;
  Timer? _sessionTimer;
  Map<String, dynamic>? _shareSession;
  late AnimationController _animationController;
  late Animation<double> _scaleAnimation;
  double _transferProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 500),
      vsync: this,
    );
    _scaleAnimation = Tween<double>(begin: 1.0, end: 1.1).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );
    _initializeShareHandler();
  }

  @override
  void dispose() {
    _sessionTimer?.cancel();
    _animationController.dispose();
    super.dispose();
  }

  Future<void> _initializeShareHandler() async {
    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString('device_id') ?? 'unknown_device';
    _serverUrl = 'http://127.0.0.1:8440';

    // Generate session token (not yet used but kept for future auth)
    _sessionToken = DateTime.now().millisecondsSinceEpoch.toString();

    setState(() {
      _shareState = ShareState.waitingForClient;
    });

    // Start polling share session so we can react when a browser connects
    _startShareSessionPolling();
  }


  Future<void> _startTransfer() async {
    setState(() {
      _shareState = ShareState.preparing;
      _transferProgress = 0.0;
    });

    // Simulate a short preparation progress visually while the server prepares the APK
    for (int i = 0; i <= 100; i += 20) {
      await Future.delayed(const Duration(milliseconds: 250));
      if (mounted && _shareState == ShareState.preparing) {
        setState(() {
          _transferProgress = i / 100.0;
        });
      }
    }
  }

  Future<void> _prepareAppOnServer() async {
    try {
      await http.post(
        Uri.parse('$_serverUrl/share-session'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': 'prepare'}),
      );
      await _startTransfer();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to prepare app: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      setState(() {
        _shareState = ShareState.waitingForClient;
      });
    }
  }

  Future<void> _permitDownloadOnServer() async {
    try {
      await http.post(
        Uri.parse('$_serverUrl/share-session'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': 'permit'}),
      );
      if (mounted) {
        setState(() {
          _shareState = ShareState.permitted;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to permit download: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _downloadAPK() async {
    try {
      // Try to download from the server
      final response = await http.get(Uri.parse('$_serverUrl/download-apk'));

      if (response.statusCode == 200) {
        // Save the APK file
        final directory = await getExternalStorageDirectory();
        final filePath = '${directory?.path}/wowzee.apk';
        final file = File(filePath);
        await file.writeAsBytes(response.bodyBytes);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('APK downloaded to: $filePath'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('APK download failed - file not found on server'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Download failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _resetShareSession() async {
    if (_serverUrl == null) return;
    try {
      await http.post(
        Uri.parse('$_serverUrl/share-session'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': 'reset'}),
      );

      if (!mounted) return;

      setState(() {
        _shareState = ShareState.waitingForClient;
        _transferProgress = 0.0;
        _shareSession = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Share session reset. You can start a new transfer.'),
          backgroundColor: Colors.blueGrey,
          duration: Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to reset share session: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8EEE4),
      // AppBar removed: the listings-page top button group below (back icon
      // + non-clickable 'Share APK' label) takes its place.
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Column(
            children: [
              // Same design as the listings (items-of-sale) pages' top button
              // group: [back icon | white divider | action label]. 'Share APK'
              // is a non-clickable label here (onPressed: null) with
              // disabledForegroundColor keeping the white-on-orange look.
              Container(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: const Color(0xFFEC5D10).withOpacity(0.3),
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(12.0),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFEC5D10),
                    borderRadius: BorderRadius.circular(10.5),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 1,
                        child: ElevatedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.transparent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 18.0),
                            shadowColor: Colors.transparent,
                            elevation: 0,
                          ),
                          child: const Icon(Icons.arrow_back, color: Colors.white),
                        ),
                      ),
                      Container(
                        width: 3.0,
                        height: 65.0,
                        color: Colors.white.withOpacity(0.9),
                        margin: const EdgeInsets.symmetric(horizontal: 2.0),
                      ),
                      Expanded(
                        flex: 4,
                        // Plain non-interactive label (no ElevatedButton): a
                        // disabled button bakes in Material's darker
                        // disabled-background overlay. A transparent container
                        // on the same orange keeps the exact back-button color.
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(vertical: 22.5),
                          child: Text('Share APK', style: AppTextStyles.buttonPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Share Wowzee APK',
                style: Theme.of(context).textTheme.displayLarge?.copyWith(
                  color: const Color(0xFFEC5D10),
                  fontSize: 28,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              // One-line URL under the title — IP data only, no sentences.
              FutureBuilder<String>(
                future: _getLocalIPAddress(),
                builder: (context, snapshot) {
                  final ip = snapshot.data ?? '…';
                  return Text(
                    'http://$ip:8440/share',
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontFamily: 'monospace',
                        ),
                    textAlign: TextAlign.center,
                  );
                },
              ),
              const SizedBox(height: 40),

              // Main content area - Show IP address instead of QR code
              Expanded(
                child: _buildIPAddressView(),
              ),

              const SizedBox(height: 40),

              // Action buttons
              if (_shareState == ShareState.waitingForClient)
                SizedBox(
                  width: double.infinity,
                  height: 60,
                  child: ElevatedButton(
                    onPressed: _copyShareInstructions,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFEC5D10),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 4,
                    ),
                    child: Text(
                      'Copy Share Instructions',
                      style: AppTextStyles.buttonLarge,
                    ),
                  ),
                ),

              if (_shareState == ShareState.clientConnected)
                SizedBox(
                  width: double.infinity,
                  height: 60,
                  child: ElevatedButton(
                    onPressed: _prepareAppOnServer,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFEC5D10),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 4,
                    ),
                    child: Text(
                      'Prepare App',
                      style: AppTextStyles.buttonLarge,
                    ),
                  ),
                ),

              // The transfer bar that used to sit here moved into stage 3
              // ("Prepare") of the flow panel above — see `_buildTransferBar`.
              // Duplicating it in both places was the obvious risk of leaving it.

              if (_shareState == ShareState.readyToPermit)
                SizedBox(
                  width: double.infinity,
                  height: 60,
                  child: ElevatedButton(
                    onPressed: _permitDownloadOnServer,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 4,
                    ),
                    child: Text(
                      'Permit Download',
                      style: AppTextStyles.buttonLarge,
                    ),
                  ),
                ),

              const SizedBox(height: 20),

              // Status Text
              Text(
                _getStatusText(),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Colors.black54,
                ),
                textAlign: TextAlign.center,
              ),

              const SizedBox(height: 12),

              // After permitting the download, 'Reset share session' takes the
              // block interface of the static 'Share APK' bar at the top
              // (hairline outer border + solid inner fill, single button) and
              // the full width of the Permit Download action button — in red.
              // Other states keep the lightweight grey link below.
              if (_shareState == ShareState.permitted)
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Colors.red.withOpacity(0.3),
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(12.0),
                  ),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.red,
                      borderRadius: BorderRadius.circular(10.5),
                    ),
                    child: ElevatedButton(
                      onPressed: _resetShareSession,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(60),
                        padding: const EdgeInsets.symmetric(vertical: 22.5),
                        shadowColor: Colors.transparent,
                        elevation: 0,
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(10.5)),
                        ),
                      ),
                      child: Text(
                        'Reset share session',
                        style: AppTextStyles.buttonPrimary,
                      ),
                    ),
                  ),
                )
              else
                TextButton(
                  onPressed: _resetShareSession,
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.black54,
                  ),
                  child: const Text('Reset share session'),
                ),

              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }



  Widget _buildIPAddressView() {
    // Get the local IP address
    return FutureBuilder<String>(
      future: _getLocalIPAddress(),
      builder: (context, snapshot) {
        final ipAddress = snapshot.data ?? 'Getting IP address...';

        // White card = current instruction ONLY. The old address block
        // (wifi icon, "Server IP Address" label, big IP, "Open …" sentence)
        // is gone — the URL line above the card already carries the IP.
        final active = _shareStageIndex;
        final step = _shareSteps(ipAddress)[active.clamp(0, 3)];
        final stageTint = flowStatusColour(step.status, dark: false);

        return SingleChildScrollView(
          child: Center(
            child: Container(
              width: 300,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: const Color(0xFFEC5D10),
                width: 4,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.1),
                  blurRadius: 10,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                    decoration: BoxDecoration(
                      color: stageTint.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: stageTint.withOpacity(0.55),
                        width: 1.4,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: stageTint.withOpacity(0.22),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '${active + 1}',
                                style: TextStyle(
                                  color: stageTint,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                step.title,
                                style: const TextStyle(
                                  color: Colors.black87,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: stageTint,
                                boxShadow: [
                                  BoxShadow(
                                    color: stageTint.withOpacity(0.55),
                                    blurRadius: 7,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          step.body,
                          style: const TextStyle(
                            color: Colors.black54,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                        if (step.child != null) ...[
                          const SizedBox(height: 10),
                          step.child!,
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Stage the share flow is on, as an index into [_shareSteps].
  ///
  ///   0 Address  this phone is waiting for the other device to open the URL
  ///   1 Connect  the other device's browser is on the page
  ///   2 Prepare  this phone stages the APK
  ///   3 Permit   the sender releases the download
  ///
  /// `clientConnected` jumps straight to 2: stage 1 is the *friend's* action and
  /// has completed itself by then, so the stage worth opening is the sender's
  /// next one.
  int get _shareStageIndex {
    switch (_shareState) {
      case ShareState.initializing:
      case ShareState.waitingForClient:
        return 0;
      case ShareState.clientConnected:
      case ShareState.preparing:
        return 2;
      case ShareState.readyToPermit:
      case ShareState.permitted:
        return 3;
    }
  }

  /// Grey → yellow → green for stage [index], [active] being the live stage.
  FlowStepStatus _stageStatus(int index, int active) {
    // `permitted` is the end of the flow: nothing is left "in progress".
    if (_shareState == ShareState.permitted) return FlowStepStatus.done;
    if (index < active) return FlowStepStatus.done;
    if (index == active) return FlowStepStatus.active;
    return FlowStepStatus.pending;
  }

  /// The four stages of the share flow, with the live session folded in.
  ///
  /// Written in procedure order (what the two people actually do), not in
  /// `ShareState` order, because the whole point of the expansion is that the
  /// open stage is the next thing to do.
  List<FlowStep> _shareSteps(String ipAddress) {
    final active = _shareStageIndex;
    final url = 'http://$ipAddress:8440/share';

    return [
      FlowStep(
        title: 'Address — open it on the other device',
        status: _stageStatus(0, active),
        body: 'Both devices on the same Wi-Fi. Your friend types the address into '
            'their browser; nothing is installed on their side yet.',
        details: [url],
      ),
      FlowStep(
        title: 'Connect — their browser reaches this phone',
        status: _stageStatus(1, active),
        body: 'Their page shows "connected" the moment it reaches this phone. '
            'This step completes on its own — there is nothing for you to tap.',
      ),
      FlowStep(
        title: 'Prepare — stage the APK here',
        status: _stageStatus(2, active),
        body: 'Tap Prepare App. This phone copies the APK out of its own install '
            'so it is ready to hand over.',
        child: _shareState == ShareState.preparing ? _buildTransferBar() : null,
      ),
      FlowStep(
        title: 'Permit — release the download',
        status: _stageStatus(3, active),
        body: 'Tap Permit Download. Until you do, their page can see the file '
            'but cannot pull it.',
      ),
    ];
  }

  String _getStatusText() {
    switch (_shareState) {
      case ShareState.initializing:
        return 'Initializing...';
      case ShareState.waitingForClient:
        return 'Ready to share - waiting for client to connect.';
      case ShareState.clientConnected:
        return 'Client connected - tap Prepare App to warm up the APK.';
      case ShareState.preparing:
        return 'Preparing APK on this device...';
      case ShareState.readyToPermit:
        return 'APK ready. Tap Permit Download to allow client download.';
      case ShareState.permitted:
        return 'Download permitted - client can now download the APK.';
    }
  }

  /// Transfer bar for the Prepare stage (shown inside the white card).
  Widget _buildTransferBar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          height: 8,
          decoration: BoxDecoration(
            color: Colors.grey.shade300,
            borderRadius: BorderRadius.circular(4),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: _transferProgress,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFFEC5D10),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Transferring APK… ${(_transferProgress * 100).toInt()}%',
          style: const TextStyle(color: Colors.black54, fontSize: 12),
        ),
      ],
    );
  }

  Future<String> _getLocalIPAddress() async {
    try {
      // Get network interfaces
      final interfaces = await NetworkInterface.list();
      for (var interface in interfaces) {
        for (var addr in interface.addresses) {
          // Prefer IPv4 addresses that are not localhost
          if (addr.type == InternetAddressType.IPv4 &&
              !addr.address.startsWith('127.') &&
              !addr.address.startsWith('169.254.')) {
            return addr.address;
          }
        }
      }
      // Fallback to localhost if no suitable address found
      return 'localhost';
    } catch (e) {
      return 'localhost';
    }
  }

  Future<void> _copyShareInstructions() async {
    try {
      final ipAddress = await _getLocalIPAddress();
      // Full share URL: device IP + the /share path the other device opens.
      final shareUrl = 'http://$ipAddress:8440/share';
      await Clipboard.setData(ClipboardData(text: shareUrl));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Copied: $shareUrl'),
            backgroundColor: const Color(0xFFEC5D10),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to get IP address: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _startShareSessionPolling() {
    _sessionTimer?.cancel();
    _sessionTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _pollShareSession();
    });
  }

  Future<void> _pollShareSession() async {
    if (_serverUrl == null) return;
    try {
      final res = await http.get(Uri.parse('$_serverUrl/share-session'));
      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      _shareSession = data;
      final status = (data['status'] as String?) ?? 'idle';

      if (!mounted) return;

      setState(() {
        switch (status) {
          case 'idle':
            _shareState = ShareState.waitingForClient;
            break;
          case 'connected':
            _shareState = ShareState.clientConnected;
            break;
          case 'preparing':
            _shareState = ShareState.preparing;
            break;
          case 'ready':
            _shareState = ShareState.readyToPermit;
            break;
          case 'permitted':
            _shareState = ShareState.permitted;
            break;
          case 'error':
            _shareState = ShareState.waitingForClient;
            break;
          default:
            _shareState = ShareState.waitingForClient;
        }
      });
    } catch (_) {
      // Ignore transient errors; polling will continue
    }
  }
}
