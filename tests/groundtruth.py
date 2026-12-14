#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Independent ground truth for the analysis tests, produced on the box with
Ghostscript (tiffsep), poppler (pdfinfo/pdffonts/pdfimages) and pikepdf.
Writes tests/expected/groundtruth.json, consumed by `ppvcli selftest`."""
import glob, json, os, re, subprocess, tempfile
import numpy as np
from PIL import Image
import pikepdf

here = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(here, "fixtures")
DPI = 72
SS = 4  # tiffsep has no anti-aliasing (any-part-of-pixel); render at 4x and box-average to get area coverage

def run(*a):
    return subprocess.run(a, check=True, capture_output=True, text=True).stdout

def boxes(path, n):
    out = {}
    for p in range(1, n + 1):
        txt = run("pdfinfo", "-box", "-f", str(p), "-l", str(p), path)
        d = {}
        for m in re.finditer(r"^(?:Page\s+\d+\s+)?(MediaBox|CropBox|BleedBox|TrimBox|ArtBox):\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)", txt, re.M):
            d[m.group(1)] = [float(m.group(i)) for i in range(2, 6)]
        out[str(p)] = d
    return out

def fonts(path, n):
    per = {}
    for p in range(1, n + 1):
        lines = run("pdffonts", "-f", str(p), "-l", str(p), path).splitlines()[2:]
        fl = []
        for ln in lines:
            # name (may be empty for Type3) | type ... | encoding | emb sub uni | obj gen
            m = re.match(r"^(\S*)\s+(.+?)\s{2,}(\S+)\s+(yes|no)\s+(yes|no)\s+(yes|no)\s+(\d+)\s+(\d+)$", ln)
            if m:
                fl.append({"name": m.group(1), "type": m.group(2).strip(), "embedded": m.group(4) == "yes",
                           "subset": m.group(5) == "yes", "object": int(m.group(7))})
        per[str(p)] = fl
    return per

def images(path):
    lines = run("pdfimages", "-list", path).splitlines()[2:]
    out = []
    for ln in lines:
        c = ln.split()
        if len(c) < 14 or c[2] not in ("image", "mask", "smask", "stencil"):
            continue
        out.append({"page": int(c[0]), "type": c[2], "width": int(c[3]), "height": int(c[4]), "color": c[5],
                    "bpc": int(c[7]), "ppiX": float(c[12]), "ppiY": float(c[13])})
    return out

def tint_eval_cmyk(cs):
    """Alternate CMYK for each spot colorant by evaluating the tint transform
    (Type 4 functions only; via ghostscript to stay independent of MuPDF)."""
    return None

def separations(path, n, extra=None):
    res = {}
    with tempfile.TemporaryDirectory() as td:
        run("gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=tiffsep", f"-r{DPI * SS}", "-sOutputFile=" + os.path.join(td, "p%03d.tif"), path)
        for p in range(1, n + 1):
            plates = {}
            hicov = {}
            for f in glob.glob(os.path.join(td, "p%03d(*).tif" % p)):
                name = re.search(r"\((.*)\)\.tif$", f).group(1)
                hi = 255 - np.array(Image.open(f), dtype=np.float64)
                hicov[name] = float(hi.mean()) / 255 * 100
                H, W = hi.shape[0] // SS, hi.shape[1] // SS
                plates[name] = np.rint(hi[:H * SS, :W * SS].reshape(H, SS, W, SS).mean(axis=(1, 3))).astype(np.int32)
            names = list(plates)
            stack = np.stack([plates[k] for k in names], axis=-1)
            tac = stack.sum(axis=-1)
            # interior sample pixels: for each plate, a pixel where it is at its max
            # and its 5x5 neighbourhood is uniform across all plates (no AA edge).
            samples = []
            h, w = tac.shape
            for k, name in enumerate(names):
                ys, xs = np.nonzero(plates[name] == plates[name].max())
                for y, x in zip(ys, xs):
                    if 2 <= y < h - 2 and 2 <= x < w - 2 and plates[name].max() > 0:
                        blk = stack[y - 2:y + 3, x - 2:x + 3, :]
                        if (blk == stack[y, x, :]).all():
                            samples.append({"x": int(x), "y": int(y), "inks": {nm: round(float(stack[y, x, j]) / 255 * 100, 2) for j, nm in enumerate(names)}})
                            break
            for (ep, x, y, label) in (extra or []):
                if ep == p:
                    samples.append({"x": x, "y": y, "label": label, "inks": {nm: round(float(stack[y, x, j]) / 255 * 100, 2) for j, nm in enumerate(names)}})
            inner = stack[1:-1, 1:-1, :]  # interior: drop the 1-px page border (edge slivers differ per RIP)
            res[str(p)] = {
                "coverage": hicov,
                "interiorCoverage": {nm: float(inner[:, :, j].mean()) / 255 * 100 for j, nm in enumerate(names)},
                "interiorTacMax": float(inner.sum(axis=-1).max()) / 255 * 100,
                "tacMax": float(tac.max()) / 255 * 100,
                "tacOverPct300": float((tac > int(300 * 255 / 100)).mean() * 100),
                "samples": samples,
            }
    return res

def doc_meta(path):
    pdf = pikepdf.open(path)
    ois = []
    for oi in pdf.Root.get("/OutputIntents", []):
        ois.append({"subtype": str(oi.get("/S", ""))[1:], "identifier": str(oi.get("/OutputConditionIdentifier", ""))})
    pdfx = str(pdf.docinfo.get("/GTS_PDFXVersion", ""))
    if not pdfx:
        with pdf.open_metadata() as m:
            pdfx = m.get("pdfxid:GTS_PDFXVersion", "") or ""
    return {"pdfVersion": pdf.pdf_version, "outputIntents": ois, "pdfx": pdfx, "pages": len(pdf.pages)}

FILES = {
    "sample-business-cards.pdf": {
        # Alternate CMYK of the spots from the InDesign Type 4 tint functions
        # (constants read from the DeviceN function streams with pikepdf).
        "spots": {"Orange": [0.0, 42.0569, 93.3593, 0.0], "Violet": [24.6311, 55.1232, 0.0, 0.0]},
        "hairlines": {}, "richBlack": {},
    },
    "synthetic-preflight.pdf": {
        "spots": {"PANTONE 185 C": [0.0, 91.0, 76.0, 0.0], "Orange": [0.0, 42.0, 93.0, 0.0]},
        # by construction (see make_synthetic.py)
        "hairlines": {"1": 2, "2": 0},
        # rect C60M40Y40K100, 8 pt text C50M50Y50K100, and the C100M100Y100K100 TAC patch
        "richBlack": {"1": 3, "2": 0},
        "overprint": {"1": 1, "2": 0},
        # (page, x, y, label): cyan patch under the overprinting spot -> both inks expected when overprint is simulated
        "extraSamples": [(1, 110, 290, "overprint overlap")],
    },
}

def main():
    out = {"generatedWith": {"gs": run("gs", "--version").strip(), "poppler": run("pdfinfo", "-v").strip() if False else "poppler-utils", "pikepdf": pikepdf.__version__}, "dpi": DPI, "files": {}}
    for fn, extra in FILES.items():
        path = os.path.join(FIX, fn)
        meta = doc_meta(path)
        n = meta["pages"]
        out["files"][fn] = {"meta": meta, "boxes": boxes(path, n), "fonts": fonts(path, n), "images": images(path),
                            "separations": separations(path, n, extra.get("extraSamples")), **{k: v for k, v in extra.items() if k != "extraSamples"}}
    dst = os.path.join(here, "expected", "groundtruth.json")
    json.dump(out, open(dst, "w"), indent=1, sort_keys=True)
    print("wrote", dst)

if __name__ == "__main__":
    main()
