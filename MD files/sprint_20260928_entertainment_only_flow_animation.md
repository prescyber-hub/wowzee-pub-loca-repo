# Sprint: Entertainment-only entry, animated Share/Stream flows — 2026-09-28

**Date:** 2026-09-28
**Status:** 🟢 Implemented, analysed clean, tests green
**Deferred out of this sprint:** `FLAG_SECURE` (non-screenshottable) — recorded as
a deployable requirement in `MD files/product_backlog.md` **#5**, not dropped.

## Scope agreed at the start

1. **Start at entertainment delivery** — hide the other catalogue navigation
   (Layer-1/Layer-2 Private and Public delivery) so the app opens on
   entertainment. Hidden, **not deleted**.
2. **Share-APK interface: make it dynamic.** Replace the static white panel and
   the single static instruction paragraph with a live, animated flow.
3. **Scan/Stream interface: show the four stages** (Scan → Pair → Connect →
   Stream), expanding each as the flow reaches it, including the pairing-code
   display, flow-first and CLI-menu shaped, with the diagnostic log collapsed.
   Must state that streaming works **with or without** the touchpad.
4. **`FLAG_SECURE`** — paused; persisted as a future-release requirement.

## What changed

### `lib/widgets/flow_instructions.dart` (new)

Dependency-free shared primitives, used by both interfaces so they cannot drift
apart (no `animated_text_kit` — the two effects needed are built-in animation
widgets):

- `AnimatedSentence` — sentence carousel, fade + 320ms slide, auto-advance on a
  configurable interval, **tap to skip**, `play` switch to stop cycling while
  something else is the focus, and a **reduced-motion path**
  (`MediaQuery.disableAnimations`) that prints every sentence at once as a
  static list instead of animating. The reduced-motion path is why sentence
  lists have to read sensibly as lists, not as one wrapping paragraph.
- `FlowStepList` / `FlowStep` / `FlowStepStatus` — the CLI-menu stage list:
  `[n]` mono badge, title, **grey → yellow → green (→ accent red on failure)**
  status dot, `▸`/`▾` marker, and per-stage expansion.
  - `autoExpandIndex` is **progression**: computed by the caller from real
    state, and the list opens that stage by itself.
  - Tapping a header is **peeking**: it opens any stage to read, and the peek
    is dropped the moment progression moves on — so the list can never sit
    pointing at a stage the app is not actually on.
  - Tapping never *runs* a stage. Actions stay on the real buttons; an
    `onStepTap` hook exists if that ever changes. (This resolves the open
    question "do stage taps run the stages?" in favour of read-only.)

### `lib/page1.dart` (entertainment-only entry)

- New top-level `kEntertainmentOnly`, `kEntertainmentCategory`,
  `kHiddenDeliveryCategories`.
- `offers` (the Layer-1 carousel) filters to entertainment when the flag is on —
  so `_currentIndex = 0` now *is* entertainment and the app opens there.
  Private stays filtered independently, as before.
- `_handleSelect` gained an explicit hidden-category guard in front of the
  Private/Public → `Layer2Page` branches. Those branches are kept (not deleted):
  the guard makes "unreachable while hidden" explicit instead of implied.
- The Layer-1 **Next** button (and its separator) is now rendered only when the
  carousel holds more than one category — with one card, Next cycled straight
  back to the same card.
