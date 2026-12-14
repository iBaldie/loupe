#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Loupe dmg window backgrounds (4 options), Finder mock-ups and a comparison sheet.

  python3 dmg/make_backgrounds.py            # writes dmg/backgrounds, dmg/mockups, dmg/dmg-options-sheet.png

Backgrounds are WIN_W x WIN_H (@1x) and 2x (@2x), from dmg/layout.conf. Mock-ups show the window as
Finder draws it: window chrome, the background, the Loupe icon on the left and an Applications alias on the
right. The Applications icon in the mock-ups is a stand-in; Finder shows the real system icon.

Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later.
"""
from __future__ import annotations
import math
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageChops

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
ICON = ROOT / "icon-options" / "Loupe-1024.png"
BG_DIR = HERE / "backgrounds"
MOCK_DIR = HERE / "mockups"
SS = 4  # supersampling for drawing; masters are rendered at 2x

def conf():
    c = {}
    for line in (HERE / "layout.conf").read_text().splitlines():
        line = line.split("#")[0].strip()
        if "=" in line:
            k, v = line.split("=", 1)
            c[k.strip()] = v.strip()
    return {k: (int(v) if v.lstrip("-").isdigit() else v) for k, v in c.items()}
C = conf()
W, H = C["WIN_W"], C["WIN_H"]
APP = (C["APP_X"], C["APP_Y"]); APPS = (C["APPS_X"], C["APPS_Y"])
ICON_SIZE = C["ICON_SIZE"]

INTER = "/usr/share/fonts/truetype/sand-box/google/Inter/Inter-VariableFont_opsz,wght.ttf"
MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
def font(size, weight="Medium", path=INTER):
    f = ImageFont.truetype(path, int(round(size)))
    if path == INTER:
        try: f.set_variation_by_name(weight)
        except Exception: pass
    return f

# ---------------------------------------------------------------- helpers
def lerp(a, b, t): return a + (b - a) * t

def corner_gradient(w, h, tl, tr, bl, br):
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    u = (x / (w - 1))[..., None]; v = (y / (h - 1))[..., None]
    tl, tr, bl, br = (np.array(c, np.float32) for c in (tl, tr, bl, br))
    top = tl * (1 - u) + tr * u; bot = bl * (1 - u) + br * u
    return top * (1 - v) + bot * v

def to_img(arr): return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8)).convert("RGBA")

def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1); return t * t * (3 - 2 * t)

def rrect_mask(size, box, r, blur=0):
    m = Image.new("L", size, 0); ImageDraw.Draw(m).rounded_rectangle(box, r, fill=255)
    return m.filter(ImageFilter.GaussianBlur(blur)) if blur else m

def bezier(p0, p1, p2, n=200):
    t = np.linspace(0, 1, n)[:, None]
    p0, p1, p2 = (np.array(p, np.float32) for p in (p0, p1, p2))
    return (1 - t) ** 2 * p0 + 2 * (1 - t) * t * p1 + t ** 2 * p2

def stroke(draw, pts, width, fill):
    pts = [tuple(p) for p in pts]
    draw.line(pts, fill=fill, width=int(width), joint="curve")
    r = width / 2
    for p in (pts[0], pts[-1]):
        draw.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=fill)

def arrowhead(draw, tip, direction, size, fill, spread=0.55):
    d = np.array(direction, np.float32); d /= (np.linalg.norm(d) + 1e-9)
    n = np.array([-d[1], d[0]])
    base = np.array(tip) - d * size
    draw.polygon([tuple(tip), tuple(base + n * size * spread), tuple(base - n * size * spread)], fill=fill)

def chevron(draw, tip, direction, size, width, fill, rounded=False):
    d = np.array(direction, np.float32); d /= (np.linalg.norm(d) + 1e-9)
    n = np.array([-d[1], d[0]])
    a = np.array(tip) - d * size + n * size * 0.8
    b = np.array(tip) - d * size - n * size * 0.8
    stroke(draw, [tuple(a), tuple(tip), tuple(b)], width, fill)
    if rounded:
        # stroke() already rounds the two caps; add a cap at the tip so the join is round too.
        r = width / 2
        for p in (a, tip, b):
            draw.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=fill)

def shadowed(base, layer, offset=(0, 4), blur=6, color=(30, 20, 60), opacity=0.35):
    a = layer.split()[3]
    sh = Image.new("RGBA", base.size, color + (0,))
    sh.putalpha(a.point(lambda v: int(v * opacity)))
    sh = ImageChops.offset(sh, *offset).filter(ImageFilter.GaussianBlur(blur))
    base = Image.alpha_composite(base, sh)
    return Image.alpha_composite(base, layer)

def centered_text(draw, xy, text, f, fill, anchor="mm"):
    draw.text(xy, text, font=f, fill=fill, anchor=anchor)

def grain(img, amount=3.0, seed=7):
    rng = np.random.default_rng(seed)
    a = np.array(img.convert("RGB"), np.float32)
    a += rng.normal(0, amount, a.shape[:2])[..., None]
    out = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8)).convert("RGBA")
    out.putalpha(img.split()[3]); return out

# ---------------------------------------------------------------- the 4 backgrounds
# All drawn at 2x*SS then reduced, in "1x design units" through s().
def canvas_scale(): return 2 * SS

def new_canvas():
    k = canvas_scale(); return k, (W * k, H * k)

def design_frosted():
    k, size = new_canvas(); s = lambda v: v * k
    base = corner_gradient(size[0] // 2, size[1] // 2,
                           (136, 222, 246), (206, 190, 238), (232, 192, 236), (255, 220, 116))
    img = to_img(base).resize(size, Image.BICUBIC)
    # soft colour blobs, like the icon's CMY wash
    blobs = Image.new("RGBA", size, (0, 0, 0, 0)); bd = ImageDraw.Draw(blobs)
    for (cx, cy, r, col) in [(80, 40, 170, (90, 215, 245, 150)), (590, 60, 150, (222, 170, 240, 130)),
                             (560, 380, 190, (255, 214, 90, 170)), (90, 380, 150, (240, 170, 225, 120))]:
        bd.ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], fill=col)
    img = Image.alpha_composite(img, blobs.filter(ImageFilter.GaussianBlur(s(60))))
    # frosted glass panel: blurred backdrop + white veil + bright rim
    box = [s(26), s(26), s(W - 26), s(H - 26)]
    mask = rrect_mask(size, box, s(30))
    frosted = img.filter(ImageFilter.GaussianBlur(s(10)))
    veil = Image.new("RGBA", size, (255, 255, 255, 70))
    panel = Image.composite(Image.alpha_composite(frosted, veil), img, mask)
    rim = Image.new("RGBA", size, (0, 0, 0, 0)); ImageDraw.Draw(rim).rounded_rectangle(box, s(30), outline=(255, 255, 255, 190), width=int(s(1.6)))
    inner = Image.new("RGBA", size, (0, 0, 0, 0)); ImageDraw.Draw(inner).rounded_rectangle([box[0]+s(3), box[1]+s(3), box[2]-s(3), box[3]-s(3)], s(27), outline=(255, 255, 255, 60), width=int(s(1)))
    img = Image.alpha_composite(Image.alpha_composite(panel, inner), rim)
    # glass wells where the icons sit
    for (cx, cy) in (APP, APPS):
        r = ICON_SIZE / 2 + 20
        wm = rrect_mask(size, [s(cx - r), s(cy - r - 6), s(cx + r), s(cy + r - 6)], s(34))
        wl = Image.new("RGBA", size, (255, 255, 255, 0)); wl.putalpha(wm.point(lambda v: int(v * 0.26)))
        edge = Image.new("RGBA", size, (0, 0, 0, 0)); ImageDraw.Draw(edge).rounded_rectangle([s(cx - r), s(cy - r - 6), s(cx + r), s(cy + r - 6)], s(34), outline=(255, 255, 255, 120), width=int(s(1.2)))
        img = Image.alpha_composite(Image.alpha_composite(img, wl), edge)
    # curved arrow
    layer = Image.new("RGBA", size, (0, 0, 0, 0)); d = ImageDraw.Draw(layer)
    p0, p1, p2 = (268, 168), (330, 100), (392, 168)
    pts = bezier([s(x) for x in p0], [s(x) for x in p1], [s(x) for x in p2])
    stroke(d, pts[:-6], s(6.5), (255, 255, 255, 235))
    tang = pts[-1] - pts[-8]
    arrowhead(d, tuple(pts[-1] + tang / np.linalg.norm(tang) * s(3)), tang, s(20), (255, 255, 255, 240), 0.62)
    img = shadowed(img, layer, (0, int(s(3))), s(5), (70, 40, 120), 0.35)
    d = ImageDraw.Draw(img)
    centered_text(d, (s(W / 2), s(H - 52)), "Drag Loupe to Applications", font(s(14.5), "Medium"), (60, 52, 100, 150))
    return grain(img.resize((W * 2, H * 2), Image.LANCZOS), 2.2)

def halftone_layer(w, h, field, angle_deg, cell, color, strength):
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    a = math.radians(angle_deg)
    u = x * math.cos(a) + y * math.sin(a); v = -x * math.sin(a) + y * math.cos(a)
    fu = (u % cell) - cell / 2; fv = (v % cell) - cell / 2
    rr = np.hypot(fu, fv)
    radius = np.sqrt(np.clip(field, 0, 1)) * cell * 0.62
    dot = 1 - smoothstep(radius - 0.7, radius + 0.7, rr)
    out = np.zeros((h, w, 4), np.float32)
    out[..., :3] = np.array(color, np.float32); out[..., 3] = dot * strength * 255
    return Image.fromarray(out.astype(np.uint8), "RGBA")

def design_dark():
    k, size = new_canvas(); s = lambda v: v * k
    w2, h2 = W * 2, H * 2
    y, x = np.mgrid[0:h2, 0:w2].astype(np.float32)
    nx, ny = x / w2, y / h2
    base = np.zeros((h2, w2, 3), np.float32)
    base[...] = corner_gradient(w2, h2, (12, 14, 30), (22, 14, 44), (10, 20, 38), (30, 14, 40))
    glow = np.exp(-(((nx - .5) / .38) ** 2 + ((ny - .47) / .55) ** 2))[..., None]
    base += glow * np.array([22, 12, 34], np.float32)
    img = to_img(base)
    # halftone rosette field: dots grow toward the edges and corners, and vanish behind the icons
    dist = np.hypot((nx - .5) * 1.3, (ny - .5) * 1.0)
    field = smoothstep(.34, .85, dist) * 0.22
    cell = 9.0 * 2
    for ang, col, st in ((15, (0, 200, 255), .55), (75, (255, 45, 160), .55), (0, (255, 222, 50), .40), (45, (170, 170, 200), .16)):
        img = Image.alpha_composite(img, halftone_layer(w2, h2, field, ang, cell, col, st))
    img = img.resize(size, Image.BICUBIC)
    # soft centre vignette so the icons stay calm
    vig = Image.new("RGBA", size, (8, 8, 18, 0))
    m = Image.new("L", size, 0); ImageDraw.Draw(m).ellipse([s(70), s(40), s(W - 70), s(H - 30)], fill=150)
    vig.putalpha(m.filter(ImageFilter.GaussianBlur(s(60))))
    img = Image.alpha_composite(img, vig)
    # glowing arrow: CMY gradient stroke with bloom
    layer = Image.new("RGBA", size, (0, 0, 0, 0)); d = ImageDraw.Draw(layer)
    p0, p1, p2 = (262, 190), (330, 150), (396, 190)
    pts = bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], 300)
    n = len(pts)
    for i in range(n - 14):
        t = i / (n - 1)
        col = (int(lerp(40, 255, t)), int(lerp(210, 70, t)), int(lerp(255, 190, t)), 255) if t < .5 else \
              (int(lerp(150, 255, (t - .5) * 2)), int(lerp(100, 220, (t - .5) * 2)), int(lerp(255, 80, (t - .5) * 2)), 255)
        col = (int(lerp(0, 255, t)), int(lerp(215, 60, t)), int(lerp(255, 175, t)), 255)
        a, b = tuple(pts[i]), tuple(pts[i + 1])
        d.line([a, b], fill=col, width=int(s(5.5)))
    tang = pts[-1] - pts[-10]
    arrowhead(d, tuple(pts[-1] + tang / np.linalg.norm(tang) * s(3)), tang, s(19), (255, 80, 170, 255), 0.62)
    glow1 = layer.filter(ImageFilter.GaussianBlur(s(9))); glow2 = layer.filter(ImageFilter.GaussianBlur(s(3.2)))
    for g, op in ((glow1, 1.0), (glow1, 0.7), (glow2, 0.8)):
        gg = g.copy(); gg.putalpha(g.split()[3].point(lambda v, op=op: min(255, int(v * op))))
        img = Image.alpha_composite(img, gg)
    img = Image.alpha_composite(img, layer)
    d = ImageDraw.Draw(img)
    centered_text(d, (s(W / 2), s(H - 46)), "Drag Loupe to Applications", font(s(14.5), "Medium"), (214, 218, 240, 205))
    return img.resize((W * 2, H * 2), Image.LANCZOS)

def design_minimal():
    k, size = new_canvas(); s = lambda v: v * k
    img = to_img(corner_gradient(W, H, (250, 250, 252), (245, 245, 249), (240, 240, 245), (236, 236, 243))).resize(size, Image.BICUBIC)
    d = ImageDraw.Draw(img)
    # hairline frame
    d.rounded_rectangle([s(18), s(18), s(W - 18), s(H - 18)], s(22), outline=(222, 222, 232, 255), width=int(s(1)))
    # dotted arrow with growing dots
    p0, p1, p2 = (262, 178), (330, 146), (394, 178)
    pts = bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], 400)
    seg = np.r_[0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
    gap = s(13); count = int(seg[-1] // gap)
    for i in range(count - 1):
        idx = int(np.searchsorted(seg, i * gap)); idx = min(idx, len(pts) - 1)
        t = i / max(1, count - 1)
        r = s(lerp(1.9, 3.6, t))
        col = (int(lerp(168, 112, t)), int(lerp(170, 112, t)), int(lerp(186, 150, t)), 255)
        c = pts[idx]; d.ellipse([c[0] - r, c[1] - r, c[0] + r, c[1] + r], fill=col)
    tang = pts[-1] - pts[-12]
    chevron(d, tuple(pts[-1] + tang / np.linalg.norm(tang) * s(5)), tang, s(10), int(s(3.6)), (104, 104, 146, 255))
    centered_text(d, (s(W / 2), s(H - 62)), "Drag Loupe to Applications", font(s(17), "Medium"), (70, 70, 88, 255))
    centered_text(d, (s(W / 2), s(H - 40)), "then eject this disk image", font(s(12), "Regular"), (150, 150, 165, 255))
    return img.resize((W * 2, H * 2), Image.LANCZOS)

def design_print():
    k, size = new_canvas(); s = lambda v: v * k
    img = Image.new("RGBA", size, (252, 251, 247, 255)); d = ImageDraw.Draw(img)
    ink = (28, 28, 30, 255); thin = int(s(0.8))
    # trim area (dashed cyan like a TrimBox) and bleed
    tx0, ty0, tx1, ty1 = 40, 40, W - 40, H - 40
    for (x0, y0, x1, y1) in [(tx0, ty0, tx1, ty0), (tx1, ty0, tx1, ty1), (tx1, ty1, tx0, ty1), (tx0, ty1, tx0, ty0)]:
        L = math.hypot(x1 - x0, y1 - y0); n = int(L // 7)
        for i in range(0, n, 2):
            a = i / n; b = min(1, (i + 1) / n)
            d.line([(s(lerp(x0, x1, a)), s(lerp(y0, y1, a))), (s(lerp(x0, x1, b)), s(lerp(y0, y1, b)))], fill=(0, 160, 215, 255), width=thin)
    # crop marks (offset from the trim corners)
    off, ln = 6, 16
    for (cx, cy, sx, sy) in [(tx0, ty0, -1, -1), (tx1, ty0, 1, -1), (tx0, ty1, -1, 1), (tx1, ty1, 1, 1)]:
        d.line([(s(cx + sx * off), s(cy)), (s(cx + sx * (off + ln)), s(cy))], fill=ink, width=thin)
        d.line([(s(cx), s(cy + sy * off)), (s(cx), s(cy + sy * (off + ln)))], fill=ink, width=thin)
    # registration marks at the edge midpoints
    def reg(cx, cy, r=7.5):
        d.ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], outline=ink, width=thin)
        d.ellipse([s(cx - r * .45), s(cy - r * .45), s(cx + r * .45), s(cy + r * .45)], outline=ink, width=thin)
        d.line([(s(cx - r * 1.6), s(cy)), (s(cx + r * 1.6), s(cy))], fill=ink, width=thin)
        d.line([(s(cx), s(cy - r * 1.6)), (s(cx), s(cy + r * 1.6))], fill=ink, width=thin)
    for p in [(W / 2, 20), (W / 2, H - 20), (20, H / 2), (W - 20, H / 2)]: reg(*p)
    # colour bar along the bottom: C M Y K, overprints, K tint ramp
    bx, by, bh, bw = 118, H - 49, 14, 16
    patches = [(0, 174, 239), (236, 0, 140), (255, 242, 0), (35, 31, 32), (237, 28, 36), (0, 166, 81), (46, 49, 146)]
    x = bx
    for col in patches:
        d.rectangle([s(x), s(by), s(x + bw), s(by + bh)], fill=col + (255,)); x += bw
    x += 8
    for i in range(10):
        v = int(255 - (i + 1) / 10 * 255 * 0.86)
        d.rectangle([s(x), s(by), s(x + bw * .75), s(by + bh)], fill=(v, v, v, 255)); x += bw * .75
    x += 8
    for i in range(6):
        t = (i + 1) / 6
        d.rectangle([s(x), s(by), s(x + bw), s(by + bh)], fill=(int(lerp(255, 0, t)), int(lerp(255, 174, t)), int(lerp(255, 239, t)), 255)); x += bw
    # dimension-line arrow with CMY rosette dots
    ax0, ax1, ay = 262, 398, 185
    d.line([(s(ax0), s(ay)), (s(ax1 - 12), s(ay))], fill=ink, width=int(s(2.4)))
    arrowhead(d, (s(ax1), s(ay)), (1, 0), s(17), ink, 0.5)
    for xx in (ax0, ax0 + 0.0):
        d.line([(s(xx), s(ay - 8)), (s(xx), s(ay + 8))], fill=ink, width=int(s(1.6)))
    for (dx, dy, col) in ((-8, -2, (0, 174, 239, 190)), (8, -2, (236, 0, 140, 190)), (0, -13, (255, 242, 0, 200))):
        cx, cy, r = 330 + dx, 160 + dy + 6, 11
        lay = Image.new("RGBA", size, (0, 0, 0, 0)); ImageDraw.Draw(lay).ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], fill=col)
        img = ImageChops.multiply(img, Image.alpha_composite(Image.new("RGBA", size, (255, 255, 255, 255)), lay)); d = ImageDraw.Draw(img)
    centered_text(d, (s(W / 2), s(ay + 22)), "DRAG LOUPE TO APPLICATIONS", font(s(10.5), path=MONO), ink)
    centered_text(d, (s(W / 2), s(H - 66)), "LOUPE 1.0.0  ·  C15 M75 Y0 K45  ·  100% @ 660 × 400", font(s(8.5), path=MONO), (110, 110, 112, 255))
    return img.resize((W * 2, H * 2), Image.LANCZOS)

DESIGNS = [
    ("1", "frosted-pastel", "Frosted pastel", "Soft CMY wash, frosted glass panel, curved arrow", design_frosted, False),
    ("2", "dark-halftone", "Dark halftone", "Dark mode, CMYK rosette pattern, glowing arrow", design_dark, True),
    ("3", "clean-minimal", "Clean minimal", "Light, dotted arrow and a plain caption", design_minimal, False),
    ("4", "print-marks", "Print marks", "Crop and registration marks, colour bar", design_print, False),
]

# ---------------------------------------------------------------- Finder mock-up
_icon_cache = {}
def loupe_icon(px):
    if "i" not in _icon_cache: _icon_cache["i"] = Image.open(ICON).convert("RGBA")
    return _icon_cache["i"].resize((px, px), Image.LANCZOS)

def applications_icon(px):
    """Stand-in for the system Applications folder icon (Finder draws the real one)."""
    S = 1024; im = Image.new("RGBA", (S, S), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
    d.rounded_rectangle([60, 250, 964, 880], 70, fill=(52, 140, 232, 255))
    d.rounded_rectangle([60, 180, 470, 330], 60, fill=(80, 170, 245, 255))
    grad = Image.new("RGBA", (S, S)); g = ImageDraw.Draw(grad)
    for y in range(280, 900):
        t = (y - 280) / 620; g.line([(0, y), (S, y)], fill=(int(lerp(120, 36, t)), int(lerp(200, 120, t)), 255, 255))
    m = Image.new("L", (S, S), 0); ImageDraw.Draw(m).rounded_rectangle([60, 280, 964, 880], 70, fill=255)
    im.paste(grad, (0, 0), m)
    d = ImageDraw.Draw(im); w = 56; col = (255, 255, 255, 235)
    d.line([(400, 780), (512, 450)], fill=col, width=w); d.line([(624, 780), (512, 450)], fill=col, width=w)
    d.line([(560, 460), (700, 700)], fill=col, width=w); d.line([(352, 650), (672, 650)], fill=col, width=w)
    # alias arrow badge
    bd = Image.new("RGBA", (S, S), (0, 0, 0, 0)); b = ImageDraw.Draw(bd)
    b.ellipse([70, 700, 330, 960], fill=(255, 255, 255, 255)); b.ellipse([90, 720, 310, 940], fill=(235, 235, 240, 255))
    b.line([(150, 880), (230, 780)], fill=(60, 60, 70, 255), width=26); b.polygon([(240, 770), (170, 790), (230, 840)], fill=(60, 60, 70, 255))
    im = Image.alpha_composite(im, bd)
    return im.resize((px, px), Image.LANCZOS)

def desktop_backdrop(size, dark):
    w, h = size
    if dark: g = corner_gradient(w // 4, h // 4, (40, 44, 90), (92, 62, 130), (28, 52, 96), (120, 70, 110))
    else: g = corner_gradient(w // 4, h // 4, (88, 150, 214), (150, 120, 205), (60, 120, 190), (220, 140, 170))
    return to_img(g).resize(size, Image.BICUBIC).filter(ImageFilter.GaussianBlur(20))

def mock(bg_2x: Image.Image, dark: bool, title="Loupe", labels=True):
    """Returns a 2x mock-up (RGBA): desktop, Finder window with chrome, background, icons and labels."""
    PADX, PADY = 100, 80                      # desktop margin around the window (1x)
    TB = C["TITLEBAR"]
    PB = int(C.get("PATHBAR") or 0)
    CW, CH = W + 2 * PADX, H + TB + PB + 2 * PADY
    k = 2
    desk = desktop_backdrop((CW * k, CH * k), dark)
    wx, wy = PADX * k, PADY * k
    ww, wh = W * k, (H + TB + PB) * k
    radius = 20 * k
    # shadow
    sh = Image.new("RGBA", desk.size, (0, 0, 0, 0))
    sm = rrect_mask(desk.size, [wx, wy + 14 * k, wx + ww, wy + wh + 14 * k], radius, blur=26 * k)
    sh.putalpha(sm.point(lambda v: int(v * 0.55))); desk = Image.alpha_composite(desk, sh)
    # window body
    win = Image.new("RGBA", (ww, wh), (0, 0, 0, 0))
    chrome = (46, 46, 50, 255) if dark else (240, 240, 243, 255)
    path_ch = (71, 75, 78, 255) if dark else (232, 232, 236, 255)
    ImageDraw.Draw(win).rectangle([0, 0, ww, (TB + PB) * k], fill=chrome)
    if PB:
        ImageDraw.Draw(win).rectangle([0, TB * k, ww, (TB + PB) * k], fill=path_ch)
        # search / path field, as in macOS 26
        fld = ImageDraw.Draw(win)
        fx0, fy0 = 80 * k, (TB + 8) * k
        fx1, fy1 = ww - 80 * k, (TB + PB - 8) * k
        fld.rounded_rectangle([fx0, fy0, fx1, fy1], 8 * k, fill=(255, 255, 255, 255) if dark else (255, 255, 255, 255))
        if dark:
            # dark-mode field is a slightly lighter grey, not white
            fld.rounded_rectangle([fx0, fy0, fx1, fy1], 8 * k, fill=(250, 250, 252, 255))
        fld.text(((fx0 + fx1) / 2, (fy0 + fy1) / 2), "Loupe", font=font(13 * k, "Medium"),
                 fill=(60, 60, 66, 255), anchor="mm")
    win.paste(bg_2x.convert("RGBA").resize((W * k, H * k), Image.LANCZOS), (0, (TB + PB) * k))
    # icons + labels
    isz = ICON_SIZE * k
    def put(icon, c):
        x = int((c[0]) * k - isz / 2); y = int((c[1] + TB + PB) * k - isz / 2)
        lay = Image.new("RGBA", win.size, (0, 0, 0, 0)); lay.paste(icon, (x, y), icon)
        return shadowed(Image.alpha_composite(Image.new("RGBA", win.size, (0, 0, 0, 0)), Image.new("RGBA", win.size, (0, 0, 0, 0))), lay, (0, 3 * k), 5 * k, (0, 0, 0), 0.25)
    # compose icons over the window image
    base = win
    for icon, c in ((loupe_icon(isz), APP), (applications_icon(isz), APPS)):
        base = Image.alpha_composite(base, put(icon, c))
    d = ImageDraw.Draw(base)
    if labels:
        # Site-dark bakes its own labels into the background and hides Finder's.
        lf = font(C["TEXT_SIZE"] * k, "Medium")
        txt = (255, 255, 255, 255) if dark else (24, 24, 26, 255)
        for label, c in (("Loupe", APP), ("Applications", APPS)):
            y = (c[1] + TB + PB + ICON_SIZE / 2 + 16) * k
            if dark: d.text((c[0] * k + 1, y + 1), label, font=lf, fill=(0, 0, 0, 160), anchor="mm")
            d.text((c[0] * k, y), label, font=lf, fill=txt, anchor="mm")
    # title bar: traffic lights + title
    ty = TB * k / 2
    for i, col in enumerate(((255, 95, 87), (254, 188, 46), (40, 200, 64))):
        cx = (20 + i * 20) * k; r = 6 * k
        d.ellipse([cx - r, ty - r, cx + r, ty + r], fill=col + (255,))
    d.text((ww / 2, ty), title, font=font(13 * k, "SemiBold"), fill=(235, 235, 240, 255) if dark else (60, 60, 66, 255), anchor="mm")
    d.line([(0, TB * k), (ww, TB * k)], fill=(0, 0, 0, 40 if not dark else 120), width=1)
    # rounded window mask
    wm = rrect_mask(base.size, [0, 0, ww - 1, wh - 1], radius)
    clipped = Image.new("RGBA", base.size, (0, 0, 0, 0)); clipped.paste(base, (0, 0), wm)
    # 1px hairline edge
    edge = Image.new("RGBA", base.size, (0, 0, 0, 0))
    ImageDraw.Draw(edge).rounded_rectangle([0, 0, ww - 1, wh - 1], radius, outline=(255, 255, 255, 70 if dark else 90), width=k)
    clipped = Image.alpha_composite(clipped, edge)
    desk.alpha_composite(clipped, (wx, wy))
    return desk

# ---------------------------------------------------------------- main
def main():
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    mocks = []
    for num, slug, name, blurb, fn, dark in DESIGNS:
        bg2 = fn().convert("RGBA")
        bg1 = bg2.resize((W, H), Image.LANCZOS)
        p1 = BG_DIR / f"bg-{num}-{slug}.png"; p2 = BG_DIR / f"bg-{num}-{slug}@2x.png"
        bg1.convert("RGB").save(p1, dpi=(72, 72)); bg2.convert("RGB").save(p2, dpi=(144, 144))
        m = mock(bg2, dark)
        mp = MOCK_DIR / f"mock-{num}-{slug}.png"; m.convert("RGB").save(mp)
        mocks.append((num, name, blurb, m, dark))
        print("wrote", p1.name, p2.name, mp.name, bg1.size, bg2.size, m.size)
    # comparison sheet (1x layout, 2 x 2)
    mw, mh = mocks[0][3].size[0] // 2, mocks[0][3].size[1] // 2
    gap, head, cap = 36, 96, 62
    SW, SH = 2 * mw + 3 * gap, head + 2 * (mh + cap) + 3 * gap - gap
    sheet = Image.new("RGB", (SW, SH), (236, 236, 240)); d = ImageDraw.Draw(sheet)
    d.text((gap, 34), "Loupe disk image: window designs", font=font(30, "SemiBold"), fill=(28, 28, 32))
    d.text((gap, 70), f"Window {W} × {H} pt, icons {ICON_SIZE} pt. Backgrounds supplied @1x and @2x. Applications icon is a stand-in for the system icon.", font=font(14, "Regular"), fill=(110, 110, 120))
    for i, (num, name, blurb, m, dark) in enumerate(mocks):
        cx = gap + (i % 2) * (mw + gap); cy = head + gap + (i // 2) * (mh + cap + gap) - gap
        sheet.paste(m.convert("RGB").resize((mw, mh), Image.LANCZOS), (cx, cy))
        d.ellipse([cx, cy + mh + 12, cx + 30, cy + mh + 42], fill=(28, 28, 32))
        d.text((cx + 15, cy + mh + 27), num, font=font(16, "SemiBold"), fill=(255, 255, 255), anchor="mm")
        d.text((cx + 42, cy + mh + 18), name, font=font(19, "SemiBold"), fill=(28, 28, 32), anchor="lm")
        d.text((cx + 42, cy + mh + 42), blurb, font=font(13.5, "Regular"), fill=(105, 105, 115), anchor="lm")
    out = HERE / "dmg-options-sheet.png"; sheet.save(out)
    print("wrote", out, sheet.size)


# ---------------------------------------------------------------- light halftone variants of design 2
# Same CMYK rosette field as design_dark, on a light paper wash. No glowing arrow.
# (a) caption only  (b) thin CMYK dotted chevron  (c) soft halftone-dot trail

def _light_paper(size, k, s):
    base = corner_gradient(size[0] // 2, size[1] // 2,
                           (234, 244, 252), (244, 236, 250),
                           (250, 240, 246), (252, 248, 226))
    img = to_img(base).resize(size, Image.BICUBIC)
    blobs = Image.new("RGBA", size, (0, 0, 0, 0)); bd = ImageDraw.Draw(blobs)
    for (cx, cy, r, col) in [(40, 20, 200, (120, 210, 240, 50)), (620, 20, 180, (220, 170, 240, 40)),
                             (620, 390, 200, (255, 220, 120, 55)), (40, 390, 170, (240, 180, 220, 40))]:
        bd.ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], fill=col)
    img = Image.alpha_composite(img, blobs.filter(ImageFilter.GaussianBlur(s(70))))
    return img

def _rosette_layer(k, s, size):
    """The exact edge CMYK rosette used by style 2d.

    Dots grow toward the edges and corners and stay calm behind the icons.
    No paper and no centre wash — those belong to the light or dark ground.
    """
    w2, h2 = size
    y, x = np.mgrid[0:h2, 0:w2].astype(np.float32)
    nx, ny = x / w2, y / h2
    dist = np.hypot((nx - .5) * 1.3, (ny - .5) * 1.0)
    field = smoothstep(.30, .88, dist) * 0.26
    # extra calm wells around the two icons
    for (cx, cy) in (APP, APPS):
        dlt = np.hypot((x / k - cx) / (ICON_SIZE * 0.95), (y / k - cy) / (ICON_SIZE * 0.95))
        field = field * (0.15 + 0.85 * smoothstep(0.55, 1.15, dlt))
    cell = 9.0 * k
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    for ang, col, st in ((15, (0, 175, 220), .50), (75, (230, 30, 140), .50),
                         (0, (230, 200, 20), .38), (45, (70, 70, 110), .14)):
        layer = Image.alpha_composite(layer, halftone_layer(w2, h2, field, ang, cell, col, st))
    return layer

def _light_halftone_field(img, k, s, size):
    """CMYK rosette field like design 2: dots grow toward the edges, stay calm behind the icons."""
    img = Image.alpha_composite(img, _rosette_layer(k, s, size))
    # soft white centre so icons and the caption sit on quieter paper
    vig = Image.new("RGBA", size, (255, 255, 255, 0))
    m = Image.new("L", size, 0); ImageDraw.Draw(m).ellipse([s(80), s(50), s(W - 80), s(H - 36)], fill=70)
    vig.putalpha(m.filter(ImageFilter.GaussianBlur(s(54))))
    return Image.alpha_composite(img, vig)

def _caption(img, s, text="Drag to Applications", fill=(58, 54, 86, 230), typeface=None):
    """Sit the caption ~46 pt below the icon labels, well above the bottom edge."""
    label_center = C["APP_Y"] + C["ICON_SIZE"] / 2 + 16
    label_bottom = label_center + C["TEXT_SIZE"] / 2
    y = label_bottom + 46  # ~317 on a 400 pt canvas
    d = ImageDraw.Draw(img)
    face = typeface or font(s(14), "Medium")
    centered_text(d, (s(W / 2), s(y)), text, face, fill)
    return img

# liambaldwin.uk /loupe/ tokens from public/assets/loupe.css
SITE_BG = (0, 0, 0)           # --bg #000
SITE_INK = (244, 244, 242)    # --ink #f4f4f2
SITE_DIM = (200, 200, 194)    # --dim #c8c8c2
SITE_FONTS = Path("../site-fonts")

SITE_MUTE = (138, 138, 134)   # --mute #8a8a86
# Exact /loupe/ CMYK, used muted on black so the dots sit in the ink, not on top of it.
SITE_C = (0, 163, 224)        # --c #00a3e0
SITE_M = (228, 0, 124)        # --m #e4007c
SITE_Y = (255, 209, 0)        # --y #ffd100
SITE_K = (110, 110, 106)      # --k #6e6e6a

def _site_font(size, family="sans", weight="Medium"):
    try:
        if family == "mono":
            path = SITE_FONTS / "dm-mono-500.woff2"
        else:
            path = SITE_FONTS / "space-grotesk-var.woff2"
        f = ImageFont.truetype(str(path), int(round(size)))
        if family != "mono":
            try:
                if isinstance(weight, (int, float)):
                    f.set_variation_by_axes([float(weight)])
                else:
                    f.set_variation_by_name(weight)
            except Exception:
                pass
        return f
    except Exception:
        return font(size, "Bold" if weight in (600, 650, 700, "SemiBold", "Bold") else "Medium")

def _mute_ink(rgb, t=0.62):
    """Lerp a site ink toward black so it reads as printed on #000, not stuck on."""
    return tuple(int(c * t) for c in rgb)

