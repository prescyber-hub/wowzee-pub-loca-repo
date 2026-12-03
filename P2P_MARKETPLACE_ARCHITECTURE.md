# P2P Marketplace Architecture for Small Devices (Android Micro-Server)

> **A lightweight, decentralized P2P marketplace network designed for resource-constrained devices (Android phones on SIM data) that overcomes CGNAT/firewall limitations using WebRTC mesh networking with a thin signaling relay.**

---

## Table of Contents

1. [Problem Statement](#1-problem-statement)
2. [Core Architecture Overview](#2-core-architecture-overview)
3. [Primary Blocks (Core Modules)](#3-primary-blocks-core-modules)
4. [Key Peer Tables / Data Structures](#4-key-peer-tables--data-structures)
5. [Signaling Wall Server (Relay)](#5-signaling-wall-server-relay)
6. [WebRTC Mesh & Connection Flow](#6-webrtc-mesh--connection-flow)
7. [Concurrency & Atomicity via WebRTC](#7-concurrency--atomicity-via-webrtc)
8. [Windowed Synchronization (15-min Cycles)](#8-windowed-synchronization-15-min-cycles)
9. [User Flows](#9-user-flows)
10. [Strengths & Challenges](#10-strengths--challenges)
11. [Protocol Sketch](#11-protocol-sketch)
12. [Android Implementation Notes](#12-android-implementation-notes)

---

## 1. Problem Statement

### The CGNAT Reality on Mobile Networks

When running a micro-server on an Android device over SIM/mobile data:

| Observation | Explanation |
|---|---|
| **Browser "What is my IP"** shows a public-facing IP | This is the **egress IP of the carrier's NAT gateway** — shared by hundreds of subscribers |
| **Device's assigned/broadcast IP** is internal (e.g., `10.x.x.x`, `100.64.x.x`) | This is a **private/CGNAT-range IP** — not directly reachable from the public internet |

**Result:** Outbound connections work fine (browsing, apps), but **inbound connections cannot reach the device directly**. Traditional port forwarding does not work on mobile carriers. This is standard on virtually all mobile/SIM data plans due to IPv4 exhaustion.

### The Solution: Hybrid P2P with WebRTC + Signaling Relay

- **Mostly decentralized** — peers talk directly via WebRTC DataChannels when possible
- **Relay-assisted** — thin signaling server handles discovery and ICE negotiation only
- **Token-based transactions** — for purchasing goods/services
- **Windowed synchronization** — 15-minute cycles to handle intermittent connectivity and reduce battery/traffic load

---

## 2. Core Architecture Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                    Signaling Wall Server (Relay)                 │
│  • Always-online bridge with public IP                          │
│  • Only does signaling (introduction + ICE negotiation)         │
│  • Does NOT relay application data after connection             │
│  • Maintains lightweight directory of online peers              │
│  • Optional: caches recent listings for offline discovery       │
└──────────────────────┬──────────────────────────────────────────┘
                       │
         ┌─────────────┼─────────────┐
         │             │             │
    ┌────▼────┐  ┌────▼────┐  ┌────▼────┐
    │ Peer A  │  │ Peer B  │  │ Peer C  │  ...
    │ (Phone) │  │ (Phone) │  │ (Phone) │
    └────┬────┘  └────┬────┘  └────┬────┘
         │             │             │
         └─────────────┼─────────────┘
                       │
            WebRTC DataChannel Mesh
         (Direct P2P after signaling)
```

**Core Principle:** Every peer is both **client and server**. Direct WebRTC DataChannel connections form the primary communication mesh.

---

## 3. Primary Blocks (Core Modules)

| Block | Responsibility | Handled Over |
|---|---|---|
| **Listing** | Broadcast, discover, and sync items for sale | WebRTC mesh + gossip |
| **Order** | Create, negotiate, and reserve items | WebRTC direct |
| **Transaction** | Token movement, atomic commit, receipts | WebRTC + consensus |
| **Routing** | Peer discovery, connection management, signaling coordination | Signaling Wall + ICE |

### 3.1 Listing Block

Handles discovery and advertising of goods/services across the mesh.

- Peers broadcast new items to connected peers and swarms
- Items are gossiped across the mesh during sync windows
- Each peer maintains a local catalog + cached items from connected peers
- Conflict resolution via highest timestamp / majority signature

### 3.2 Order Block

Manages purchase intent, reservations, and order lifecycle.

- Buyer sends reservation request directly to seller via WebRTC
- Seller processes atomically (checks stock + existing reservations)
- Responds with signed acceptance + reservation token (with short expiry)
- Both sides store reservation with version number / Lamport timestamp

### 3.3 Transaction Block

Handles token movement, confirmation, and settlement.

- Buyer sends signed token transfer + reservation proof over direct channel
- Seller validates → applies state change (marks item sold) → sends signed receipt
- Both peers acknowledge the commit
- If one side crashes mid-tx, the other can replay on reconnect

### 3.4 Routing Block

Manages peer discovery, connection establishment, and message delivery.

- Peer comes online → registers with Signaling Wall (pubkey, swarm interests)
- Wall facilitates SDP Offer/Answer + ICE candidate exchange
- Once successful → WebRTC DataChannel established directly
- Reconnect logic on connection drop

---

## 4. Key Peer Tables / Data Structures

Each peer (and optionally the relay) maintains local versions of these tables:

| Table | Description | Key Fields |
|---|---|---|
| **router** | Known peers + connection info | Peer ID (pubkey), WebRTC connection state, ICE info, last seen, supported swarms, NAT type |
| **items** | Local catalog + cached items from connected peers | Item ID, title, description, price (tokens), quantity, expiry, image hash, seller pubkey, status |
| **swarms** | Interest groups for selective gossip | Swarm ID, name (e.g., "electronics", "local-services"), member list, gossip rules |
| **reservation** | Temporary holds on items (prevents double-selling) | Reservation ID, item ID, buyer pubkey, seller pubkey, timestamp, expiry, status, version |
| **elicitation** | Requests/wants (optional) | Want ID, item description, max price, buyer pubkey, expiry |
| **transaction** | Pending + completed transactions | Tx ID, item ID, buyer/seller pubkey, amount, timestamp, signature, status (pending/committed/failed) |

---

## 5. Signaling Wall Server (Relay)

### Role

- **Always-online** bridge node with public IP (VPS or dedicated hardware)
- **Very thin** — only does signaling, does NOT relay application data after connection
- Acts as:
  - **Signaling server** — introduces peers via SDP Offer/Answer exchange
  - **ICE helper** — facilitates STUN/TURN candidate exchange
  - **Directory** — maintains lightweight registry of currently online peers
  - **Optional cache** — stores recent listings for offline peer discovery

### What the Wall Does NOT Do

- ❌ Relay application data (after WebRTC connection)
- ❌ Store transaction state (peers own their data)
- ❌ Validate transactions (peers validate each other)
- ❌ Act as a central authority

---

## 6. WebRTC Mesh & Connection Flow

### Signaling Phase

```
Peer A                    Signaling Wall                    Peer B
  │                            │                              │
  │  1. Register (pubkey,      │                              │
  │     swarm interests)       │                              │
  │───────────────────────────►│                              │
  │                            │  2. Register (pubkey,        │
  │                            │     swarm interests)         │
  │                            │◄─────────────────────────────│
  │                            │                              │
  │  3. Request connect to B   │                              │
  │───────────────────────────►│                              │
  │                            │  4. Forward A's SDP offer    │
  │                            │─────────────────────────────►│
  │  5. B's SDP answer         │                              │
  │◄───────────────────────────│                              │
  │  6. ICE candidates         │  6. ICE candidates           │
  │◄──────────────────────────►│◄────────────────────────────►│
  │                            │                              │
  │  7. WebRTC DataChannel     │                              │
  │◄═══════════════════════════║══════════════════════════════►│
  │         (Direct P2P)       │                              │
```

### Mesh Formation

Peers form a **partial mesh** (not full mesh for scalability). Each peer connects to:
- **Nearby / high-trust peers**
- **Peers in the same swarm**
- **Key "super-peers"** (if needed for routing)

Connections are **persistent** while both peers are online, with reconnect logic on drop.

### NAT Traversal

- **STUN** — works for most peers behind simple NAT
- **TURN** — fallback when both peers are behind symmetric NAT / CGNAT
- TURN server can be co-located with the signaling wall

---

## 7. Concurrency & Atomicity via WebRTC

Since each peer runs as a server over WebRTC DataChannels, concurrency control is handled at the **seller peer level** (source of truth for its own inventory).

### Reservation Atomicity

```
Buyer Peer                          Seller Peer
    │                                    │
    │  1. Reservation Request            │
    │  (item_id, quantity, offer)        │
    │───────────────────────────────────►│
    │                                    │
    │                        2. Check stock + existing
    │                           reservations atomically
    │                                    │
    │  3. Signed Acceptance +            │
    │     Reservation Token (with expiry)│
    │◄───────────────────────────────────│
    │                                    │
    │  4. Store reservation locally      │
    │     (version + Lamport timestamp)  │
```

### Transaction Atomicity

```
Buyer Peer                          Seller Peer
    │                                    │
    │  1. Signed Token Transfer +        │
    │     Reservation Proof              │
    │───────────────────────────────────►│
    │                                    │
    │                        2. Validate tokens
    │                           Apply state change
    │                           Mark item sold
    │                                    │
    │  3. Signed Receipt                 │
    │◄───────────────────────────────────│
    │                                    │
    │  4. Both acknowledge commit        │
    │     (if crash → replay on reconnect)│
```

### Conflict Resolution

- **Highest timestamp / majority signature** wins for reservations
- **Double-spend attempts** rejected by the original seller's peer (source of truth for its own items)
- **Vector clocks or CRDT-like structures** on critical objects (items, reservations) for merge during sync

---

## 8. Windowed Synchronization (15-min Cycles)

### Why Windowed?

- **Battery friendly** — devices sleep between windows
- **Traffic efficient** — batch updates reduce overhead
- **Handles intermittent connectivity** — mobile networks are unreliable

### Sync Flow

```
┌─────────────┐    ┌─────────────┐    ┌─────────────┐
│  Window N   │    │  Window N+1 │    │  Window N+2 │
│  (15 min)   │    │  (15 min)   │    │  (15 min)   │
└──────┬──────┘    └──────┬──────┘    └──────┬──────┘
       │                  │                  │
       │ Wake up          │ Wake up          │ Wake up
       │ Push new items   │ Push new items   │ Push new items
       │ Pull latest      │ Pull latest      │ Pull latest
       │ Process orders   │ Process orders   │ Process orders
       │ Sleep            │ Sleep            │ Sleep
       ▼                  ▼                  ▼
```

### What Happens Each Window

1. **Wake up** — device comes online
2. **Push** — broadcast new listings / sales to relay + known direct peers
3. **Pull** — fetch latest items from relay and swarms
4. **Process** — handle pending orders, reservations, transactions
5. **Gossip** — exchange deltas across the mesh (new items, sold items, resolved txs)
6. **Sleep** — device goes back to low-power state

---

## 9. User Flows

### Flow 1: Broadcast a Sale

```
1. Peer creates item listing (title, description, price, quantity)
2. Signs it with Ed25519 keypair
3. Adds to local items table
4. Pushes to relay + connected swarm peers
5. Appears in other peers' listings during next window
```

### Flow 2: Purchase an Item

```
1. Buyer sees item in listing
2. Buyer creates Order (reservation request) → sent via WebRTC to seller
3. Seller checks stock atomically → confirms reservation
4. Both update reservation tables with version/timestamp
5. Buyer sends tokens → Transaction block executes
6. On success: item marked sold, ownership transferred
7. Both update local transaction logs + item status
```

### Flow 3: Offline Discovery

```
1. Peer A lists an item while Peer B is offline
2. Relay caches the listing
3. Peer B comes online in next window
4. Peer B pulls latest listings from relay
5. Peer B connects to Peer A via WebRTC (if both online)
6. Peer B sends reservation request directly
```

---

## 10. Strengths & Challenges

### Strengths

| Aspect | Benefit |
|---|---|
| **Latency** | Low once connected (true P2P via WebRTC) |
| **Privacy** | Data doesn't flow through the wall after signaling |
| **Atomicity** | Natural — seller peer has final say on its inventory |
| **Resilience** | Reconnect + windowed delta sync handles intermittent connectivity |
| **NAT traversal** | WebRTC + STUN/TURN handles CGNAT hole punching |
| **Decentralization** | No single point of failure for transactions |

### Challenges & Mitigations

| Challenge | Mitigation |
|---|---|
| **TURN fallback needed** | Co-locate TURN server with signaling wall |
| **Full mesh doesn't scale beyond ~20-50 peers** | Use swarm-based partial mesh + gossip protocols |
| **Offline listings** | Relay caches recent listings until peers connect |
| **Battery/thermal on phones** | Windowed operation + sleep between cycles |
| **Carrier port blocking** | WebRTC uses ephemeral ports + UDP/TCP fallback |

---

## 11. Protocol Sketch

### Identity

- Each peer has an **Ed25519 keypair**
- All messages are **signed**
- Peer identity = public key hash

### Transport

- **Primary:** WebRTC DataChannel (direct P2P)
- **Fallback:** Relay-mediated (if WebRTC fails)
- **Discovery:** Relay + gossip via swarms

### Message Format (JSON over DataChannel)

```json
{
  "type": "reservation_request",
  "from": "<buyer_pubkey>",
  "to": "<seller_pubkey>",
  "timestamp": 1712345678,
  "signature": "<ed25519_signature>",
  "payload": {
    "item_id": "abc123",
    "quantity": 1,
    "offer_price": 50
  }
}
```

### Message Types

| Type | Direction | Description |
|---|---|---|
| `listing_broadcast` | Peer → Mesh | New item for sale |
| `listing_pull` | Peer → Relay | Fetch latest listings |
| `reservation_request` | Buyer → Seller | Request to reserve item |
| `reservation_accept` | Seller → Buyer | Reservation confirmed |
| `reservation_reject` | Seller → Buyer | Reservation denied |
| `tx_submit` | Buyer → Seller | Token transfer + proof |
| `tx_receipt` | Seller → Buyer | Signed confirmation |
| `sync_delta` | Peer ↔ Peer | Window sync update |
| `peer_discover` | Peer → Relay | Register online status |

---

## 12. Android Implementation Notes

### Recommended Stack

| Component | Technology |
|---|---|
| **Identity** | Ed25519 (libsodium or TweetNaCl) |
| **WebRTC** | Google's WebRTC for Android (org.webrtc) |
| **Signaling** | WebSocket (to relay server) |
| **Data persistence** | SQLite (local tables) |
| **Runtime** | Termux + Go/Rust binary, or native Kotlin/Java |
| **TURN server** | coturn (co-located with signaling wall) |

### Key Considerations

- **Battery management** — use windowed sync, avoid persistent connections when idle
- **Thermal management** — phones aren't ideal for 24/7 servers; consider charging limits
- **Network interface** — check `rmnet` interfaces via `ip addr` in Termux
- **Port blocking** — some carriers block common server ports; WebRTC uses ephemeral ports

### Quick Start (Termux)

```bash
# Install dependencies
pkg install golang nodejs

# Run signaling wall (on VPS)
go run cmd/signaling-wall/main.go

# Run peer (on Android)
go run cmd/peer/main.go --listen=:0 --wall=wss://your-wall-server.com
```

---

## Appendix: Comparison of Approaches

| Approach | Pros | Cons | Best For |
|---|---|---|---|
| **WebRTC Mesh** (this design) | Low latency, private, NAT-friendly | Complex setup, TURN costs | Active marketplace with frequent trades |
| **Cloudflare Tunnel** | Free, easy, HTTPS | HTTP/HTTPS only, single point | Simple web server |
| **Tailscale/ZeroTier** | Full network access, easy | Requires app install, mesh VPN | Remote access, file sharing |
| **VPS Relay** | Full control, reliable | Costs money, central point | Production deployments |
| **IPv6 direct** | True P2P, no relay | Carrier support varies | Future-proofing |

---

*Documented from Grok conversation — Android SIM CGNAT Micro-Server Challenges & P2P Marketplace Architecture*