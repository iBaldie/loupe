#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Appearance-neutral Loupe DMG background + Light/Dark Finder previews.

Finder stores ONE background picture per DMG window (.background/background.tiff in .DS_Store)
and draws icon labels in the system label colour, which follows Light/Dark appearance and cannot
be set. So one background has to read in both:
  * ground #ECECEF (light neutral) with the existing chevrons / caption / "Applications" label
    recoloured dark, keeping their opacity ramps;
  * a mid-grey #767676 capsule behind Finder's own "Loupe" label, so the label reads whether
    Finder draws it near-black (Light) or white (Dark). Contrast ~4.6:1 both ways.

  python3 dmg/appearance/make_neutral.py
"""
from pathlib import Path
import sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
DMG = HERE.parent
sys.path.insert(0, str(DMG))
import make_backgrounds as mb  # noqa: E402

GROUND = np.array([236, 236, 239.0])   # #ECECEF
INK = np.array([42, 42, 46.0])         # #2A2A2E
PILL = (0x76, 0x76, 0x76, 255)         # #767676
LIGHT_ICON = Path("../loupe-icon/appearance/loupe-icon-light-1024.png")
DARK_ICON = Path("../loupe-icon/final/loupe-icon-black-1024.png")


def neutral(scale: int) -> Image.Image:
    src = np.array(Image.open(DMG / "backgrounds" / f"bg-site-black{'@2x' if scale == 2 else ''}.png").convert("RGB")).astype(float)
    lum = src.mean(axis=2) / 255.0
    # The black design's chevrons/caption are muted greys; dark-on-light at the same strength looks
    # washed out, so boost the ink coverage (gamma < 1) while leaving the ground untouched.
    lum = np.power(lum, 0.6)
    out = GROUND[None, None, :] * (1 - lum[..., None]) + INK[None, None, :] * lum[..., None]
    im = Image.fromarray(out.clip(0, 255).astype(np.uint8), "RGB").convert("RGBA")
    k = scale
    label_y = mb.APP[1] + mb.ICON_SIZE / 2 + 16
    f = mb.font(12 * k, "Medium")
    l, t, r, b = f.getbbox("Loupe")
    tw, th = r - l, b - t
    cx = mb.APP[0] * k
    pad_x, pad_y = 11 * k, 5.5 * k
    x0, x1 = cx - tw / 2 - pad_x, cx + tw / 2 + pad_x
    y0, y1 = label_y * k - th / 2 - pad_y, label_y * k + th / 2 + pad_y
    ImageDraw.Draw(im).rounded_rectangle([x0, y0, x1, y1], (y1 - y0) / 2, fill=PILL)
    return im.convert("RGB")


def preview(bg2: Image.Image, dark: bool, icon_path: Path) -> Image.Image:
    """Finder window mock-up. The Loupe icon uses the appearance variant; its label is Finder's."""
    old = mb.ICON
    mb.ICON = icon_path
    mb._icon_cache.clear()
    try:
        m = mb.mock(bg2.convert("RGBA"), dark, labels=False)
    finally:
        mb.ICON = old
        mb._icon_cache.clear()
    # draw Finder's labels: near-black in Light, white in Dark
    C = mb.C
    k = 2
    TB, PB = C["TITLEBAR"], int(C.get("PATHBAR") or 0)
    PADX, PADY = 100, 80
    d = ImageDraw.Draw(m)
    lf = mb.font(C["TEXT_SIZE"] * k, "Medium")
    txt = (255, 255, 255, 255) if dark else (24, 24, 26, 255)
    label_y = mb.APP[1] + mb.ICON_SIZE / 2 + 16
    x = (PADX + mb.APP[0]) * k
    y = (PADY + TB + PB + label_y) * k
    if dark:
        d.text((x + 1, y + 1), "Loupe", font=lf, fill=(0, 0, 0, 120), anchor="mm")
    d.text((x, y), "Loupe", font=lf, fill=txt, anchor="mm")
    return m


def main():
    for sc, suf in ((1, ""), (2, "@2x")):
        p = DMG / "backgrounds" / f"bg-neutral{suf}.png"
        neutral(sc).save(p, dpi=(72 * sc, 72 * sc))
        print("wrote", p)
    bg2 = Image.open(DMG / "backgrounds" / "bg-neutral@2x.png")
    for dark, icon, name in ((False, LIGHT_ICON, "dmg-preview-light.png"), (True, DARK_ICON, "dmg-preview-dark.png")):
        p = HERE / name
        preview(bg2, dark, icon).convert("RGB").save(p)
        print("wrote", p)


if __name__ == "__main__":
    main()