def _site_rosette_layer(k, s, size):
    """Edge CMYK rosette for the dark dmg: same litho character as style 2d / the site,
    but with true size-and-density falloff and quieter inks so it belongs to the black.

    Site cues (loupe.css): 9px rosette cell, C/M/Y at 15/75/0°, opacities ~.38/.28/.20
    on the edge fields; inks #00a3e0 / #e4007c / #ffd100. Falloff is coverage (dot
    radius), not an alpha veil over full-size dots.
    """
    w2, h2 = size
    y, x = np.mgrid[0:h2, 0:w2].astype(np.float32)
    nx, ny = x / w2, y / h2
    # Same ellipse as the 2d rosette (the frame he liked), plus an edge term so
    # the mid-sides stay populated rather than only the corners.
    dist = np.hypot((nx - .5) * 1.3, (ny - .5) * 1.0)
    field_d = smoothstep(0.24, 0.92, dist)
    dx = np.minimum(x, w2 - 1 - x) / k
    dy = np.minimum(y, h2 - 1 - y) / k
    field_e = 1 - smoothstep(10, 112, np.minimum(dx, dy))
    corner = (1 - smoothstep(8, 170, dx)) * (1 - smoothstep(8, 140, dy))
    field = np.clip(np.maximum(field_d * 0.90, field_e * 0.85) + corner * 0.12, 0, 1)
    # Soft wells around the icons (wide, no cut-out edge).
    for (cx, cy) in (APP, APPS):
        dlt = np.hypot((x / k - cx) / (ICON_SIZE * 1.2), (y / k - cy) / (ICON_SIZE * 1.2))
        field = field * smoothstep(0.7, 1.55, dlt)
    cell = 9.0 * k
    # Radius follows coverage (AM halftone). Inner dots shrink away rather than
    # staying large and only fading. Soften tiny dots so they dissolve into black.
    radius = np.clip(field, 0, 1) ** 1.08 * cell * 0.50
    soft = np.maximum(0.9, radius * 0.38)
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    # Site relative strengths (.38/.28/.20), slightly lowered; quieter as field falls.
    screens = (
        (15, _mute_ink(SITE_C, 0.78), 0.34),
        (75, _mute_ink(SITE_M, 0.78), 0.26),
        (0,  _mute_ink(SITE_Y, 0.70), 0.18),
        (45, _mute_ink(SITE_K, 0.85), 0.11),
    )
    for ang, col, st in screens:
        a = math.radians(ang)
        u = x * math.cos(a) + y * math.sin(a)
        v = -x * math.sin(a) + y * math.cos(a)
        fu = (u % cell) - cell / 2
        fv = (v % cell) - cell / 2
        rr = np.hypot(fu, fv)
        dot = 1 - smoothstep(radius - soft, radius + soft, rr)
        alpha = dot * st * (0.35 + 0.65 * field)
        out = np.zeros((h2, w2, 4), np.float32)
        out[..., 0] = col[0]
        out[..., 1] = col[1]
        out[..., 2] = col[2]
        out[..., 3] = np.clip(alpha, 0, 1) * 255
        layer = Image.alpha_composite(layer, Image.fromarray(out.astype(np.uint8), "RGBA"))
    return layer

