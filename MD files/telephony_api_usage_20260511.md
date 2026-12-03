# Telephony API Usage in Wowzee (loca_v6)

> **Documentation of Android Telephony/SIM/SMS API usage in the Wowzee Flutter application.**
> Date: 2026-05-11

---

## Table of Contents

1. [Overview](#1-overview)
2. [Architecture](#2-architecture)
3. [SIM Information Plugin](#3-sim-information-plugin)
4. [SMS Information Plugin](#4-sms-information-plugin)
5. [Flutter Platform Channels (Dart Side)](#5-flutter-platform-channels-dart-side)
6. [UI Integration: Wallet Status Card](#6-ui-integration-wallet-status-card)
7. [Android Permissions](#7-android-permissions)
8. [API Reference](#8-api-reference)
9. [Data Flow Diagrams](#9-data-flow-diagrams)

---

## 1. Overview

The Wowzee app uses **custom native Android platform plugins** (not third-party packages) to access telephony APIs for:

- **SIM Card Information** — carrier name, network operator, SIM state, country ISO, MCC/MNC codes
- **SMS Information** — message counts (total/unread), SMS capability detection

These are implemented as **Flutter MethodChannel plugins** written in Kotlin, registered directly in `MainActivity.kt` rather than through the auto-generated plugin registry.

### Purpose

The telephony data is displayed in the **Wallet Status Card** UI widget, providing:
- Carrier network identification
- SMS-based payment message tracking (unread/total counts)
- Device identity verification

---

## 2. Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                        Flutter (Dart) Layer                         │
│                                                                     │
│  wallet_status_card.dart                                            │
│    └─ imports PlatformChannels                                      │
│         └─ calls getSimInfo() / getSmsInfo()                        │
│              └─ MethodChannel.invokeMethod()                        │
└──────────────────────────┬──────────────────────────────────────────┘
                           │ MethodChannel
                           │ "com.loca_v6/sim_info"
                           │ "com.loca_v6/sms_info"
                           ▼
┌─────────────────────────────────────────────────────────────────────┐
│                     Android Native (Kotlin) Layer                    │
│                                                                     │
│  MainActivity.kt                                                    │
│    └─ registers SimInfoPlugin() and SmsInfoPlugin()                 │
│                                                                     │
│  SimInfoPlugin.kt  ──── uses ────►  TelephonyManager                │
│                                      SubscriptionManager (API 22+)  │
│                                                                     │
│  SmsInfoPlugin.kt   ──── uses ────►  ContentResolver                │
│                                        (Telephony.Sms provider)     │
│                                        PackageManager               │
└─────────────────────────────────────────────────────────────────────┘
```

### Key Design Decision: Custom Plugins vs Third-Party

The app uses **custom native plugins** instead of packages like `telephony` or `sms` from pub.dev. This provides:
- **Minimal API surface** — only the needed functionality
- **Privacy-conscious** — only reads counts/timestamps, not message content
- **Direct control** — no dependency on third-party package maintenance

---

## 3. SIM Information Plugin

**File:** `android/app/src/main/kotlin/com/loca_v6/SimInfoPlugin.kt`

### Class: `SimInfoPlugin`

Implements `FlutterPlugin` and `MethodChannel.MethodCallHandler`.

#### Channel: `com.loca_v6/sim_info`

#### Method: `getSimInfo()`

Returns a `Map<String, Any>` with the following fields:

| Field | Type | Description | Source API |
|---|---|---|---|
| `carrierName` | String | Network operator name | `TelephonyManager.networkOperatorName` |
| `isNetworkRoaming` | Boolean | Whether device is roaming | `TelephonyManager.isNetworkRoaming` |
| `mobileCountryCode` | String | MCC (3 digits) | `TelephonyManager.networkOperator.substring(0,3)` |
| `mobileNetworkCode` | String | MNC (2-3 digits) | `TelephonyManager.networkOperator.substring(3)` |
| `simState` | String | SIM card state (see table below) | `TelephonyManager.simState` |
| `countryIso` | String | Network country ISO code | `TelephonyManager.networkCountryIso` |
| `detailedCarrierName` | String | Carrier name from subscription (API 22+) | `SubscriptionManager.activeSubscriptionInfoList[0].carrierName` |
| `simSlotIndex` | Int | SIM slot index (API 22+) | `SubscriptionInfo.simSlotIndex` |
| `subscriptionId` | Int | Subscription ID (API 22+) | `SubscriptionInfo.subscriptionId` |

#### SIM State Mapping

| Android Constant | Returned String |
|---|---|
| `SIM_STATE_ABSENT` | `"ABSENT"` |
| `SIM_STATE_NETWORK_LOCKED` | `"NETWORK_LOCKED"` |
| `SIM_STATE_PIN_REQUIRED` | `"PIN_REQUIRED"` |
| `SIM_STATE_PUK_REQUIRED` | `"PUK_REQUIRED"` |
| `SIM_STATE_READY` | `"READY"` |
| `SIM_STATE_NOT_READY` | `"NOT_READY"` |
| `SIM_STATE_PERM_DISABLED` | `"PERM_DISABLED"` |
| `SIM_STATE_CARD_IO_ERROR` | `"CARD_IO_ERROR"` |
| `SIM_STATE_CARD_RESTRICTED` | `"CARD_RESTRICTED"` |
| (other) | `"UNKNOWN"` |

#### Android APIs Used

| API Class | Methods Used | Min SDK |
|---|---|---|
| `TelephonyManager` | `getNetworkOperatorName()`, `getNetworkOperator()`, `isNetworkRoaming()`, `getSimState()`, `getNetworkCountryIso()` | API 1 |
| `SubscriptionManager` | `getActiveSubscriptionInfoList()` | API 22 (LOLLIPOP_MR1) |

#### Permission Required

- `android.permission.READ_PHONE_STATE` — checked at runtime; returns error map if not granted

---

## 4. SMS Information Plugin

**File:** `android/app/src/main/kotlin/com/loca_v6/SmsInfoPlugin.kt`

### Class: `SmsInfoPlugin`

Implements `FlutterPlugin` and `MethodChannel.MethodCallHandler`.

#### Channel: `com.loca_v6/sms_info`

#### Methods

| Method | Returns | Description |
|---|---|---|
| `getSmsInfo()` | `Map<String, Any>` | SMS statistics (counts, capability) |
| `checkSmsPermission()` | `Boolean` | Whether READ_SMS is granted |
| `requestSmsPermission()` | `Boolean` | Checks current status (actual request handled in Flutter) |

#### `getSmsInfo()` Return Fields

| Field | Type | Description | Source |
|---|---|---|---|
| `smsEnabled` | Boolean | Whether READ_SMS permission is granted | `ContextCompat.checkSelfPermission` |
| `totalMessages` | Int | Total SMS inbox count | `ContentResolver.query("content://sms/inbox")` |
| `unreadMessages` | Int | Count of unread messages | `Cursor` iteration checking `Telephony.Sms.READ == 0` |
| `lastSmsTime` | String | Timestamp of most recent SMS (epoch ms) | `Telephony.Sms.DATE` |
| `canSendSms` | Boolean | Device can send SMS | `PackageManager.hasSystemFeature(FEATURE_TELEPHONY)` |
| `supportsSms` | Boolean | Device supports SMS | `FEATURE_TELEPHONY` or `FEATURE_TELEPHONY_CDMA` |

#### Android APIs Used

| API Class | Methods Used | Min SDK |
|---|---|---|
| `ContentResolver` | `query(Uri, projection, ...)` | API 1 |
| `Telephony.Sms` | `_ID`, `READ`, `DATE` columns | API 1 |
| `PackageManager` | `hasSystemFeature()` | API 1 |

#### Permissions Required

- `android.permission.READ_SMS` — checked at runtime; returns zero counts if not granted

#### Privacy Note

The plugin only reads **message counts and timestamps** — it does **not** read message body content. The projection is limited to `_ID`, `READ`, and `DATE` columns only.

---

## 5. Flutter Platform Channels (Dart Side)

**File:** `lib/services/platform_channels.dart`

### Class: `PlatformChannels`

Static utility class wrapping the two MethodChannels.

```dart
static const MethodChannel _simChannel = MethodChannel('com.loca_v6/sim_info');
static const MethodChannel _smsChannel = MethodChannel('com.loca_v6/sms_info');
```

#### Methods

| Method | Returns | Description |
|---|---|---|
| `getSimInfo()` | `Future<Map<String, dynamic>>` | Fetches SIM/carrier information |
| `getSmsInfo()` | `Future<Map<String, dynamic>>` | Fetches SMS statistics |
| `checkSmsPermission()` | `Future<bool>` | Checks if SMS permission is granted |
| `requestSmsPermission()` | `Future<bool>` | Requests SMS permission (delegates to native) |

### Data Models

#### `SimInfo`

| Field | Type | Default |
|---|---|---|
| `carrierName` | String | `'Unknown'` |
| `countryIso` | String | `''` |
| `mobileNetworkCode` | String | `''` |
| `mobileCountryCode` | String | `''` |
| `isNetworkRoaming` | bool | `false` |
| `simState` | String | `'UNKNOWN'` |

Factory: `SimInfo.fromMap(Map<String, dynamic> map)`

#### `SmsInfo`

| Field | Type | Default |
|---|---|---|
| `totalMessages` | int | `0` |
| `unreadMessages` | int | `0` |
| `smsEnabled` | bool | `false` |
| `lastSmsTime` | String | `''` |

Factory: `SmsInfo.fromMap(Map<String, dynamic> map)`

---

## 6. UI Integration: Wallet Status Card

**File:** `lib/widgets/wallet_status_card.dart`

### Widget: `WalletStatusCard`

Displays telephony data in a three-row card layout:

```
┌──────────────────────────────────────────────┐
│  Regular                    Active ● ●       │
├──────────────────────────────────────────────┤
│  📶          💰              💬              │
│  Safaricom   1500 ST        3/12             │
│  (carrier)   (balance)      (Payments)       │
├──────────────────────────────────────────────┤
│  device_id_here                        [📋]  │
└──────────────────────────────────────────────┘
```

### Data Loading Flow

```
_initializeDeviceInfo()
  ├── _requestPermissions()
  │     ├── Permission.phone.request()   ← READ_PHONE_STATE
  │     └── Permission.sms.request()     ← READ_SMS
  │
  ├── _loadCarrierInfo()
  │     └── PlatformChannels.getSimInfo()
  │           └── MethodChannel → SimInfoPlugin.getSimInformation()
  │
  └── _loadSmsInfo()
        └── PlatformChannels.getSmsInfo()
              └── MethodChannel → SmsInfoPlugin.getSmsInformation()
```

### Permission Handling

- Uses `permission_handler` package (`Permission.phone`, `Permission.sms`)
- Shows a dialog with "Open Settings" option if permission is permanently denied
- Gracefully degrades to "Unknown" / "0/0" if permissions are not granted

### Carrier Animation

The carrier name cycles through a display animation:
1. Shows `"Connected"` for 2 seconds
2. Shows actual carrier name (e.g., `"Safaricom"`) for 3 seconds
3. Returns to `"Connected"` for 3 seconds
4. Repeats every 8 seconds

---

## 7. Android Permissions

### Declared in `AndroidManifest.xml`

```xml
<!-- SIM Card and SMS permissions for wallet functionality -->
<uses-permission android:name="android.permission.READ_PHONE_STATE" />
<uses-permission android:name="android.permission.READ_PHONE_NUMBERS" />
<uses-permission android:name="android.permission.READ_SMS" />
<uses-permission android:name="android.permission.RECEIVE_SMS" />
```

### Runtime Permission Flow

| Permission | When Requested | UI Impact if Denied |
|---|---|---|
| `READ_PHONE_STATE` | On wallet card load | Carrier shows "Permission Required" |
| `READ_SMS` | On wallet card load | SMS shows "0/0", `smsEnabled: false` |

### Permission Groups

- `READ_PHONE_STATE` belongs to the **PHONE** permission group
- `READ_SMS` belongs to the **SMS** permission group
- Both are considered **dangerous** permissions and require runtime requests on Android 6.0+

---

## 8. API Reference

### Native Plugin Registration

**File:** `android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt`

```kotlin
override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    flutterEngine.plugins.add(SimInfoPlugin())
    flutterEngine.plugins.add(SmsInfoPlugin())
    // ... package_info channel also registered here
}
```

### MethodChannel Identifiers

| Channel Name | Plugin Class | Dart Handler |
|---|---|---|
| `com.loca_v6/sim_info` | `SimInfoPlugin` | `PlatformChannels._simChannel` |
| `com.loca_v6/sms_info` | `SmsInfoPlugin` | `PlatformChannels._smsChannel` |
| `package_info` | (inline in MainActivity) | (separate handler) |

### Error Handling

Both plugins return error maps rather than throwing exceptions:

```dart
// Dart side catches PlatformException
try {
  final result = await _simChannel.invokeMethod('getSimInfo');
  return Map<String, dynamic>.from(result ?? {});
} on PlatformException catch (e) {
  print('Error getting SIM info: ${e.message}');
  return {};
}
```

---

## 9. Data Flow Diagrams

### SIM Info Request Flow

```mermaid
sequenceDiagram
    participant WC as WalletStatusCard
    participant PC as PlatformChannels (Dart)
    participant SP as SimInfoPlugin (Kotlin)
    participant TM as TelephonyManager
    participant SM as SubscriptionManager (API 22+)

    WC->>WC: _loadCarrierInfo()
    WC->>PC: getSimInfo()
    PC->>SP: MethodChannel.invokeMethod("getSimInfo")
    
    activate SP
    SP->>SP: getSimInformation()
    
    SP->>TM: getNetworkOperatorName()
    TM-->>SP: "Safaricom"
    
    SP->>TM: getNetworkOperator()
    TM-->>SP: "63902"
    
    SP->>SP: parse MCC/MNC from operator
    
    SP->>TM: isNetworkRoaming()
    TM-->>SP: false
    
    SP->>TM: getSimState()
    TM-->>SP: SIM_STATE_READY
    
    SP->>TM: getNetworkCountryIso()
    TM-->>SP: "KE"
    
    alt API 22+ (LOLLIPOP_MR1)
        SP->>SM: getActiveSubscriptionInfoList()
        SM-->>SP: [SubscriptionInfo]
        SP->>SP: extract carrierName, simSlotIndex, subscriptionId
    end
    
    SP-->>PC: Map { carrierName, simState, countryIso, ... }
    deactivate SP
    
    PC-->>WC: Map<String, dynamic>
    WC->>WC: setState(_carrier = "Safaricom")
```

### SMS Info Request Flow

```mermaid
sequenceDiagram
    participant WC as WalletStatusCard
    participant PC as PlatformChannels (Dart)
    participant SP as SmsInfoPlugin (Kotlin)
    participant PM as PackageManager
    participant CR as ContentResolver

    WC->>WC: _loadSmsInfo()
    WC->>PC: getSmsInfo()
    PC->>SP: MethodChannel.invokeMethod("getSmsInfo")
    
    activate SP
    SP->>SP: getSmsInformation()
    
    SP->>SP: checkSmsPermission()
    alt Permission Granted
        SP->>CR: query("content://sms/inbox", [_ID, READ, DATE], null, null, "DATE DESC")
        activate CR
        CR-->>SP: Cursor
        deactivate CR
        
        SP->>SP: iterate cursor for counts
        Note over SP: totalMessages = cursor.count<br/>unreadMessages = count where READ == 0<br/>lastSmsTime = first row DATE
        
        SP->>PM: hasSystemFeature(FEATURE_TELEPHONY)
        PM-->>SP: true
        
        SP-->>PC: Map { totalMessages, unreadMessages, smsEnabled, ... }
    else Permission Denied
        SP-->>PC: Map { totalMessages: 0, unreadMessages: 0, error: "READ_SMS permission not granted" }
    end
    deactivate SP
    
    PC-->>WC: Map<String, dynamic>
    WC->>WC: setState(_smsStatus = "3/12")
```

### Permission Request Flow

```mermaid
flowchart TD
    A[WalletStatusCard.initState] --> B[_initializeDeviceInfo]
    B --> C[_requestPermissions]
    
    C --> D{Phone Permission<br/>Granted?}
    D -->|No| E[Request Permission.phone]
    E --> F{Result?}
    F -->|Granted| G[✅ Phone permission]
    F -->|Permanently Denied| H[Show Settings Dialog]
    F -->|Denied| I[Continue with limited data]
    
    D -->|Yes| G
    
    C --> J{SMS Permission<br/>Granted?}
    J -->|No| K[Request Permission.sms]
    K --> L{Result?}
    L -->|Granted| M[✅ SMS permission]
    L -->|Permanently Denied| N[Show Settings Dialog]
    L -->|Denied| O[Continue with limited data]
    
    J -->|Yes| M
    
    G --> P[_loadCarrierInfo]
    M --> Q[_loadSmsInfo]
    P --> R[setState: _isLoading = false]
    Q --> R
```

### Complete Initialization Flow

```mermaid
flowchart TD
    START([Wallet Card Loads]) --> PERM[_requestPermissions]
    
    PERM --> SIM[_loadCarrierInfo]
    PERM --> SMS[_loadSmsInfo]
    
    SIM --> SIM_PC[PlatformChannels.getSimInfo]
    SIM_PC --> SIM_MC[MethodChannel: com.loca_v6/sim_info]
    SIM_MC --> SIM_NATIVE[SimInfoPlugin.getSimInformation]
    
    SIM_NATIVE --> TM1[TelephonyManager<br/>networkOperatorName]
    SIM_NATIVE --> TM2[TelephonyManager<br/>networkOperator]
    SIM_NATIVE --> TM3[TelephonyManager<br/>isNetworkRoaming]
    SIM_NATIVE --> TM4[TelephonyManager<br/>simState]
    SIM_NATIVE --> TM5[TelephonyManager<br/>networkCountryIso]
    SIM_NATIVE --> SUB[SubscriptionManager<br/>activeSubscriptionInfoList]
    
    TM1 --> SIM_RESULT[Return Map to Dart]
    TM2 --> SIM_RESULT
    TM3 --> SIM_RESULT
    TM4 --> SIM_RESULT
    TM5 --> SIM_RESULT
    SUB --> SIM_RESULT
    
    SIM_RESULT --> SIM_UI[Update Carrier: Safaricom]
    SIM_UI --> ANIM[Start Carrier Animation Cycle]
    
    SMS --> SMS_PC[PlatformChannels.getSmsInfo]
    SMS_PC --> SMS_MC[MethodChannel: com.loca_v6/sms_info]
    SMS_MC --> SMS_NATIVE[SmsInfoPlugin.getSmsInformation]
    
    SMS_NATIVE --> SMS_PERM{READ_SMS<br/>Granted?}
    SMS_PERM -->|Yes| SMS_QUERY[ContentResolver.query<br/>content://sms/inbox]
    SMS_PERM -->|No| SMS_ERROR[Return zero counts]
    
    SMS_QUERY --> SMS_CURSOR[Iterate Cursor]
    SMS_CURSOR --> SMS_COUNT[Count total + unread]
    SMS_COUNT --> SMS_CAP[PackageManager<br/>hasSystemFeature]
    SMS_CAP --> SMS_RESULT[Return Map to Dart]
    SMS_ERROR --> SMS_RESULT
    
    SMS_RESULT --> SMS_UI[Update SMS Status: 3/12]
    
    SIM_UI --> DONE[✅ Card Displayed]
    SMS_UI --> DONE
```

---

## Appendix: File Reference

| File | Purpose |
|---|---|
| `android/app/src/main/kotlin/com/loca_v6/SimInfoPlugin.kt` | Native SIM info plugin (Kotlin) |
| `android/app/src/main/kotlin/com/loca_v6/SmsInfoPlugin.kt` | Native SMS info plugin (Kotlin) |
| `android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt` | Plugin registration + package info channel |
| `lib/services/platform_channels.dart` | Dart-side MethodChannel wrappers + data models |
| `lib/widgets/wallet_status_card.dart` | UI widget consuming telephony data |
| `android/app/src/main/AndroidManifest.xml` | Permission declarations |
| `pubspec.yaml` | Flutter dependencies (permission_handler) |

---

*Documentation generated from source code analysis — Wowzee (loca_v6) Telephony API Usage*