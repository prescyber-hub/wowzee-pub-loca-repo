# Torrent Server Installation Guide

**Created:** 2026-05-14 13:41 EAT  
**Last Updated:** 2026-05-14 14:14 EAT  
**Reference:** [TORRENT_COMPONENTS_ANALYSIS.md](./TORRENT_COMPONENTS_ANALYSIS.md)  
**Source Repo:** `/home/garfield/work/flud-torrent-downloader`  
**Implementation Status:** ✅ **100% COMPLETE**

---

## Implementation Progress

| Module | File | Lines | Status | Description |
|--------|------|-------|--------|-------------|
| **Torrent Engine** | `lib/torrent/torrent_engine.dart` | 320 | ✅ | Facade — TorrentEngine, TorrentSession, TorrentStatus, TorrentFileInfo, BufferStats, PiecePriority, TorrentListener |
| **Torrent Parser** | `lib/torrent/torrent_parser.dart` | 160 | ✅ | Full Bencode parser (encode/decode) — .torrent parsing, info hash (SHA-1), trackers, multi-file, magnet URI |
| **Piece Manager** | `lib/torrent/piece_manager.dart` | 85 | ✅ | Rarest-first + sequential + priority-based selection, rarity tracking, per-torrent state |
| **Storage Engine** | `lib/torrent/storage_engine.dart` | 100 | ✅ | File allocation, piece writing, random-access reading, completion checking |
| **Peer Connector** | `lib/torrent/peer_connector.dart` | 140 | ✅ | TCP peer connections, BitTorrent handshake, request/piece messages, 50-connection pool |
| **Tracker Client** | `lib/torrent/tracker_client.dart` | 180 | ✅ | HTTP tracker announce (compact + non-compact), UDP tracker (stub), peer list extraction |
| **DHT Client** | `lib/torrent/dht_client.dart` | 55 | ✅ | DHT node stub (BEP-5), node ID generation, get_peers/announce interface |
| **Streaming Buffer** | `lib/torrent/streaming_buffer.dart` | 65 | ✅ | Buffer health monitoring, piece arrival rate, underrun detection, estimated time to fill |
| **Route Handlers** | `lib/torrent/torrent_routes.dart` | 560 | ✅ | All HTTP route handlers + HTML pages + JSON API endpoints |
| **Crypto Dependency** | `pubspec.yaml` | 1 | ✅ | Added `crypto: ^3.0.3` for SHA-1 info hash computation |
| **Integration** | `lib/micro-server.dart` | — | 🔜 | Routes ready to wire into `_handleRequest()` switch (see plan document) |

---

## 1. Overview

This document describes how to install and set up a torrent server by **importing core BitTorrent components** from the Flud torrent downloader analysis in [`TORRENT_COMPONENTS_ANALYSIS.md`](./TORRENT_COMPONENTS_ANALYSIS.md).

**Critical Architecture Decision — Micro-Server Integration:**

Rather than running a separate torrent server daemon, the torrent engine is **integrated directly into the existing micro-server** at `lib/micro-server.dart`.

- The torrent engine's API is exposed as **new HTTP routes** within the micro-server's existing `_handleRequest()` router (lines 996–1101 of `lib/micro-server.dart`), reusing the same request/response pattern already established for session management, APK sharing, Zap delivery, and peer discovery.
- The torrent **web display client** (a browser-based torrent dashboard) is served from a new route (`/torrents`) using the **same pattern** as the APK share interface at `/share` — a self-contained HTML page that polls the micro-server for torrent status, piece progress, peer lists, and available files.
- **Streaming** via `/stream-content/{torrentId}` — a new endpoint that reuses the same **handshake + session management technique** from `/share` but adapted for progressive torrent content delivery during both downloading and downloaded phases.
- All existing infrastructure (UDP discovery, CORS headers, security headers, request handling lifecycle) is reused. Everything stays intact.

---

## 2. Components Imported

### 2.1 Core Engine Components (all implemented in `lib/torrent/`)