def _site_chevrons(size, s):
    """A straight row of four › chevrons in --dim, between the two icons.

    Stroke is ~2× the v2 hairline so they read as bolder, with the same
    left-to-right opacity ramp.
    """
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    mid_x = (APP[0] + APPS[0]) / 2
    mid_y = (APP[1] + APPS[1]) / 2
    n, gap, arm = 4, 24.0, 13.0
    x0 = mid_x - (n - 1) * gap / 2
    opacities = (0.38, 0.55, 0.74, 0.94)
    stroke_w = max(1, int(s(3.2)))
    for i, op in enumerate(opacities):
        tip = (s(x0 + i * gap), s(mid_y))
        col = (*SITE_DIM, int(round(255 * op)))
        ch = Image.new("RGBA", size, (0, 0, 0, 0))
        chevron(ImageDraw.Draw(ch), tip, (1, 0), s(arm), stroke_w, col, rounded=True)
        layer = Image.alpha_composite(layer, ch)
    return layer

def _draw_tracked_centered(draw, xy, text, face, fill, tracking_em=0.14):
    """Draw uppercase site-style type with letter-spacing in ems, centred on xy."""
    extra = tracking_em * face.size
    widths = [face.getlength(ch) for ch in text]
    total = sum(widths) + extra * max(0, len(text) - 1)
    x = xy[0] - total / 2
    y = xy[1]
    for ch, w in zip(text, widths):
        draw.text((x + w / 2, y), ch, font=face, fill=fill, anchor="mm")
        x += w + extra

