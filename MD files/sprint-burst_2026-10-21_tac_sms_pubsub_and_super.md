# Sprint burst — TAC SMS PubSub bound + Super linkage + admin PubSub view

**Date:** 2026-10-21  
**Repos:** loca_v6 (APK UX already bounded) · chainz2 (admin TAC table + PubSub panel) · Super (SMS PubSub runtime)

## Decision (locked)

P2P for TAC is **SMS PubSub only**.

- No APK↔APK peer transport for TAC/COMMS.
- No new Flutter networking for PubSub.
- APK only shows **wallet transaction rows** and existing **button morphs** keyed by TAC-shaped txs.
- Settlement path: SMS ↔ Super publishers/subscribers ↔ chainz2 credit after action (`TAC-BASE | TAC-SYN | TAC-LOAD | TAC-COMMS`).

## Notebook map (28 Oct production UX)

| Item | Owner | Status |
|------|--------|--------|
| Wallet Transmit / Upload \| Display | loca_v6 | Done |
| L3 episode rows ≈ wallet txs | loca_v6 | Done |
| TAC row label / code / gold thumb | loca_v6 | Done |
| Process 4 TAC-BASE first contact | Super + SMS + chainz2 | Spec |
| Process 5 TAC-SYN share broadcast | Super + SMS | Spec |
| Process 6 TAC-COMMS media share (M.C. / calendar merge) | Super + chainz2 | Spec |
| Buyer / Seller SMS roles [Pu, Pr] | Super | Spec |
| Super schedule / SUPER-TAC merge | Super | Spec |
| Admin: PubSub view **below TAC table** | chainz2 | **This sprint** |
| Play Store clean (strip residual non-SMS P2P) | loca_v6 | Backlog |

## TAC type → wallet UX (APK, no transport)

| Type | Meaning | APK surface today |
|------|---------|-------------------|
| `TAC-LOAD` | Credit / load | Recognized as TAC row + redeem outbox |
| `TAC-BASE` | First-time base contact | Same row morph when tx carries type in item/category |
| `TAC-SYN` | Recurring message-broadcast sync | Row morph when type encoded |
| `TAC-COMMS` | Media share COMMS buyer/seller | Row morph when type encoded |

Chainz2 / Super should write a stable field on the transaction (e.g. `category: tac.base` or `item: TAC-BASE …`) so future button morphs key off it without APK P2P.

## Super / M.C project / repo (PRO)

**Canonical build:** https://github.com/garfieldotieno/PRO

| Piece | Path in PRO | Role |
|-------|-------------|------|
| Super | `lib/super/` | Phone unit (Chrome/adb search) — **not** SMS transport |
| M.C | `lib/mc.js` | **SMS-only** PubSub-style messaging (Termux:API) |
| Calendar | `lib/calendar.js` | Schedule M.C / project runs |

**SMS P2P PubSub for TAC = M.C**, not Super Chrome and not the APK.

**APK does not depend on PRO at build time.** M.C/Super talk to SMS + (later) chainz2; APK reads resulting wallet txs only.

## chainz2 admin — PubSub view below TAC table

### Placement
Below the existing TAC codes / redemptions table on the admin dashboard:

1. **TAC table** (unchanged contract)  
2. **PubSub panel** (new)

### Panel columns (SMS-only)

| Column | Description |
|--------|-------------|
| Channel | `sms` (fixed for v1) |
| Topic / type | `BASE` · `SYN` · `LOAD` · `COMMS` |
| Role | `publisher` · `subscriber` · `buyer` · `seller` |
| Peer id | MSISDN or opaque peer key (no APK device id required) |
| Last message at | Schedule / last SMS hop |
| State | `queued` · `sent` · `acked` · `failed` |
| Linked TAC | Code or program id |
| Super ref | Optional external message id from Super |

### Actions (admin only)
- Refresh from Super / local SMS outbox mirror  
- Filter by type / state  
- Open linked TAC row  

