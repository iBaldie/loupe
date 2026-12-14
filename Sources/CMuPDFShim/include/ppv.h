/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Copyright (c) 2026 Liam Baldwin */
/*
 * ppv.h - thin, exception-safe C shim over MuPDF for Loupe.
 * All MuPDF fz_try/fz_catch handling lives on the C side so Swift never
 * sees setjmp/longjmp. One ppv_doc owns one fz_context; callers must
 * serialise access to a ppv_doc (the Swift wrapper uses a lock).
 *
 */
#ifndef PPV_H
#define PPV_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ppv_doc ppv_doc;

#define PPV_MAX_PLATES 64
#define PPV_NAME_LEN 128

typedef struct {
	int count;                               /* number of plates (process first, then spots) */
	char names[PPV_MAX_PLATES][PPV_NAME_LEN];
	float cmyk[PPV_MAX_PLATES][4];           /* CMYK equivalent of 100% of the plate */
	float rgb[PPV_MAX_PLATES][3];            /* RGB equivalent of 100% of the plate */
	int is_process[PPV_MAX_PLATES];
} ppv_plates;

typedef struct {
	int width, height, n;    /* n == plates.count, no alpha */
	ptrdiff_t stride;
	unsigned char *samples;  /* malloc'ed, free with ppv_free_raster; 0 = no ink, 255 = 100% */
	float dpi;
	float page_w_pt, page_h_pt; /* MediaBox size of the rendered area in points */
} ppv_raster;

const char *ppv_mupdf_version(void);

/* Accessors so Swift does not need to index fixed-size C arrays. */
const char *ppv_plate_name(const ppv_plates *p, int i);
float ppv_plate_cmyk(const ppv_plates *p, int i, int c);
float ppv_plate_rgb(const ppv_plates *p, int i, int c);
int ppv_plate_is_process(const ppv_plates *p, int i);

ppv_doc *ppv_open(const char *path, char *err, int errlen);
void ppv_close(ppv_doc *d);
int ppv_page_count(ppv_doc *d);

/* Whole-document preflight analysis as a UTF-8 JSON string (free with ppv_free). */
char *ppv_analyze_json(ppv_doc *d, float hairline_pt, float tac_limit, float coverage_dpi, char *err, int errlen);
void ppv_free(void *p);

/* Render one page (0-based) of the MediaBox into a CMYK+spots raster with
 * overprint simulation. Returns 0 on success. */
int ppv_render_separations(ppv_doc *d, int page, float dpi, ppv_plates *plates, ppv_raster *out, char *err, int errlen);
void ppv_free_raster(ppv_raster *r);

/* Box editing (box is "MediaBox", "CropBox", "BleedBox", "TrimBox" or "ArtBox"),
 * rect in PDF user space points. page < 0 means every page. */
int ppv_set_box(ppv_doc *d, int page, const char *box, float x0, float y0, float x1, float y1, char *err, int errlen);
/* Save. incremental=1 appends an update section (path must be the file the doc was opened from). */
int ppv_save(ppv_doc *d, const char *path, int incremental, char *err, int errlen);

/* Effective /Rotate of a page (0, 90, 180, 270). -1 on error. */
int ppv_page_rotation(ppv_doc *d, int page);

/* Page arranging. One item per page of the NEW document, in order:
 * src 0 = a page of main_path, src k>0 = a page of extra_paths[k-1]; page is 0-based; rotate is a
 * clockwise delta in degrees (multiple of 90) added to the page's own rotation.
 * Writes a complete new file to out_path; main_path and the extras are only read, and out_path must differ from all of them.
 * Pages from other files are grafted (resources are copied). Tagged-PDF structure is dropped (it cannot survive a reorder). */
typedef struct { int src; int page; int rotate; } ppv_arrange_item;
int ppv_arrange(const char *main_path, const char **extra_paths, int n_extra,
                const ppv_arrange_item *items, int n_items, const char *out_path, char *err, int errlen);

/* ---- Editing (phase 2). All of these change the document in memory only; save with ppv_save_new. ---- */

/* A colour: kind 0 = gray (v[0] 0..1 black-ink fraction is NOT used: v[0] is the gray level, 1 = white),
 * 1 = RGB (0..1), 2 = CMYK (0..1), 3 = spot (name, v[0..3] = its CMYK alternate, tint = 1 unless set). */
typedef struct { int kind; float v[4]; float tint; const char *name; } ppv_colour;

/* Swap every use of `from` for `to` (page < 0 = every page), through MuPDF's colour filter.
 * CMYK/RGB/gray match within `tol` per channel (0..1). *changed = uses rewritten. */
int ppv_swap_colour(ppv_doc *d, int page, const ppv_colour *from, const ppv_colour *to, float tol, int *changed, char *err, int errlen);

/* Convert RGB, gray, ICC and Lab colour (and images, shadings) to CMYK. keep_spots: leave Separation/DeviceN alone.
 * neutral_to_k: gray and R=G=B become K only. images: also convert images. */
int ppv_convert_cmyk(ppv_doc *d, int page, int keep_spots, int neutral_to_k, int images, int *changed, int *images_changed, char *err, int errlen);

/* Find/replace text inside single text-showing operators. apply = 0: report only. fallbacks: lines of
 * "FontName\tpath\tfaceIndex\n" naming an installed font file to take missing glyphs from. keep_in_place: the rest of
 * the line keeps its position. Returns a UTF-8 JSON report (free with ppv_free), NULL on error. */
char *ppv_text_replace(ppv_doc *d, int page, const char *find, const char *repl, const char *fallbacks, int keep_in_place, int apply, char *err, int errlen);

/* Every painted object on a page in paint order, as JSON:
 * [{"i":0,"kind":"fill|stroke|fillstroke|text|image|form|shading","bbox":[x0,y0,x1,y1],"fill":"…","stroke":"…","text":"…"}]
 * bbox in PDF user space of the page. Free with ppv_free. */
char *ppv_list_objects(ppv_doc *d, int page, char *err, int errlen);

/* Recolour one object (index from ppv_list_objects): which = 0 fill, 1 stroke. */
int ppv_recolour_object(ppv_doc *d, int page, int index, int which, const ppv_colour *to, char *err, int errlen);

/* Move one object (index from ppv_list_objects) by dx, dy PDF points in page space. Paths, images and forms are wrapped
 * in q <cm> … Q; a text run is lifted out of its text object (ET q <cm> BT <Tm> … ET Q BT <Tm>) so the rest of the
 * text keeps its place. Shadings and clipping paths can't be moved. */
int ppv_move_object(ppv_doc *d, int page, int index, float dx, float dy, char *err, int errlen);
/* Inline editing: applies a page-space matrix [a b c d e f] to one object (resize = scale about an anchor,
 * move = translate). The same rules as ppv_move_object: paths, images and text (scaled as a whole). */
int ppv_transform_object(ppv_doc *d, int page, int index, float a, float b, float c, float dd, float e, float f, char *err, int errlen);

/* Replace the whole text of one text object (index from ppv_list_objects) with `text`, using the same glyph and
 * font-fallback logic as ppv_text_replace (fallbacks, apply = 0 report only). Returns the same JSON report. */
char *ppv_text_set_object(ppv_doc *d, int page, int index, const char *text, const char *fallbacks, int apply, char *err, int errlen);

/* Save as a complete new file (garbage-collected, new streams compressed). Never incremental. */
int ppv_save_new(ppv_doc *d, const char *path, char *err, int errlen);

#ifdef __cplusplus
}
#endif
#endif
