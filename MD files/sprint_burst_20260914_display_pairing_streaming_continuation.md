# Sprint Burst: Display Pairing Truth + Dedicated Streaming Service — 2026-09-14 Continuation

**Date:** 2026-09-14
**Status:** 🟡 Open for today's development
**Continues:** `MD files/sprint_burst_20260911_display_pairing_streaming_service.md` (In progress, ~79% complete)

## Carry-forward (from 2026-09-11)

- `lib/services/tv_stage.dart` fixed — **Scan** until `TvRemoteService.isConnected`.
- Structured native pairing stage/error events — Complete (TLS/request/options/config/PIN/secret/paired/failure over event channel).
- `TvRemoteService`: `remotePaired`, `isConnected`, `pairingStage`, `kioskDiscovered` exposed (85%); share readiness still page-level.
- `DisplayStreamingService`: owns session/play/status/control (85%); `page3.dart` still builds sender torrent URL + polling state.
- `DisplayKiosk`: validated play/control via bus + real player state (80%); injection/lifecycle cleanup left.
- Session validation + real status — Complete.
- Legacy `8441` `/control`+`/status` no longer called from `page3.dart` (80%, pending physical two-device test + compat cleanup).
- Local CLI precursor 31/31 pass (2026-09-11 17:49-17:50) after `--media-host 0.0.0.0 --media-advertised-host %LOCAL_IP%` fix. Protocol-only confidence; APK + real TV still the final gate.
- Phone PIN mirrored in centered circle (`lib/widgets/tv_connect_flow.dart`); TV native PIN owned by TV.
- Ports: `8440` display, `6467` pairing, `6466` remote, `8441` discovery, `18442` fixture → sender `8440` torrent endpoint.

## Blocked / pending entering today

1. Real Android TV `6467/6466` success + failure log (0%, instrumentation ready).
2. Physical two-device streaming verification + final legacy `8441` removal.
3. Consolidate sender URL construction + player ownership fully into service.
4. `/share-session` still in-memory session-local; sender must stay reachable; wake endpoint MVP stub.

## Acceptance (unchanged)

- Remote: discover → 6-char PIN → `secret_ack` → `6466` → Scan→Install/Launch only after connect; wrong PIN = visible failure, stays Scan.
- Streaming: kiosk `_wowzee._tcp` → session → reachable Range URL → real `media loaded/playing` → play/pause/stop/disconnect both ends; restart/expired = unavailable, never false playing.

## Today's log (append below)

### 2026-09-14 — real Google TV Streamer (192.168.100.160, kirkwood) session

**Root cause of the pairing failure is fixed and proven:**
- `error:04000044 RSA OPENSSL_internal` was the AndroidKeyStore client key:
  PKCS1-only padding → TLS 1.3 `CertificateVerify` (requires RSA-PSS) → Conscrypt
  died mid-handshake. CLI passed because python `cryptography` keys are
  unrestricted.
- Fix in `TvRemoteCert.kt`: alias rotated to `wowzee_tv_remote_v2` (legacy
  poisoned key auto-deleted), `SIGNATURE_PADDING_RSA_PSS` added alongside
  PKCS1, explicit `TLSv1.2/1.3` on the socket, 10s handshake timeout.

**Real-TV CLI (cli_phone_simulator.py --tv-host 192.168.100.160 --force-pair):**
- 9/9 PASS — real Android TV pairing secret acknowledgement, remote channel on
  6466, D-pad, market launch. `androidtvremote2` against the same box.
- `GET http://192.168.100.160:8440/api/status` → WinError 10061 (connection
  refused) — **expected**: the Streamer is a stock Android TV with no Loca V6
  running, so no display HTTP service on 8440. This is exactly what the
  "Install app" phase (phone `/share` → TV browser) must deliver before
  app-to-app streaming can be tested. It is not a pairing failure.

**APK scan-sheet fixes (tap-does-nothing root cause):**
- `_busy` stuck true after a cancelled PIN dialog (or an unhandled
  `startPairing` exception) disabled every ListTile forever. Now every exit
  path — cancel, failure, exception, 12s tap→PIN deadline, sheet close — goes
  through `_cancelPairingSession()` which resets state and closes the native
  session (`stopPairing` added to `TvRemotePlugin` / `cancelPairing()` in
  `TvRemoteService`).