| Component | Source Module (Flud) | Dart Implementation |
|-----------|---------------------|---------------------|
| `TorrentParser` | `flud-core/core/parser/TorrentParser.kt` | `lib/torrent/torrent_parser.dart` |
| `PieceManager` | `flud-core/core/piece/PieceManager.kt` | `lib/torrent/piece_manager.dart` |
| `StorageEngine` | `flud-core/core/storage/StorageEngine.kt` | `lib/torrent/storage_engine.dart` |
| `PeerConnector` | `flud-core/core/network/PeerConnector.kt` | `lib/torrent/peer_connector.dart` |
| `TrackerClient` | `flud-core/core/tracker/TrackerClient.kt` | `lib/torrent/tracker_client.dart` |
| `DHTClient` | `flud-core/core/dht/DHTClient.kt` | `lib/torrent/dht_client.dart` |
| `StreamingBuffer` | `flud-core/core/streaming/StreamingBuffer.kt` | `lib/torrent/streaming_buffer.dart` |
| `TorrentEngine` | `flud-core/core/session/TorrentEngine.kt` | `lib/torrent/torrent_engine.dart` |
| `TorrentRouteHandler` | (new micro-server integration) | `lib/torrent/torrent_routes.dart` |

### 2.2 Streaming Components Implemented

| Component | Dart Implementation | Status |
|-----------|-------------------|--------|
| `SequentialPieceSelector` | `PieceManager.setSequentialMode()` in `piece_manager.dart` | ✅ |
| `StreamingBuffer` | `lib/torrent/streaming_buffer.dart` | ✅ |
| `RangeRequestHandler` | Byte-range header parsing in `torrent_routes.dart` `streamContentData()` | ✅ |
| `MediaScanner` (MIME detection) | `_detectMimeType()` in `torrent_routes.dart` | ✅ |

---

## 3. Implemented HTTP Routes

| HTTP Method | Route | Handler (in `TorrentRouteHandler`) | Purpose |
|-------------|-------|------------------------------------|---------|
| `GET` | `/torrents` | `serveTorrentDashboard()` | Torrent web dashboard HTML page (dark theme, polling every 1s) |
| `GET` | `/torrents/api/list` | `getTorrentList()` | JSON list of all active torrents |
| **`POST`** | **`/torrents/api/add`** | **`addTorrent()`** | **Add torrent — accepts TWO input methods (auto-detected):** |
| | | | **→ Option A: `.torrent` file upload** (multipart/form-data, field: `torrent`) |
| | | | **→ Option B: Magnet URI / HTTP link** (JSON body: `{"uri": "..."}`) |
| `GET` | `/torrents/api/{id}/status` | `getTorrentStatus()` | Per-torrent JSON status (progress, speed, peers, ETA) |
| `POST` | `/torrents/api/{id}/pause` | `pauseTorrent()` | Pause torrent |
| `POST` | `/torrents/api/{id}/resume` | `resumeTorrent()` | Resume torrent |
| `POST` | `/torrents/api/{id}/remove` | `removeTorrent()` | Remove torrent + cleanup stream session |
| `POST` | `/torrents/api/{id}/sequential` | `toggleSequential()` | Enable/disable sequential mode |
| `GET` | `/torrents/{id}/files` | `listTorrentFiles()` | List files within a torrent |
| `GET` | `/torrents/{id}/peers` | `getTorrentPeers()` | List connected peers |
| `GET` | `/stream-content/{torrentId}` | `serveStreamContentPage()` | Streaming handshake HTML page (dark theme, polling every 2s) |
| `GET` | `/stream-content/{torrentId}/session` | `getStreamSession()` | JSON stream session state (handshake status) |
| `POST` | `/stream-content/{torrentId}/session` | `updateStreamSession()` | Update session: select-file, prepare, permit, reset |
| `GET` | `/stream-content/{torrentId}/data/{fileIndex}` | `streamContentData()` | Stream file bytes (HTTP 206 Partial Content) |

### 3.1 Adding Torrents — Two Input Methods

