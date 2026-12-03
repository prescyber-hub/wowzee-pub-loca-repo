# Share Functionality Implementation Documentation

## Overview

This document provides comprehensive documentation of the APK sharing functionality in the Loca V6 application, including implementation details, UX flows, and technical architecture. The QR code flow has been excluded as requested.

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Core Components](#core-components)
3. [UX Flow Diagrams](#ux-flow-diagrams)
4. [Implementation Details](#implementation-details)
5. [Technical Specifications](#technical-specifications)
6. [Integration Points](#integration-points)

## Architecture Overview

### System Components

```mermaid
graph TB
    A[Main App UI] --> B[Share Handler]
    B --> C[Micro Server]
    C --> D[APK Discovery]
    C --> E[Network Discovery]
    C --> F[Share Session Management]
    
    G[Receiver Browser] --> H[Share Page]
    H --> I[Download APK]
    I --> J[Install APK]
    
    K[Admin Dashboard] --> L[APK Upload]
    L --> M[Database Storage]
    M --> N[Update Distribution]
    
    style B fill:#ec5d10,color:#fff
    style C fill:#2ecc71,color:#fff
    style H fill:#3498db,color:#fff
```

### Data Flow

```mermaid
sequenceDiagram
    participant User as Sender User
    participant App as Main App
    participant Share as Share Handler
    participant Server as Micro Server
    participant Browser as Receiver Browser
    participant APK as APK File
    
    User->>App: Tap Share Button
    App->>Share: Navigate to Share Handler
    Share->>Server: Start Share Session
    Server->>Server: Initialize UDP Discovery
    
    Note over Browser: Receiver opens http://[IP]:8440/share
    
    Browser->>Server: Connect to Share Page
    Server->>Share: Update Status (clientConnected)
    Share->>User: Show "Client Connected"
    
    User->>Share: Tap "Prepare App"
    Share->>Server: Request APK Preparation
    Server->>Server: Discover Installed APK
    Server->>Server: Validate APK
    Server->>Share: Status (preparing → ready)
    Share->>User: Show Progress & "Permit Download"
    
    User->>Share: Tap "Permit Download"
    Share->>Server: Grant Download Permission
    Server->>Share: Status (permitted)
    Share->>Browser: Update UI (Download Available)
    
    Browser->>Server: Download APK
    Server->>APK: Stream APK File
    APK->>Browser: APK Download Complete
    Browser->>Browser: Install APK
```

## Core Components

### 1. Share Handler (`lib/share_handler.dart`)

**Purpose**: Main UI interface for APK sharing functionality

**Key Features**:
- State management for share process
- Visual progress indicators
- Network status display
- User interaction handling

**Share States**:
```dart
enum ShareState {
  initializing,      // App starting up
  waitingForClient,  // Sender ready, waiting for browser to open /share
  clientConnected,   // Browser has opened /share
  preparing,         // Sender is preparing APK for sharing
  readyToPermit,     // APK ready, waiting for sender to permit download
  permitted,         // Sender has permitted, client can download
}
```

### 2. Micro Server (`lib/micro-server.dart`)

**Purpose**: Backend server handling APK distribution and network discovery

**Key Features**:
- Self-serving APK discovery
- UDP network discovery
- HTTP server for file serving
- Share session management

**Share Session States**:
```javascript
// Server-side states
{
  'idle': 'Waiting for client connection',
  'connected': 'Browser connected to share page',
  'preparing': 'APK being prepared for sharing',
  'ready': 'APK ready for download',
  'permitted': 'Download permission granted',
  'error': 'Something went wrong'
}
```

### 3. Main App Integration (`lib/page1.dart`)

**Purpose**: Integration point for share functionality in main application

**Key Features**:
- Share button placement
- Navigation to share handler
- Location dependency validation

## UX Flow Diagrams

### Sender Device Flow

```mermaid
flowchart TD
    A[User on Main App] --> B{Location Set?}
    B -->|No| C[Show Location Required]
    B -->|Yes| D[Tap Share Button]
    
    D --> E[Navigate to Share Handler]
    E --> F[Show Waiting for Client]
    F --> G[Display IP Address]
    
    G --> H{Browser Connected?}
    H -->|No| I[Continue Waiting]
    H -->|Yes| J[Show Client Connected]
    
    J --> K[User Taps Prepare App]
    K --> L[Show Progress Bar]
    L --> M[APK Preparation]
    
    M --> N{APK Ready?}
    N -->|No| O[Show Error]
    N -->|Yes| P[Show Ready Status]
    
    P --> Q[User Taps Permit Download]
    Q --> R[Grant Download Permission]
    R --> S[Show Download Permitted]
    
    S --> T[Wait for Download Completion]
    T --> U[Share Session Complete]
    
    style E fill:#ec5d10,color:#fff
    style J fill:#2ecc71,color:#fff
    style P fill:#f1c40f,color:#fff
    style S fill:#3498db,color:#fff
```

### Receiver Device Flow

```mermaid
flowchart TD
    A[Open Browser] --> B[Enter IP Address]
    B --> C[Navigate to /share]
    
    C --> D[Load Share Page]
    D --> E[Show Connecting Status]
    
    E --> F{Sender Prepares App?}
    F -->|No| G[Continue Waiting]
    F -->|Yes| H[Show Preparing Status]
    
    H --> I{APK Ready?}
    I -->|No| J[Show Error]
    I -->|Yes| K[Show Ready Status]
    
    K --> L{Sender Permits Download?}
    L -->|No| M[Continue Waiting]
    L -->|Yes| N[Show Download Available]
    
    N --> O[User Clicks Download]
    O --> P[Download APK File]
    P --> Q[Install APK]
    Q --> R[Share Complete]
    
    style D fill:#3498db,color:#fff
    style K fill:#f1c40f,color:#fff
    style N fill:#2ecc71,color:#fff
    style Q fill:#9b59b6,color:#fff
```

### State Transition Diagram

```mermaid
stateDiagram-v2
    [*] --> Initializing
    Initializing --> WaitingForClient : Server Ready
    WaitingForClient --> ClientConnected : Browser Connects
    ClientConnected --> Preparing : User Taps Prepare
    Preparing --> ReadyToPermit : APK Ready
    ReadyToPermit --> Permitted : User Taps Permit
    Permitted --> WaitingForClient : Download Complete
    
    Preparing --> Error : APK Not Found
    ReadyToPermit --> Error : Preparation Failed
    Error --> WaitingForClient : Reset Session
    
    WaitingForClient --> [*] : User Cancels
    Permitted --> [*] : Session Complete
```

## Implementation Details

### 1. Network Discovery

**UDP Broadcasting**:
- Port 8441 for discovery messages
- Broadcast message: "MICRO_SERVER_DISCOVERY"
- Device information exchange
- Session status sharing

**HTTP Server**:
- Port 8440 for main service
- CORS enabled for browser access
- HTTPS support for secure downloads
- Static file serving for APK files

### 2. APK Discovery System

**Self-Serving Architecture**:
```dart
class TrueSelfDiscovery {
  static Future<void> initialize() async {
    // Find actual installed APK on device
    _installedAPKPath = await APKSelfDiscovery.findInstalledAPK();
  }
  
  static String? getInstalledAPK() => _installedAPKPath;
}
```

**Discovery Methods**:
1. Android Package Manager API (preferred)
2. Standard Android install paths
3. Environment-based discovery
4. Runtime reflection

### 3. Share Session Management

**Session States**:
```javascript
// Share session object structure
{
  "status": "connected|preparing|ready|permitted|error",
  "client_ip": "192.168.1.100",
  "last_updated": "2026-03-05T08:00:00Z",
  "error": "Optional error message"
}
```

**Session Actions**:
- `prepare`: Start APK preparation
- `permit`: Grant download permission
- `reset`: Reset session to initial state

### 4. UI Components

**Share Handler Interface**:
```dart
class ShareHandler extends StatefulWidget {
  // Main share interface with state management
  // Progress indicators and status updates
  // Network status display
}
```

**Key UI Elements**:
- IP address display for browser connection
- Progress bar for APK preparation
- Status indicators for each share state
- Action buttons for user interactions

## Technical Specifications

### 1. File Structure

```
lib/
├── share_handler.dart          # Main share UI
├── micro-server.dart           # Backend server
├── page1.dart                  # Main app integration
└── config/
    └── app_config.dart         # Server configuration

backend2/
├── app.py                      # Flask backend
├── dashboard/
│   ├── dashboard.html          # Admin interface
│   └── dashboard.js            # Upload functionality
└── uploads/                    # APK storage
```

### 2. API Endpoints

**Micro Server Endpoints**:
- `GET /share` - Share page for browser access
- `POST /share-session` - Session management
- `GET /download-apk` - APK download
- `GET /api/status` - Server status

**Backend Endpoints**:
- `POST /admin/upload-apk` - APK upload
- `GET /admin/app-updates` - Update information
- `GET /uploads/<filename>` - File serving

### 3. Security Features

**File Validation**:
- APK format verification
- File size validation
- Security headers for downloads

**Network Security**:
- CORS configuration
- HTTPS support
- Session-based access control

### 4. Error Handling

**Common Error Scenarios**:
- Network connectivity issues
- Permission denials
- File corruption
- Session timeouts

**Error Recovery**:
- Session reset functionality
- User-friendly error messages
- Automatic retry mechanisms

## Integration Points

### 1. Session Management

**Dependencies**:
- Session status validation
- Account activation requirements
- Location service integration

**Integration Code**:
```dart
// Location dependency check
bool _hasValidLocation() {
  final activationManager = ActivationManager();
  final storedLocation = activationManager.getLocation('Delivery');
  return storedLocation != null &&
         storedLocation['lat'] != null &&
         storedLocation['lon'] != null &&
         storedLocation['lat'] != 0.0 &&
         storedLocation['lon'] != 0.0;
}
```

### 2. Wallet System

**Integration Points**:
- Balance display in share interface
- Payment processing for premium features
- Token management for share operations

### 3. Device Discovery

**Shared Components**:
- UDP discovery system
- Network status monitoring
- Peer-to-peer communication

### 4. Admin Dashboard

**Upload Integration**:
- APK upload functionality
- Version management
- Update distribution

## Usage Examples

### Basic Share Flow

1. **User initiates share**:
   ```dart
   Navigator.push(
     context,
     MaterialPageRoute(builder: (context) => const ShareHandler()),
   );
   ```

2. **Server setup**:
   ```dart
   await startMicroServer(port: 8440, enableHttps: true);
   ```

3. **Browser access**:
   ```
   http://192.168.1.100:8440/share
   ```

### Error Handling

```dart
try {
  await _prepareAppOnServer();
} catch (e) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('Failed to prepare app: $e'),
      backgroundColor: Colors.red,
    ),
  );
}
```

## Conclusion

This documentation provides a comprehensive overview of the APK sharing functionality in the Loca V6 application. The system implements a robust peer-to-peer sharing mechanism with proper error handling, security measures, and user-friendly interfaces.

The architecture supports both sender and receiver workflows with clear state management and visual feedback. The self-serving APK discovery ensures each device shares its own installed version, maintaining consistency across the network.

For implementation in other projects, the modular design allows for easy adaptation while maintaining the core functionality and user experience.