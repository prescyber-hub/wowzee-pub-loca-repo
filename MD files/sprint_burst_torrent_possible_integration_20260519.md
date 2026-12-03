# Sprint Burst: Torrent Functionality Integration Analysis

**Date:** 2026-05-19  
**Author:** Code Analysis  
**Source:** `../frostwire-jlibtorrent/sprint_burst_20260519_121523.md`  
**Status:** Analysis & Planning

---

## Executive Summary

The `frostwire-jlibtorrent` project provides a ready-to-use Java JNI wrapper for the libtorrent BitTorrent library. Key findings for integrating torrent functionality into `loca_v6`:

- **REST API Implementation**: 100% complete (Sections 16.1-16.5)
- **Android Integration**: Fully documented (Sections 11-16.11)
- **Native Libraries**: Pre-built for all Android architectures (arm, arm64, x86, x86_64) with 16KB page size support

---

## Integration Options for loca_v6

### Option A: Direct Android Integration (Recommended)

**Use Case:** Embedding torrent downloads directly in the Flutter Android app

**Prerequisites:**
- Android SDK located at `/home/garfield/android-dev/android-sdk`
- Min SDK 24+ (Android 7.0)

**Dependencies to Add** in `android/app/build.gradle`:
```gradle
dependencies {
    implementation 'com.frostwire:jlibtorrent:2.0.12.9'
    implementation 'com.frostwire:jlibtorrent-android-arm64:2.0.12.9'
    implementation 'com.frostwire:jlibtorrent-android-arm:2.0.12.9'
    implementation 'com.frostwire:jlibtorrent-android-x86_64:2.0.12.9'
    implementation 'com.frostwire:jlibtorrent-android-x86:2.0.12.9'
}
```

**Required Permissions** in `AndroidManifest.xml`:
```xml
<uses-permission android:name="android.permission.INTERNET" />
<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" />
```

### Option B: REST API Service (Desktop/Server)

**Use Case:** Local torrent proxy service communicating with Flutter via HTTP

**Status:** Ready for testing with native library present

**Endpoints Available:**
- `POST /api/v1/session/start` - Start session
- `POST /api/v1/torrents/magnet` - Add magnet (JSON body)
- `GET /api/v1/torrents` - List torrents
- `GET /api/v1/stats` - Get statistics
- `DELETE /api/v1/torrents/{infoHash}` - Remove torrent

---

## Implemented Components (Source: frostwire-jlibtorrent)

### REST API Layer (Ready)
| File | Purpose |
|------|---------|
| `TorrentRequest.java` | DTO for incoming requests |
| `TorrentResponse.java` | DTO for torrent status |
| `StatsResponse.java` | Session statistics |
| `TorrentController.java` | REST endpoint handler |
| `SessionController.java` | Session management endpoints |
| `TorrentService.java` | Wraps SessionManager for API |
| `TorrentRestServer.java` | Main Javalin server |

### Android Layer (Ready)
| File | Location |
|------|----------|
| `TorrentEngineService.java` | `android-library/` (Android Service) |
| `TorrentEnginePlugin.java` | `flutter_torrent_engine/` (Flutter plugin) |
| Dart API | `lib/src/torrent_engine.dart` |

---

## Integration Steps for loca_v6

### Step 1: Add Dependencies
```gradle
// In android/app/build.gradle
dependencies {
    implementation 'com.frostwire:jlibtorrent:2.0.12.9'
    implementation 'com.frostwire:jlibtorrent-android-arm64:2.0.12.9'
}
```

### Step 2: Create Android Service
Copy `TorrentEngineService.java` from `android-library/src/main/java/com/frostwire/jlibtorrent/android/` to `loca_v6/android/app/src/main/java/`

### Step 3: Create Flutter Plugin
Add `TorrentEnginePlugin.java` and register in `MainActivity.java`

### Step 4: Add Dart API (from flutter_torrent_engine)
```dart
// torrent_engine.dart - Copy from flutter_torrent_engine package
import 'dart:async';
import 'package:flutter/services.dart';

class TorrentEngine {
  static const MethodChannel _methodChannel =
      MethodChannel('torrent_engine/method');
  static const EventChannel _eventChannel =
      EventChannel('torrent_engine/status');

  static Future<void> start() async {
    await _methodChannel.invokeMethod('start');
  }

  static Future<void> stop() async {
    await _methodChannel.invokeMethod('stop');
  }

  static Future<Map<dynamic, dynamic>> getStats() async {
    return await _methodChannel.invokeMethod('stats');
  }

  static Future<Map<dynamic, dynamic>> addMagnet(
      String magnet, String savePath) async {
    return await _methodChannel.invokeMethod('addMagnet', {
      'magnet': magnet,
      'savePath': savePath,
    });
  }

  static Future<List<dynamic>> getTorrents() async {
    return await _methodChannel.invokeMethod('getTorrents');
  }

  static Stream<dynamic> get statusStream => _eventChannel.receiveBroadcastStream();
}
```