- Native pairing stages are now rendered as a live status line in the sheet
  instead of being silently swallowed.
- Deadline cancelled once `code_required` arrives (human is now in charge).

**Probe vs discovery disagreement (green list vs dark log):**
- `TvProbeService` now seeds its HOST sweep with Nsd-browsed hosts, so the
  diagnostic log reaches every device the "Nearby TVs" list resolved (a
  sleeping/slow TV can miss a raw TCP sweep while still answering mDNS).
- 6467 PAIRING added to the sweep port list.
- Conclusion matches the scan data: Streamer exposes 6466/6467 but does not
  answer unicast mDNS — connect by IP or by browsed hostname, never rely on
  unicast browse.

**TLS client-auth hardening (round 2, after same error seen on a fresh run):**
The CLI still passes 9/9 with a file-based key, so the TV is not the problem.
If the APK repeatably throws `04000044` even with the v2 PSS-enabled key, the
remaining suspects are (a) the TV's `CertificateRequest` listing only
rsa_pss_rsae_sha384/sha512, or (b) Conscrypt+hardware-keystore TLS 1.3
client-auth incompatibility on this phone generation. Hardening applied:
- `TvRemoteCert`: key now authorises digest SHA-256/384/512/SHA1 (not just
  SHA-256/SHA1), PSS+PKCS1 paddings, rotated alias (unchanged v2).
- `TvRemotePairing`/`TvRemoteConnection`: TLS 1.3+1.2 attempt, automatic
  retry of the **same session on TLSv1.2-only** on handshake failure, logging
  `handshake failed on [TLSv1.2, TLSv1.3] — retrying` then the negotiated
  `proto=/cipher=` on success.

**Still open:** 1) re-test APK pair from the fixed sheet (expect: status line →
  PIN circle → secret_ack → 6466 connected → **Install app**); 2) physical
  two-device streaming once the TV runs Loca V6 on 8440.

### 2026-09-18 — APK pairing failure "Caller-provided IV not permitted" (fixed)

**Report:** Google TV Streamer (192.168.100.160) discovered on `6467`/`6466`, but
the pairing handshake aborts immediately with the toast
`Pairing failed: Caller-provided IV not permitted`, dropping back to the
dashboard (no PIN circle).

**Root cause (not TLS):** the error is thrown *before* any TLS socket is opened,
while persisting the software RSA client identity in `TvRemoteCert`. This is the
downgrade path introduced for the TEE RSA-PSS `04000044` fix: the software RSA
private key is wrapped at rest with an AndroidKeyStore-backed AES-GCM key.

AndroidKeyStore AES/GCM keys default to *randomized encryption required*
(`setRandomizedEncryptionRequired(true)`). For such keys the provider **rejects a
caller-supplied IV on `ENCRYPT_MODE`** — exactly "Caller-provided IV not
permitted". `generateAndPersist` was doing:

```kotlin
val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
cipher.init(Cipher.ENCRYPT_MODE, wrapKey(), GCMParameterSpec(128, iv)) // rejected
```

This fired on the very first key-generating run (fresh install / wiped identity),
so the pairing sheet never reached `pin_required`.

**Fix (`android/app/src/main/kotlin/com/loca_v6/tvremote/TvRemoteCert.kt`):**
- On `ENCRYPT_MODE`, let the provider generate the IV: `init(Cipher.ENCRYPT_MODE, wrapKey())`.
- Read the generated IV back via `cipher.iv` and persist it to `tv_remote_key.iv`.
- `DECRYPT_MODE` is unchanged: it still supplies the stored IV via
  `GCMParameterSpec(128, ...)`, which the provider permits for decryption.

Net effect: first-run identity generation no longer throws, the existing
identity-unreadable catch/regenerate path stays intact, and `SecureRandom` is
still used by `sslContext()`, so no import churn.

**Not affected:** `DeviceIdentityPlugin` (RSA sign only, no GCM/IV), and the TLS
layer (`TvRemotePairing`/`TvRemoteConnection`) which the earlier `04000044` work
already hardened. No Dart-layer AES/GCM code exists.

**Still open:** re-test the APK pair from the fixed sheet on the Streamer —
expect the status line → PIN circle → `secret_ack` → `6466` connected →
**Install app**.

