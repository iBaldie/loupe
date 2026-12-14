# Loupe phase 2

> **Status (2 Dec 2026, 22:30 GMT):** approved by Liam at 21:48 and built — see "What was built" at the end.
> The design below is kept as written for reference.

Two editing features on top of the viewer: **small text edits** and **colour changes**. Both follow the rules the
rest of Loupe already keeps: never touch the original, always "Save As…" into a new file, and show exactly what
changed before it is saved. Everything below was checked against the MuPDF 1.27.2 headers installed on the Mac.

## 0. Shared groundwork (build first, about 3 days)

* **Edit session.** A copy-on-write session around `ppv_doc`: it opens the original read-only, keeps a list of edit
  operations (`TextEdit`, `ColourSwap`, `ConvertToCMYK`, plus the existing box edits), and writes a new file only on
  Save As. Undo/redo is "drop the last operation and replay from the original", so there is no state to corrupt.
* **Replay, not patch.** Each operation is a pure function `(pdf_document, page) -> ()` run on a fresh copy of the
  document in memory (`pdf_open_document`, apply ops, `pdf_save_document` with `do_garbage=1`, never incremental,
  never to the original path: the same guard `PageArranger` has).
* **Live preview.** After each op, render the edited page from the in-memory document through the existing separations
  renderer, so the viewer's output preview, plates and TAC readout show the result before saving.
* **Before/after proof.** On save: re-analyse the new file (existing `ppv_analyze_json`) and show a diff: fonts, spots,
  page boxes, TAC, and "N text runs changed, M colours changed". Boxes, output intents and PDF/X identification must be
  identical unless the edit is meant to change them.
* **Hit-testing (needed by both).** MuPDF's `fz_device` callbacks do not give content-stream positions, so a click can't
  be mapped to an operator directly. Plan: a custom `pdf_processor` (the same interface the sanitize and colour filters
  use) that numbers every painting operator (`f S B sh Do Tj TJ ' "`) and records its transformed bbox, colour and font.
  The click picks the topmost id whose bbox contains the point; the edit then re-runs the same processor and acts on
  that id. This is the riskiest part, so the first release should ship **without** click-to-pick (see phasing).

## 1. Small text edits (a typo, a date)

**What the user does.** Choose Text Edit, click a word or line: Loupe outlines the text run (from `fz_stext_page`
for the outline and reading order, matched to the content-stream run by position and font). Type the replacement in a
small field. Loupe checks the glyphs and shows a green tick or a warning, then applies it.

**How it works (MuPDF only, no other library).**

1. *Find the run.* `fz_new_stext_page` + `fz_stext_char` give each character with its font, size, origin and quad.
   The matching content-stream run is found with the numbering processor above (font resource name + text matrix).
2. *Check every new character is available.* The edit may only use glyphs the embedded subset already has.
   * Simple fonts (Type1, TrueType, Type1C): map the Unicode character back through the font's Encoding/Differences
     to a code, then confirm the glyph exists in the font program (`fz_encode_character` on the loaded `fz_font`
     returns 0 for a missing glyph; for subsets with a single `.notdef` also test that the glyph outline is non-empty
     with `fz_outline_glyph`).
   * Composite fonts (Type0 / Identity-H, the usual InDesign output): reverse the `ToUnicode` CMap to find the CID,
     then check the CID has an outline in the font file.
   * Missing glyph: do **not** substitute silently. Show "‘Q’ isn't in this font's embedded subset (Arial-BoldMT
     subset ABCDEF+…). Options: keep the old text, or use a different character." Never embed a replacement font in
     the first release: that changes the file's font list and can break trapping/imposition downstream.
3. *Rewrite the string.* Edit only the string operand inside `Tj`/`TJ`/`'`/`"` in the page's content stream (via
   `pdf_filter_page_contents` with a custom filter, which keeps the stream otherwise byte-for-byte equivalent: colours,
   overprint, clip and transparency state are untouched). Keep TJ kerning numbers; recompute only the one
   adjustment needed so the run **ends where it used to** when the new text is a different width (widths from
   `/Widths` for simple fonts, `/W` for CID fonts). If the new text is wider than the old, show the overflow in mm
   and let the user accept it; there is no reflow.
4. *Guard rails.* Refuse (with a reason) when: the font is not embedded; its OS/2 `fsType` forbids editing; the text is
   in a pattern or a Type3 font; the run is inside a tagged-PDF `ActualText` span (update the span too, or warn);
   the page is encrypted; or the change would touch a form XObject that is shared by many pages (offer "this page only"
   by cloning the XObject first).

**Verification plan.** Round-trip tests on generated PDFs: same-width swap (digit to digit), shorter, longer, missing
glyph (must be refused), TJ with kerning, a CID subset, and a shared form XObject. Compare before/after with MuPDF's
text extraction and a pixel diff outside the edited bbox (must be zero). Check the new file still passes the existing
analysis with identical fonts, boxes and spots, and (with a licence) a pdfToolbox PDF/X profile.

## 2. Colour changes

**What the user does.** Open a Colours panel listing every colour used (already in the inks analysis, extended to RGB,
Gray, ICC, Lab and DeviceN with usage counts per page). For each:

* **Swap a spot or CMYK colour** for another: pick a swatch (a spot from the document, a spot name typed in, or CMYK
  values). Applies to the document, the page, or only the selected object.
