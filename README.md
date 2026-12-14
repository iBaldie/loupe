# Loupe (macOS)

**Loupe** is a native macOS PDF viewer/editor for print production.
Website: https://liambaldwin.uk/loupe/

Copyright © 2026 Liam Baldwin. All rights reserved.
SwiftUI `NavigationSplitView` (page thumbnails · page canvas · inspector), light & dark mode,
SF Symbols toolbar, with **MuPDF** doing the print-accurate work.

## Install / first open
1. Open `Loupe-1.0.0.dmg` and drag **Loupe** to Applications (or run it from anywhere).
2. The app is **ad-hoc signed** (no Developer ID), so Gatekeeper blocks a double-click the first time:
   right-click the app → **Open** → Open, *or* run
   `xattr -dr com.apple.quarantine "/Applications/Loupe.app"`.
3. Open a PDF (⌘O, drag onto the Dock icon, or Finder → Open With → Loupe).
Requires macOS 26 on Apple silicon (the bundled Homebrew MuPDF dylibs are arm64 / macOS 26).

## Icon
The app icon is Liam's chosen frosted-glass loupe artwork, cut out to a macOS squircle
(824 px of art on a 1024 canvas, transparent corners, original colours kept). 
`scripts/generate_icon.py` builds the 1024 master and `Resources/AppIcon.iconset`;
`scripts/bundle.sh` runs `iconutil` to build `AppIcon.icns`. Files live in `icon-options/`
(`Loupe-1024.png`, `Loupe-concept-vs-final.png`, and the source concept PNG).

