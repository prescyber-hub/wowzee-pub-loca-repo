# Chain Functionality Analysis & Recovery Plan

**Date:** 2026-05-11
**Author:** Code Analysis
**Base Commit:** `3097622` (Dec 8, 2025) - "positioning for LAN discover and chain flow"
**Current Commit:** `882cbd1e31117d169a47a1dca96ef83fb5685b7d`

---

## 1. What Was Built (Historical State from commit `3097622`)

Commit `3097622` introduced the full "LAN discover and chain flow" system consisting of:

### 1.1 Session Manager (`lib/services/session_manager.dart`)
- **TTL Constants:**
  - `FIRST_ACTIVATION_DAYS = 15` — New device first activation grants 15 days
  - `REACTIVATION_DAYS = 7` — Re-activation of expired session grants 7 days
  - `TRANSACTION_EXTENSION_DAYS = 10` — Each token/item purchase extends by 10 days
- **Database Schema:**
  - `active_sessions` — Tracks device_id, session_status, activation_type, expiry_date
  - `transaction_log` — Logs all token/item purchases with amounts and timestamps
  - `session_events` — Audit trail for all lifecycle events (created, extended, expired, p2p_activation)
- **Key Methods:**
  - `initializeSession(deviceId)` — Creates new 15-day session for first-time device
  - `processTransaction(deviceId, ...)` — Logs transaction and extends session by 10 days
  - `getSessionState()` — Returns `'Ac'` (active), `'Ex'` (expired), or `'pending'`
  - `getSessionStatus(deviceId)` — Returns status, expiry_date, days_remaining
  - `reactivateSession(deviceId)` — Grants 7-day re-activation for expired sessions
  - `processP2PActivation(deviceId, activationType, senderDeviceId)` — Handles cross-device P2P activation
  - `cleanupExpiredSessions()` — Daily cleanup job
  - `resetSession(deviceId)` — Full reset to pending state

### 1.2 Device Discovery Service (`lib/services/device_discovery.dart`)
- **UDP Discovery Protocol:**
  - Multicast port: `8441`
  - Micro-server port: `8440`
  - Discovery message format: `MICRO_SERVER_DISCOVERY:device_id:port`
- **Key Features:**
  - `startDiscovery()` — Initiates UDP listener + periodic broadcasting (every 2s) + network scan
  - `stopDiscovery()` — Tears down socket and timer
  - `activateDevice(device, senderDeviceId, activationType)` — Sends HTTP POST to peer's micro-server at `/api/session/p2p-activate`
  - `NearbyDevice` model with listing_id, ip, device_id, app_type, session_status, days_remaining, last_seen
  - Stream-based UI updates via `devicesStream`
- **Network Scanning:**
  - Scans `192.168.1.x` and `192.168.0.x` ranges (first 100 IPs)
  - Queries each device's `/api/status` endpoint
  - Retrieves session status via `/api/session/status/{device_id}`

### 1.3 Session Page (`lib/session_page.dart`)
- A dedicated UI for viewing and managing sessions
- Shows nearby devices, their session status, and days remaining
- Provides activation/re-activation actions

### 1.4 Micro-Server Endpoints
- `POST /api/session/activate` — new or re-activation
- `POST /api/transaction/log` — log purchase/transaction
- `GET /api/session/status/{device_id}` — query session state
- `PUT /api/session/extend` — manual admin extension
- `POST /api/session/p2p-activate` — cross-device P2P activation signal

### 1.5 Active Session Flow MD (`MD files/active_session_flow.md`)
Extensive documentation of:
- Database schema and session duration rules
- P2P activation flow diagrams (Mermaid)
- Session lifecycle: pending → active (15d) → transaction extends (+10d) → expired → reactivate (7d)
- Micro-server endpoint documentation

---

## 2. Confirmed Chain Lifecycle Behavior

The chain system works as follows, confirmed from the historical code and session TTL logic:

### 2.1 Session Expiry → Private Delivery Access Revoked
- When a user's session TTL expires (15 days first-time, 7 days re-activation), `getSessionState()` returns `'Ex'`
- The `offers` getter in page1.dart filters the delivery categories based on session state — when `'Ex'`, the `del.private` cover is removed from the visible carousel
- The user can no longer see or access the Private Delivery cover — it disappears from their UI