def _site_caption(img, s):
    """Two-line mixed-case caption under the chevron row: Drag to / Applications.

    Space Grotesk 600, lighter tracking than the old uppercase labels, with
    extra space under the chevrons so the two don't collide.
    """
    mid_y = (APP[1] + APPS[1]) / 2
    # Arm 13, spread 0.8; +36 pt of breathing room (was +16).
    y0 = mid_y + 13 * 0.8 + 36
    face = _site_font(s(13), "sans", 600)
    d = ImageDraw.Draw(img)
    _draw_tracked_centered(d, (s(W / 2), s(y0)), "Drag to", face, (*SITE_MUTE, 255), 0.04)
    _draw_tracked_centered(d, (s(W / 2), s(y0 + 20)), "Applications", face, (*SITE_MUTE, 255), 0.04)
    return img

def _site_icon_labels(img, s):
    """Bake 'Applications' in light Space Grotesk, centred under the folder icon.

    'Loupe' is left to Finder: hiding the app's own label required editing the
    signed bundle (a dangling InfoPlist.strings), which broke the seal. The
    Applications symlink still uses an invisible name, so only that word is baked.
    """
    face = _site_font(s(13), "sans", 600)
    label_y = C["APP_Y"] + C["ICON_SIZE"] / 2 + 16
    d = ImageDraw.Draw(img)
    _draw_tracked_centered(d, (s(APPS[0]), s(label_y)), "Applications", face, (*SITE_INK, 250), 0.02)
    return img

