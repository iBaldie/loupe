# Licences

## Loupe
Copyright © 2026 Liam Baldwin. All rights reserved.

## MuPDF — GNU AGPL-3.0
Loupe links **MuPDF 1.27.2** (Artifex Software) for separations, overprint
simulation, ink readout, analysis and box saving. MuPDF is dual-licensed: **AGPL-3.0** or
a commercial licence from Artifex. Linking it makes this app a "work based on" MuPDF, so:

* Internal use is fine.
* If the app (the .dmg/.app) is **distributed outside the company** (customers, partners,
  public download) the complete corresponding source of the app must be offered under
  AGPL-3.0 — or a commercial MuPDF licence is obtained from Artifex.
  Licences: https://liambaldwin.uk/loupe/licences/

## Other bundled libraries (copied from Homebrew into Contents/Frameworks)
freetype (FTL/GPLv2), harfbuzz (MIT), libjpeg-turbo (BSD-style/IJG), openjpeg (BSD-2),
jbig2dec (AGPL-3.0, Artifex), gumbo-parser (Apache-2.0), brotli (MIT), leptonica (BSD-2),
tesseract (Apache-2.0), libarchive (BSD-2), OpenSSL libcrypto (Apache-2.0), zstd (BSD),
lz4 (BSD-2), xz/liblzma (0BSD), libb2 (CC0), libtiff (libtiff), libpng (libpng), webp (BSD),
giflib (MIT), icu4c (Unicode) and their dependencies — see `otool -L` on the bundled dylibs.
(tesseract/leptonica/libarchive are pulled in only because Homebrew's MuPDF is built with OCR
and archive support; a custom MuPDF build without them would shrink the app by ~40 MB.)

Apple frameworks used: SwiftUI, AppKit, PDFKit, CoreGraphics.