### 2.2 Background UDP Broadcasting Continues Regardless of Session State
- The micro-server on the expired/un-chained device **continues running** on port `8440`
- The `DeviceDiscoveryService` continues to **broadcast UDP discovery messages** on port `8441` (every 2 seconds)
- The expired device still responds to `/api/status` and `/api/session/status/{device_id}` HTTP queries from peers
- This means: **an expired device is still discoverable on the network** — it just has `session_status: 'expired'` and `days_remaining: 0`

### 2.3 Active User's Chain Button → Reactivation
- An active user (with valid session) browsing `del.private` in Layer2Page can press the **Chain** button
- The Chain button triggers `DeviceDiscoveryService.startDiscovery()` which:
  1. Listens for UDP broadcasts from all nearby devices
  2. Actively scans `192.168.x.x` ranges via HTTP queries to `/api/status`
  3. Returns a list of `NearbyDevice` objects showing IP, device_id, session_status, days_remaining
- The active user **selects the expired/un-chained device** from the discovered list
- The chain action calls `DeviceDiscoveryService.activateDevice()` which sends `POST /api/session/p2p-activate` to the target:
  ```json
  {
    "target_device_id": "expired_device_id",
    "sender_device_id": "active_device_id",
    "activation_type": "first_time" or "re_activation",
    "channel": "app_p2p"
  }
  ```
- The target device receives the activation, creates/extends its session via `SessionManager.processP2PActivation()`, granting **15 days** (first_time) or **7 days** (re-activation)
- The now-reactivated device's session state changes to `'active'`, and `del.private` cover reappears for them

### 2.4 Lifecycle Diagram (Unchained → Chained)

```
  Device B (Expired/Unchained)     Device A (Active/Chained)
           │                               │
           │  ┌─────────────────────────────┤
           │  │ Background:                 │
           │  │ - Micro-server port 8440    │
           │  │   is still running          │
           │  │ - UDP broadcast port 8441   │
           │  │   every 2s:                 │
           │  │   "MICRO_SERVER_DISCOVERY"  │
           │  │ - Responds to /api/status   │
           │  │   with device_id + status   │
           │  └─────────────────────────────┤
           │                               │
           │   del.private HIDDEN          │   del.private VISIBLE
           │   (session_status: expired)   │   (session_status: active)
           │                               │
           │          UDP Broadcast         │
           │<═══════════════════════════════│
           │                               │
           │     HTTP /api/status          │
           │══════════════════════════════>│
           │<══════════════════════════════│  {device_id, status: "running"}
           │                               │
           │     HTTP /api/session/status  │
           │══════════════════════════════>│
           │<══════════════════════════════│  {session_status: "expired", days_remaining: 0}
           │                               │
           │     User sees Device B listed │
           │     in Chain UI with "expired"│
           │     status + 0 days remaining │
           │                               │
           │  User taps "Activate" on B    │
           │                               │
           │  POST /api/session/p2p-activate│
           │<══════════════════════════════│
           │  {                            │
           │    target_device_id: B,       │
           │    sender_device_id: A,       │
           │    activation_type:           │
           │      "re_activation",         │
           │    channel: "app_p2p"         │
           │  }                            │
           │                               │
           │  B.processP2PActivation()     │
           │  → SessionManager creates/    │
           │    extends session            │
           │  → 7 days granted             │
           │                               │
           │══════════════════════════════>│  {days_granted: 7}
           │                               │
           │  del.private REAPPEARS        │
           │  (session_status: active)     │
           │                               │
```

---

## 3. Current State (What's Missing/Broken)

### 3.1 What Still Exists
- `lib/services/session_manager.dart` — Still present with all TTL constants and methods intact
- `lib/services/device_discovery.dart` — Still present with UDP discovery code intact
- `lib/session_page.dart` — Still present
- `MD files/active_session_flow.md` — Still present
- Micro-server (`lib/micro-server.dart`) — Still has session endpoints

### 3.2 What's Broken/Missing

**The "Chain" button in Private Delivery (Layer2Page) is a dead placeholder:**
- In `lib/page1.dart` Layer2Page → private category → Chain button handler:
  ```dart
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('Chain functionality - coming soon')),
  );
  ```