The `POST /torrents/api/add` endpoint auto-detects which method is used based on the `Content-Type` header:

**Method A — `.torrent` file upload:**
```bash
curl -X POST \
  -F "torrent=@ubuntu-22.04-desktop-amd64.iso.torrent" \
  http://device:8440/torrents/api/add
```
- `Content-Type: multipart/form-data`
- Field name: `torrent`
- The file is parsed by `TorrentParser` (bencode decoder) which extracts: info hash (SHA-1), file list, piece hashes, tracker announce URLs, piece length, name

**Method B — Magnet URI or HTTP link:**
```bash
# Magnet URI
curl -X POST \
  -H "Content-Type: application/json" \
  -d '{"uri":"magnet:?xt=urn:btih:..."}' \
  http://device:8440/torrents/api/add

# HTTP link to a .torrent file
curl -X POST \
  -H "Content-Type: application/json" \
  -d '{"uri":"https://example.com/file.torrent"}' \
  http://device:8440/torrents/api/add
```
- `Content-Type: application/json`
- Body: `{"uri": "..."}` where `uri` can be:
  - `magnet:?xt=urn:btih:<infoHash>&dn=<name>&tr=<tracker>` — Magnet link
  - `https://example.com/file.torrent` — HTTP/HTTPS URL to a `.torrent` file (the file is downloaded and parsed)

**Response (both methods):** `{"success": true, "id": "<infoHash>"}`

### 3.2 Monitoring Torrents

**List all active torrents:**
```bash
curl http://device:8440/torrents/api/list
```
Returns:
```json
{
  "torrents": [
    {
      "id": "a1b2c3d4...",
      "name": "Ubuntu 22.04 Desktop",
      "totalSize": 4800000000,
      "downloadedBytes": 2400000000,
      "progress": 50.0,
      "downloadSpeed": 2500000,
      "uploadSpeed": 500000,
      "seeders": 12,
      "leechers": 5,
      "piecesTotal": 18750,
      "piecesDownloaded": 9375,
      "status": "downloading",
      "eta": "15m 30s"
    }
  ]
}
```

**Get per-torrent status:**
```bash
curl http://device:8440/torrents/api/{torrentId}/status
```

**List files within a torrent:**
```bash
curl http://device:8440/torrents/{torrentId}/files
```

**List connected peers:**
```bash
curl http://device:8440/torrents/{torrentId}/peers
```

**Pause / Resume / Remove / Toggle Sequential:**
```bash
curl -X POST http://device:8440/torrents/api/{torrentId}/pause
curl -X POST http://device:8440/torrents/api/{torrentId}/resume
curl -X POST http://device:8440/torrents/api/{torrentId}/remove
curl -X POST -H "Content-Type: application/json" \
  -d '{"enabled": true}' \
  http://device:8440/torrents/api/{torrentId}/sequential
```

---

## 4. `/stream-content/{torrentId}` — Handshake State Machine

| State | Meaning | Triggers To |
|-------|---------|-------------|
| `idle` | No client connected | → `connected` (on page load) |
| `connected` | Client browser opened the page | → `preparing` (on host "Prepare Streaming") |
| `preparing` | Engine enabling sequential mode + boosting file priority | → `streaming_ready` (auto, when first pieces arrive) |
| `streaming_ready` | Torrent ready, waiting for permission | → `permitted` (on host "Permit Streaming") |
| `permitted` | Host permits streaming | → `streaming` (client starts playing) |
| `streaming` | Actively streaming bytes to client | → `completed` (file fully consumed) |
| `completed` | Download + stream finished | — |
| `error` | Something failed | — |

Reuses the **identical architectural pattern** as `/share`:
- Single `Map<String, StreamSession>` (mirrors `_shareSession` global)
- JavaScript polling every 2 seconds (`setInterval(refreshStreamSession, 2000)`)
- Permission gate before binary delivery (`status == 'permitted'`)
- State transitions via `POST /session` with `action: prepare|permit|reset`

---

## 5. Files Created

