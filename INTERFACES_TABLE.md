# Loca V6 — Interfaces Table (Interface → File → Interface Code)

> Generated 2026-09-29 from source reads + `INTERFACE_DOCUMENTATION.md`.
> "Interface code" = the public widget / class that *is* the interface.

| # | Interface (UI name) | File | Interface code (class / entry) |
|---|---------------------|------|--------------------------------|
| 1 | App entry / root | `lib/main.dart` | `WalletApp extends StatelessWidget`, `TrueSelfDiscovery`, `_bootstrap()` |
| 2 | Page1 — Main / Cover (Layer 1) | `lib/page1.dart` | `class Page1 extends StatefulWidget` + `_Page1State`; consts `kEntertainmentOnly` |
| 3 | Layer2 — Cover-Topic-Listing | `lib/page1.dart` | `class Layer2Page extends StatefulWidget` + `_Layer2PageState` |
| 4 | Layer3 — Items listing (L3) | `lib/page1_l3.dart` | `class Layer3Page extends StatefulWidget`; models `L3Item`, `L3Episode` |
| 5 | Page1Cover (legacy doc name) | `lib/page1_cover.dart` | stub (6 import lines); live code is `Page1` in `page1.dart` |
| 6 | Page2 — Setup (Delivery/BT) | `lib/page2.dart` | `class Page2 extends StatefulWidget` + `_Page2State` (`menu` param) |
| 7 | Page3 — Wallet / Streaming | `lib/page3.dart` | `class Page3 extends StatefulWidget` + `_Page3State` (`initialPage`) |
| 8 | Page4 — Item details | `lib/page4.dart` | `class Page4 extends StatelessWidget` (`item` map) |
| 9 | Page5 — Listings | `lib/page5.dart` | `class Page5 extends StatefulWidget` + `_Page5State` (`menu`, `isActivated`) |
| 10 | Page12 — QR scanner (general) | `lib/page12.dart` | `class Page12 extends StatefulWidget` + `_Page12State` |
| 11 | QRScannerPage — QR to APK | `lib/qr_scanner_page.dart` | `class QRScannerPage extends StatefulWidget` + `_QRScannerPageState` |
| 12 | CheckoutPage3 — M-Pesa checkout | `lib/checkout_page3.dart` | `class CheckoutPage3 extends StatefulWidget` + `_CheckoutPage3State` |
| 13 | SessionPage — P2P activation | `lib/session_page.dart` | `class SessionPage extends StatefulWidget` + `_SessionPageState` |
| 14 | ShareHandler — Share-APK flow | `lib/share_handler.dart` | `class ShareHandler extends StatefulWidget`; `enum ShareState` |
| 15 | Wallet (service, no screen) | `lib/wallet.dart` | `class Wallet extends ChangeNotifier` (`Wallet.instance`); `WalletTransaction` |
| 16 | DisplayKiosk — Display-Bot | `lib/widgets/display_kiosk.dart` | `class DisplayKiosk extends StatefulWidget` + `_DisplayKioskState` |
| 17 | WalletStatusCard | `lib/widgets/wallet_status_card.dart` | `class WalletStatusCard extends StatefulWidget` + `_WalletStatusCardState` |
| 18 | TvTrackpad | `lib/widgets/tv_trackpad.dart` | `class TvTrackpad extends StatefulWidget` + `_TvTrackpadState` |
| 19 | TV connect sheet | `lib/widgets/tv_connect_flow.dart` | `Future showTvConnectFlow(BuildContext)` (function, not a class) |
| 20 | Flow primitives (shared) | `lib/widgets/flow_instructions.dart` | `enum FlowStepStatus`, `class FlowStep`, `flowStatusColour()` |
| 21 | VoteButton (shared) | `lib/vote_button.dart` | `class VoteButton extends StatefulWidget` + `_VoteButtonState` |
| 22 | App text system (shared) | `lib/theme/app_text_styles.dart` | `class AppTextStyles` (`display`, `pageTitle`, `cardTitle`, `buttonPrimary`, `theme()`) |
| 23 | Micro-server (:8440) | `lib/micro-server.dart` | `class APKSelfDiscovery`, `startMicroServer({port, enableHttps})` |
| 24 | BT / TCP fallback server | `lib/bt-server.dart` | `startBtServer()`, `_startTcpFallbackServer()` |
| 25 | Persistence / DB layer | `lib/store.dart` | `class DatabaseProvider` (+ purchase/download helpers) |
| 26 | Session lifecycle service | `lib/services/session_manager.dart` | `class SessionManager` (15d / 7d / 10d constants) |
| 27 | LAN discovery service | `lib/services/device_discovery.dart` | `class NearbyDevice`, `class DeviceDiscoveryService` (8440/8441) |
| 28 | TV remote client | `lib/services/tv_remote_service.dart` | `class TvRemoteService` (`instance`); `TvRemoteUnavailableException` |
| 29 | Config / platform / misc | `lib/config/app_config.dart`, `lib/platform.dart`, `lib/activation_manager.dart`, `lib/steganography.dart` | `AppConfig`, `PlatformService`, `ActivationManager`, `LSBSteganography` |