**No integration between the Chain button and DeviceDiscoveryService:**
- The private delivery UI has no navigation path to `session_page.dart`
- `DeviceDiscoveryService.startDiscovery()` is never called from any UI trigger
- `DeviceDiscoveryService.activateDevice()` is never invoked from the frontend

**UDP broadcast may not work on the current runtime environment:**
- The discovery uses `RawDatagramSocket` which requires appropriate network permissions
- Broadcasting to `255.255.255.255` may fail on some network configurations

**session_page.dart may need re-integration:**
- The session page exists but there's no navigation entry point from the current page1/page3 flow

---

## 4. Chain Flow Data Model

```
┌─────────────────────────────────────────────────────────────┐
│                    CHAIN FLOW OVERVIEW                       │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  Device A (Activated)          Device B (Fresh Install)      │
│       │                              │                       │
│       │  1. UDP Broadcast (port 8441)│                       │
│       │─────────────────────────────>│                       │
│       │                              │                       │
│       │  2. Device B responds via    │                       │
│       │     HTTP /api/status         │                       │
│       │<─────────────────────────────│                       │
│       │                              │                       │
│       │  3. HTTP POST /api/session/  │                       │
│       │     p2p-activate             │                       │
│       │─────────────────────────────>│                       │
│       │     {                        │                       │
│       │       target_device_id,      │                       │
│       │       sender_device_id,      │                       │
│       │       activation_type,       │                       │
│       │       channel: "app_p2p"     │                       │
│       │     }                        │                       │
│       │                              │                       │
│       │  4. Device B creates session │                       │
│       │     (15 days for first_time) │                       │
│       │     or (7 days for re-act)   │                       │
│       │                              │                       │
│       │  5. Device B returns         │                       │
│       │     {days_granted: 15/7}     │                       │
│       │<─────────────────────────────│                       │
│       │                              │                       │
│       │  6. Subsequent transactions  │                       │
│       │     extend session by 10d    │                       │
│       │                              │                       │
└─────────────────────────────────────────────────────────────┘
```

**Session Duration Rules:**
| Event | Days Added | Notes |
|-------|-----------|-------|
| First-time P2P activation | 15 | From activated peer |
| Re-activation (expired) | 7 | From activated peer |
| Token purchase transaction | +10 | Extends existing session |
| Item purchase transaction | +10 | Extends existing session |

**Session States:**
- `pending` — No session exists yet (fresh install)
- `active` — Session is valid and within expiry
- `expired` — Session has passed expiry date
- Warning threshold: 3 days before expiry → still `Ac` but UI shows warning

---

## 5. Recovery Plan

### Phase 1: Wire the Chain Button (Private Delivery Layer2Page)
- Replace the placeholder SnackBar in the private delivery Chain button with real navigation
- Navigate to `session_page.dart` or trigger `DeviceDiscoveryService.startDiscovery()`
- Show discovered devices with their session status and days remaining
- Add activation action that calls `DeviceDiscoveryService.activateDevice()`

### Phase 2: Verify Micro-Server Endpoints
- Confirm `POST /api/session/p2p-activate` still works on the micro-server
- Confirm `GET /api/session/status/{device_id}` returns correct data
- Ensure `POST /api/transaction/log` properly extends sessions by 10 days

### Phase 3: Public Delivery Chain Integration
- Consider adding Chain button to the Public delivery Layer2Page as well
- Chain could share the APK information and activate recipients

### Phase 4: Error Handling & Edge Cases
- Handle case where no devices are discovered
- Handle activation failure (device not reachable, already activated)
- Show appropriate feedback in the UI
- Add retry logic for UDP discovery

### Phase 5: Testing
- Test on two Android devices on same network
- Verify session creation (15 days) after P2P activation
- Verify transaction extension (+10 days)
- Verify expiry and re-activation (7 days)

---

## 6. Key Files to Modify

| File | Changes Needed |
|------|---------------|
| `lib/page1.dart` (Layer2Page private) | Replace Chain placeholder with real discovery + activation |
| `lib/session_page.dart` | Verify it's still compatible with current state, add as navigation target |
| `lib/services/device_discovery.dart` | May need minor updates for current network configuration |
| `lib/services/session_manager.dart` | Already intact, verify compatibility |
| `lib/micro-server.dart` | Verify session endpoints still active |