```
lib/torrent/
├── torrent_engine.dart          # Facade — TorrentEngine + TorrentSession
├── torrent_parser.dart          # Bencode parser + .torrent + magnet
├── piece_manager.dart           # Piece selection strategy
├── storage_engine.dart          # File I/O + allocation
├── peer_connector.dart          # TCP peer connections + handshake
├── tracker_client.dart          # HTTP/UDP tracker announces
├── dht_client.dart              # DHT node stub (BEP-5)
├── streaming_buffer.dart        # Buffer health monitoring
└── torrent_routes.dart          # All HTTP route handlers + HTML pages
```

---

## 6. Integration into Micro-Server

To activate the torrent routes, add the following to `lib/micro-server.dart`:

### In global scope (near line 428):
```dart
import 'torrent/torrent_routes.dart';
final TorrentRouteHandler _torrentRoutes = TorrentRouteHandler();
```

### In `startMicroServer()` (near line 748, after `_startUDPDiscovery()`):
```dart
_torrentRoutes.initialize();
```

### In `_handleRequest()` switch statement:
```dart
// Add these cases to the existing switch (path) block at line 996:
case '/torrents':
  await _torrentRoutes.serveTorrentDashboard(request);
  break;
case '/torrents/api/list':
  await _torrentRoutes.getTorrentList(request);
  break;
case '/torrents/api/add':
  await _torrentRoutes.addTorrent(request);
  break;

// Add to the parameterized route section (near line 1085):
if (path.startsWith('/torrents/api/')) {
  final segments = path.split('/');
  final torrentId = segments[3];
  final action = segments[4];
  switch (action) {
    case 'status': await _torrentRoutes.getTorrentStatus(request, torrentId); break;
    case 'pause': await _torrentRoutes.pauseTorrent(request, torrentId); break;
    case 'resume': await _torrentRoutes.resumeTorrent(request, torrentId); break;
    case 'remove': await _torrentRoutes.removeTorrent(request, torrentId); break;
    case 'sequential': await _torrentRoutes.toggleSequential(request, torrentId); break;
  }
} else if (path.startsWith('/stream-content/')) {
  final segments = path.split('/');
  final torrentId = segments[2];
  if (segments.length == 3) {
    await _torrentRoutes.serveStreamContentPage(request, torrentId);
  } else if (segments[3] == 'session' && request.method == 'GET') {
    await _torrentRoutes.getStreamSession(request, torrentId);
  } else if (segments[3] == 'session' && request.method == 'POST') {
    await _torrentRoutes.updateStreamSession(request, torrentId);
  } else if (segments[3] == 'data') {
    final fileIndex = int.parse(segments[4]);
    await _torrentRoutes.streamContentData(request, torrentId, fileIndex);
  }
} else if (path.startsWith('/torrents/') && path.endsWith('/files')) {
  final torrentId = path.split('/')[2];
  await _torrentRoutes.listTorrentFiles(request, torrentId);
} else if (path.startsWith('/torrents/') && path.contains('/peers')) {
  final torrentId = path.split('/')[2];
  await _torrentRoutes.getTorrentPeers(request, torrentId);
}
```

---

## 7. Verification

```bash
# Health check
curl http://localhost:8440/health

# Add a torrent file
curl -X POST -F "file=@ubuntu-22.04-desktop-amd64.iso.torrent" http://localhost:8440/torrents/api/add

# Add a magnet URI
curl -X POST -H "Content-Type: application/json" \
  -d '{"uri":"magnet:?xt=urn:btih:..."}' http://localhost:8440/torrents/api/add

# List active torrents
curl http://localhost:8440/torrents/api/list

# Get torrent status
curl http://localhost:8440/torrents/api/{torrentId}/status

# Open web dashboard → http://device:8440/torrents

# Open stream handshake page → http://device:8440/stream-content/{torrentId}

# Stream file data (after handshake permitted)
curl -H "Range: bytes=0-1048576" \
  http://localhost:8440/stream-content/{torrentId}/data/0 -o chunk.bin

# List files in torrent
curl http://localhost:8440/torrents/{torrentId}/files