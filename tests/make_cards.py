#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Build tests/fixtures/sample-business-cards.pdf: a neutral, synthetic 12-page business-card
file (85 x 55 mm with 1.5 mm bleed) used by the selftests in place of a real customer job.

What the tests rely on, all by construction:
  * Media/Crop/Bleed 260.787 x 153.071 pt, Trim/Art inset by 4.25197 pt on every page.
  * Two spot inks, "Orange" (alt C0 M42.0569 Y93.3593 K0) and "Violet" (alt C24.6311 M55.1232 Y0 K0),
    used through DeviceN [Cyan Magenta Yellow Black <spot>] spaces with an InDesign-style
    multiplicative Type 4 tint transform (c' = 1 - (1 - c)(1 - s * alt)).
  * Page 1, object 0: an Orange panel; object 1: a DeviceN [C M Y K Violet] 0.72 0.82 0 0 0.21 fill,
    which converts to C73 M84 (tested in SelfTestEdit).
  * Text in an embedded subset of DejaVu Sans (Bitstream Vera licence), drawn in DeviceN [Black].
Requires pikepdf and fontTools.  Run: python3 tests/make_cards.py
"""
import io, os
import pikepdf
from pikepdf import Name, Dictionary, Array, Stream
from fontTools.ttLib import TTFont
from fontTools import subset

here = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(here, "fixtures", "sample-business-cards.pdf")
FONT = os.environ.get("CARDS_FONT", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")

W, H = 260.787, 153.071
TRIM = [4.25197, 4.25197, 256.535, 148.819]
ORANGE = [0.0, 0.420569, 0.933593, 0.0]
VIOLET = [0.246311, 0.551232, 0.0, 0.0]

FRONT = ["Alex Example", "Studio Manager", "Example Print Co", "1 Sample Street",
         "Anytown", "AB1 2CD", "T +44 0000 000000", "www.example.com"]
BACK = ["EXAMPLE PRINT CO", "Sample card for testing"]

def tint4(alt):
    a = ["%.6f" % v for v in alt]
    return ("{ 4 index 1 exch sub 1 2 index %s mul sub mul 1 exch sub "
            "4 index 1 exch sub 1 3 index %s mul sub mul 1 exch sub "
            "4 index 1 exch sub 1 4 index %s mul sub mul 1 exch sub "
            "4 index 1 exch sub 1 5 index %s mul sub mul 1 exch sub "
            "9 4 roll pop pop pop pop pop }" % tuple(a)).encode()

def main():
    pdf = pikepdf.new()
    def devn(spot, alt):
        fn = Stream(pdf, tint4(alt))
        fn.FunctionType = 4
        fn.Domain = Array([0, 1] * 5)
        fn.Range = Array([0, 1] * 4)
        return pdf.make_indirect(Array([Name.DeviceN, Array([Name.Cyan, Name.Magenta, Name.Yellow, Name.Black, Name("/" + spot)]), Name.DeviceCMYK, fn]))
    kfn = Stream(pdf, b"{ 0 0 0 4 -1 roll }")
    kfn.FunctionType = 4; kfn.Domain = Array([0, 1]); kfn.Range = Array([0, 1] * 4)
    black = pdf.make_indirect(Array([Name.DeviceN, Array([Name.Black]), Name.DeviceCMYK, kfn]))
    violet, orange = devn("Violet", VIOLET), devn("Orange", ORANGE)

    # embedded TrueType subset (WinAnsi, printable ASCII used by the cards)
    chars = sorted(set("".join(FRONT + BACK)))
    tt = TTFont(FONT)
    opts = subset.Options(); opts.name_IDs = ["*"]; opts.notdef_outline = True; opts.recalc_timestamp = False
    sub = subset.Subsetter(opts); sub.populate(text="".join(chars)); sub.subset(tt)
    buf = io.BytesIO(); tt.save(buf); data = buf.getvalue()
    upm = tt["head"].unitsPerEm; cmap = tt.getBestCmap(); hmtx = tt["hmtx"]
    widths = [round(hmtx[cmap[c]][0] * 1000 / upm) if c in cmap else 0 for c in range(32, 127)]
    ff = Stream(pdf, data); ff.Length1 = len(data)
    head = tt["head"]
    desc = pdf.make_indirect(Dictionary(Type=Name.FontDescriptor, FontName=Name("/LPTEST+DejaVuSans"), Flags=32,
        FontBBox=Array([round(v * 1000 / upm) for v in (head.xMin, head.yMin, head.xMax, head.yMax)]),
        ItalicAngle=0, Ascent=760, Descent=-240, CapHeight=729, StemV=80, FontFile2=pdf.make_indirect(ff)))
    font = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.TrueType, BaseFont=Name("/LPTEST+DejaVuSans"),
        FirstChar=32, LastChar=126, Widths=Array(widths), Encoding=Name.WinAnsiEncoding, FontDescriptor=desc))

    def text(lines, x, y, size, lead):
        out = ["/CSK cs 1 scn BT /F1 %g Tf %g TL %g %g Td" % (size, lead, x, y)]
        for i, s in enumerate(lines):
            esc = s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
            out.append(("(%s) Tj" if i == 0 else "T* (%s) Tj") % esc)
        out.append("ET")
        return "\n".join(out)

    for n in range(12):
        if n % 2 == 0:  # front
            c = "\n".join([
                "/CSO cs 0 0 0 0 1 scn 0 0 %g 30 re f" % W,                    # object 0: Orange panel (bleeds)
                "/CSV cs 0.72 0.82 0 0 0.21 scn 196 92 52 48 re f",             # object 1: rich violet block
                "/CSV cs 0 0 0 0 1 scn 204 100 36 32 re f",                     # 100% Violet
                text(FRONT[:2], 14, 128, 9, 11),
                text(FRONT[2:], 14, 98, 6.5, 8),
            ])
        else:  # back
            c = "\n".join([
                "/CSV cs 0 0 0 0 1 scn 0 0 %g %g re f" % (W, H),               # full-bleed Violet
                "/CSO cs 0 0 0 0 1 scn 98 60 64 36 re f",                       # Orange logo block
                text(BACK, 70, 40, 8, 10),
            ])
        page = pdf.add_blank_page(page_size=(W, H))
        page.obj.CropBox = Array([0, 0, W, H]); page.obj.BleedBox = Array([0, 0, W, H])
        page.obj.TrimBox = Array(TRIM); page.obj.ArtBox = Array(TRIM)
        page.obj.Resources = Dictionary(ColorSpace=Dictionary(CSV=violet, CSO=orange, CSK=black), Font=Dictionary(F1=font))
        page.obj.Contents = pdf.make_stream(c.encode())
    pdf.docinfo[Name.Title] = "Sample business cards (synthetic test fixture)"
    pdf.docinfo[Name.Creator] = "tests/make_cards.py"
    pdf.save(OUT, deterministic_id=True, compress_streams=True, min_version="1.4")
    print("wrote", OUT)

if __name__ == "__main__":
    main()