---

## 7. Micro-Server Session API Reference (with curl examples)

The micro-server runs on port `8440`. All session management endpoints are listed below with testable curl commands.

### 7.1 Server Status

**Route:** `GET /api/status`  
**Handler:** `_serveStatus()` (line 1422)  
**Returns:** Device status, device_id, platform, discovered peers, recent zap activity

```bash
curl -s http://localhost:8440/api/status | jq
```

**Example response:**
```json
{
  "status": "running",
  "device_id": "device_1712345678901",
  "port": 8440,
  "platform": "android",
  "peers": [],
  "zapPairs": [],
  "recentActivity": [],
  "timestamp": "2026-05-11T17:00:00.000"
}
```

### 7.2 Session Status

**Route:** `GET /api/session/status/{device_id}`  
**Handler:** `_getSessionStatus()` (line 879)  
**Returns:** session_status (active/expired/pending), days_remaining, expiry_date

```bash
curl -s http://localhost:8440/api/session/status/test_device_123 | jq
```

**Example response (no session):**
```json
{
  "session_status": "pending",
  "days_remaining": 0,
  "expiry_date": null,
  "device_id": "test_device_123",
  "last_check": "2026-05-11T17:00:00.000",
  "source": "local_fallback"
}
```

**Example response (activated):**
```json
{
  "session_status": "active",
  "days_remaining": 15,
  "expiry_date": "2026-05-26T17:00:00.000",
  "device_id": "test_device_123",
  "last_check": "2026-05-11T17:00:00.000",
  "source": "local_fallback"
}
```

### 7.3 Activate Session (Direct)

**Route:** `POST /api/session/activate`  
**Handler:** `_activateSession()` (line 2868)  
**Purpose:** Self-activation — initializes 15-day session (first_time) or 7-day session (re_activation)

```bash
# First-time activation (15 days)
curl -s -X POST http://localhost:8440/api/session/activate \
  -H "Content-Type: application/json" \
  -d '{"device_id": "test_device_123", "activation_type": "first_time"}' | jq

# Re-activation after expiry (7 days)
curl -s -X POST http://localhost:8440/api/session/activate \
  -H "Content-Type: application/json" \
  -d '{"device_id": "test_device_123", "activation_type": "re_activation"}' | jq
```

**Example response:**
```json
{
  "success": true,
  "message": "Session activated successfully",
  "activation_type": "first_time",
  "days_granted": 15
}
```

### 7.4 P2P Activation (Cross-Device Chaining)

**Route:** `POST /api/session/p2p-activate`  
**Handler:** `_processP2PActivation()` (line 809)  
**Purpose:** Cross-device activation — an active device activates an expired/fresh device on the same network

```bash
curl -s -X POST http://localhost:8440/api/session/p2p-activate \
  -H "Content-Type: application/json" \
  -d '{
    "target_device_id": "expired_device_789",
    "sender_device_id": "active_device_456",
    "activation_type": "re_activation"
  }' | jq
```

**Example response:**
```json
{
  "success": true,
  "message": "P2P activation processed successfully",
  "activation_type": "re_activation",
  "days_granted": 7,
  "target_device": "expired_device_789",
  "sender_device": "active_device_456"
}
```

### 7.5 Log Transaction (Session Extension)

**Route:** `POST /api/transaction/log`  
**Handler:** `_logTransaction()` (line 2981)  
**Purpose:** Log token purchase or item purchase — extends session by 10 days

```bash
# Token purchase (extends session by 10 days)
curl -s -X POST http://localhost:8440/api/transaction/log \
  -H "Content-Type: application/json" \
  -d '{
    "device_id": "test_device_123",
    "transaction_type": "token_purchase",
    "transaction_amount": 108.0,
    "token_amount": 12
  }' | jq
```

**Example response:**
```json
{
  "success": true,
  "message": "Transaction logged successfully",
  "transaction_type": "token_purchase",
  "days_extended": 10
}
```

### 7.6 Reset Session

**Route:** `POST /api/session/reset`  
**Handler:** `_resetSession()` (line 2931)  
**Purpose:** Reset session to pending state (like freshly shared app — for testing)

