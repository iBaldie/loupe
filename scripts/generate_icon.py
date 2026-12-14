#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Build the Loupe app icon from Liam's chosen concept art.

No restyling and no colour shifts: the only edits are a clean squircle cut-out
(transparent corners, grey field removed, the original drop shadow kept) and a
fit to the macOS icon grid (824 px of artwork on a 1024 canvas).

The source is a 1024×1024 JPEG of a silver/black stand loupe on a white
rounded-square tile with registration marks and a colour bar. The tile is
already a macOS-style squircle (superellipse, n ≈ 5.5). We fit that shape,
keep every interior pixel as drawn, and place it on the Apple icon grid.

Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later.
"""
from __future__ import annotations

from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont
from scipy import ndimage

SS_MASTER = 1024
GRID_INSET = 100          # Apple icon grid: 824 px plate on a 1024 canvas
PLATE = SS_MASTER - 2 * GRID_INSET  # 824

ROOT = Path(__file__).resolve().parents[1]
SOURCE_CANDIDATES = [
    ROOT / "icon-options" / "concept-stand-loupe-source.jpg",
    Path("/cursor/stores/user/grok-bot/agents/66ba578c-4502-4567-bae3-ab0479f0cc63/assets/daaa7963e56c23931e060bfef8b2b26ab3ef17325b6e5a6c0bc232ebacee423b.jpg"),
]


def find_source() -> Path:
    for p in SOURCE_CANDIDATES:
        if p.is_file():
            return p
    raise SystemExit("concept source JPG not found")


def background_plane(rgb: np.ndarray) -> np.ndarray:
    """Smoothly varying estimate of the grey field, from a thin border."""
    h, w = rgb.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    border = (yy < 16) | (yy > h - 17) | (xx < 16) | (xx > w - 17)
    med = np.median(rgb[border], axis=0)
    d = np.linalg.norm(rgb.astype(np.float32) - med, axis=2)
    use = border & (d < 10)
    pts = np.column_stack([xx[use].ravel(), yy[use].ravel(), np.ones(int(use.sum()))])
    bg = np.empty_like(rgb, dtype=np.float32)
    for c in range(3):
        coef, *_ = np.linalg.lstsq(pts, rgb[:, :, c][use].ravel(), rcond=None)
        bg[:, :, c] = coef[0] * xx + coef[1] * yy + coef[2]
    return bg


def fit_squircle(rgb: np.ndarray) -> tuple[float, float, float, float]:
    """Centre, half-side and superellipse exponent of the white tile."""
    luma = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    blur = cv2.GaussianBlur(luma, (5, 5), 1)
    edges = cv2.dilate(
        cv2.Canny(blur, 8, 30),
        cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3)),
    )
    cnts, _ = cv2.findContours(edges, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    if not cnts:
        raise SystemExit("could not find the tile contour")
    c = max(cnts, key=cv2.contourArea)
    pts = c.reshape(-1, 2).astype(np.float64)
    bx, by, bw, bh = cv2.boundingRect(c)

    def mid(side: str) -> float:
        if side in ("L", "R"):
            band = pts[(pts[:, 1] > by + bh * 0.35) & (pts[:, 1] < by + bh * 0.65)]
            if side == "L":
                return float(np.median(band[band[:, 0] < bx + bw * 0.3][:, 0]))
            return float(np.median(band[band[:, 0] > bx + bw * 0.7][:, 0]))
        band = pts[(pts[:, 0] > bx + bw * 0.35) & (pts[:, 0] < bx + bw * 0.65)]
        if side == "T":
            return float(np.median(band[band[:, 1] < by + bh * 0.3][:, 1]))
        return float(np.median(band[band[:, 1] > by + bh * 0.7][:, 1]))

    L, R, T, B = mid("L"), mid("R"), mid("T"), mid("B")
    # Left/right edges are the sharpest (the bottom edge is softened by the
    # drop shadow, the top by the highlight rim), so the width is the side.
    half = (R - L) / 2
    cx, cy = (L + R) / 2, (T + B) / 2

    # Fit n so the contour's corner points sit on |x/h|^n + |y/h|^n = 1.
    ang = np.arctan2(pts[:, 1] - cy, pts[:, 0] - cx)
    ns = []
    for mid_a in (np.pi / 4, 3 * np.pi / 4, -np.pi / 4, -3 * np.pi / 4):
        d = np.abs((ang - mid_a + np.pi) % (2 * np.pi) - np.pi)
        sel = pts[d < np.deg2rad(8)]
        if len(sel) < 5:
            continue
        x = np.abs(sel[:, 0] - cx) / half
        y = np.abs(sel[:, 1] - cy) / half
        best = None
        for n in np.linspace(3.0, 8.0, 251):
            err = float(np.mean((x ** n + y ** n - 1) ** 2))
            if best is None or err < best[0]:
                best = (err, float(n))
        ns.append(best[1])
    n = float(np.median(ns)) if ns else 5.0
    print(f"  squircle centre ({cx:.2f},{cy:.2f}) half {half:.2f} n {n:.3f}")
    return cx, cy, half, n


def squircle_alpha(h: int, w: int, cx: float, cy: float, half: float, n: float) -> np.ndarray:
    """Anti-aliased mask of the superellipse, 1 inside, 0 outside."""
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    val = (np.abs(xx - cx) / half) ** n + (np.abs(yy - cy) / half) ** n
    # Convert the implicit value to an approximate pixel distance along the axes.
    dist = (1.0 - val) * half / n
    return np.clip(dist + 0.75, 0.0, 1.0).astype(np.float32)


def defringe(rgb: np.ndarray, alpha: np.ndarray) -> np.ndarray:
    """Keep interior pixels exact. For the AA ring, sample a colour from just inside the plate."""
    solid = alpha >= 0.99
    iy, ix = ndimage.distance_transform_edt(~solid, return_distances=False, return_indices=True)
    inward = rgb[iy, ix].astype(np.float32)
    out = rgb.astype(np.float32).copy()
    edge = (alpha > 0.0) & (~solid)
    out[edge] = inward[edge]
    return out


def extract_shadow(rgb: np.ndarray, bg: np.ndarray, plate: np.ndarray) -> np.ndarray:
    """The original drop shadow, as premultiplied-ready RGBA, with the grey field gone."""
    luma_p = 0.2126 * rgb[:, :, 0] + 0.7152 * rgb[:, :, 1] + 0.0722 * rgb[:, :, 2]
    luma_b = 0.2126 * bg[:, :, 0] + 0.7152 * bg[:, :, 1] + 0.0722 * bg[:, :, 2]
    dark = np.clip(luma_b - luma_p, 0, None)
    # Shadow lives just outside the plate. Ignore the small residual of the
    # background gradient (a few grey levels) so the far corners stay clear.
    outside = 1.0 - plate
    near = ndimage.binary_dilation(plate >= 0.5, iterations=140)
    sh_a = np.clip((dark - 8.0) / 102.0, 0, 1) * outside * near
    # Use the pixel's own colour (already the shadowed grey) so the tone matches the art.
    rgba = np.zeros((rgb.shape[0], rgb.shape[1], 4), np.float32)
    rgba[..., :3] = rgb.astype(np.float32)
    rgba[..., 3] = sh_a * 255.0
    return rgba


def cutout(concept: Image.Image) -> Image.Image:
    rgb = np.array(concept.convert("RGB"), dtype=np.uint8)
    print("  fitting the squircle…")
    cx, cy, half, n = fit_squircle(rgb)
    # Pull the mask 2 px inward so the original grey anti-alias fringe is not treated as plate.
    alpha = squircle_alpha(*rgb.shape[:2], cx, cy, half - 2.0, n)
    rgb_f = defringe(rgb, alpha)
    bg = background_plane(rgb)
    shadow = extract_shadow(rgb, bg, alpha)

    plate = np.zeros((rgb.shape[0], rgb.shape[1], 4), np.float32)
    plate[..., :3] = rgb_f
    plate[..., 3] = alpha * 255.0

    # Tight box of plate + shadow, so the shadow travels with the tile onto the 1024 canvas.
    coverage = np.maximum(alpha, shadow[..., 3] / 255.0)
    ys, xs = np.where(coverage >= 0.02)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    plate_i = Image.fromarray(np.clip(plate, 0, 255).astype(np.uint8), "RGBA")
    sh_i = Image.fromarray(np.clip(shadow, 0, 255).astype(np.uint8), "RGBA")
    print(f"  content bbox ({x0},{y0})–({x1},{y1}) size {x1-x0}×{y1-y0}")
    print(f"  plate is {2*half:.1f} px; target {PLATE} px")

    # Scale so the plate (not the shadow) is 824 px, centred on the 1024 canvas.
    scale = PLATE / (2 * half)
    def scale_layer(im: Image.Image) -> Image.Image:
        nw, nh = max(1, round(im.size[0] * scale)), max(1, round(im.size[1] * scale))
        return im.resize((nw, nh), Image.Resampling.LANCZOS)

    plate_s = scale_layer(plate_i)
    sh_s = scale_layer(sh_i)
    canvas = Image.new("RGBA", (SS_MASTER, SS_MASTER), (0, 0, 0, 0))
    # Where the original plate centre lands after scaling the full 1024 source.
    # We scale the whole source-sized layers, then paste so the plate centre is at (512,512).
    px = round(SS_MASTER / 2 - cx * scale)
    py = round(SS_MASTER / 2 - cy * scale)
    canvas.alpha_composite(sh_s, (px, py))
    canvas.alpha_composite(plate_s, (px, py))
    print(f"  scaled ×{scale:.5f}; layers placed at ({px},{py})")
    return canvas


def down(im: Image.Image, px: int) -> Image.Image:
    """High-quality downsample. Light unsharp at 16 and 32 px only."""
    out = im.resize((px, px), Image.Resampling.LANCZOS)
    if px <= 32:
        out = out.filter(ImageFilter.UnsharpMask(radius=0.6, percent=55, threshold=1))
    return out


ICONSET = [
    ("icon_16x16", 16),
    ("icon_16x16@2x", 32),
    ("icon_32x32", 32),
    ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_128x128@2x", 256),
    ("icon_256x256", 256),
    ("icon_256x256@2x", 512),
    ("icon_512x512", 512),
    ("icon_512x512@2x", 1024),
]


def on_bg(im: Image.Image, color, size=None) -> Image.Image:
    if size:
        im = im.resize((size, size), Image.Resampling.LANCZOS)
    bg = Image.new("RGBA", im.size, color)
    return Image.alpha_composite(bg, im.convert("RGBA"))


def chequer(size: int, cell: int = 32) -> Image.Image:
    bg = Image.new("RGB", (size, size), (200, 200, 204))
    d = ImageDraw.Draw(bg)
    for y in range(0, size, cell):
        for x in range(0, size, cell):
            if ((x // cell) + (y // cell)) % 2 == 0:
                d.rectangle([x, y, x + cell - 1, y + cell - 1], fill=(186, 186, 190))
    return bg


def comparison_sheet(concept: Image.Image, icon: Image.Image, dest: Path) -> None:
    """His original image beside the final icon at 1024, 128 and 32 px."""
    grey = (214, 214, 218, 255)
    white = (255, 255, 255, 255)
    pad, gap, label_h, title_h = 48, 40, 36, 70
    col_w = 1024
    width = pad * 2 + col_w * 2 + gap
    height = title_h + 1024 + 24 + 128 + label_h + pad
    sheet = Image.new("RGB", (width, height), (214, 214, 218))
    draw = ImageDraw.Draw(sheet)
    font_path = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
    font_b = ImageFont.truetype(font_path, 26)
    font = ImageFont.truetype(font_path, 18)
    draw.text((pad, 20), "Loupe icon  —  concept  vs  final cut-out", font=font_b, fill=(40, 40, 45))

    orig = concept.convert("RGBA")
    if orig.size != (1024, 1024):
        orig = orig.resize((1024, 1024), Image.Resampling.LANCZOS)
    left = on_bg(orig, white, 1024)
    right = on_bg(icon, grey, 1024)
    x0, y0 = pad, title_h
    x1 = pad + col_w + gap
    sheet.paste(left.convert("RGB"), (x0, y0))
    sheet.paste(right.convert("RGB"), (x1, y0))
    draw.text((x0, y0 + 1024 + 6), "Concept (as provided)", font=font, fill=(50, 50, 55))
    draw.text((x1, y0 + 1024 + 6), "Final icon  ·  1024 px  ·  transparent corners", font=font, fill=(50, 50, 55))

    y2 = y0 + 1024 + 36
    for col_x, src, sharpen in ((x0, on_bg(orig, white, 1024), False),
                                (x1, on_bg(icon, grey, 1024), True)):
        s128 = src.resize((128, 128), Image.Resampling.LANCZOS)
        s32 = src.resize((32, 32), Image.Resampling.LANCZOS)
        if sharpen:
            s128 = icon.resize((128, 128), Image.Resampling.LANCZOS)
            s32 = down(icon, 32)
            s128 = Image.alpha_composite(Image.new("RGBA", (128, 128), grey), s128.convert("RGBA"))
            s32 = Image.alpha_composite(Image.new("RGBA", (32, 32), grey), s32.convert("RGBA"))
        sheet.paste(s128.convert("RGB"), (col_x, y2 + 128 - 128))
        sheet.paste(s32.convert("RGB"), (col_x + 128 + 24, y2 + 128 - 32))
        draw.text((col_x, y2 + 128 + 8), "128 px", font=font, fill=(50, 50, 55))
        draw.text((col_x + 128 + 24, y2 + 128 + 8), "32 px", font=font, fill=(50, 50, 55))

    dest.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(dest, "PNG")
    print("wrote", dest)


def preview_board(icon: Image.Image, dest: Path) -> None:
    """Masked icon on chequer, mid-grey and dark, plus small sizes — for visual QA."""
    pad, gap, title_h = 40, 28, 56
    cols = 3
    width = pad * 2 + 1024 * cols + gap * (cols - 1)
    height = title_h + 1024 + 24 + 128 + 40 + pad
    board = Image.new("RGB", (width, height), (236, 236, 240))
    draw = ImageDraw.Draw(board)
    font_b = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 24)
    font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 16)
    draw.text((pad, 16), "Loupe app icon  ·  masked 1024 master  ·  transparent corners", font=font_b, fill=(40, 40, 45))
    bgs = [
        ("Chequer (transparency)", chequer(1024, 32)),
        ("Mid grey", Image.new("RGB", (1024, 1024), (214, 214, 218))),
        ("Dark", Image.new("RGB", (1024, 1024), (40, 40, 44))),
    ]
    y0 = title_h
    for i, (label, bg) in enumerate(bgs):
        x = pad + i * (1024 + gap)
        composed = bg.convert("RGBA")
        composed = Image.alpha_composite(composed, icon.convert("RGBA"))
        board.paste(composed.convert("RGB"), (x, y0))
        draw.text((x, y0 + 1024 + 6), label, font=font, fill=(50, 50, 55))
        s128 = Image.alpha_composite(bg.resize((128, 128)).convert("RGBA"), icon.resize((128, 128), Image.Resampling.LANCZOS))
        s32 = Image.alpha_composite(bg.resize((32, 32)).convert("RGBA"), down(icon, 32))
        board.paste(s128.convert("RGB"), (x, y0 + 1024 + 36))
        board.paste(s32.convert("RGB"), (x + 128 + 16, y0 + 1024 + 36 + 96))
    dest.parent.mkdir(parents=True, exist_ok=True)
    board.save(dest, "PNG")
    print("wrote", dest)


def main():
    src = find_source()
    print("source:", src)
    ref = ROOT / "icon-options" / "concept-stand-loupe-source.jpg"
    ref.parent.mkdir(parents=True, exist_ok=True)
    if src.resolve() != ref.resolve():
        Image.open(src).save(ref, quality=95)
        print("wrote", ref)

    concept = Image.open(src).convert("RGB")
    print("cutting out the squircle…")
    icon = cutout(concept)

    out_dir = ROOT / "icon-options"
    p1024 = out_dir / "Loupe-1024.png"
    icon.save(p1024, "PNG")
    print("wrote", p1024)

    for px in (16, 32, 128):
        down(icon, px).save(out_dir / f"Loupe-{px}.png", "PNG")

    comparison_sheet(concept, icon, out_dir / "Loupe-concept-vs-final.png")
    preview_board(icon, ROOT / "shots" / "icon" / "Loupe-icon-preview.png")

    iconset = ROOT / "Resources" / "AppIcon.iconset"
    iconset.mkdir(parents=True, exist_ok=True)
    for name, px in ICONSET:
        down(icon, px).save(iconset / f"{name}.png", "PNG")
    print("wrote", iconset)


if __name__ == "__main__":
    main()