### Step 5: Usage in Flutter
```dart
await TorrentEngine.start();
await TorrentEngine.addMagnet(magnetUri, '/storage/emulated/0/Download');
final stats = await TorrentEngine.getStats();
```

---

## Testing Workflow

### Android Device Testing
1. Connect Android device or start emulator (API 24+)
2. Build and deploy: `flutter run`
3. Verify native library loads (check logcat for libjlibtorrent)

### Verification Points
- Session starts without errors
- Magnet link accepted and torrent added
- Progress updates received via callbacks/streams
- Files download to specified directory

---

## Key Considerations

### Storage Paths (Android)
```dart
// Use app-specific directory for scoped storage compliance
final directory = await getExternalStorageDirectory();
final savePath = '${directory.path}/torrents';
```

### Background Execution (Android 8+)
- Torrent downloads require foreground service
- Notification required via `startForegroundService`

### ProGuard Rules
Add to `proguard-rules.pro`:
```pro
-keep class com.frostwire.jlibtorrent.** { *; }
-keep class com.frostwire.jlibtorrent.swig.** { *; }
```

---

## Directive: Micro-Server Based Integration for Android Testing

**Goal:** Integrate torrent functionality INSIDE the micro-server (`lib/micro-server.dart`) running on Android device for endpoint testing before UI/UX development.

### Rationale
- Test REST endpoints against a live installed Android version
- Validate native library loading, session management, and torrent operations
- Confirm API contract before connecting Flutter UI
- Enable iterative development without requiring full UI implementation

### Integration Strategy

#### Phase 1: Micro-Server Endpoint Layer
Add these endpoints to `lib/micro-server.dart`:

```dart
// Add to _handleRequest switch statement
case '/api/v1/session/start':
  await _torrentSessionStart(request);
  break;
case '/api/v1/session/stop':
  await _torrentSessionStop(request);
  break;
case '/api/v1/session/status':
  await _torrentSessionStatus(request);
  break;
case '/api/v1/torrents/magnet':
  await _torrentAddMagnet(request);
  break;
case '/api/v1/torrents':
  await _torrentList(request);
  break;
case '/api/v1/stats':
  await _torrentStats(request);
  break;
```

#### Phase 2: Android Native Layer
1. Add jlibtorrent dependencies to `android/app/build.gradle`
2. Copy `TorrentEngineService.java` to `android/app/src/main/java/com/frostwire/jlibtorrent/android/`
3. Expose service via MethodChannel for micro-server to call

#### Phase 3: Testing Workflow
```bash
# On Android device with micro-server running
curl http://localhost:8440/api/v1/session/start
curl -X POST http://localhost:8440/api/v1/torrents/magnet \
  -H "Content-Type: application/json" \
  -d '{"magnet": "magnet:?xt=...", "savePath": "/storage/emulated/0/Download"}'
curl http://localhost:8440/api/v1/torrents
curl http://localhost:8440/api/v1/stats
curl -X POST http://localhost:8440/api/v1/session/stop
```

---

## Next Actions (Micro-Server First Approach)

| Phase | Task | Priority | Status |
|-------|------|----------|--------|
| P0 | Add torrent endpoints to `_handleRequest` in `lib/micro-server.dart` | High | ⬜ |
| P0 | Add jlibtorrent dependencies to `android/app/build.gradle` | High | ⬜ |
| P0 | Copy `TorrentEngineService.java` to Android source tree | High | ⬜ |
| P1 | Create MethodChannel wrapper in `TorrentEnginePlugin.java` | High | ⬜ |
| P1 | Test endpoints via curl on Android device | High | ⬜ |
| P2 | Add Dart API to `lib/` for Flutter UI consumption | Medium | ⬜ |
| P2 | Develop UI/UX after endpoint validation | Medium | ⬜ |

---

## References

- **Source Documentation:** `../frostwire-jlibtorrent/sprint_burst_20260519_121523.md` (932 lines)
- **Android Library Module:** `../frostwire-jlibtorrent/android-library/`
- **Flutter Plugin:** `../frostwire-jlibtorrent/flutter_torrent_engine/`
- **Core Java API:** `../frostwire-jlibtorrent/src/main/java/com/frostwire/jlibtorrent/`