No “push to APK peer” control.

### Data source options
1. Mirror table written by Super → chainz2 (preferred)  
2. Read-only poll of Super API if exposed  
3. Files under availability bucket `pubsub/*.json` drained like wallet outbox  

## loca_v6 recent stream/download work (same week, separate track)

- Display stream URL rewrite, buffer %, hotspot guidance  
- Download one-owner progress (pause cancels poller; switch auto-parks)  
- Prefill concurrency calm + phone silent keeps local play  

Does **not** change the TAC SMS PubSub bound.

## To-do product backlog (this topic)

- [ ] Confirm Super repo URL / deploy host  
- [ ] chainz2: PubSub panel UI under TAC table  
- [ ] chainz2: schema or file contract for SMS PubSub rows  
- [ ] Super → chainz2 write of BASE/SYN/LOAD/COMMS events  
- [ ] Encode TAC type on wallet txs for future APK button morphs  
- [ ] Play Store audit: remove unused non-SMS P2P activation paths if still shipped  

## Explicit non-goals

- Embedding SMS send/receive inside the APK  
- APK WebRTC / mesh PubSub for TAC  
- Changing Supabase auth publication shape for entertainment catalog  


---

## Reconciliation — PRO build (2026-10-21)

**Canonical Super / M.C codebase:** https://github.com/garfieldotieno/PRO  
**HEAD reviewed:** `ea70408` (fix(mc): reliable one-shot job firing)

### Name map (notebook ↔ PRO)

| Notebook / TAC notes | PRO module | Role |
|----------------------|------------|------|
| **Super** | `lib/super/` + CLI menu “Super (phone unit)” | Phone Chrome via adb/CDP; search/fetch; not the SMS bus |
| **M.C** | `lib/mc.js` + CLI “M.C – messaging (SMS)” | **SMS-only** outbound/inbound; Termux:API; DNC / STOP; daily cap; schedule |
| **Calendar** | `lib/calendar.js` + daemon one-shot M.C jobs | Schedule SMS / project runs on phone calendar |
| **SMS P2P PubSub** | M.C send + inbox (STOP/replies) | Peer messaging is **SMS**, not APK sockets |
| **Publishers / subscribers** | M.C templates + project contact cohorts | Admin/operator publishes; scraped MSISDNs subscribe as recipients |
| **Buyer / Seller peers** | Contact roles / future TAC-COMMS metadata | Encode on chainz2 tx; M.C delivers SMS |

### Bound confirmed in PRO source

From `lib/mc.js` header:

> M.C – messaging component. Sends YOUR message by SMS (Termux:API) … **SMS only.**

So TAC process 5–6 (SYN / COMMS) and “P2P PubSub” in the production note **attach to M.C**, not to Super’s Chrome unit and not to loca_v6 networking.

### Super vs M.C (do not conflate)

- **Super** = phone browser automation for search/scrape pipelines.  
- **M.C** = SMS messaging + opt-out + scheduled cohort sends.  
- TAC wallet credits remain **chainz2** after action; APK only shows txs.

### Admin PubSub panel (chainz2) should mirror M.C concepts

Prefer columns aligned with M.C logs: phone key, template, status (`sent` / `reply` / fail), project, scheduled job id, linked TAC type (`BASE|SYN|LOAD|COMMS`).

### Follow-ups

- [ ] chainz2 PAT: implement PubSub panel under TAC table using M.C log shape  
- [ ] Optional: Super/M.C emit TAC-typed events to chainz2 / availability outbox  
- [ ] Deprecate placeholder `garfieldotieno/super` — use **PRO** only  


## PRO wire-up landed (2026-10-21)

- PRO commit: SMS PubSub export `lib/tacPubsub.js` → `runtime/pubsub/events.json`
- Hooks: `logContact`, daemon M.C job completion
- chainz2: still needs PAT to render PubSub panel under TAC table from this snapshot
