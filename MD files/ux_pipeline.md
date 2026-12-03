# UX Translation Pipeline

How a picture becomes a Flutter component in this repo, with the fewest
clarifying round-trips. Written so any Claude session — CLI or chat — picks
it up cold. Figma-connector-independent: Figma arrives as an **image**, same
as a hand sketch.

This is **Part A** (the contract). `ux_render.sh` is Part B (tooling that
encodes it). The bridge between them is §5.

---

## 1. Three shot ROLES (not three sources)

Every image you send plays one role. State it when you send the shot.

| Role | What it is | Fidelity | Claude treats it as |
|---|---|---|---|
| **wireframe** | hand-drawn OR a rough Figma frame | low, ambiguous | *intent* — structure, hierarchy, what-goes-where |
| **render** | polished Figma export | high | *spec* — exact color / spacing / type |
| **screenshot** | a shot of the running build | actual | *current state* — the thing to change |

The power is in **pairs**:
- `wireframe + render` → full spec (intent + exactness).
- `render + screenshot` → the **diff to close** (this is most of the work).
- `wireframe` alone → build it, but expect flagged guesses (see §3).

## 2. EDIT vs NEW RENDER — decided by anatomy, not by feel

Stop deciding this case-by-case. The rule:

- **EDIT** an existing component if the target shares its *anatomy* — same
  slots in the same arrangement (e.g. "the card, but bolder title" → edit
  `_buildDesignCard`).
- **NEW RENDER** only if the anatomy is structurally different — different
  slots, a different container relationship (e.g. the 2-segment split button
  vs. the single button was a real anatomy change).

Subdividing an existing component into "flowchart-style vs illustrative" to
justify a rewrite is a **style opinion, not an anatomy mismatch** — that's an
edit. When unsure, it's an edit.

## 3. The AMBIGUITY rule (the one that saved this project grief)

Claude **never invents data-backed content**. If a shot shows a value with no
source in the data model, Claude **stubs it and flags it** rather than
fabricating. Precedents from this repo:
- The `5st` / `98st` badges: left `topBadge: null` until the `fee` field
  existed (`708900f`). Correct — one badge is right when there's no fee.
- The description slot: Figma showed lorem ipsum → filled with real date/ref
  data, flagged as "intended content unconfirmed".

Corollary: **tokens beat photos.** A color read off a shot never overrides a
defined token. The `#EC5D0F` (Figma) vs `#EC5D10` (app token) drift is why —
one digit, sourced from a picture instead of the token. Tokens win; a shot
can only *propose* a new token, explicitly.

## 4. Source of truth: the tokens

Design constants live in ONE place and are named. Current set
(`lib/page3.dart`):

```
_kCardFill    = 0xFFF8EEE4   // card body (soft beige)
_kAccent      = 0xFFEC5D10   // action button + badges (THE app accent)
_kPlaceholder = 0xFFD9D9D9   // thumb bg + progress track
```

Component vocabulary already in place (reuse before adding):
`_buildDesignCard`, `_singleActionButton`, `_badge`, `_thumb`,
`_buildStatSlot`, `_buildSwipePage`, `_buildPageDots`.

## 5. The FLOW (what a session actually does)

```
  shot(s) in ──► classify roles ──► EDIT or NEW? (§2)
                                        │
              ┌─────────────────────────┴───────────────┐
              ▼                                          ▼
        map to tokens/                            identify the target
        existing component                        component + its slots
              │                                          │
              └──────────────► write / edit ◄────────────┘
                                    │
                          flag every guess (§3)
                                    │
                              build + screenshot
                                    │
                     screenshot becomes next shot ──► loop
```

The loop terminates when a `render + screenshot` pair shows no diff.

## 6. Scale caveat (Figma-specific, bit us this session)

Figma frames here are drawn at ~2.8× but text is dropped in at literal px
(16px body, 48px label). **Shape proportions and text sizes cannot both be
taken literally.** Trust proportions; re-decide type sizes against the
running build. Never copy a Figma px value straight into a `fontSize`.

## 7. Caption grammar (how to send a shot)

Minimal, unambiguous, parseable by Part B:
```
[role] of [component]: [instruction]
```
Examples:
- `wireframe of transaction-card: 8 item types, numbering before LabelB`
- `render of transaction-card: match exactly`
- `screenshot of streaming-page: close the diff — title too thin, track faint`

If the caption is just an image with no role, Claude asks for the role once,
then proceeds.
