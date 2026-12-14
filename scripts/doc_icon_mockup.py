#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Finder mock-up of the Loupe PDF document icon at 512, 128, 32 and 16 px (true pixel sizes, not scaled).
Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later."""
from pathlib import Path
import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont
ROOT = Path(__file__).resolve().parent.parent
SET = ROOT / "Resources" / "LoupePDF.iconset"
OUT = ROOT / "icon-options" / "LoupePDF-finder-mockup.png"
INTER = "/usr/share/fonts/truetype/sand-box/google/Inter/Inter-VariableFont_opsz,wght.ttf"
def font(s, w="Regular"):
    f = ImageFont.truetype(INTER, s)
    try: f.set_variation_by_name(w)
    except Exception: pass
    return f
NAMES = ["Business-Cards_Proof.pdf", "Brochure_A4_v3.pdf", "Label_Front_CMYK.pdf", "Annual-Report_2026.pdf", "Poster_A2_Final.pdf",
         "Packaging_Dieline.pdf", "Invoice_1042.pdf", "Menu_Spring.pdf", "Flyer_DL.pdf", "Booklet_Cover.pdf"]
def icon(px):
    # the iconset ships 16..512 plus @2x; a 512 px file is icon_512x512.png, 128 is icon_128x128.png, etc.
    return Image.open(SET / f"icon_{px}x{px}.png").convert("RGBA")
def rm(size, box, r, fill=255):
    m = Image.new("L", size, 0); ImageDraw.Draw(m).rounded_rectangle(box, r, fill=fill); return m
def backdrop(w, h):
    y, x = np.mgrid[0:h // 8, 0:w // 8].astype(np.float32)
    u = (x / (w // 8 - 1))[..., None]; v = (y / (h // 8 - 1))[..., None]
    c = [np.array(t, np.float32) for t in ((88, 150, 214), (150, 120, 205), (60, 120, 190), (220, 140, 170))]
    g = (c[0] * (1 - u) + c[1] * u) * (1 - v) + (c[2] * (1 - u) + c[3] * u) * v
    return Image.fromarray(g.astype(np.uint8)).convert("RGBA").resize((w, h), Image.BICUBIC).filter(ImageFilter.GaussianBlur(24))

def window(w, h, title, tb=52):
    win = Image.new("RGBA", (w, h), (255, 255, 255, 255)); d = ImageDraw.Draw(win)
    d.rectangle([0, 0, w, tb], fill=(238, 238, 241, 255)); d.line([(0, tb), (w, tb)], fill=(0, 0, 0, 40))
    for i, c in enumerate(((255, 95, 87), (254, 188, 46), (40, 200, 64))):
        cx = 26 + i * 22; d.ellipse([cx - 7, tb // 2 - 7, cx + 7, tb // 2 + 7], fill=c)
    d.text((w // 2, tb // 2), title, font=font(15, "SemiBold"), fill=(60, 60, 66), anchor="mm")
    return win, d, tb

def paste_icon(win, ic, x, y):
    sh = Image.new("RGBA", win.size, (0, 0, 0, 0)); sh.paste(Image.new("RGBA", ic.size, (0, 0, 0, 255)), (x, y + max(1, ic.width // 60)), ic.split()[3])
    sh.putalpha(sh.split()[3].point(lambda v: int(v * 0.0)))   # document icons carry their own shadow
    win.alpha_composite(ic, (x, y))

def label(d, cx, y, text, selected=False, maxw=200, f=None):
    f = f or font(13, "Medium")
    while d.textlength(text, font=f) > maxw and len(text) > 8: text = text[:-5] + "…"
    tw = d.textlength(text, font=f)
    if selected:
        d.rounded_rectangle([cx - tw / 2 - 7, y - 3, cx + tw / 2 + 7, y + 20], 6, fill=(36, 106, 224))
        d.text((cx, y + 9), text, font=f, fill=(255, 255, 255), anchor="mm")
    else:
        d.text((cx, y + 9), text, font=f, fill=(34, 34, 38), anchor="mm")

def grid_window():
    w, h = 1340, 760; win, d, tb = window(w, h, "Proofs  –  Icon view, 128 px")
    cw, ch = 262, 262
    for i, n in enumerate(NAMES):
        col, row = i % 5, i // 5
        cx = 40 + col * cw + cw // 2; y = tb + 40 + row * (ch + 40)
        if i == 1:
            d.rounded_rectangle([cx - 76, y - 8, cx + 76, y + 136], 14, fill=(222, 222, 228))
        paste_icon(win, icon(128), cx - 64, y)
        label(d, cx, y + 140, n, selected=(i == 1), maxw=cw - 24)
    return win

def big_window():
    w, h = 720, 760; win, d, tb = window(w, h, "Proofs  –  Icon view, 512 px")
    paste_icon(win, icon(512), (w - 512) // 2, tb + 70)
    label(d, w // 2, tb + 70 + 512 + 12, "Brochure_A4_v3.pdf", selected=True, maxw=500, f=font(15, "Medium"))
    return win

def list_window(px, title, w, h, rowh, fsz):
    win, d, tb = window(w, h, title)
    y = tb + 6
    hf = font(12, "Medium")
    d.text((70, y + 12), "Name", font=hf, fill=(120, 120, 128), anchor="lm")
    d.text((w - 440, y + 12), "Date Modified", font=hf, fill=(120, 120, 128), anchor="lm")
    d.text((w - 250, y + 12), "Size", font=hf, fill=(120, 120, 128), anchor="lm")
    d.text((w - 140, y + 12), "Kind", font=hf, fill=(120, 120, 128), anchor="lm")
    y += 30; d.line([(0, y), (w, y)], fill=(0, 0, 0, 25))
    for i, n in enumerate(NAMES):
        ry = y + 4 + i * rowh
        if i == 1: d.rounded_rectangle([10, ry, w - 10, ry + rowh - 2], 8, fill=(36, 106, 224))
        elif i % 2: d.rounded_rectangle([10, ry, w - 10, ry + rowh - 2], 8, fill=(244, 244, 247))
        ic = icon(px)
        win.alpha_composite(ic, (28, ry + (rowh - 2 - px) // 2))
        ink = (255, 255, 255) if i == 1 else (30, 30, 34); sub = (235, 240, 255) if i == 1 else (110, 110, 118)
        f = font(fsz, "Regular")
        d.text((28 + px + 10, ry + rowh // 2 - 1), n, font=f, fill=ink, anchor="lm")
        d.text((w - 440, ry + rowh // 2 - 1), f"{(i * 3) % 27 + 1} Nov 2026 at {9 + i}:{(i * 7) % 60:02d}", font=f, fill=sub, anchor="lm")
        d.text((w - 250, ry + rowh // 2 - 1), f"{(i * 1.7) % 9 + 0.4:.1f} MB", font=f, fill=sub, anchor="lm")
        d.text((w - 140, ry + rowh // 2 - 1), "PDF document", font=f, fill=sub, anchor="lm")
    return win

def put_window(canvas, win, x, y, r=18):
    w, h = win.size
    sh = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    sh.putalpha(rm(canvas.size, [x, y + 12, x + w, y + h + 12], r).filter(ImageFilter.GaussianBlur(24)).point(lambda v: int(v * 0.5)))
    canvas.alpha_composite(sh)
    m = rm(win.size, [0, 0, w - 1, h - 1], r)
    clip = Image.new("RGBA", win.size, (0, 0, 0, 0)); clip.paste(win, (0, 0), m)
    ImageDraw.Draw(clip).rounded_rectangle([0, 0, w - 1, h - 1], r, outline=(255, 255, 255, 90), width=1)
    canvas.alpha_composite(clip, (x, y))

def main():
    W, H = 2160, 1500
    cv = backdrop(W, H)
    put_window(cv, big_window(), 40, 40)
    put_window(cv, grid_window(), 800, 40)
    put_window(cv, list_window(32, "Proofs  –  List view, 32 px icons", 1040, 590, 44, 14), 40, 850)
    put_window(cv, list_window(16, "Proofs  –  List view, 16 px icons", 1040, 590, 26, 13), 1100, 850)
    d = ImageDraw.Draw(cv)
    d.text((W // 2, H - 24), "Mock-up: Loupe is the default app for PDFs. Icons shown at true pixel size (512, 128, 32, 16).  “Show icon preview” off.",
           font=font(15, "Medium"), fill=(255, 255, 255, 235), anchor="mm")
    cv.convert("RGB").save(OUT, optimize=True); print("wrote", OUT, cv.size)
main()
