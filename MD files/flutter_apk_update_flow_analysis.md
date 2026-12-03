# Flutter APK Update Flow Analysis

## Overview

This document analyzes the APK upload and update system in the Loca V6 Flutter application, focusing on how the app detects when an uploaded file in the admin interface is marked as active and prompts users with a special dialog.

## System Architecture

### 1. Backend Components

**Admin Dashboard (backend2/dashboard/dashboard.js)**
- Chunked upload system for APK files
- Server-Sent Events (SSE) for real-time progress updates
- Finalization endpoint that processes uploaded chunks
- App updates management with active/inactive states

**Backend API (backend2/app.py)**
- `/admin/app-updates` - Returns list of available updates
- `/admin/toggle-update/{id}` - Activates/deactivates updates
- `/admin/delete-update/{id}` - Removes updates
- Authentication required for all admin endpoints

### 2. Flutter App Components

**Page1.dart - Main Update Detection**
- Polls backend every 5 seconds via `_loadFlags()` method
- Checks `app_update_available` flag and `update_link` from server
- Shows update dialog when new update is detected

**Key Update Flow Components:**

1. **Update Detection (`_loadFlags()` method)**
```dart
// Polls backend every 5 seconds
_pollTimer = Timer.periodic(const Duration(seconds: 5), (timer) {
  _loadFlags();
});

// Fetches update status from backend
final response = await http.get(
  Uri.parse('${AppConfig.baseUrl}/api/flags/$deviceId'),
  headers: {'Content-Type': 'application/json'},
);
```

2. **Update Dialog (`_showUpdateDialog()` method)**
```dart
void _showUpdateDialog() {
  showDialog(
    context: context,
    barrierDismissible: false, // Persistent dialog
    builder: (BuildContext context) {
      return AlertDialog(
        title: const Text('App Update Available'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('A new version is ready. Download and install to get the latest features.'),
            const SizedBox(height: 16),
            if (_isDownloading)
              LinearProgressIndicator(value: _downloadProgress)
            else
              const SizedBox.shrink(),
            if (_downloadedFilePath != null)
              const Text('Download complete! Ready to install.'),
          ],
        ),
        actions: [
          // Later, Download, Install buttons
        ],
      );
    },
  );
}
```

3. **Download Process (`_startDownload()` method)**
```dart
Future<void> _startDownload() async {
  setState(() {
    _isDownloading = true;
    _downloadProgress = 0.0;
  });

  // Permission handling for Android
  if (Platform.isAndroid) {
    final androidInfo = await DeviceInfoPlugin().androidInfo;
    final sdkInt = androidInfo.version.sdkInt;
    
    if (sdkInt >= 33) {
      // Android 13+: Use app's external directory (no special permissions)
      dir = await getExternalStorageDirectory();
    } else if (sdkInt >= 30) {
      // Android 11-12: Request MANAGE_EXTERNAL_STORAGE
      final status = await Permission.manageExternalStorage.request();
    } else {
      // Android 10 and below: Request WRITE_EXTERNAL_STORAGE
      final status = await Permission.storage.request();
    }
  }

  // Download APK from server
  final uri = Uri.parse('${AppConfig.baseUrl}${updateLink!}');
  final client = http.Client();
  final request = http.Request('GET', uri);
  
  try {
    final streamedResponse = await client.send(request);
    if (streamedResponse.statusCode != 200) {
      throw Exception('Download failed: HTTP ${streamedResponse.statusCode}');
    }

    // Stream download with progress tracking
    var receivedBytes = 0;
    final sink = file.openWrite();
    
    await for (final chunk in streamedResponse.stream) {
      sink.add(chunk);
      receivedBytes += chunk.length;
      
      if (totalBytes > 0 && mounted) {
        setState(() {
          _downloadProgress = receivedBytes / totalBytes;
        });
      }
    }
    
    await sink.close();
    
  } finally {
    client.close();
  }
}
```

