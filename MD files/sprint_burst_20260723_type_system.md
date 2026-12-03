# Sprint Burst: App-wide Type System + Font Standardisation
**Date:** 2026-07-23
**Status:** 🔨 Proposal — awaiting font/design confirmation

---



## 1. Problem

Font styling is currently scattered:

| File | Evidence |
|------|----------|
| `lib/main.dart:176-200` | One partial `TextTheme` using `GoogleFonts.poppins()` |
| `lib/page3.dart` | Mix of `GoogleFonts.poppins(...)` and inline `TextStyle(...)` with magic numbers |
| `lib/page1.dart`, `page1_l3.dart`, `page2.dart`, `share_handler.dart` | Inline `TextStyle(fontSize: ..., fontWeight: ...)` with no shared constants |
| `lib/page12.dart`, `checkout_page3.dart` | More inline styles, some `fontFamily: 'monospace'` |

Result: 30+ magic-number font sizes and weights. Hard to iterate on the design language.

---



## 2. Font Choice: Discussion

**Current standing decision (from `sprint_burst_20260719.md`):** Poppins.
- Poppins is already in `pubspec.yaml` via `google_fonts`
- Used in Flutter's main `TextTheme`
- Matches Figma design tokens in `DNWOBWhpm9VyT6au5JW04W`

**Alternatives worth a 2-min look:**

| Font | Character | Why it might fit / not fit |
|------|-----------|----------------------------|
| **Poppins** (current) | Geometric, friendly, wide | Already wired up; aligns with orange playful brand; good legibility at small sizes |
| **Plus Jakarta Sans** | Neo-grotesque, slightly tighter | Cleaner for dense wallet lists; less "friendly" but more premium feel |
| **Space Grotesk** | Distinctive, techy | Too stylised for a payments wallet; better for gaming arcades |
| **DM Sans** | Neutral, compact | Could save horizontal space in cards; slightly less personality than Poppins |

**My recommendation:** Stick with **Poppins**. The sprint notes from 2026-07-19 already locked this in, and the brand's orange playful identity suits Poppins better than a Swiss-neutral sans. The real value here is not changing the font — it's centralising the type scale.

---



## 3. Proposed Type System

Once font is confirmed, we create `lib/theme/app_text_styles.dart`:

```dart
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTextStyles {
  AppTextStyles._();

  // Font family
  static const String _font = 'Poppins';

  // ─── Type scale ────────────────────────────────────────────────
  // Semantics: display / page headers / section headers / card titles /
  //            body / caption / badge / button label

  static TextStyle get display        => GoogleFonts.poppins(fontSize: 32, fontWeight: FontWeight.bold, color: Colors.black87);
  static TextStyle get pageTitle      => GoogleFonts.poppins(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.black87);
  static TextStyle get sectionHeader  => GoogleFonts.poppins(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.black87);
  static TextStyle get cardTitle      => GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.black);
  static TextStyle get cardTitleGrey  => GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.black54);

  static TextStyle get bodyLarge      => GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w400, color: Colors.black87);
  static TextStyle get bodyMedium     => GoogleFonts.poppins(fontSize: 14, fontWeight: FontWeight.w400, color: Colors.black54);
  static TextStyle get bodySmall      => GoogleFonts.poppins(fontSize: 12, fontWeight: FontWeight.w400, color: Colors.black54);

  static TextStyle get caption        => GoogleFonts.poppins(fontSize: 11, fontWeight: FontWeight.w400, color: Colors.black87);
  static TextStyle get captionMuted   => GoogleFonts.poppins(fontSize: 11, fontWeight: FontWeight.w400, color: Colors.black45);

  static TextStyle get badge          => GoogleFonts.poppins(fontSize: 10, fontWeight: FontWeight.w500, color: Colors.black);
  static TextStyle get badgeSmall     => GoogleFonts.poppins(fontSize: 7,  fontWeight: FontWeight.w500, color: Colors.black);

  static TextStyle get buttonPrimary  => GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w500, color: Colors.black);
  static TextStyle get buttonSecondary=> GoogleFonts.poppins(fontSize: 14, fontWeight: FontWeight.w500, color: Colors.black);

  static TextStyle get statValue      => GoogleFonts.poppins(fontSize: 24, fontWeight: FontWeight.bold,   color: Colors.black);
  static TextStyle get statLabel      => GoogleFonts.poppins(fontSize: 10, fontWeight: FontWeight.w400,  color: Colors.white);

  // ─── Theme integration ─────────────────────────────────────────
  static ThemeData theme(Color accent) {
    return ThemeData(
      textTheme: TextTheme(
        displayLarge:    display,
        headlineMedium:  pageTitle,
        bodyLarge:       bodyLarge,
        bodyMedium:      bodyMedium,
        labelLarge:      buttonPrimary,
      ),
      // Keep accent-driven colors for badges / buttons separate from
      // the text theme so we can reuse `badge` / `badgeSmall` on orange
      // backgrounds without hardcoding in widget trees.
    );
  }
}
```

---



## 4. Migration Plan — "Max Coverage Now"

Coverage target: replace every inline `TextStyle(...)` and ad-hoc `GoogleFonts.poppins(...)` with one token from `AppTextStyles`.

### Pass order (atomic, low-risk)

| Pass | Files | What we touch |
|------|-------|---------------|
| P1 | `lib/page3.dart` | Card anatomy: cardTitle, body description, caption, badge, buttonPrimary |
| P2 | `lib/page1.dart`, `lib/page1_l3.dart` | Wallet header statValue/statLabel, offer cards, section titles |
| P3 | `lib/page2.dart`, `lib/page12.dart` | Item rows, prices (orange `bodySmall` accents), processing labels |
| P4 | `lib/share_handler.dart` | Share UI titles and action labels |
| P5 | `lib/checkout_page3.dart`, `lib/session_page.dart` | Checkout steps, session status chips |
| P6 | `lib/main.dart` | Slim down the inline `TextTheme` to `AppTextStyles.theme(accent)` |
| P7 | `lib/widgets/*` | Any remaining widget-local styles |
| P8 | Sweep | `grep -rn "TextStyle(" lib/ | grep -v app_text_styles.dart` — kill any stragglers |

### Safety rule
- **One file per pass.** After each pass:
  - `flutter analyze lib/<file>.dart`
  - `flutter run -d emulator-5554` hot-reload check
  - Only move to next file if the previous pass is green.

### Risk areas
- Font size changes can shift badge clipping / card height. We already shrunk badges to `26×26` + `fontSize: 7`; the token set above preserves those values.
- `monospace` usages in `page12.dart` and `share_handler.dart` are for device IDs / refs — leave those alone (not part of the brand type scale).
- `page5.dart` progress animation overlay is transient UI — leave alone.

---



## 5. What needs your call

1. **Font:** Confirm Poppins, or pick one of the alternatives above. I recommend Poppins — one file of constants and we're done.
2. **Type scale numbers:** The table in §3 is my proposal. Say the word if you want sizes shifted up/down.
3. **Execution:** Do you want me to do this now as a live hot-reload pass on the emulator, or batch-edit offline and rebuild?
