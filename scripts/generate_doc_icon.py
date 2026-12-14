#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Loupe PDF document icon: a macOS 26 style page (folded corner, PDF pill) with a CMYK halftone
rosette printed on the page. The rosette is the colour structure of the app-icon art
(icon-options/Loupe-1024.png), re-screened with a finer cell and no glass loupe, rim or highlight.
Same vivid ink colours; less zoomed in, so more of the flower is visible.

Writes Resources/LoupePDF.iconset/*.png (build LoupePDF.icns with iconutil) and
icon-options/LoupePDF-1024.png. 16/32 px use a simplified master (no pill, stronger outline,
slightly coarser rosette).

Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later.
"""
from __future__ import annotations
import math
from pathlib import Path
import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
APP_ICON = ROOT / "icon-options" / "Loupe-1024.png"
ICONSET = ROOT / "Resources" / "LoupePDF.iconset"
OPT = ROOT / "icon-options"
INTER = "/usr/share/fonts/truetype/sand-box/google/Inter/Inter-VariableFont_opsz,wght.ttf"
S = 1024
# Process inks sampled from the app-icon rosette (vivid, not restyled).
INK_C, INK_M, INK_Y, INK_K = (0, 185, 230), (230, 10, 125), (250, 215, 15), (22, 28, 50)

def font(size, weight="ExtraBold"):
    f = ImageFont.truetype(INTER, int(size))
    try: f.set_variation_by_name(weight)
    except Exception: pass
    return f

def rrect(size, box, r):
    m = Image.new("L", size, 0); ImageDraw.Draw(m).rounded_rectangle(box, r, fill=255); return m

def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1); return t * t * (3 - 2 * t)

def page_gradient(w, h, mix=0.55):
    """Pale frosted version of the app-icon wash: cyan top-left, lilac, peach, yellow bottom-right."""
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    u = (x / (w - 1))[..., None]; v = (y / (h - 1))[..., None]
    c = [np.array(t, np.float32) for t in ((176, 232, 250), (222, 206, 246), (238, 210, 244), (255, 232, 160))]
    col = (c[0] * (1 - u) + c[1] * u) * (1 - v) + (c[2] * (1 - u) + c[3] * u) * v
    col = col * mix + 255 * (1 - mix)
    return Image.fromarray(np.clip(col, 0, 255).astype(np.uint8)).convert("RGBA")

def _rgb_to_cmyk(rgb):
    r, g, b = rgb[:, :, 0] / 255, rgb[:, :, 1] / 255, rgb[:, :, 2] / 255
    k = np.clip(1 - np.maximum(np.maximum(r, g), b), 0, 1)
    d = np.clip(1 - k, 1e-5, 1)
    c = np.clip((1 - r - k) / d, 0, 1)
    m = np.clip((1 - g - k) / d, 0, 1)
    y = np.clip((1 - b - k) / d, 0, 1)
    return c, m, y, k

def rosette_coverages():
    """CMYK coverage fields from the inner rosette of the app icon, glass rim cropped away."""
    src = Image.open(APP_ICON).convert("RGBA")
    cx, cy, R = 510, 511, 218
    crop = src.crop((cx - R, cy - R, cx + R, cy + R))
    # Lift the baked-in glass highlight so it does not become a pale wedge in the field.
    lum = crop.convert("L").filter(ImageFilter.GaussianBlur(48))
    L = np.clip(np.array(lum).astype(np.float32) / 255.0, 0.42, 1.0)
    ca = np.array(crop).astype(np.float32)
    ca[:, :, :3] *= (0.78 / L)[..., None]
    ca = np.clip(ca, 0, 255)
    field = Image.fromarray(ca.astype(np.uint8)).filter(ImageFilter.GaussianBlur(6))
    rgb = np.array(field).astype(np.float32)[:, :, :3]
    yy, xx = np.ogrid[: 2 * R, : 2 * R]
    dist = np.hypot(xx - R, yy - R) / R
    fade = 1 - smoothstep(0.64, 1.02, dist)
    c, m, y, k = _rgb_to_cmyk(rgb)
    # Drop a little of the pale icon wash so the flower sits on the page, keep the dotted halo.
    floor = 0.05
    c = np.clip((c - floor) / (1 - floor), 0, 1) * fade
    m = np.clip((m - floor) / (1 - floor), 0, 1) * fade
    y = np.clip((y - floor) / (1 - floor), 0, 1) * fade
    k = np.clip(k * 1.35, 0, 0.55) * fade
    return (np.clip(c * 1.25, 0, 1), np.clip(m * 1.25, 0, 1),
            np.clip(y * 1.25, 0, 1), k)

def _screen(h, w, coverage, angle_deg, cell):
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    a = math.radians(angle_deg)
    u = x * math.cos(a) + y * math.sin(a)
    v = -x * math.sin(a) + y * math.cos(a)
    fu, fv = (u % cell) - cell / 2, (v % cell) - cell / 2
    rr = np.hypot(fu, fv)
    radius = np.sqrt(np.clip(coverage, 0, 1)) * cell * 0.62
    return 1 - smoothstep(radius - 0.7, radius + 0.7, rr)

def print_rosette(page: Image.Image, centre, diameter, cell, mask: Image.Image, gain=1.0):
    """Multiply CMYK rosette inks onto `page` (RGBA), clipped to `mask`. Units are page pixels."""
    cx, cy = (int(centre[0]), int(centre[1]))
    D = int(diameter)
    # Render at the destination pixel size (page is already 2x).
    covs = rosette_coverages()
    def placed(arr):
        im = Image.fromarray((np.clip(arr * gain, 0, 1) * 255).astype(np.uint8), "L")
        im = im.resize((D, D), Image.LANCZOS)
        canvas = Image.new("L", page.size, 0)
        canvas.paste(im, (cx - D // 2, cy - D // 2))
        if mask is not None:
            canvas = ImageChops.multiply(canvas, mask)
        return np.array(canvas).astype(np.float32) / 255.0
    cc, mm, yy, kk = (placed(a) for a in covs)
    rgb = np.array(page).astype(np.float32)
    for ink, ang, cov in ((INK_C, 15, cc), (INK_M, 75, mm), (INK_Y, 0, yy), (INK_K, 45, kk)):
        dots = _screen(page.height, page.width, cov, ang, cell)
        ink = np.array(ink, np.float32)
        rgb[:, :, :3] = rgb[:, :, :3] * (1 - dots[..., None] * (1 - ink / 255.0))
    out = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGBA")
    return out

def build(small: bool = False) -> Image.Image:
    """Master at 1024 px. `small` drops the label and uses a coarser, slightly larger rosette."""
    k = 2; W = S * k
    sc = lambda v: int(v * k)
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    px0, py0, px1, py1 = 168, 76, 856, 948
    r = 44; fold = 190
    def page_poly(inset=0):
        x0, y0, x1, y1 = px0 + inset, py0 + inset, px1 - inset, py1 - inset
        return [(x0, y0), (x1 - fold, y0), (x1, y0 + fold), (x1, y1), (x0, y1)]
    pm = Image.new("L", (W, W), 0)
    ImageDraw.Draw(pm).polygon([(sc(x), sc(y)) for x, y in page_poly()], fill=255)
    rr = rrect((W, W), [sc(px0), sc(py0), sc(px1), sc(py1)], sc(r))
    pm = ImageChops.multiply(pm, rr)
    # drop shadow
    sh = Image.new("RGBA", (W, W), (30, 24, 70, 0)); sh.putalpha(pm.point(lambda v: int(v * 0.42)))
    sh = ImageChops.offset(sh, 0, sc(18)).filter(ImageFilter.GaussianBlur(sc(26)))
    img = Image.alpha_composite(img, sh)
    body = page_gradient(W, W, 0.55 if not small else 0.95)
    pg = Image.new("RGBA", (W, W), (0, 0, 0, 0)); pg.paste(body, (0, 0), pm)
    img = Image.alpha_composite(img, pg)
    # glass highlight across the upper half and a bright rim (the page, not a loupe)
    hl = Image.new("RGBA", (W, W), (255, 255, 255, 0))
    hm = Image.new("L", (W, W), 0); ImageDraw.Draw(hm).ellipse([sc(px0 - 260), sc(py0 - 560), sc(px1 + 260), sc(py0 + 330)], fill=110)
    hl.putalpha(ImageChops.multiply(hm.filter(ImageFilter.GaussianBlur(sc(30))), pm)); img = Image.alpha_composite(img, hl)
    rim = Image.new("RGBA", (W, W), (0, 0, 0, 0)); rd = ImageDraw.Draw(rim)
    rd.line([(sc(x), sc(y)) for x, y in page_poly(3)] + [(sc(px0 + 3), sc(py0 + 3))], fill=(255, 255, 255, 215), width=sc(4), joint="curve")
    rimm = ImageChops.multiply(rim.split()[3], pm); rim.putalpha(rimm); img = Image.alpha_composite(img, rim)
    edge = Image.new("RGBA", (W, W), (0, 0, 0, 0)); ed = ImageDraw.Draw(edge)
    ed.line([(sc(x), sc(y)) for x, y in page_poly(0)] + [(sc(px0), sc(py0))], fill=(120, 110, 170, 70) if not small else (92, 84, 150, 235), width=sc(2) if not small else sc(14), joint="curve")
    edge.putalpha(ImageChops.multiply(edge.split()[3], pm.filter(ImageFilter.MaxFilter(3)))); img = Image.alpha_composite(img, edge)
    # folded corner
    x1 = px1; y0 = py0
    flap = [(x1 - fold, y0), (x1 - fold, y0 + fold), (x1, y0 + fold)]
    fm = Image.new("L", (W, W), 0); ImageDraw.Draw(fm).polygon([(sc(x), sc(y)) for x, y in flap], fill=255)
    fm = fm.filter(ImageFilter.GaussianBlur(sc(0.6)))
    fs = Image.new("RGBA", (W, W), (40, 30, 90, 0)); fs.putalpha(fm.point(lambda v: int(v * 0.30)))
    fs = ImageChops.offset(fs, -sc(8), sc(10)).filter(ImageFilter.GaussianBlur(sc(10)))
    fs.putalpha(ImageChops.multiply(fs.split()[3], pm)); img = Image.alpha_composite(img, fs)
    fl = Image.new("RGBA", (W, W), (0, 0, 0, 0)); fd = ImageDraw.Draw(fl)
    for i in range(fold):
        t = i / fold
        col = (int(250 - 26 * t), int(250 - 30 * t), 255, 255)
        fd.line([(sc(x1 - fold + i), sc(y0 + fold)), (sc(x1 - fold + i), sc(y0 + fold - (fold - i)))], fill=col, width=sc(1) + 1)
    flm = Image.new("L", (W, W), 0); ImageDraw.Draw(flm).polygon([(sc(x), sc(y)) for x, y in flap], fill=255)
    fl.putalpha(ImageChops.multiply(fl.split()[3], flm)); img = Image.alpha_composite(img, fl)
    fe = Image.new("RGBA", (W, W), (0, 0, 0, 0)); fed = ImageDraw.Draw(fe)
    fed.line([(sc(x1 - fold), sc(y0)), (sc(x1 - fold), sc(y0 + fold)), (sc(x1), sc(y0 + fold))], fill=(255, 255, 255, 230), width=sc(3))
    fed.line([(sc(x1 - fold), sc(y0)), (sc(x1), sc(y0 + fold))], fill=(130, 120, 190, 90), width=sc(2))
    img = Image.alpha_composite(img, fe)
    # Keep the rosette off the folded flap.
    print_mask = ImageChops.subtract(pm, fm)
    if small:
        img = print_rosette(img, (sc(512), sc(520)), sc(680), cell=11.0 * k, mask=print_mask, gain=1.15)
    else:
        img = print_rosette(img, (sc(512), sc(455)), sc(600), cell=6.5 * k, mask=print_mask, gain=1.0)
    # PDF label
    if not small:
        bx0, bx1, by0, by1 = 250, 774, 800, 912
        bm = rrect((W, W), [sc(bx0), sc(by0), sc(bx1), sc(by1)], sc(56))
        bg = Image.new("RGBA", (W, W), (255, 255, 255, 0)); bg.putalpha(bm.point(lambda v: int(v * 0.62)))
        img = Image.alpha_composite(img, bg)
        be = Image.new("RGBA", (W, W), (0, 0, 0, 0))
        ImageDraw.Draw(be).rounded_rectangle([sc(bx0), sc(by0), sc(bx1), sc(by1)], sc(56), outline=(255, 255, 255, 230), width=sc(3))
        img = Image.alpha_composite(img, be)
        d = ImageDraw.Draw(img)
        d.text((sc(512), sc(858)), "PDF", font=font(sc(104), "ExtraBold"), fill=(54, 50, 88, 255), anchor="mm")
    return img.resize((S, S), Image.LANCZOS)

def downscale(master: Image.Image, px: int, small_master: Image.Image) -> Image.Image:
    src = small_master if px <= 32 else master
    out = src.resize((px, px), Image.LANCZOS)
    if px <= 32:
        out = out.filter(ImageFilter.UnsharpMask(radius=0.6, percent=55, threshold=1))
    return out

def main():
    master = build(False); small = build(True)
    master.save(OPT / "LoupePDF-1024.png"); small.save(OPT / "LoupePDF-small-master.png")
    ICONSET.mkdir(parents=True, exist_ok=True)
    for base in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = base * scale
            name = f"icon_{base}x{base}{'@2x' if scale == 2 else ''}.png"
            downscale(master, px, small).save(ICONSET / name)
    print("wrote", ICONSET, sorted(p.name for p in ICONSET.iterdir()))

if __name__ == "__main__":
    main()