## Features
| Area | What it does |
|---|---|
| Viewing | Smooth zoom (pinch, ⌘+ / ⌘− / ⌘0, Fit Page ⌘9, Fit Width ⌘8, animated), thumbnails sidebar, Single / Continuous / Spreads (1–2, 3–4) / Spreads with cover. PDFKit draws the normal view. |
| Separations | Output preview rendered by MuPDF into CMYK + one channel per spot (Separation / DeviceN, e.g. Orange, Violet, PANTONE …) **with overprint simulation**. Every plate is a rounded swatch chip (ink's alternate colour) with its own toggle; All / Process / Spots presets. Per-plate coverage. |
| Ink readout & TAC | Ink % of every plate under the pointer (inspector + status pill), total ink, page max TAC with gauge, configurable limit (default 300 %), optional tint of over-limit areas, % of page over limit. |
| Page boxes | Media / Crop / Bleed / Trim / Art drawn in distinct colours with size labels in mm. Edit inline in mm (left/bottom/right/top) or drag edges/corners/the whole box on the canvas (Shift snaps 0.5 mm). Scope: this page or all pages. Quick fixes: Bleed = Trim + n mm, copy page boxes to all pages. Save Copy (beside the file), Save Copy As…, or Overwrite with a timestamped byte-identical backup. Saves are **incremental updates** (original bytes untouched). |
| Fonts | Per page or whole document: name (subset prefix dimmed), type (Type 1/1C/TrueType/CID/Type 3, OT), embedded / subset / **missing**, encoding, object number, pages. |
| Preflight | Spot colours with alternate CMYK; overprint usage + overprint preview; image list with pixel size, colour space, bpc, placed size and **effective ppi**; output intent (+ICC) and PDF/X version (Info and XMP); rich-black objects (K ≥ 95 % + other inks, flags small text/thin lines); hairlines < 0.25 pt (configurable); TAC; bleed / box sanity; RGB images; non-embedded fonts. Identical per-page findings are merged. |
| Report | Export HTML + paginated A4 PDF + JSON next to the PDF (inspector button, ⇧⌘E). CLI: `ppvcli report`. |

## Command-line helper (inside the app)
`"Loupe.app/Contents/Helpers/ppvcli"`:
```
ppvcli analyze  file.pdf [--tac 300] [--hairline 0.25] [--dpi 72]     # JSON analysis + findings
ppvcli report   file.pdf --html out.html --json out.json
ppvcli inks     file.pdf <page> <x_pt> <y_pt> [--dpi 150]              # ink % at a point
ppvcli set-box  in.pdf out.pdf|--overwrite <page|all> BleedBox x0 y0 x1 y1 [--mm]
ppvcli selftest tests/expected/groundtruth.json tests/fixtures         # analysis tests
```
The app also takes automation flags (used for the screenshots, see `scripts/shots.sh`):
`--open f.pdf --page N --mode single|continuous|spreads --tab separations|boxes|fonts|preflight
--output-preview --plate-off Orange --tac-limit 160 --tac-overlay --hover x,y(mm) --edit-boxes
--drag-box BleedBox --box "BleedBox=x0,y0,x1,y1"(mm) --scope-all --save-copy out.pdf
--appearance light|dark --window 1600x1000 --snapshot out.png`.

## Stack
* **Swift 6.4 / SwiftUI + AppKit**, built with SwiftPM and the Command Line Tools only (no Xcode project).
  SwiftUI's `@State` is a macro in the macOS 26 SDK whose plugin ships only with Xcode, so the code
  uses the property-wrapper type through `typealias PState = SwiftUI.State`.
* **PDFKit** for the normal page rendering, thumbnails and PDF-space geometry.
* **MuPDF 1.27.2 (C API)** via a small C shim (`Sources/CMuPDFShim/ppv.c`) that keeps all
  `fz_try/fz_catch` on the C side: separations raster with spot channels + overprint, a custom
  analysis `fz_device` (hairlines, rich black, image ppi, overprint use), resource walk (fonts,
  colour spaces), output intents / PDF/X, ink coverage, box editing and incremental save.
* `scripts/bundle.sh` copies libmupdf and every non-system dependency (28 dylibs) into
  `Contents/Frameworks`, rewrites install names to `@rpath`, signs everything ad-hoc with the
  hardened runtime and builds the .dmg with `hdiutil`.

## Build
Source: https://github.com/iBaldie/loupe. The packaged
`.app` and `Loupe-1.0.0.dmg` are written to `~/Builds/loupe/dist-release/`.
```
scripts/bundle.sh ../dist-release        # on the Mac, from ~/Builds/loupe/src: needs Swift CLT + Homebrew mupdf (build time only)
```
## Notarisation (not done)
Needs an Apple Developer account: a **Developer ID Application** certificate in the keychain and
`notarytool` (ships with full **Xcode**; not in the Command Line Tools here). Then:
```
SIGN_IDENTITY="Developer ID Application: Liam Baldwin (TEAMID)" scripts/bundle.sh ../dist-release
xcrun notarytool submit ../dist-release/Loupe-1.0.0.dmg --keychain-profile <profile> --wait
xcrun stapler staple ../dist-release/Loupe-1.0.0.dmg
```
The bundle is already notarisation-shaped: hardened runtime on every binary/dylib, secure
timestamp when a real identity is used, and a single entitlement
(`com.apple.security.cs.disable-library-validation`, needed only while the dylibs are ad-hoc
signed; removable once everything is signed with the same Team ID).

## Tests
`tests/make_synthetic.py` builds a fixture with known problems; `tests/groundtruth.py` produces
independent ground truth on Linux with Ghostscript `tiffsep` (4× supersampled), poppler
(`pdfinfo -box`, `pdffonts`, `pdfimages -list`) and pikepdf; `ppvcli selftest` compares the app's
engine against it (boxes, fonts, images/ppi, plate lists, coverage, TAC, ink readout incl. an
overprint overlap pixel, spot alternates, hairlines, rich black, overprint, box save round trips,
plate toggle compositing, findings, report export).

## Licence
Copyright © 2026 Liam Baldwin. All rights reserved.

See LICENSES.md — MuPDF is **AGPL-3.0**: fine for internal use; distributing the app
requires publishing the source under AGPL or a commercial MuPDF licence. Licences: https://liambaldwin.uk/loupe/licences/