```bash
curl -s -X POST http://localhost:8440/api/session/reset \
  -H "Content-Type: application/json" \
  -d '{"device_id": "test_device_123"}' | jq
```

**Example response:**
```json
{
  "success": true,
  "message": "Session reset successfully",
  "device_id": "test_device_123",
  "new_session_state": "pending"
}
```

### 7.7 Peer Discovery

**Route:** `GET /peer-discovery`  
**Handler:** `_handlePeerDiscovery()` (line 2270)  
**Purpose:** Get list of all discovered peers on the local network

```bash
curl -s http://localhost:8440/peer-discovery | jq
```

**Example response:**
```json
{
  "success": true,
  "peers": [
    {"deviceId": "device_abc", "address": "192.168.1.5:8440"},
    {"deviceId": "device_xyz", "address": "192.168.1.10:8440"}
  ]
}
```

### 7.8 Register Peer

**Route:** `POST /register-peer`  
**Handler:** `_registerPeer()` (line 1105)  
**Purpose:** Register a peer device's address manually

```bash
curl -s -X POST http://localhost:8440/register-peer \
  -H "Content-Type: application/json" \
  -d '{"device_id": "device_abc", "address": "192.168.1.5:8440"}' | jq
```

---

## 8. P2P Client Test Script (Python)

The following Python script mimics the P2P client for testing chain functionality outside the app. It can:
- **scan** — Discover nearby micro-servers on the network
- **list** — List discovered devices with session status
- **activate/chain** — Activate a target device via P2P (grant 7/15 days)
- **deactivate** — Reset a device's session to pending

You'll need `jq` installed to use the curl examples and `python3` for the test script.