4. **Installation Process (`_installApk()` method)**
```dart
Future<void> _installApk() async {
  if (_downloadedFilePath == null || !Platform.isAndroid) {
    return;
  }

  final file = File(_downloadedFilePath!);
  if (!await file.exists()) {
    return;
  }

  try {
    // Check install permissions
    if (Platform.isAndroid) {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      if (androidInfo.version.sdkInt >= 26) {
        final canInstall = await Permission.requestInstallPackages.request();
        if (!canInstall.isGranted) {
          _showInstallPermissionDialog();
          return;
        }
      }
    }

    // Use OpenFile plugin for installation
    final result = await OpenFile.open(_downloadedFilePath!);
    
    if (result.type == ResultType.done) {
      Navigator.of(context).pop(); // Close dialog
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('APK opened for installation'),
          backgroundColor: Colors.green,
        ),
      );
    }
    
  } catch (e) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Install failed: ${e.toString()}'),
        backgroundColor: Colors.red,
      ),
    );
  }
}
```

## Update Flow Sequence

### 1. Admin Upload Process
1. Admin uploads APK via chunked upload in dashboard
2. System processes and stores chunks
3. Admin marks update as "Active" in dashboard
4. Backend sets `app_update_available = true` and provides `update_link`

### 2. App Detection Process
1. App polls backend every 5 seconds via `_loadFlags()`
2. Compares local flags with server flags
3. If `app_update_available` is true and wasn't true before:
   - Sets `_updateDialogShown = true`
   - Calls `_showUpdateDialog()`

### 3. User Experience Flow
1. **Dialog Appears**: "App Update Available" with description
2. **User Options**:
   - "Later" - Dismisses dialog
   - "Download" - Starts download process
3. **During Download**:
   - Shows progress bar
   - Updates progress percentage
   - Displays "Download complete!" when done
4. **After Download**:
   - "Install" button appears
   - "Cancel" button to dismiss
5. **Installation**:
   - Requests install permissions if needed
   - Opens APK file for installation
   - Shows success/failure messages

## Key Features

### 1. Permission Handling
- **Android 13+**: Uses app's external directory (no special permissions)
- **Android 11-12**: Requests `MANAGE_EXTERNAL_STORAGE` permission
- **Android 10 and below**: Requests `WRITE_EXTERNAL_STORAGE` permission
- **Install Permissions**: Requests `REQUEST_INSTALL_PACKAGES` for Android 8.0+

### 2. Download Management
- **Progress Tracking**: Real-time download progress with percentage
- **Error Handling**: Comprehensive error handling for network issues
- **File Management**: Creates downloads directory, handles existing files
- **Platform Adaptation**: Different strategies for different Android versions

### 3. User Interface
- **Persistent Dialog**: Cannot be dismissed during download
- **Progress Visualization**: Linear progress indicator
- **Clear Messaging**: Informative text throughout the process
- **Error Feedback**: Clear error messages for failed operations

### 4. Security Considerations
- **Authentication**: All admin endpoints require authentication
- **Permission Checks**: Validates permissions before operations
- **File Verification**: Checks file existence before installation
- **Platform Safety**: Handles different Android security models

## Integration Points

### 1. Backend Integration
- **API Endpoints**: `/api/flags/{deviceId}` for status checks
- **Authentication**: Uses device ID for identification
- **Real-time Updates**: Polling mechanism for immediate detection

### 2. Platform Integration
- **Android**: Full APK download and installation support
- **iOS**: Limited to download only (no installation)
- **Desktop**: Download to documents directory

### 3. External Libraries
- **OpenFile**: For APK installation
- **Permission Handler**: For runtime permissions
- **Device Info Plus**: For Android version detection
- **Path Provider**: For file system access

## Current Limitations

1. **iOS Installation**: Cannot install APKs on iOS (expected limitation)
2. **Desktop Installation**: Cannot install APKs on desktop platforms
3. **Network Dependencies**: Requires stable internet connection
4. **Storage Permissions**: May fail if user denies permissions
5. **Install Permissions**: May fail if user denies install permissions

## Recommendations

1. **Enhanced Error Handling**: Add more specific error messages
2. **Background Downloads**: Consider background download support
3. **Update Scheduling**: Allow users to schedule updates
4. **Version Comparison**: Add version comparison logic
5. **Rollback Support**: Consider rollback mechanisms for failed updates

## Conclusion

The APK update system in Loca V6 provides a comprehensive solution for delivering app updates to users. It includes proper permission handling, progress tracking, error management, and a user-friendly interface. The system is well-integrated with the backend admin interface and provides a smooth update experience for users.