def _label_wells(img, s):
    """Light capsules behind Finder's icon names, so dark system text stays legible.

    Finder's icon view options (AppleScript / Finder.sdef) expose arrangement, icon
    size, text size, label position, background picture and background colour — but
    no text colour, so the label colour cannot be forced to light.
    """
    measure = font(s(C["TEXT_SIZE"]), "Medium")
    label_y = C["APP_Y"] + C["ICON_SIZE"] / 2 + 16
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    shadow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    sd = ImageDraw.Draw(shadow)
    for text, (cx, _) in (("Loupe", APP), ("Applications", APPS)):
        l, t, r, b = measure.getbbox(text)
        tw, th = r - l, b - t
        pad_x, pad_y = s(11), s(5.5)
        x0, x1 = s(cx) - tw / 2 - pad_x, s(cx) + tw / 2 + pad_x
        y0, y1 = s(label_y) - th / 2 - pad_y, s(label_y) + th / 2 + pad_y
        rad = (y1 - y0) / 2
        sd.rounded_rectangle([x0, y0 + s(1), x1, y1 + s(1.4)], rad, fill=(0, 0, 0, 120))
        d.rounded_rectangle([x0, y0, x1, y1], rad, fill=(*SITE_INK, 245))
    shadow = shadow.filter(ImageFilter.GaussianBlur(s(1.4)))
    return Image.alpha_composite(Image.alpha_composite(img, shadow), layer)