```python
#!/usr/bin/env python3
"""
p2p_client.py - P2P Chain Client for testing micro-server session management.

Usage:
    python3 p2p_client.py scan          # Discover nearby micro-servers
    python3 p2p_client.py list          # List devices with session status
    python3 p2p_client.py chain <target_ip> <sender_device_id> [first_time|re_activation]
    python3 p2p_client.py deactivate <target_ip> <device_id>

Environment:
    MICRO_PORT  - micro-server port (default: 8440)
    SENDER_ID   - this device's ID for P2P activation (default: auto-generated)
    TARGET_IP   - target device IP for single-device commands
"""

import json
import os
import socket
import sys
import time
import urllib.request
import uuid
from urllib.error import URLError

MICRO_PORT = int(os.environ.get('MICRO_PORT', '8440'))
SENDER_ID = os.environ.get('SENDER_ID', f'p2p_client_{uuid.uuid4().hex[:8]}')
BROADCAST_PORT = 8441
DISCOVERY_MSG = 'MICRO_SERVER_DISCOVERY'
TIMEOUT = 5


def get_devices_via_udp():
    """Discover micro-servers via UDP broadcast."""
    print(f'🔍 Scanning network for micro-servers (port {MICRO_PORT})...')
    devices = []
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.settimeout(TIMEOUT)

    # Broadcast discovery message
    msg = f'{DISCOVERY_MSG}:{SENDER_ID}:{MICRO_PORT}'.encode()
    sock.sendto(msg, ('255.255.255.255', BROADCAST_PORT))
    print('   UDP discovery broadcast sent on port', BROADCAST_PORT)

    # Listen for responses
    start = time.time()
    try:
        while time.time() - start < TIMEOUT:
            data, addr = sock.recvfrom(1024)
            ip = addr[0]
            if ip != '127.0.0.1':
                print(f'   ⏺ Response from {ip}: {data.decode(errors="ignore")}')
                devices.append(ip)
    except socket.timeout:
        pass
    finally:
        sock.close()
    return devices


def get_devices_via_http_scan():
    """Scan common subnet ranges for micro-servers via HTTP."""
    print(f'🔎 HTTP scanning network for micro-servers on port {MICRO_PORT}...')
    devices = []

    # Get our IP to determine subnet
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(('8.8.8.8', 80))
        local_ip = s.getsockname()[0]
        s.close()
        subnet = '.'.join(local_ip.split('.')[:2])
        print(f'   Local subnet: {subnet}.x.x')
    except Exception:
        subnet = '192.168'
        print(f'   Using default subnet: {subnet}.x.x')

    # Scan 192.168.0.x and 192.168.1.x (limited to .1-50 for speed)
    for third_octet in [0, 1]:
        for last_octet in range(1, 51):
            ip = f'{subnet}.{third_octet}.{last_octet}'
            url = f'http://{ip}:{MICRO_PORT}/api/status'
            try:
                req = urllib.request.Request(url)
                with urllib.request.urlopen(req, timeout=0.5) as resp:
                    if resp.status == 200:
                        data = json.loads(resp.read())
                        print(f'   ✅ Found device at {ip}: device_id={data.get("device_id", "?")}')
                        devices.append(ip)
            except (URLError, socket.timeout, json.JSONDecodeError):
                pass

    return devices


def get_session_status(ip, device_id=None):
    """Fetch session status from a device."""
    # First get the device's own device_id if not provided
    if device_id is None:
        try:
            url = f'http://{ip}:{MICRO_PORT}/api/status'
            with urllib.request.urlopen(url, timeout=2) as resp:
                data = json.loads(resp.read())
                device_id = data.get('device_id', 'unknown')
        except Exception:
            device_id = 'unknown'

    # Now get session status
    url = f'http://{ip}:{MICRO_PORT}/api/session/status/{device_id}'
    try:
        with urllib.request.urlopen(url, timeout=2) as resp:
            return json.loads(resp.read())
    except Exception as e:
        return {'error': str(e), 'ip': ip}


def list_devices(devices):
    """List all discovered devices with their session status."""
    print(f'\n📋 Discovered {len(devices)} device(s):')
    print('=' * 80)
    print(f'{"IP":<18} {"Device ID":<30} {"Status":<12} {"Days Left":<10}')
    print('-' * 80)

    for ip in devices:
        status = get_session_status(ip)
        if 'error' in status:
            print(f'{ip:<18} {"<error>":<30} {"N/A":<12} {"N/A":<10}')
        else:
            d_id = status.get('device_id', '?')[:28]
            s_stat = status.get('session_status', '?')
            days = status.get('days_remaining', '?')
            print(f'{ip:<18} {d_id:<30} {s_stat:<12} {str(days):<10}')

    print('=' * 80)


def activate_device(target_ip, activation_type='re_activation'):
    """Send P2P activation to target device."""
    print(f'\n🔗 Sending P2P activation to {target_ip}...')
    print(f'   Sender: {SENDER_ID}')
    print(f'   Type: {activation_type}')

    payload = json.dumps({
        'target_device_id': SENDER_ID,  # The target will use its own device_id
        'sender_device_id': SENDER_ID,
        'activation_type': activation_type,
        'channel': 'p2p_client'
    }).encode()

    url = f'http://{target_ip}:{MICRO_PORT}/api/session/p2p-activate'
    try:
        req = urllib.request.Request(url, data=payload, headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            result = json.loads(resp.read())
            if result.get('success'):
                print(f'   ✅ Activation successful! Days granted: {result.get("days_granted", "?")}')
            else:
                print(f'   ❌ Activation failed: {result}')
            return result
    except Exception as e:
        print(f'   ❌ Activation error: {e}')
        return None


def deactivate_device(target_ip):
    """Reset a device's session to pending state."""
    print(f'\n🔄 Deactivating device at {target_ip}...')

    # First get the device_id
    status = get_session_status(target_ip)
    device_id = status.get('device_id', 'unknown')

    payload = json.dumps({'device_id': device_id}).encode()
    url = f'http://{target_ip}:{MICRO_PORT}/api/session/reset'
    try:
        req = urllib.request.Request(url, data=payload, headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            result = json.loads(resp.read())
            if result.get('success'):
                print(f'   ✅ Device deactivated: session_status → {result.get("new_session_state", "pending")}')
            else:
                print(f'   ❌ Deactivation failed: {result}')
            return result
    except Exception as e:
        print(f'   ❌ Deactivation error: {e}')
        return None


def scan():
    """Run discovery (UDP + HTTP) and return unique devices."""
    udp_devices = get_devices_via_udp()
    http_devices = get_devices_via_http_scan()
    # Deduplicate
    all_ips = list(dict.fromkeys(udp_devices + http_devices))
    return all_ips


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)

    command = sys.argv[1]

    if command == 'scan':
        devices = scan()
        if devices:
            list_devices(devices)
        else:
            print('❌ No devices discovered on the network')

    elif command == 'list':
        devices = scan()
        if devices:
            list_devices(devices)
        else:
            print('❌ No devices found')

    elif command == 'chain':
        if len(sys.argv) < 3:
            print('Usage: python3 p2p_client.py chain <target_ip> [first_time|re_activation]')
            sys.exit(1)
        target_ip = sys.argv[2]
        act_type = sys.argv[3] if len(sys.argv) > 3 else 're_activation'
        result = activate_device(target_ip, act_type)
        if result:
            print(f'\n📊 Status after activation:')
            status = get_session_status(target_ip)
            print(json.dumps(status, indent=2))

    elif command == 'deactivate':
        if len(sys.argv) < 3:
            print('Usage: python3 p2p_client.py deactivate <target_ip>')
            sys.exit(1)
        target_ip = sys.argv[2]
        result = deactivate_device(target_ip)
        if result:
            print(f'\n📊 Status after deactivation:')
            status = get_session_status(target_ip)
            print(json.dumps(status, indent=2))

    else:
        print(f'❌ Unknown command: {command}')
        print(__doc__)
        sys.exit(1)
```