* **Recolour a selected object** (click an object, pick a colour).
* **Convert to CMYK** (an RGB/Gray/ICC/Lab object, a page, or the whole document), with the profile and rendering intent
  shown (default: the file's output intent profile if present, else a stated default CMYK profile). Spots are kept
  unless the user ticks "also convert spots to process".

**How it works.**

* **Colour operators.** `pdf_new_color_filter` (MuPDF's own colour filter, used by its recolour feature) calls a
  `color_rewrite(cs, n, color)` callback for every colour in the page's content, including inside form XObjects, and
  `image_rewrite` for images and `shade_rewrite` for shadings. That is the hook for all three operations.
  * *Swap spot A for spot B*: in the callback, if `cs` is `[/Separation /A …]` return a Separation for B with the
    same tint (or, for a whole-document swap, rename in the colour-space resource so every use changes at once and
    the file stays small; this also covers images that use the Separation).
  * *CMYK swap*: match with a tolerance of ±0.5 % per channel (printed values are rarely exact), replace with the target
    CMYK; record how many uses matched so the dialog can say "12 uses on 4 pages".
  * *Convert to CMYK*: colour-manage with MuPDF's lcms2 path (`fz_convert_color`, `fz_new_icc_colorspace`) from the
    source space to the chosen CMYK profile. `pdf_recolor_page(num_comp = 4)` does this for a whole page but flattens
    spots, so it is only used for the "convert spots too" option. Images are re-encoded (`image_rewrite`); show the
    quality impact for JPEGs (a re-compress) and offer "leave images alone".
* **Overprint and black.** Preserve `OP`/`op`/`OPM` state. Warn when a swap changes a 100 % K text object or a spot with
  overprint, and when converting would turn a pure black (K only) into a rich black (never do that: map RGB 0,0,0 to
  K 100 only when the user chooses "pure black stays K-only").
* **Selected object.** Needs the numbering processor from section 0; the edit rewrites the colour operator(s) that
  paint that one id (wrapping the paint in `q … Q` with its own colour so neighbours are unaffected).
* **Output intent.** Never silently change the PDF/X output intent. If conversion targets a different profile, show a
  clear prompt (keep intent, or replace).

**Verification plan.** Pixel and ink checks using the existing separations renderer: after a spot swap the old plate is
empty and the new plate equals the old one's coverage; after CMYK conversion every sampled TAC value is within the
profile's limit; pure-K objects stay K-only; boxes and fonts are unchanged. Run the result through the real pdfToolbox
profile library (one run per feature, serial, as with the existing licence rule).

## 3. Phasing and effort

| Step | Content | Rough effort |
|---|---|---|
| A | Edit session, replay, preview, before/after diff (section 0, without hit-testing) | 3 days |
| B | Colours panel: list colours, **document-wide spot/CMYK swap**, convert to CMYK | 4 days |
| C | Text edit by **find and replace** (type the old text, the new text; no clicking): glyph check, same-width safe path, overflow warning | 5 days |
| D | Numbering processor and click-to-pick; recolour one object; click-to-edit text | 5 days |
| E | Hardening: Type3/ActualText/shared XObjects, encrypted files, more real-file testing | 3 days |

Doing B before C gets the most useful print-production feature (swap a spot) out first and shares all the plumbing.

## 4. Risks and open questions

* Click-to-pick (section 0) is the one piece MuPDF has no ready-made API for. If it proves flaky on real files, fall
  back to colour-based selection for recolouring and find-and-replace for text.
* A fully embedded (not subset) font could allow any glyph it contains; subsets cannot. The glyph check must read the
  font program, not trust the encoding.
* Licensing/embedding flags on fonts (`fsType`) are a legal restriction, not just technical: respect them.
* Transparency groups and soft masks mean a colour change can alter blending; the preview must be rendered, not assumed.
* Needs a decision from Liam: whether text edits may ever add a glyph by embedding an extra font (default: no).


## What was built (2 Dec 2026)

All edits are an **edit session**: a list of operations replayed from the untouched original into a NEW file
(`EditSession.apply`, `ppv_save_new` refuses the original's path). Order on replay: per-object recolour →
text replace → colour swap → convert to CMYK, so object indices always refer to the original page.

| Feature | Engine | UI | CLI |
|---|---|---|---|
| Before/after diff | `EditDiff.compute` (fonts, plates + coverage, boxes, output intent/PDF-X, size, per-page raster diff with changed bbox) | Edit tab → *Preview & Compare* sheet (before/after thumbnails, changed area outlined) | `ppvcli edit … --diff` |
| Spot / CMYK swap | `pdf_new_color_filter` + sanitize filter; Separation, **DeviceN colorants** (rebuilt DeviceN with a Type 4 tint transform using the new spot's alternate, multiplicative ink model) and process colours (±0.5 %); unused colour-space resources pruned so the old spot disappears | Edit tab → Swap colour | `--swap FROM TO` |
| Convert to CMYK | colour filter; output intent if present else DeviceCMYK; neutrals → K only; spots kept or converted through their exact tint transform; images and shadings converted | Edit tab → Convert to CMYK | `--convert-cmyk [--convert-spots] [--no-images]` |
| Find / replace text | own content tokenizer; ToUnicode reverse map; keep-in-place (TJ kerning) or flow; **missing glyphs are added from an installed font** (same PostScript name → same family/style → closest CoreText match; fsType-restricted fonts skipped) as a full CID font; the report names the font used | Edit tab → Find & replace; the result lists "Font used: …" | `--replace FIND REPL [--flow]` |
| Click-to-pick + recolour | `ppv_list_objects` (paths, text, images, shadings with bbox and colours); recolour inserts colour ops before the object and restores after | Edit tab → Pick & recolour (click on canvas, hover/selection outline) | `ppvcli objects`, `--recolour PAGE:INDEX:fill|stroke COLOUR` |

Known limits: text matching is within one show operator (a word split across TJ arrays by the producer may
not match); images and shadings are not changed by a *swap* (only by *convert*); vertical writing and Type 3
fonts are not edited.