def design_site_dark():
    """Website-dark ground: quiet edge rosette, ›››› chevrons, site-styled caption."""
    k, size = new_canvas()
    s = lambda v: v * k
    img = Image.new("RGBA", size, (*SITE_BG, 255))
    img = Image.alpha_composite(img, _site_rosette_layer(k, s, size))
    # Soft black in the very centre only, to dissolve leftover inner dots — not
    # an edge vignette, which would flatten the frame.
    veil = Image.new("RGBA", size, (0, 0, 0, 0))
    vm = Image.new("L", size, 0)
    ImageDraw.Draw(vm).ellipse([s(100), s(62), s(W - 100), s(H - 56)], fill=80)
    veil.putalpha(vm.filter(ImageFilter.GaussianBlur(s(52))))
    img = Image.alpha_composite(img, veil)
    img = Image.alpha_composite(img, _site_chevrons(size, s))
    img = _site_icon_labels(img, s)
    img = _site_caption(img, s)
    return img.resize((W * 2, H * 2), Image.LANCZOS)

def make_site_dark():
    """Write bg-site-dark 1x/2x and a Finder mock-up. Does not touch style 2d or LoupePDF."""
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    bg2 = design_site_dark().convert("RGBA")
    bg1 = bg2.resize((W, H), Image.LANCZOS)
    p1 = BG_DIR / "bg-site-dark.png"
    p2 = BG_DIR / "bg-site-dark@2x.png"
    bg1.convert("RGB").save(p1, dpi=(72, 72))
    bg2.convert("RGB").save(p2, dpi=(144, 144))
    m = mock(bg2, True, labels=False)
    mp = MOCK_DIR / "mock-site-dark.png"
    m.convert("RGB").save(mp)
    print("wrote", p1, p2, mp, bg1.size, bg2.size, m.size)

def design_site_black():
    """Plain #000 ground with the v3 chevrons, baked labels and two-line caption.

    The edge rosette stays available as design_site_dark / style site; this is an
    additional 'black' variant, not a replacement.
    """
    k, size = new_canvas()
    s = lambda v: v * k
    img = Image.new("RGBA", size, (0, 0, 0, 255))
    img = Image.alpha_composite(img, _site_chevrons(size, s))
    img = _site_icon_labels(img, s)
    img = _site_caption(img, s)
    return img.resize((W * 2, H * 2), Image.LANCZOS)

def make_site_black():
    """Write bg-site-black 1x/2x and a Finder mock-up. Leaves site-dark and LoupePDF alone."""
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    bg2 = design_site_black().convert("RGBA")
    bg1 = bg2.resize((W, H), Image.LANCZOS)
    p1 = BG_DIR / "bg-site-black.png"
    p2 = BG_DIR / "bg-site-black@2x.png"
    bg1.convert("RGB").save(p1, dpi=(72, 72))
    bg2.convert("RGB").save(p2, dpi=(144, 144))
    m = mock(bg2, True, labels=False)
    mp = MOCK_DIR / "mock-site-black.png"
    m.convert("RGB").save(mp)
    print("wrote", p1, p2, mp, bg1.size, bg2.size, m.size)

def _arrow_path(s, n=320):
    p0, p1, p2 = (248, 176), (330, 146), (412, 176)
    return bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], n)

def design_light_caption():
    k, size = new_canvas(); s = lambda v: v * k
    img = _light_halftone_field(_light_paper(size, k, s), k, s, size)
    img = _caption(img, s)
    return grain(img.resize((W * 2, H * 2), Image.LANCZOS), 1.6)

def design_light_chevron():
    k, size = new_canvas(); s = lambda v: v * k
    img = _light_halftone_field(_light_paper(size, k, s), k, s, size)
    layer = Image.new("RGBA", size, (0, 0, 0, 0)); d = ImageDraw.Draw(layer)
    pts = _arrow_path(s, 400)
    seg = np.r_[0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
    gap = s(10); count = int(seg[-1] // gap)
    inks = [(0, 175, 220), (230, 30, 140), (230, 200, 20), (70, 70, 110)]
    for i in range(count - 1):
        idx = int(np.searchsorted(seg, i * gap)); idx = min(idx, len(pts) - 1)
        t = i / max(1, count - 1)
        r = s(lerp(1.8, 2.8, t))
        col = inks[i % 4] + (235,)
        c = pts[idx]; d.ellipse([c[0] - r, c[1] - r, c[0] + r, c[1] + r], fill=col)
    tang = pts[-1] - pts[-14]
    chevron(d, tuple(pts[-1] + tang / np.linalg.norm(tang) * s(2)), tang, s(10), int(s(2.3)), (230, 30, 140, 235))
    img = Image.alpha_composite(img, layer)
    img = _caption(img, s)
    return grain(img.resize((W * 2, H * 2), Image.LANCZOS), 1.6)

def design_light_trail():
    k, size = new_canvas(); s = lambda v: v * k
    img = _light_halftone_field(_light_paper(size, k, s), k, s, size)
    pts = _arrow_path(s, 500)
    # soft ribbon field along the path, then a CMYK rosette screen
    ribbon = Image.new("L", size, 0); rd = ImageDraw.Draw(ribbon)
    # a slightly longer, higher arch so the trail visibly bridges the two icons
    p0, p1, p2 = (230, 178), (330, 140), (430, 178)
    pts = bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], 500)
    stroke(rd, pts, s(30), 255)
    ribbon = ribbon.filter(ImageFilter.GaussianBlur(s(10)))
    # only soften the last few pixels so the trail meets each icon rather than stopping short
    tips = Image.new("L", size, 0); td = ImageDraw.Draw(tips)
    for p in (pts[0], pts[-1]):
        rr = s(14)
        td.ellipse([p[0]-rr, p[1]-rr, p[0]+rr, p[1]+rr], fill=255)
    ribbon = ImageChops.subtract(ribbon, tips.filter(ImageFilter.GaussianBlur(s(8))))
    field = np.array(ribbon).astype(np.float32) / 255.0 * 0.42
    cell = 9.0 * k
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    for ang, col, st in ((15, (0, 175, 220), .50), (75, (230, 30, 140), .50),
                         (0, (230, 200, 20), .38), (45, (70, 70, 110), .10)):
        layer = Image.alpha_composite(layer, halftone_layer(size[0], size[1], field, ang, cell, col, st))
    img = Image.alpha_composite(img, layer)
    img = _caption(img, s)
    return grain(img.resize((W * 2, H * 2), Image.LANCZOS), 1.6)

LIGHT_DESIGNS = [
    ("2a", "light-caption", "Caption only", "Light rosette field, no arrow, small caption", design_light_caption, False),
    ("2b", "light-chevron", "Thin CMYK chevron", "Dotted CMYK line and a thin magenta chevron", design_light_chevron, False),
    ("2c", "light-trail", "Halftone-dot trail", "Soft CMYK rosette trail between the icons", design_light_trail, False),
]

