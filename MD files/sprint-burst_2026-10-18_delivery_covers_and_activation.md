# Sprint burst — 2026-10-18 — public delivery covers back, activation card scrapped

App-side half of the delivery-class work. The chainz2 half (matcher, device
flags, activation removal) is in
`chainz2/local_md/sprint-burst_2026-10-18_delivery_matcher_and_flags.md`.

## Covers unhidden

```dart
const bool kEntertainmentOnly = false;                      // was true
const List<String> kHiddenDeliveryCategories = <String>['private'];  // was ['private','public']
```

Public — callback and physical — is the porter market and has to be visible for
anyone to request a delivery. The doc comment above the flag claimed it was
"now off" while it was set `true`; corrected in passing.

Private is no longer hidden by a build flag. It is gated on the admin's
`private_ok` flag for the device, which is now the only way in. The gate point
is marked in the Layer-1 `offers` getter:

```dart
// Private is withheld unless the admin has flagged this device. This is the
// one gate point: swap the literal for the cached `private_ok` from
// GET /api/device/<id>/flags and flagged devices see the Haze cover.
const privateOk = false;
```

## Activation card removed

Private delivery used to be opened device-to-device between installed APKs. The
`_sessionItem` card ("Network / Activate", `assets/images/reactivate_new.jpg`)
was its entry point, and the QR/steganography artifacts behind it lived in
chainz2. Removed here:

- `_sessionItem` constant and its `isSessionItem` branch in `_handleSelect`.
- The `isSessionItem` filter in `_votes`, which can no longer match anything.
- The hidden-category guard rewritten: it no longer keys on `kEntertainmentOnly`,
  since private is now a per-device grant rather than a build-time hide.

`ActivationManager` was **not** removed — despite the name it is the
micro-server's location store (`micro-server.dart` lines ~2097, ~2150, ~2335)
and has nothing to do with the activation flow.

## Still open

`_sessionState` and `SessionManager.getSessionState()` are the last tail of the
scrapped flow. They still feed `Layer2Page.currentSessionState`, so unpicking
them is a multi-file refactor; left for a pass that can run `flutter analyze`,
since this session has no Flutter toolchain to verify against.

The delivery card morph (idle → requested → matched → talk → message → zap),
the 5×15s ration UI, and the bucket clip transport are the next pieces. The
agreed flow is drawn in `.design/delivery-class-flow.html`.