### 2026-09-19 — Reference diagram: which device acts at each stage

Reference for the phone-to-TV bootstrap (Scan → Pair → Connect + D-pad →
Install → Kiosk starts → Find kiosk → Launch → Stream). Each row shows the
acting device coloured (phone purple, TV teal), the responding or idle device
dashed, and arrows pointing from whichever side starts the exchange. Ports and
servers per stage are in the boxes. Stage status reflects the logs up to
2026-09-18: pairing and connect are proven by the CLI only; the APK has not
been re-tested on the Streamer since the `test 35` fix.

![Loca V6 phone-to-TV flow: device acting at each stage](diagrams/tv_bootstrap_flow_actors_20260919.svg)

Source: `MD files/diagrams/tv_bootstrap_flow_actors_20260919.svg`

### 2026-09-21 — CI/CD state and x86 porting plan (draft, nothing applied yet)

Context: PR #1 (`claude-upstream-fix-1`) was merged into `main` at `5bb05af` on
2026-09-20. This entry records what was found while trying to run the APK on
Waydroid, and the change proposed from it.

**Waydroid test (screenshots 2026-09-21).** Image `lineage_waydroid_x86`
(LineageOS 20, Android 13, 32-bit x86). The APK installs, then "Wowzee keeps
stopping" at launch, so this is a launch crash, not an install failure (the
crash itself is not yet confirmed with `logcat`). The test host (HP Compaq 6000
Pro) has no SSE4.2, so `waydroid init` falls back from x86_64 to x86. Its 404 came
from passing full JSON URLs: `-c` / `-v` take base URLs
(`https://ota.waydro.id/system`, `https://ota.waydro.id/vendor`).

**Current CI/CD (`.github/workflows/flutter-apk-build.yml`).**
- Runs on every push to any branch and on manual dispatch; Java 17, Flutter
  `stable` (unpinned), `flutter build apk --release`.
- Signed with the keystore CI writes from repo secrets.
- Publishes release `build-<run_number>` with a ~189 MB universal APK and
  `make_latest: true`, so any branch build becomes the "latest" release
  (build-188, from the PR branch, was the latest release when checked).

**What the build-188 APK contains.**
- `arm64-v8a`, `armeabi-v7a`, `x86_64`: complete (`libflutter.so`, `libapp.so`,
  `liblibtorrent_flutter.so`, `libsqlite3.so`).
- `x86`: partial, four plugin libraries only (`libbarhopper_v3`,
  `libdatastore_shared_counter`, `libimage_processing_util_jni`,
  `libjingle_peerconnection_so`), no engine, app, torrent or sqlite library.
- `minSdk 24`, `targetSdk 36`, every `uses-feature` optional,
  `extractNativeLibs=false`.

**Cause.** `abiFilters += listOf("x86")` in `android/app/build.gradle.kts`
(`defaultConfig`, added in `7f9b511` on 2026-07-24). Flutter's Gradle plugin
supports only `android-arm`, `android-arm64` and `android-x64`
(`FlutterPluginConstants.kt`), and its own comment in `FlutterPlugin.kt`
describes this exact failure: an x86 device installs the app and crashes because
the Flutter libraries are missing. A 32-bit x86 build is not possible here:
Flutter has no x86 release engine, and `libtorrent_flutter` and `sqlite3` ship
no x86 libraries.

**Proposed change (kiosk mode unaffected).**
1. Delete the `abiFilters` line. Expected effect: only the partial `lib/x86/`
   folder disappears; the ARM ABIs the phones and the TV kiosk use are built
   from the same inputs as before (the acceptance check below verifies it).
2. Add a CI guard: fail the build if any `lib/<abi>/` folder in the APK lacks
   `libflutter.so` or `libapp.so`.
3. Optional: a second artifact for modern PCs, `--target-platform android-x64`
   (about 75 MB), next to the unchanged universal APK.
4. Optional: mark a release `latest` only when built from `main`.

**Acceptance.**
- Compare `unzip -l` of the new build with build-188: the `arm64-v8a`,
  `armeabi-v7a` and `x86_64` entries are identical in name and size, and there is
  no `lib/x86/`.
- Kiosk smoke on the TV: launches, advertises `_wowzee._tcp`, `/api/status`
  reports `DISPLAY BOT`, a stream reaches `playing / pause`.