def write_sheet(mocks, out, title, subtitle, columns=None):
    n = len(mocks)
    columns = columns or (2 if n == 4 else n)
    rows = (n + columns - 1) // columns
    mw, mh = mocks[0][3].size[0] // 2, mocks[0][3].size[1] // 2
    gap, head, cap = 36, 96, 62
    SW, SH = columns * mw + (columns + 1) * gap, head + rows * (mh + cap) + (rows + 1) * gap - gap
    sheet = Image.new("RGB", (SW, SH), (236, 236, 240)); d = ImageDraw.Draw(sheet)
    d.text((gap, 34), title, font=font(30, "SemiBold"), fill=(28, 28, 32))
    d.text((gap, 70), subtitle, font=font(14, "Regular"), fill=(110, 110, 120))
    for i, (num, name, blurb, m, dark) in enumerate(mocks):
        cx = gap + (i % columns) * (mw + gap); cy = head + gap + (i // columns) * (mh + cap + gap) - gap
        sheet.paste(m.convert("RGB").resize((mw, mh), Image.LANCZOS), (cx, cy))
        d.rounded_rectangle([cx, cy + mh + 12, cx + 42, cy + mh + 42], 15, fill=(28, 28, 32))
        d.text((cx + 21, cy + mh + 27), num, font=font(14, "SemiBold"), fill=(255, 255, 255), anchor="mm")
        d.text((cx + 52, cy + mh + 18), name, font=font(19, "SemiBold"), fill=(28, 28, 32), anchor="lm")
        d.text((cx + 52, cy + mh + 42), blurb, font=font(13.5, "Regular"), fill=(105, 105, 115), anchor="lm")
    sheet.save(out)
    print("wrote", out, sheet.size)


def write_light_sheet(mocks):
    """Larger, tighter crops and a slight pre-blur so the halftone does not moiré on the sheet."""
    def prep(m):
        w, h = m.size
        crop = m.crop((70, 36, w - 70, h - 36))
        target = (int(crop.width * 0.62), int(crop.height * 0.62))
        return crop.filter(ImageFilter.GaussianBlur(0.7)).resize(target, Image.LANCZOS)
    prepped = [(num, name, blurb, prep(m), dark) for num, name, blurb, m, dark in mocks]
    n = len(prepped); columns = 3; rows = 1
    mw, mh = prepped[0][3].size
    gap, head, cap = 32, 100, 66
    SW, SH = columns * mw + (columns + 1) * gap, head + rows * (mh + cap) + gap + 16
    sheet = Image.new("RGB", (SW, SH), (236, 236, 240)); d = ImageDraw.Draw(sheet)
    d.text((gap, 32), "Loupe disk image: light halftone options", font=font(30, "SemiBold"), fill=(28, 28, 32))
    d.text((gap, 70), "Design 2, light. Same CMYK rosette field on a pale paper wash; no glowing arrow. "
                      f"Window {W} × {H} pt, icons {ICON_SIZE} pt. Backgrounds supplied @1x and @2x.",
           font=font(14, "Regular"), fill=(110, 110, 120))
    for i, (num, name, blurb, m, dark) in enumerate(prepped):
        cx = gap + (i % columns) * (mw + gap); cy = head
        sheet.paste(m.convert("RGB"), (cx, cy))
        d.rounded_rectangle([cx, cy + mh + 14, cx + 42, cy + mh + 44], 15, fill=(28, 28, 32))
        d.text((cx + 21, cy + mh + 29), num, font=font(14, "SemiBold"), fill=(255, 255, 255), anchor="mm")
        d.text((cx + 52, cy + mh + 20), name, font=font(19, "SemiBold"), fill=(28, 28, 32), anchor="lm")
        d.text((cx + 52, cy + mh + 44), blurb, font=font(13.5, "Regular"), fill=(105, 105, 115), anchor="lm")
    out = HERE / "light-halftone-sheet.png"
    sheet.save(out)
    print("wrote", out, sheet.size)

def make_light_variants():
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    mocks = []
    for num, slug, name, blurb, fn, dark in LIGHT_DESIGNS:
        bg2 = fn().convert("RGBA")
        bg1 = bg2.resize((W, H), Image.LANCZOS)
        p1 = BG_DIR / f"bg-{num}-{slug}.png"; p2 = BG_DIR / f"bg-{num}-{slug}@2x.png"
        bg1.convert("RGB").save(p1, dpi=(72, 72)); bg2.convert("RGB").save(p2, dpi=(144, 144))
        m = mock(bg2, dark)
        mp = MOCK_DIR / f"mock-{num}-{slug}.png"; m.convert("RGB").save(mp)
        mocks.append((num, name, blurb, m, dark))
        print("wrote", p1.name, p2.name, mp.name, bg1.size, bg2.size, m.size)
    write_light_sheet(mocks)


# ---------------------------------------------------------------- 2b + 2c mix variants
# Soft CMYK halftone-dot trail of design 2c, ending in / combined with the 2b thin magenta chevron.

def _mix_path(s, n=500):
    """Arch between the icons, ending short of Applications so the chevron has a landing."""
    p0, p1, p2 = (232, 178), (330, 138), (400, 172)
    return bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], n)

def _path_len(pts):
    return np.r_[0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]

def _screen_field(size, k, field, cell=None):
    cell = 9.0 * k if cell is None else cell
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    for ang, col, st in ((15, (0, 175, 220), .50), (75, (230, 30, 140), .50),
                         (0, (230, 200, 20), .38), (45, (70, 70, 110), .10)):
        layer = Image.alpha_composite(layer, halftone_layer(size[0], size[1], field, ang, cell, col, st))
    return layer

def _fade_tips(ribbon, size, s, pts, start_r, end_r, start_blur, end_blur):
    for p, rr, br in ((pts[0], start_r, start_blur), (pts[-1], end_r, end_blur)):
        if rr <= 0: continue
        tips = Image.new("L", size, 0); ImageDraw.Draw(tips).ellipse([p[0]-rr, p[1]-rr, p[0]+rr, p[1]+rr], fill=255)
        ribbon = ImageChops.subtract(ribbon, tips.filter(ImageFilter.GaussianBlur(br)))
    return ribbon


def _body(pts, frac=0.86):
    n = max(2, int(len(pts) * frac))
    return pts[:n]

def _end_chevron(size, s, pts, advance=6, arm=11, width=2.4):
    layer = Image.new("RGBA", size, (0, 0, 0, 0)); d = ImageDraw.Draw(layer)
    tang = pts[-1] - pts[max(0, len(pts) - 18)]
    nrm = tang / (np.linalg.norm(tang) + 1e-9)
    chevron(d, tuple(pts[-1] + nrm * s(advance)), tang, s(arm), int(s(width)), (230, 30, 140, 235))
    return layer

def _light_base():
    k, size = new_canvas(); sc = lambda v: v * k
    img = _light_halftone_field(_light_paper(size, k, sc), k, sc, size)
    return k, size, sc, img

def _halftone_chevron_mask(size, s, tip, direction, arm, width, blur):
    """A V-shaped chevron (two arms meeting at the tip) as a soft mask, later screened like the trail."""
    m = Image.new("L", size, 0); d = ImageDraw.Draw(m)
    chevron(d, tip, direction, arm, int(width), 255)
    return m.filter(ImageFilter.GaussianBlur(blur)) if blur else m

def _tidy_dot_arrow(size, s):
    """A tidy CMYK-dot arrow on a single regular hex grid.

    The lattice is aligned to the arrow axis (no jitter). A crisp silhouette —
    a shallow-arched shaft that tapers at the tail, plus a triangular chevron
    head — selects which cells are drawn. Shaft radii grow along the path;
    the head uses the full size. Colours cycle C, M, Y, K on the grid.
    """
    inks = [(0, 175, 220, 255), (230, 30, 140, 255), (230, 200, 20, 255), (55, 55, 90, 255)]
    p0, p1, p2 = (246, 180), (330, 156), (392, 180)
    pts = bezier([s(v) for v in p0], [s(v) for v in p1], [s(v) for v in p2], 500)
    seg = _path_len(pts)
    length = float(seg[-1])
    tip_dir = np.array(
        [s(C["APPS_X"] - ICON_SIZE / 2 - 8), s(C["APPS_Y"] - 4)], np.float32
    ) - pts[-1]
    tip_dir = tip_dir / (np.linalg.norm(tip_dir) + 1e-9)
    tip = pts[-1] + tip_dir * s(10)
    u = -tip_dir                         # tip -> shaft
    v = np.array([-u[1], u[0]])

    pitch = s(11.0)
    row_off = pitch * math.sqrt(3) / 2
    r_max = pitch * 0.42                 # just under touching, so the outline stays crisp
    r_min = s(2.2)
    head_len = s(40)
    head_half = s(28)

    def sample(dist):
        dist = float(np.clip(dist, 0, length))
        i = int(np.searchsorted(seg, dist))
        i = min(max(i, 1), len(pts) - 1)
        t = (dist - seg[i - 1]) / max(seg[i] - seg[i - 1], 1e-6)
        p = pts[i - 1] * (1 - t) + pts[i] * t
        tang = pts[min(i + 1, len(pts) - 1)] - pts[max(i - 2, 0)]
        tang = tang / (np.linalg.norm(tang) + 1e-9)
        return p, tang

    def classify(p):
        """Return (in_shaft, in_head, path_dist) for a lattice point p."""
        d = np.linalg.norm(pts - p, axis=1)
        i = int(d.argmin())
        dist = float(seg[i])
        pp, _ = sample(dist)
        off = float(np.linalg.norm(p - pp))
        rel = p - tip
        uu, vv = float(rel @ u), float(rel @ v)
        in_head = False
        if 0 <= uu <= head_len:
            hw = head_half * (uu / head_len)
            in_head = abs(vv) <= hw + s(0.2)
        t = dist / max(length, 1e-6)
        # Taper the shaft: 1 row at the tail, then 2, then a 3-row ribbon.
        if t < 0.12:
            hw_s = s(1.0)
        elif t < 0.28:
            hw_s = row_off * 0.55
        else:
            hw_s = row_off + r_max * 0.15
        # Shaft lives behind the head base (uu >= head_len).
        in_shaft = (off <= hw_s) and (uu >= head_len - s(2))
        return in_shaft, in_head, dist

    dots = []
    iu_max = int((length + head_len) / row_off) + 3
    for iu in range(-2, iu_max + 1):
        ou = iu * row_off
        for jv in range(-8, 9):
            ov = (jv + (0.5 if iu % 2 else 0.0)) * pitch
            p = tip + u * ou + v * ov
            in_shaft, in_head, dist = classify(p)
            if not (in_shaft or in_head):
                continue
            if in_head:
                r = r_max
            else:
                t = max(0.0, min(1.0, dist / max(length, 1e-6)))
                r = r_min + (r_max - r_min) * (t ** 0.85)
            dots.append((float(p[0]), float(p[1]), float(r), inks[(iu + 3 * jv) % 4]))

    # Keep lattice spacing honest if a shaft cell and a head cell ever coincide.
    kept = []
    min_d2 = (pitch * 0.80) ** 2
    for x, y, r, col in dots:
        if any((x - x2) ** 2 + (y - y2) ** 2 < min_d2 for x2, y2, _, _ in kept):
            continue
        kept.append((x, y, r, col))

    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for x, y, r, col in kept:
        d.ellipse([x - r, y - r, x + r, y + r], fill=col)
    return layer


