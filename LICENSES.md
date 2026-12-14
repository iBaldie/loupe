# Licences

## Loupe
Copyright (c) 2026 Liam Baldwin. Licensed under the GNU Affero General Public License v3.0 or
later (AGPL-3.0-or-later): see LICENSE. Source code: https://github.com/iBaldie/loupe

## MuPDF and jbig2dec: GNU AGPL-3.0-or-later
Loupe links **MuPDF 1.27.2** (Artifex Software) for separations, overprint simulation, ink
readout, analysis, editing and box saving, and MuPDF uses **jbig2dec** (Artifex Software). Both
are AGPL-3.0-or-later, and Loupe is offered under the same licence with its complete
corresponding source at https://github.com/iBaldie/loupe (one tag per release).

## Other bundled libraries
`scripts/bundle.sh` copies 28 dylibs from Homebrew into `Loupe.app/Contents/Frameworks`:
MuPDF, jbig2dec, GLib and libintl (LGPL-2.1-or-later, replaceable: see the relinking note),
FreeType (FTL), HarfBuzz, Graphite2, PCRE2, OpenJPEG, libjpeg-turbo, Gumbo, Tesseract,
Leptonica, libarchive, libb2, Brotli, OpenSSL libcrypto, GIFLIB, LZ4, liblzma, libpng, libwebp,
LibTIFF and Zstandard. THIRD-PARTY-NOTICES.txt lists each one with its version, licence,
upstream source and full licence text, and is shown in the app under **Loupe ▸ Licences**.
(Tesseract, Leptonica and libarchive are pulled in only because Homebrew's MuPDF is built with
OCR and archive support.)

## callas pdfToolbox
A separate commercial product. Loupe can run a pdfToolbox CLI that you have installed and
licensed yourself; nothing from callas is bundled.

Apple frameworks used: SwiftUI, AppKit, PDFKit, CoreGraphics (part of macOS, not bundled).