- **Not changed on purpose:** `Layer2Page`'s per-category action labels
  (`Display` / `Share` / `Chain`) and the Private/Public screens themselves.
  They stay correct for whichever category reaches them, and the Wallet's
  transaction history labels were left alone — those are labels on past
  transactions, not catalogue navigation. (Answers the open question "does
  'hide everywhere' include Wallet history labels?" — no, only L1/L2 browsing.)

### `lib/share_handler.dart` (dynamic Share-APK interface)

- The static instruction paragraph (`_getInstructionText()`) is gone; it is now
  an `AnimatedSentence` fed by a new stage-aware `_instructionSentences` getter
  (separate wording for waiting / connected / preparing / ready / permitted),
  and cycling stops while the transfer bar is the thing being watched.
- The static white 280×280 card is gone. The panel keeps the share screen's card
  language (white fill, 4px orange border, rounded, shadow) but its contents are
  now the **flow**: address header (`_buildAddressRow`) plus a four-stage
  `FlowStepList` — Address → Connect → Prepare → Permit — driven by a new
  `_shareStageIndex` / `_stageStatus` pair that maps `ShareState` onto the
  stages. `clientConnected` jumps straight to *Prepare*, because *Connect* is
  the friend's action and has completed itself by then.
- The APK transfer bar moved out of the button column and into stage 3
  ("Prepare") via `_buildTransferBar()` — it was duplicating once both places
  existed, and preparation is that stage's activity.
- Panel went from a fixed 280×280 square to a width-300, content-height card
  inside the existing `Expanded`, wrapped in a `SingleChildScrollView` so a
  longer stage body cannot overflow the page.
- `_getStatusText()` (the bottom status line) and every action button are
  unchanged; stage status is not stated twice.

### `lib/widgets/tv_connect_flow.dart` (four-stage flow-first sheet)

- The sheet is now **flow first**: `_buildFlowSection()` renders a
  "Wowzee on the TV" header with a `Stage n of 4` readout, the four-stage
  `FlowStepList`, and the animated sentence line. The TV list and the
  diagnostics sit below it as reference material, and the whole sheet body is
  now inside a `SingleChildScrollView` because the stage list makes it tall.
- Stages and their evidence lines mirror `android_tv_cli/phone_cli_menu.py`
  `STEP_HELP` (`1 Scan - probe :8440 HTTP + :6466/:6467 TCP …`), so a field
  report reads the same from the phone as from the CLI.
- Status is derived from **live state only** (`_found`, `_pairSettled`,
  `_displayKnown`, `_activeStageIndex`) — never from how many times a button was
  tapped, so the list cannot claim progress the TV disagrees with. On a build
  with no remote stack, **Pair** counts as settled with a body that says pairing
  is not part of how streaming works here, rather than sitting "pending"
  forever.
- **The pairing code is now entered inside the Pair stage.** The modal
  `_askForCode()` dialog is deleted; `code_required` sets `_awaitingCode`, which
  opens the Pair stage with the same mirrored-circle treatment (116px circle,
  upper-cased live) plus the field and Send code / Cancel. The sheet stays
  visible behind the code, and cancelling is a stage button rather than a dialog
  dismissal. `_busy` is still held true while awaiting the code so a second tap
  cannot start a competing session.
- **Bug found by the new test:** the code was submitted as typed
  (`a1b2c3`) while the circle mirrored `A1B2C3` — `textCapitalization` is only a
  keyboard hint. `_submitCode()` now upper-cases before sending *and* rewrites
  the field, so what is sent is what the sender just confirmed on screen.
- **Touchpad-optional claim, explicitly.** `_flowSentences` carries, at every
  stage: *"Streaming works with or without the touchpad: with a remote session
  you drive the TV over :6466, without one you foreground the Wowzee app on the
  TV by hand — the display session on :8440 plays either way."* This mirrors the
  CLI's own wording ("no Remote-v2 session; foreground the kiosk by hand —
  streaming does not need it"), and the Stream stage body repeats it.
- **Diagnostic log collapsed by default** (`_showLog = false`), behind a
  `_buildLogToggle()` header showing the line count and the live probe spinner.
  Rescan / By IP stay visible. The log used to be a 240px black box sitting in
  the middle of the flow.
- Failure now marks the stage that broke: `_failedStage` drives the accent-red
  dot (set on `pairing_failed`, on both 12s deadlines; cleared when a new attempt
  starts or the code is requested).

### `test/widget_test.dart` (extended)

Two new tests on top of the three existing ones:

- **`flow first: four stages, live progress, touchpad-optional line`** —
  asserts all four stage labels exist inside one `FlowStepList`, that the
  readout says `Stage 3 of 4` once a TV is listed (not 1), and that tapping the
  sentence line twice lands on the touchpad-optional sentence.
- **`Android: the TV code is entered inside the Pair stage`** — pushes a real
  `pairing_code_required` event through the `com.loca_v6/tv_remote_events`
  channel, then asserts there is **no modal**, that the stage readout says
  `Stage 2 of 4`, that the circle mirrors typing, and that Send code invokes
  `submitPairingCode` with the upper-cased value.

## The deferred requirement: non-screenshottable surfaces

**Discussed, agreed to be paused, and recorded so it is not lost:**
`MD files/product_backlog.md` **#5 — "Non-screenshottable surfaces:
`FLAG_SECURE` (deferred deployable requirement)"**.

Summary of the deferral: `FLAG_SECURE` on `MainActivity` is the mechanism
(global vs. per-screen via a `MethodChannel` is the open scope decision), and
the reason it is *paused* rather than done is that the TV sheet's diagnostic log
is itself the thing field pairing work screenshots — a global flag blackens the
whole window, so enabling it now removes the primary debugging tool before the
real-TV pairing/streaming gate has passed. The backlog entry carries the hook
point, both scope options, the candidate screen list, and the blocking question.

## Verification

- `flutter analyze` (whole project): **0 errors**; nothing new among the
  pre-existing `withOpacity` deprecation infos and the pre-existing
  unused-field/unused-element warnings in `page1.dart` / `share_handler.dart`.
- `flutter test test/widget_test.dart test/tv_remote_service_test.dart` →
  **13/13 pass** (5 widget incl. the 2 new flow tests, 8 service).
- Not run this sprint: the on-device APK pass (the real-TV pairing/streaming
  gate), and no change was made to anything on the native side.

## Follow-ups carried forward

- The entertainment-only flag is a single const — reverting to the full
  carousel is `kEntertainmentOnly = false`, with no other edit.
- `Layer2Page`'s Private/Public destinations are now unreachable rather than
  removed; if they stay hidden across a release, decide whether to delete them
  (and `_sessionItem`) outright.
- The stage list explains stages and never runs them. If tapping a stage should
  *do* the stage (e.g. tap Pair to start pairing on the selected TV), it belongs
  in `FlowStepList.onStepTap` — deliberately unused today.
- `FLAG_SECURE` scope decision (backlog #5) is the blocker before the release
  where screenshots of the app become a problem.