def design_mix_grow():
    """2d: tidy growing CMYK-dot arrow (regular grid, crisp chevron) on the light rosette field."""
    k, size, s, img = _light_base()
    # Grain the paper only, then lay crisp dots on top so they stay sharp.
    paper = grain(img, 1.2)
    paper = Image.alpha_composite(paper, _tidy_dot_arrow(size, s))
    paper = _caption(paper, s)
    return paper.resize((W * 2, H * 2), Image.LANCZOS)


def design_mix_dots():
    """(b) Dotted CMYK line whose beads are small halftone clusters, plus a thin chevron."""
    k, size, s, img = _light_base()
    pts = _mix_path(s, 500)
    body = _body(pts, 0.86)
    seg = _path_len(body)
    ribbon = Image.new("L", size, 0); d = ImageDraw.Draw(ribbon)
    gap = s(24); count = int(seg[-1] // gap)
    for i in range(count):
        idx = int(np.searchsorted(seg, (i + 0.35) * gap)); idx = min(idx, len(body) - 1)
        ti = i / max(1, count - 1)
        r = s(lerp(6.0, 7.4, ti))
        c = body[idx]
        d.ellipse([c[0] - r, c[1] - r, c[0] + r, c[1] + r], fill=255)
    ribbon = ribbon.filter(ImageFilter.GaussianBlur(s(2.0)))
    field = np.array(ribbon).astype(np.float32) / 255.0 * 0.55
    # finer cell so each bead reads as a little CMYK cluster
    img = Image.alpha_composite(img, _screen_field(size, k, field, cell=5.2 * k))
    img = Image.alpha_composite(img, _end_chevron(size, s, pts, advance=4, arm=11, width=2.4))
    return grain(_caption(img, s).resize((W * 2, H * 2), Image.LANCZOS), 1.6)

def design_mix_curve():
    """(c) Soft curved 2c-style trail with a thin magenta chevron at the tip."""
    k, size, s, img = _light_base()
    pts = _mix_path(s, 500)
    body = _body(pts, 0.84)
    ribbon = Image.new("L", size, 0); d = ImageDraw.Draw(ribbon)
    stroke(d, body, s(30), 255)
    ribbon = ribbon.filter(ImageFilter.GaussianBlur(s(10)))
    ribbon = _fade_tips(ribbon, size, s, body, s(14), s(10), s(8), s(6))
    field = np.array(ribbon).astype(np.float32) / 255.0 * 0.42
    img = Image.alpha_composite(img, _screen_field(size, k, field))
    img = Image.alpha_composite(img, _end_chevron(size, s, pts, advance=3, arm=11, width=2.4))
    return grain(_caption(img, s).resize((W * 2, H * 2), Image.LANCZOS), 1.6)

MIX_DESIGNS = [
    ("2d", "mix-grow",  "Growing trail",  "Halftone-dot trail that grows and ends in a thin chevron", design_mix_grow, False),
    ("2e", "mix-dots",  "Halftone beads", "Dotted CMYK line of halftone clusters, with a chevron", design_mix_dots, False),
    ("2f", "mix-curve", "Curved trail",   "Soft curved rosette trail with a thin magenta chevron", design_mix_curve, False),
]

def write_mix_sheet(mocks):
    def prep(m):
        w, h = m.size
        crop = m.crop((70, 36, w - 70, h - 36))
        target = (int(crop.width * 0.62), int(crop.height * 0.62))
        return crop.filter(ImageFilter.GaussianBlur(0.7)).resize(target, Image.LANCZOS)
    prepped = [(num, name, blurb, prep(m), dark) for num, name, blurb, m, dark in mocks]
    n = len(prepped); columns = 3; rows = 1
    mw, mh = prepped[0][3].size
    gap, head, cap = 32, 100, 66
    SW, SH = columns * mw + (columns + 1) * gap, head + rows * (mh + cap) + gap + 16
    sheet = Image.new("RGB", (SW, SH), (236, 236, 240)); d = ImageDraw.Draw(sheet)
    d.text((gap, 32), "Loupe disk image: 2b + 2c mix options", font=font(30, "SemiBold"), fill=(28, 28, 32))
    d.text((gap, 70), "Soft CMYK halftone-dot trail with a thin magenta chevron. "
                      f"Window {W} × {H} pt, icons {ICON_SIZE} pt. Backgrounds supplied @1x and @2x.",
           font=font(14, "Regular"), fill=(110, 110, 120))
    for i, (num, name, blurb, m, dark) in enumerate(prepped):
        cx = gap + (i % columns) * (mw + gap); cy = head
        sheet.paste(m.convert("RGB"), (cx, cy))
        d.rounded_rectangle([cx, cy + mh + 14, cx + 42, cy + mh + 44], 15, fill=(28, 28, 32))
        d.text((cx + 21, cy + mh + 29), num, font=font(14, "SemiBold"), fill=(255, 255, 255), anchor="mm")
        d.text((cx + 52, cy + mh + 20), name, font=font(19, "SemiBold"), fill=(28, 28, 32), anchor="lm")
        d.text((cx + 52, cy + mh + 44), blurb, font=font(13.5, "Regular"), fill=(105, 105, 115), anchor="lm")
    out = HERE / "mix-sheet.png"
    sheet.save(out)
    print("wrote", out, sheet.size)


def make_2d_final():
    """Regenerate style 2d backgrounds and dmg/mockups/mock-2d-final.png."""
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    bg2 = design_mix_grow().convert("RGBA")
    bg1 = bg2.resize((W, H), Image.LANCZOS)
    p1 = BG_DIR / "bg-2d-mix-grow.png"; p2 = BG_DIR / "bg-2d-mix-grow@2x.png"
    bg1.convert("RGB").save(p1, dpi=(72, 72)); bg2.convert("RGB").save(p2, dpi=(144, 144))
    m = mock(bg2, True)   # Liam's Finder is in dark mode; include the macOS 26 path bar
    for name in ("mock-2d-mix-grow.png", "mock-2d-final.png"):
        m.convert("RGB").save(MOCK_DIR / name)
    print("wrote", p1, p2, MOCK_DIR / "mock-2d-final.png", bg1.size, bg2.size, m.size)

def make_mix_variants():
    BG_DIR.mkdir(exist_ok=True); MOCK_DIR.mkdir(exist_ok=True)
    mocks = []
    for num, slug, name, blurb, fn, dark in MIX_DESIGNS:
        bg2 = fn().convert("RGBA")
        bg1 = bg2.resize((W, H), Image.LANCZOS)
        p1 = BG_DIR / f"bg-{num}-{slug}.png"; p2 = BG_DIR / f"bg-{num}-{slug}@2x.png"
        bg1.convert("RGB").save(p1, dpi=(72, 72)); bg2.convert("RGB").save(p2, dpi=(144, 144))
        m = mock(bg2, dark)
        mp = MOCK_DIR / f"mock-{num}-{slug}.png"; m.convert("RGB").save(mp)
        mocks.append((num, name, blurb, m, dark))
        print("wrote", p1.name, p2.name, mp.name, bg1.size, bg2.size, m.size)
    write_mix_sheet(mocks)

if __name__ == "__main__":
    import sys
    if "--light" in sys.argv:
        make_light_variants()
    elif "--mix" in sys.argv:
        make_mix_variants()
    elif "--2d" in sys.argv:
        make_2d_final()
    elif "--site" in sys.argv:
        make_site_dark()
    elif "--black" in sys.argv:
        make_site_black()
    elif "--original" in sys.argv:
        main()
    else:
        main()
        make_light_variants()
        make_mix_variants()