- Waydroid on an SSE4.2 machine with the x86_64 image installs and launches.

**Test hosts.** The HP cannot run this app under Waydroid (no x86_64 image
without SSE4.2, and 32-bit x86 is unsupported). Use a machine with SSE4.2
(`sudo waydroid init -f -s GAPPS -c https://ota.waydro.id/system -v https://ota.waydro.id/vendor`),
the Dart-on-Linux server-only route, or a phone over `adb` against the TV CLI.

**Open.** Confirm the Waydroid ABI list (`waydroid shell getprop
ro.product.cpu.abilist`) and the crash (`waydroid logcat -d | grep -E
"FATAL|libflutter|UnsatisfiedLink|dlopen"`). Bluetooth is unavailable in
Waydroid, so BLE discovery will find no adapter.

### 2026-09-22 — Waydroid on this host: root cause found, corrects the 2026-09-21 entry

Corrects the "only build-188 installs" premise in the 2026-09-21 entry above:
**build-188 was never actually working here either.** It installed, then crashed
at launch ("Wowzee keeps stopping", screenshots same day) — same root cause as
build-192's install refusal, caught at a different stage.

**Host:** HP Compaq 6000 Pro. `lscpu | grep -i sse4_2` returns nothing — this CPU
has no SSE4.2. Waydroid's own `init` falls back from the x86_64 image to a
32-bit x86 image for that reason (confirmed 2026-09-21 log: "x86_64 CPU does not
support SSE4.2, falling back to x86"). The resulting image reports as
`20260403-VANILLA-waydroid_x86` — "VANILLA" carries no Google native bridge
(no libhoudini / ARM translation). So this device's Android ABI list is
effectively just `x86` (32-bit), with no ARM translation and no x86_64 support.

**Why build-188 installed but crashed.** Its `lib/x86/` folder is incomplete —
four plugin libraries (`libbarhopper_v3`, `libdatastore_shared_counter`,
`libimage_processing_util_jni`, `libjingle_peerconnection_so`), no
`libflutter.so`. Android's installer only checks that *some* folder exists for
the device's ABI before accepting the install; it doesn't verify every library
inside it. It picked `x86` as the primary ABI, installed, then failed to
`dlopen(libflutter.so)` at launch.

**Why build-192 refuses outright.** No `lib/x86/` folder at all (correct — see
2026-09-21 entry: Flutter has no 32-bit x86 release engine), so nothing in the
APK matches this device's ABI list:
`adb install` → `INSTALL_FAILED_NO_MATCHING_ABIS: Failed to extract native
libraries, res=-113`.

**Verified not a CI or download defect.** Downloaded `wowza-build192-main.apk`
from the GitHub release directly (`sha256
021379932efe5e9bafd952e1b49b4fc027fda039614c19295890dacfe66a489e`, matches the
file on the host exactly) and diffed its `lib/x86_64/` entries against
build-188's: byte-identical file list and sizes. The APK content is correct;
the host simply cannot run any Flutter Android build.

**Conclusion.** No build — old or new — can run this app under Waydroid on this
specific host. Not a code or CI defect; nothing to revert. `abiFilters` and the
CI hardening from 2026-09-21 stand as correct.

**Path forward for this host.**
1. A different host with SSE4.2, using the GAPPS x86_64 image
   (`waydroid init -f -s GAPPS -c https://ota.waydro.id/system -v
   https://ota.waydro.id/vendor`) — build-192's `x86_64` folder should install
   and run there.
2. Real Android hardware (already confirmed working).
3. On this host specifically: the Dart-on-Linux server-only route (2026-09-19
   discussion) — tests the HTTP/session protocol without Waydroid's native/UI
   layer.

**Open.** Confirm on an SSE4.2 host once available.

### 2026-09-22 (2) — Real-device pairing crash: R8 strips protobuf field names (release-only)

Real Google TV Streamer test (192.168.100.160) from the smartphone APK, first
attempt at pairing since testing moved onto a CI-built release APK. Screenshots:
Nearby TVs scan finds the Streamer correctly, Scan/pairing flow starts, then:

    Pairing failed: Field serviceName_ for C3.p not found. Known fields are
    [public byte C3.p.L, public static final C3.p C3.p.M,
    public static volatile com.google.protobuf.D C3.p.N]

**Cause.** Flutter's own Gradle plugin hardcodes `isMinifyEnabled = true` for
every `--release` build (`FlutterPlugin.kt`, not controlled by this project's
`build.gradle.kts`), so R8 always runs. `polo.proto` and `remotemessage.proto`
are compiled locally by the protobuf gradle plugin — unlike a prebuilt library
dependency, they carry no consumer proguard rules, and `proguard-rules.pro` had
none of our own. `GeneratedMessageLite` (protobuf-javalite) resolves each field
by its exact compiled name (`serviceName_`) via reflection when it builds its
message schema at runtime. R8 renamed that field (obfuscated class `C3.p`,
matching `polo.wire.protobuf.PoloProto$PairingRequest` by elimination), so the
first real pairing message decode throws instead of parsing.

This is a release-only crash — debug builds never run R8, so it was invisible
until a CI-built release APK was paired against a real TV for the first time.
It has nothing to do with the ABI/CI work from 2026-09-21/22, or with the
Waydroid host limitation above; those stand as diagnosed.

**Fix (`android/app/proguard-rules.pro`).** Added keep rules scoped to the two
generated proto packages (`com.google.polo.wire.protobuf`,
`com.loca_v6.tvremote.proto`) plus a general `<fields>` keep for any
`GeneratedMessageLite` subclass, so R8 can still shrink everything else.
Not yet verified against a real TV — this sandbox has no Android/Flutter
toolchain, so the fix is CI-built and untested by me beyond a source review.

**Retest.** Once CI publishes the next `build-<n>`, reinstall over the current
APK and retry pairing against the Streamer. If `Field ... not found` recurs,
capture the exact class/field names again — R8's obfuscation map changes run to
run, so the pinpointed class name may differ next time.

### 2026-09-23 — Linux desktop: black screen after pulling 1c778dc

`flutter run -d linux` (native window + header bar from `my_application.cc`
render correctly, matching the diagnostic-view screenshot that worked before
this pull) now shows a solid black content area with the header bar visible.
Confirmed with a second screenshot: title bar present, `FlView` surface never
paints.

**Traced but not reproduced (no Flutter/Android toolchain in this sandbox).**
Reviewed every file in `1c778dc` (`page1.dart`, `page1_l3.dart`,
`items_cache_service.dart`, `share_handler.dart`, `micro-server.dart`,
`my_application.cc`) for anything on the pre-`runApp()` startup path:
`page1.dart`/`page1_l3.dart`/`share_handler.dart` are cosmetic widget-tree
changes only, not reached before first frame; `micro-server.dart`'s startup
and `items_cache_service.dart`'s new `prewarm()` are both fire-and-forget
inside their own try/catch, so a throw there can't block `runApp()`.
`my_application.cc`'s `FlView` is still correctly added as the window's child
regardless of the new header-bar branch.

The one gap found: in `lib/main.dart`, every startup step is try/catch-guarded
except `await Wallet.instance.init();`. An uncaught throw there — or an error
surfacing asynchronously from within it, which no local try/catch can catch —
before `runApp()` produces exactly this symptom: native shell renders (GTK
window + header bar are unrelated to the Flutter surface), Flutter paints
nothing, and nothing prints to explain why.

**Fix applied, unverified.** `main()` now wraps `_bootstrap()` in
`runZonedGuarded` (catches async errors a local try/catch can't reach) and
`Wallet.instance.init()` is try/catch-guarded like every other step around it.
This does not identify the root cause — it turns a silent black screen into a
printed error, which is the fastest way to find the actual cause on next
retest.

**Also worth trying independently of this fix:** `flutter clean` before
re-running on Linux. `my_application.cc`'s window-chrome structure changed;
a stale `linux/flutter/ephemeral` build has caused unrelated black-screen
symptoms in other Flutter Linux projects.

**Open.** Retest `flutter run -d linux` after pulling. If the zone handler or
the wallet catch block prints something, that is the real next lead.


### 2026-09-30 — Linux stuck on Install + stream lock (wired)

Spec morphs: Scan, Pair, Connect, Install app | Launch app; stream from title row.
Surface pad / display session locks Streaming (no swipe/back to wallet).

Fixes: TvStage treats displayHost as app known; Install without remote opens sheet;
status failures clear session; page3 locks on displayHost/session/remote.
