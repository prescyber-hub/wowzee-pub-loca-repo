#!/bin/bash
# =============================================================================
# ux_render.sh — Part B of the UX pipeline (see MD files/ux_pipeline.md).
#
# Encodes the translation CONTRACT so a shot + role produces a ready-to-run
# Claude CLI prompt, instead of re-explaining the rules every iteration. It
# does NOT do the translation itself -- it assembles the request (shot + role
# + the contract + the live token/component context) and hands it to claude.
#
# Usage:
#   ./ux_render.sh <role> <image> "<instruction>" [component]
#     role        : wireframe | render | screenshot
#     image       : path to the shot
#     instruction : what to do, in quotes
#     component   : optional target (e.g. _buildDesignCard); auto-suggested if omitted
#
# Examples:
#   ./ux_render.sh render card.png "match exactly" _buildDesignCard
#   ./ux_render.sh screenshot live.png "close the diff: title thin, track faint"
#   ./ux_render.sh wireframe sketch.jpg "8 item types, numbering before LabelB"
# =============================================================================
set -euo pipefail

ROLE="${1:-}"; IMG="${2:-}"; INSTR="${3:-}"; COMPONENT="${4:-}"
CONTRACT="MD files/ux_pipeline.md"
SRC="lib/page3.dart"

die() { echo "✗ $*" >&2; exit 1; }
case "$ROLE" in wireframe|render|screenshot) ;; *) die "role must be wireframe|render|screenshot (got '$ROLE')";; esac
[ -f "$IMG" ] || die "image not found: $IMG"
[ -n "$INSTR" ] || die "instruction required (quoted)"
[ -f "$CONTRACT" ] || die "contract missing: $CONTRACT (are you in the repo root?)"

# Pull the LIVE tokens + component list so the prompt reflects the real code,
# not a stale copy baked into this script.
TOKENS=$(grep -E "_k(CardFill|Accent|Placeholder|[A-Za-z]+) *=" "$SRC" | sed 's/^ *//' | head -12)
COMPONENTS=$(grep -oE "Widget (_[a-zA-Z]+)" "$SRC" | sed 's/Widget //' | sort -u | tr '\n' ' ')

# Role -> how to treat the shot (straight from the contract, §1)
case "$ROLE" in
  wireframe)  TREAT="INTENT — structure & hierarchy only. Expect ambiguity; flag every guess (contract §3). Do NOT read exact colors/sizes off this." ;;
  render)     TREAT="SPEC — exact anatomy. But apply the scale caveat (§6): trust proportions, re-decide type sizes against the build. Colors PROPOSE tokens; existing tokens win (§3)." ;;
  screenshot) TREAT="CURRENT STATE — this is the running build. The task is the DIFF between it and the intended design. Change only what differs." ;;
esac

PROMPT=$(cat <<EOF
Follow the UX translation contract in \`$CONTRACT\` (read it first).

SHOT ROLE: $ROLE
TREAT AS: $TREAT

TARGET COMPONENT: ${COMPONENT:-"(none given — decide EDIT vs NEW per §2; suggest the component before writing)"}

INSTRUCTION: $INSTR

LIVE TOKENS (source of truth — do not override from the image, §4):
$TOKENS

EXISTING COMPONENTS (reuse before adding, §2):
$COMPONENTS

DELIVERABLES:
1. State EDIT or NEW RENDER and why (anatomy, not feel — §2).
2. Make the change in $SRC.
3. List every value you STUBBED or GUESSED (§3), with why.
4. Note any token the image proposes that we don't have yet.
EOF
)

echo "──────────────────────────────────────────────────────────────"
echo " role=$ROLE  image=$IMG  component=${COMPONENT:-auto}"
echo "──────────────────────────────────────────────────────────────"

if command -v claude >/dev/null 2>&1; then
  echo "▶ Handing to Claude CLI with the image attached..."
  # --print for a one-shot; drop it for an interactive session.
  claude --print "$PROMPT" "$IMG" 2>/dev/null || {
    echo "⚠ 'claude' invocation failed (flags vary by version)."
    echo "  Prompt saved to /tmp/ux_prompt.txt — attach $IMG manually."
    echo "$PROMPT" > /tmp/ux_prompt.txt
  }
else
  echo "⚠ Claude CLI not found. Prompt written to /tmp/ux_prompt.txt."
  echo "  Start a Claude session, attach the image, and paste it."
  echo "$PROMPT" > /tmp/ux_prompt.txt
fi
