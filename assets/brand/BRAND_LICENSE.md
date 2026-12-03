# Brand asset licensing

## Wowzee "W" mark — derived from Kablammo

The Wowzee mark is the letter **W** from the **Kablammo** typeface, at variable
axis `MORF = 0`, coloured `#FF0000` on `#000000`.

**Font:** Kablammo
**Designers:** Vectro Type Foundry — Travis Kochel, Lizy Gershenzon, Daria Cohen, Ethan Cohen
**Copyright:** Copyright 2023 The Kablammo Project Authors
(https://github.com/Vectro-Type-Foundry/kablammo)
**Licence:** SIL Open Font License, Version 1.1 — full text in `KABLAMMO_OFL.txt`
**Source:** https://github.com/google/fonts/tree/main/ofl/kablammo

### What the OFL permits here

Glyph outlines were rendered to vector paths and PNG rasters. Under OFL 1.1 this
is permitted: the licence explicitly allows modification and redistribution,
including in commercial products, and **artwork produced with the font is not
itself bound by the licence** — the OFL covers the Font Software, not documents
or images set in it.

Two obligations that do apply, and how they are met:

1. **The licence must travel with any redistributed Font Software.**
   We ship no `.ttf` — only rendered outlines. `KABLAMMO_OFL.txt` is included
   anyway, as attribution and to keep provenance auditable.
2. **Reserved Font Name.** OFL's RFN clause forbids distributing *modified font
   software* under the name "Kablammo". We do not distribute a font at all, so
   this does not bite. It would if anyone later added a subset or modified
   `.ttf` to the repo — in that case it must be renamed.

### Derived assets

| File | Use |
|---|---|
| `assets/images/wowzee_mark.svg` | Master vector, circular mark |
| `assets/images/wowzee_launcher_icon.png` | 512×512 in-app mark |
| `assets/images/wowzee_icon_1024.png` | 1024×1024 master, `flutter_launcher_icons` source |
| `assets/images/wowzee_cover_square.png` / `.svg` | Square cover tile for category cards |
| `assets/images/tv_banner.svg` | 320×180 Android TV banner source |
| `android/.../res/mipmap-*/ic_launcher.png` | Launcher icon, 48–192 |
| `android/.../res/drawable/ic_launcher_foreground.xml` | Adaptive icon vector layer |
| `android/.../res/drawable-xhdpi/banner.png` | Android TV banner |

The wordmark "Wowzee" on the TV banner is also set in Kablammo, same axis.

### If the mark is ever trademarked

OFL does not restrict trademarking artwork made with the font. Worth knowing the
letterform is a third party's design though: a trademark claim would cover the
Wowzee mark as used, not the Kablammo glyph itself.