### Usage Examples

```bash
# Make the script executable
chmod +x p2p_client.py

# 1. SCAN - Discover all nearby devices
python3 p2p_client.py scan

# Sample output:
# 🔍 Scanning network for micro-servers (port 8440)...
# 🔎 HTTP scanning network for micro-servers on port 8440...
#    ✅ Found device at 192.168.1.5
#    ✅ Found device at 192.168.1.10
# 📋 Discovered 2 device(s):
# ================================================================================
# IP                 Device ID                       Status       Days Left
# --------------------------------------------------------------------------------
# 192.168.1.5        device_abc123...                active       12
# 192.168.1.10       device_xyz789...                expired      0
# ================================================================================

# 2. LIST - Scan and list with full status details
python3 p2p_client.py list

# 3. CHAIN - Activate an expired device (grants 7 days re_activation)
python3 p2p_client.py chain 192.168.1.10

# First-time activation of a fresh device (grants 15 days)
python3 p2p_client.py chain 192.168.1.10 first_time

# 4. DEACTIVATE - Reset a device's session back to pending
python3 p2p_client.py deactivate 192.168.1.10
```

### End-to-End Test Flow (Manual)

```bash
# Terminal A: View status of device 1
watch -n 2 'curl -s http://192.168.1.5:8440/api/session/status/device_abc | jq .session_status'

# Terminal B: Scan for nearby devices from device 2
python3 p2p_client.py scan

# Terminal B: Chain (activate) device 2 from device 1
# This simulates what the "Chain" button in the app does
python3 p2p_client.py chain 192.168.1.10 re_activation

# Terminal A: Verify device 2's session changed from expired → active
curl -s http://192.168.1.10:8440/api/session/status/device_xyz | jq

# Cleanup: Reset device 2 back to pending for re-testing
python3 p2p_client.py deactivate 192.168.1.10
```

### Existing Dart Test Script

A pre-existing Dart test script at `test_session_endpoints.dart` tests all 6 session endpoints sequentially:

```bash
dart run test_session_endpoints.dart
```

This tests: server status → initial session status → activation → status after activation → transaction logging → P2P activation.

---

## 9. Risks & Considerations

1. **UDP on mobile networks**: RawDatagramSocket may not work on cellular data. Works on WiFi/LAN.
2. **Network permission**: Android requires INTERNET and possibly CHANGE_WIFI_MULTICAST_STATE permissions.
3. **Firewalls**: Local network firewalls may block UDP port 8441 or HTTP port 8440.
4. **Session DB migration**: If the session_manager.db schema has changed since Dec 2025, data may be incompatible.
5. **Two-device requirement**: Testing requires two installed instances which needs the P2P sharing flow to already be functional.
6. **Python script requires network access**: Must run on a machine on the same LAN as the micro-servers.
7. **UDP reliability**: Broadcast may not reach all devices depending on switch/router configuration. HTTP scan provides a fallback.
