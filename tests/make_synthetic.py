#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Build tests/fixtures/synthetic-preflight.pdf: a 2-page file with known
preflight problems (by construction) so the analysis can be checked:

page 1 (320 x 440 pt, Trim 10pt inset, Bleed 9pt inset = 0.35 mm bleed):
  * CMYK image 300x200 px placed at 72x48 pt   -> 300 ppi
  * RGB  image 100x100 px placed at 144x144 pt -> 50 ppi
  * Gray image 150x150 px placed at 72x72 pt   -> 150 ppi
  * strokes: 0.1 pt, 0 pt (device hairline), 1 pt  -> 2 hairlines
  * rich black: rect C60 M40 Y40 K100, 8 pt Helvetica text C50 M50 Y50 K100 -> 2 rich black objects
  * 400 % TAC patch (C100 M100 Y100 K100)
  * spot "PANTONE 185 C" (Separation, DeviceCMYK alt 0/91/76/0) overprinting a cyan patch
  * Helvetica not embedded (missing font)
page 2 (same size, no TrimBox): DeviceN [Black Orange] fill.
Document: PDF/X-4 declared in Info, GTS_PDFX output intent with embedded CMYK profile.
"""
import os, subprocess, sys, pikepdf

here = os.path.dirname(os.path.abspath(__file__))
fx = os.path.join(here, "fixtures")
ps = os.path.join(fx, "synthetic-preflight.ps")
raw = os.path.join(fx, "synthetic-raw.pdf")
out = os.path.join(fx, "synthetic-preflight.pdf")

def hexdata(n, f):
    return "".join(f(i) for i in range(n))

cmyk = "".join("%02x%02x%02x%02x" % ((x * 255 // 299), (y * 255 // 199), 64, 0) for y in range(200) for x in range(300))
rgb = "".join("%02x%02x%02x" % (x * 2, 255 - y * 2, 128) for y in range(100) for x in range(100))
gray = "".join("%02x" % ((x + y) % 256) for y in range(150) for x in range(150))

PS = f"""%!PS-Adobe-3.0
<< /PageSize [320 440] >> setpagedevice
/Helvetica findfont 8 scalefont setfont
% --- page 1 ---
gsave 20 380 translate 72 48 scale
300 200 8 [300 0 0 -200 0 200] currentfile /ASCIIHexDecode filter false 4 colorimage
{cmyk}>
grestore
gsave 120 300 translate 144 144 scale
100 100 8 [100 0 0 -100 0 100] currentfile /ASCIIHexDecode filter false 3 colorimage
{rgb}>
grestore
gsave 20 290 translate 72 72 scale
150 150 8 [150 0 0 -150 0 150] currentfile /ASCIIHexDecode filter image
{gray}>
grestore
% strokes
0 0 0 1 setcmykcolor
0.1 setlinewidth 20 270 moveto 300 270 lineto stroke
0 setlinewidth 20 260 moveto 300 260 lineto stroke
1 setlinewidth 20 250 moveto 300 250 lineto stroke
% rich black rect and small rich black text
0.6 0.4 0.4 1 setcmykcolor 20 200 80 40 rectfill
0.5 0.5 0.5 1 setcmykcolor 120 220 moveto (Rich black 8pt text) show
% 400% TAC patch
1 1 1 1 setcmykcolor 220 200 60 40 rectfill
% cyan patch with overprinting spot on top (half overlap)
1 0 0 0 setcmykcolor 20 100 120 60 rectfill
[/Separation (PANTONE 185 C) /DeviceCMYK {{dup 0 exch dup 0.91 mul exch 0.76 mul 0}}] setcolorspace
true setoverprint
1 setcolor 80 120 120 60 rectfill
false setoverprint
showpage
% --- page 2 ---
[/DeviceN [/Black /Orange] /DeviceCMYK {{ /o exch def /k exch def 0 o 0.42 mul o 0.93 mul k }}] setcolorspace
0.3 1 setcolor 40 40 240 360 rectfill
showpage
"""
open(ps, "w").write(PS)
subprocess.run(["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=pdfwrite", "-dEmbedAllFonts=false",
                "-dSubsetFonts=true", "-dCompatibilityLevel=1.6", "-dAutoFilterColorImages=false",
                "-dColorImageFilter=/FlateEncode", "-dAutoFilterGrayImages=false", "-dGrayImageFilter=/FlateEncode",
                "-dDownsampleColorImages=false", "-dDownsampleGrayImages=false", "-dColorConversionStrategy=/LeaveColorUnchanged",
                "-sOutputFile=" + raw, ps], check=True)

pdf = pikepdf.open(raw)
for i, pg in enumerate(pdf.pages):
    pg.obj.MediaBox = pikepdf.Array([0, 0, 320, 440])
    pg.obj.BleedBox = pikepdf.Array([9, 9, 311, 431])
    if i == 0:
        pg.obj.TrimBox = pikepdf.Array([10, 10, 310, 430])
prof = open("/usr/share/color/icc/ghostscript/default_cmyk.icc", "rb").read()
icc = pikepdf.Stream(pdf, prof)
icc.N = 4
pdf.Root.OutputIntents = pikepdf.Array([pikepdf.Dictionary(
    Type=pikepdf.Name.OutputIntent, S=pikepdf.Name("/GTS_PDFX"),
    OutputConditionIdentifier=pikepdf.String("FOGRA39"), Info=pikepdf.String("Coated FOGRA39 (test)"),
    RegistryName=pikepdf.String("http://www.color.org"), DestOutputProfile=pdf.make_indirect(icc))])
with pdf.open_metadata(set_pikepdf_as_editor=False) as m:
    m["pdfxid:GTS_PDFXVersion"] = "PDF/X-4"
pdf.docinfo["/GTS_PDFXVersion"] = pikepdf.String("PDF/X-4")
pdf.docinfo["/Title"] = pikepdf.String("Synthetic preflight fixture")
pdf.save(out)
os.remove(raw); os.remove(ps)
print("wrote", out)
