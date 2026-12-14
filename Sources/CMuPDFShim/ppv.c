/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Copyright (c) 2026 Liam Baldwin */
/*
 * ppv.c - MuPDF shim for Loupe.
 * Provides: separations rendering (CMYK + spot channels, overprint simulated),
 * preflight analysis (boxes, fonts, images, spots, hairlines, rich black,
 * overprint usage, ink coverage / TAC, output intents, PDF/X) as JSON,
 * and page-box editing with incremental save.
 *
 */
#include "ppv.h"
#include <mupdf/fitz.h>
#include <mupdf/pdf.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <math.h>

#include "ppv_internal.h"

void ppv_seterr(char *err, int errlen, const char *msg)
{
	if (err && errlen > 0) {
		strncpy(err, msg ? msg : "unknown error", (size_t)errlen - 1);
		err[errlen - 1] = 0;
	}
}
#define seterr ppv_seterr

static void quiet_warning(void *user, const char *message) { (void)user; (void)message; }

const char *ppv_mupdf_version(void) { return FZ_VERSION; }

const char *ppv_plate_name(const ppv_plates *p, int i) { return (i >= 0 && i < p->count) ? p->names[i] : ""; }
float ppv_plate_cmyk(const ppv_plates *p, int i, int c) { return (i >= 0 && i < p->count && c >= 0 && c < 4) ? p->cmyk[i][c] : 0; }
float ppv_plate_rgb(const ppv_plates *p, int i, int c) { return (i >= 0 && i < p->count && c >= 0 && c < 3) ? p->rgb[i][c] : 0; }
int ppv_plate_is_process(const ppv_plates *p, int i) { return (i >= 0 && i < p->count) ? p->is_process[i] : 0; }

ppv_doc *ppv_open(const char *path, char *err, int errlen)
{
	fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
	ppv_doc *d;
	if (!ctx) { seterr(err, errlen, "cannot create MuPDF context"); return NULL; }
	fz_set_warning_callback(ctx, quiet_warning, NULL);
	d = calloc(1, sizeof *d);
	d->ctx = ctx;
	fz_try(ctx) {
		fz_register_document_handlers(ctx);
		d->doc = fz_open_document(ctx, path);
		d->pdf = pdf_specifics(ctx, d->doc);
		if (!d->pdf)
			fz_throw(ctx, FZ_ERROR_GENERIC, "not a PDF document");
	}
	fz_catch(ctx) {
		seterr(err, errlen, fz_caught_message(ctx));
		fz_drop_document(ctx, d->doc);
		fz_drop_context(ctx);
		free(d);
		return NULL;
	}
	d->path = strdup(path);
	return d;
}

void ppv_close(ppv_doc *d)
{
	if (!d) return;
	fz_drop_document(d->ctx, d->doc);
	fz_drop_context(d->ctx);
	free(d->path);
	free(d);
}

int ppv_page_count(ppv_doc *d)
{
	int n = 0;
	fz_try(d->ctx) n = fz_count_pages(d->ctx, d->doc);
	fz_catch(d->ctx) n = 0;
	return n;
}

void ppv_free(void *p) { free(p); }

void ppv_free_raster(ppv_raster *r)
{
	if (r && r->samples) { free(r->samples); r->samples = NULL; }
}

/* ------------------------------------------------------------------ */
/* Separations                                                         */

static const char *process_names[4] = { "Cyan", "Magenta", "Yellow", "Black" };

static int is_process_name(const char *n)
{
	int i;
	if (!n) return 0;
	for (i = 0; i < 4; i++) if (!strcmp(n, process_names[i])) return 1;
	return 0;
}

/* Page separations with every true spot set to SPOT behaviour. Caller drops. */
static fz_separations *page_seps(fz_context *ctx, fz_page *page)
{
	fz_separations *seps = fz_page_separations(ctx, page);
	int i, n;
	if (!seps) return NULL;
	n = fz_count_separations(ctx, seps);
	for (i = 0; i < n; i++) {
		const char *name = fz_separation_name(ctx, seps, i);
		if (!name || is_process_name(name) || !strcmp(name, "All") || !strcmp(name, "None"))
			fz_set_separation_behavior(ctx, seps, i, FZ_SEPARATION_COMPOSITE);
		else
			fz_set_separation_behavior(ctx, seps, i, FZ_SEPARATION_SPOT);
	}
	return seps;
}

static void fill_plates(fz_context *ctx, fz_separations *seps, ppv_plates *pl)
{
	int i, n;
	memset(pl, 0, sizeof *pl);
	for (i = 0; i < 4; i++) {
		float src[4] = { 0, 0, 0, 0 }, dst[FZ_MAX_COLORS] = { 0 };
		src[i] = 1;
		strncpy(pl->names[i], process_names[i], PPV_NAME_LEN - 1);
		pl->cmyk[i][i] = 1;
		fz_convert_color(ctx, fz_device_cmyk(ctx), src, fz_device_rgb(ctx), dst, NULL, fz_default_color_params);
		pl->rgb[i][0] = dst[0]; pl->rgb[i][1] = dst[1]; pl->rgb[i][2] = dst[2];
		pl->is_process[i] = 1;
	}
	pl->count = 4;
	if (!seps) return;
	n = fz_count_separations(ctx, seps);
	for (i = 0; i < n && pl->count < PPV_MAX_PLATES; i++) {
		float c[FZ_MAX_COLORS] = { 0 }, r[FZ_MAX_COLORS] = { 0 };
		const char *name;
		if (fz_separation_current_behavior(ctx, seps, i) != FZ_SEPARATION_SPOT)
			continue;
		name = fz_separation_name(ctx, seps, i);
		strncpy(pl->names[pl->count], name ? name : "?", PPV_NAME_LEN - 1);
		fz_separation_equivalent(ctx, seps, i, fz_device_cmyk(ctx), c, NULL, fz_default_color_params);
		fz_separation_equivalent(ctx, seps, i, fz_device_rgb(ctx), r, NULL, fz_default_color_params);
		memcpy(pl->cmyk[pl->count], c, 4 * sizeof(float));
		memcpy(pl->rgb[pl->count], r, 3 * sizeof(float));
		pl->is_process[pl->count] = 0;
		pl->count++;
	}
}

static fz_pixmap *render_seps_pix(fz_context *ctx, fz_page *page, float dpi, fz_separations *seps, fz_rect *media_out)
{
	fz_matrix ctm = fz_scale(dpi / 72.0f, dpi / 72.0f);
	fz_rect r = fz_bound_page_box(ctx, page, FZ_MEDIA_BOX);
	fz_rect tr = fz_transform_rect(r, ctm);
	fz_irect ir;
	/* Like Ghostscript: pixel size = page size rounded to the nearest pixel (a sliver
	 * row/column from rounding outwards would pick up anti-aliased edge artwork). */
	ir.x0 = (int)floorf(tr.x0 + 0.5f); ir.y0 = (int)floorf(tr.y0 + 0.5f);
	ir.x1 = ir.x0 + (int)floorf(tr.x1 - tr.x0 + 0.5f); ir.y1 = ir.y0 + (int)floorf(tr.y1 - tr.y0 + 0.5f);
	if (ir.x1 <= ir.x0) ir.x1 = ir.x0 + 1;
	if (ir.y1 <= ir.y0) ir.y1 = ir.y0 + 1;
	fz_pixmap *pix = fz_new_pixmap_with_bbox(ctx, fz_device_cmyk(ctx), ir, seps, 0);
	fz_device *dev = NULL;
	fz_path *path = NULL;
	if (media_out) *media_out = r;
	fz_var(dev);
	fz_var(path);
	fz_try(ctx) {
		fz_clear_pixmap(ctx, pix);
		dev = fz_new_draw_device(ctx, fz_identity, pix);
		/* Clip to the MediaBox like a RIP does (MuPDF does not clip page content itself). */
		path = fz_new_path(ctx);
		fz_rectto(ctx, path, r.x0, r.y0, r.x1, r.y1);
		fz_clip_path(ctx, dev, path, 0, ctm, fz_infinite_rect);
		fz_run_page(ctx, page, dev, ctm, NULL);
		fz_pop_clip(ctx, dev);
		fz_close_device(ctx, dev);
	}
	fz_always(ctx) {
		fz_drop_device(ctx, dev);
		fz_drop_path(ctx, path);
	}
	fz_catch(ctx) {
		fz_drop_pixmap(ctx, pix);
		fz_rethrow(ctx);
	}
	return pix;
}

int ppv_render_separations(ppv_doc *d, int pageno, float dpi, ppv_plates *plates, ppv_raster *out, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	fz_page *page = NULL;
	fz_separations *seps = NULL;
	fz_pixmap *pix = NULL;
	int rc = 0;
	memset(out, 0, sizeof *out);
	fz_var(page); fz_var(seps); fz_var(pix);
	fz_try(ctx) {
		int w, h, n, y;
		ptrdiff_t stride;
		unsigned char *s;
		fz_rect media;
		page = fz_load_page(ctx, d->doc, pageno);
		seps = page_seps(ctx, page);
		fill_plates(ctx, seps, plates);
		pix = render_seps_pix(ctx, page, dpi, seps, &media);
		w = fz_pixmap_width(ctx, pix);
		h = fz_pixmap_height(ctx, pix);
		n = fz_pixmap_components(ctx, pix);
		stride = fz_pixmap_stride(ctx, pix);
		s = fz_pixmap_samples(ctx, pix);
		if (n != plates->count)
			fz_throw(ctx, FZ_ERROR_GENERIC, "plate count mismatch (%d channels vs %d plates)", n, plates->count);
		out->width = w; out->height = h; out->n = n;
		out->stride = (ptrdiff_t)w * n;
		out->dpi = dpi;
		out->page_w_pt = media.x1 - media.x0;
		out->page_h_pt = media.y1 - media.y0;
		out->samples = malloc((size_t)out->stride * (size_t)(h > 0 ? h : 1));
		if (!out->samples) fz_throw(ctx, FZ_ERROR_GENERIC, "out of memory");
		for (y = 0; y < h; y++)
			memcpy(out->samples + (size_t)y * out->stride, s + (size_t)y * stride, (size_t)out->stride);
	}
	fz_always(ctx) {
		fz_drop_pixmap(ctx, pix);
		fz_drop_separations(ctx, seps);
		fz_drop_page(ctx, page);
	}
	fz_catch(ctx) {
		seterr(err, errlen, fz_caught_message(ctx));
		ppv_free_raster(out);
		rc = -1;
	}
	return rc;
}

/* ------------------------------------------------------------------ */
/* JSON helpers                                                        */

static void jraw(fz_context *ctx, fz_buffer *b, const char *s) { fz_append_string(ctx, b, s); }

static void jnum(fz_context *ctx, fz_buffer *b, double v)
{
	char tmp[64];
	if (!isfinite(v)) v = 0;
	snprintf(tmp, sizeof tmp, "%.6g", v);
	fz_append_string(ctx, b, tmp);
}

static void jint(fz_context *ctx, fz_buffer *b, long v)
{
	char tmp[32];
	snprintf(tmp, sizeof tmp, "%ld", v);
	fz_append_string(ctx, b, tmp);
}

static void jstr(fz_context *ctx, fz_buffer *b, const char *s)
{
	const unsigned char *p = (const unsigned char *)(s ? s : "");
	char tmp[8];
	fz_append_byte(ctx, b, '"');
	for (; *p; p++) {
		unsigned c = *p;
		if (c == '"' || c == '\\') { fz_append_byte(ctx, b, '\\'); fz_append_byte(ctx, b, (int)c); }
		else if (c < 0x20 || c >= 0x7f) { snprintf(tmp, sizeof tmp, "\\u%04x", c); fz_append_string(ctx, b, tmp); }
		else fz_append_byte(ctx, b, (int)c);
	}
	fz_append_byte(ctx, b, '"');
}

static void jbool(fz_context *ctx, fz_buffer *b, int v) { jraw(ctx, b, v ? "true" : "false"); }

static void jrect(fz_context *ctx, fz_buffer *b, fz_rect r)
{
	jraw(ctx, b, "["); jnum(ctx, b, r.x0); jraw(ctx, b, ","); jnum(ctx, b, r.y0); jraw(ctx, b, ",");
	jnum(ctx, b, r.x1); jraw(ctx, b, ","); jnum(ctx, b, r.y1); jraw(ctx, b, "]");
}

static void jsep(fz_context *ctx, fz_buffer *b, int *first) { if (!*first) jraw(ctx, b, ","); *first = 0; }

/* ------------------------------------------------------------------ */
/* Analysis device                                                     */

#define MAX_LIST 200

typedef struct {
	fz_device super;
	fz_buffer *hair, *rich, *images;
	int nhair, nrich, nimages, nop_fill, nop_stroke;
	int fh, fr, fi;
	float hairline_pt;
	fz_matrix to_pdf; /* fz page space -> PDF user space */
} ana_dev;

static int inks_of(fz_context *ctx, fz_colorspace *cs, const float *color, float cmyk[4], float *spot)
{
	int i, n;
	memset(cmyk, 0, 4 * sizeof(float));
	*spot = 0;
	if (!cs || !color) return 0;
	n = fz_colorspace_n(ctx, cs);
	switch (fz_colorspace_type(ctx, cs)) {
	case FZ_COLORSPACE_CMYK:
		for (i = 0; i < 4; i++) cmyk[i] = color[i];
		return 1;
	case FZ_COLORSPACE_SEPARATION:
		for (i = 0; i < n; i++) {
			const char *name = fz_colorspace_colorant(ctx, cs, i);
			int k;
			if (!name) continue;
			if (!strcmp(name, "All")) { for (k = 0; k < 4; k++) cmyk[k] += color[i]; continue; }
			if (!strcmp(name, "None")) continue;
			for (k = 0; k < 4; k++) if (!strcmp(name, process_names[k])) break;
			if (k < 4) cmyk[k] += color[i]; else *spot += color[i];
		}
		return 1;
	default:
		return 0;
	}
}

static void check_rich(fz_context *ctx, ana_dev *a, const char *kind, fz_colorspace *cs, const float *color, fz_rect bbox, float size)
{
	float c[4], spot;
	if (!inks_of(ctx, cs, color, c, &spot)) return;
	if (c[3] >= 0.95f && (c[0] + c[1] + c[2] + spot) >= 0.10f) {
		a->nrich++;
		if (a->nrich <= MAX_LIST) {
			jsep(ctx, a->rich, &a->fr);
			jraw(ctx, a->rich, "{\"kind\":"); jstr(ctx, a->rich, kind);
			jraw(ctx, a->rich, ",\"cmyk\":["); jnum(ctx, a->rich, c[0] * 100); jraw(ctx, a->rich, ",");
			jnum(ctx, a->rich, c[1] * 100); jraw(ctx, a->rich, ","); jnum(ctx, a->rich, c[2] * 100);
			jraw(ctx, a->rich, ","); jnum(ctx, a->rich, c[3] * 100); jraw(ctx, a->rich, "],\"spot\":");
			jnum(ctx, a->rich, spot * 100);
			jraw(ctx, a->rich, ",\"size\":"); jnum(ctx, a->rich, size);
			jraw(ctx, a->rich, ",\"bbox\":"); jrect(ctx, a->rich, fz_transform_rect(bbox, a->to_pdf));
			jraw(ctx, a->rich, "}");
		}
	}
}

static void check_hair(fz_context *ctx, ana_dev *a, const char *kind, const fz_stroke_state *st, fz_matrix ctm, fz_rect bbox)
{
	float w = st ? st->linewidth * fz_matrix_expansion(ctm) : 0;
	if (w < a->hairline_pt) {
		a->nhair++;
		if (a->nhair <= MAX_LIST) {
			jsep(ctx, a->hair, &a->fh);
			jraw(ctx, a->hair, "{\"kind\":"); jstr(ctx, a->hair, kind);
			jraw(ctx, a->hair, ",\"width\":"); jnum(ctx, a->hair, w);
			jraw(ctx, a->hair, ",\"bbox\":"); jrect(ctx, a->hair, fz_transform_rect(bbox, a->to_pdf));
			jraw(ctx, a->hair, "}");
		}
	}
}

static float text_size(fz_context *ctx, const fz_text *text, fz_matrix ctm)
{
	float best = 0;
	fz_text_span *span;
	(void)ctx;
	for (span = text->head; span; span = span->next) {
		float s = fz_matrix_expansion(fz_concat(span->trm, ctm));
		if (s > best) best = s;
	}
	return best;
}

static void a_fill_path(fz_context *ctx, fz_device *dev, const fz_path *path, int eo, fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)eo; (void)alpha;
	if (cp.op) a->nop_fill++;
	check_rich(ctx, a, "fill", cs, color, fz_bound_path(ctx, path, NULL, ctm), 0);
}

static void a_stroke_path(fz_context *ctx, fz_device *dev, const fz_path *path, const fz_stroke_state *st, fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)alpha;
	fz_rect bb = fz_bound_path(ctx, path, st, ctm);
	if (cp.op) a->nop_stroke++;
	check_hair(ctx, a, "stroke", st, ctm, bb);
	check_rich(ctx, a, "stroke", cs, color, bb, st ? st->linewidth * fz_matrix_expansion(ctm) : 0);
}

static void a_fill_text(fz_context *ctx, fz_device *dev, const fz_text *text, fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)alpha;
	if (cp.op) a->nop_fill++;
	check_rich(ctx, a, "text", cs, color, fz_bound_text(ctx, text, NULL, ctm), text_size(ctx, text, ctm));
}

static void a_stroke_text(fz_context *ctx, fz_device *dev, const fz_text *text, const fz_stroke_state *st, fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)alpha;
	fz_rect bb = fz_bound_text(ctx, text, st, ctm);
	if (cp.op) a->nop_stroke++;
	check_hair(ctx, a, "text stroke", st, ctm, bb);
	check_rich(ctx, a, "text stroke", cs, color, bb, text_size(ctx, text, ctm));
}

static void emit_image(fz_context *ctx, ana_dev *a, fz_image *img, fz_matrix ctm, const char *csname, int is_mask)
{
	float wpt = sqrtf(ctm.a * ctm.a + ctm.b * ctm.b);
	float hpt = sqrtf(ctm.c * ctm.c + ctm.d * ctm.d);
	float px = wpt > 0 ? img->w / (wpt / 72.0f) : 0;
	float py = hpt > 0 ? img->h / (hpt / 72.0f) : 0;
	a->nimages++;
	if (a->nimages > MAX_LIST) return;
	jsep(ctx, a->images, &a->fi);
	jraw(ctx, a->images, "{\"index\":"); jint(ctx, a->images, a->nimages);
	jraw(ctx, a->images, ",\"width\":"); jint(ctx, a->images, img->w);
	jraw(ctx, a->images, ",\"height\":"); jint(ctx, a->images, img->h);
	jraw(ctx, a->images, ",\"bpc\":"); jint(ctx, a->images, img->bpc);
	jraw(ctx, a->images, ",\"components\":"); jint(ctx, a->images, img->n);
	jraw(ctx, a->images, ",\"colorSpace\":"); jstr(ctx, a->images, csname);
	jraw(ctx, a->images, ",\"isMask\":"); jbool(ctx, a->images, is_mask);
	jraw(ctx, a->images, ",\"hasSoftMask\":"); jbool(ctx, a->images, img->mask != NULL);
	jraw(ctx, a->images, ",\"widthPt\":"); jnum(ctx, a->images, wpt);
	jraw(ctx, a->images, ",\"heightPt\":"); jnum(ctx, a->images, hpt);
	jraw(ctx, a->images, ",\"ppiX\":"); jnum(ctx, a->images, px);
	jraw(ctx, a->images, ",\"ppiY\":"); jnum(ctx, a->images, py);
	jraw(ctx, a->images, ",\"bbox\":"); jrect(ctx, a->images, fz_transform_rect(fz_transform_rect(fz_unit_rect, ctm), a->to_pdf));
	jraw(ctx, a->images, "}");
}

static void a_fill_image(fz_context *ctx, fz_device *dev, fz_image *img, fz_matrix ctm, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)alpha; (void)cp;
	emit_image(ctx, a, img, ctm, img->colorspace ? fz_colorspace_name(ctx, img->colorspace) : "None", 0);
}

static void a_fill_image_mask(fz_context *ctx, fz_device *dev, fz_image *img, fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params cp)
{
	ana_dev *a = (ana_dev *)dev; (void)alpha;
	if (cp.op) a->nop_fill++;
	emit_image(ctx, a, img, ctm, "ImageMask", 1);
	check_rich(ctx, a, "image mask", cs, color, fz_transform_rect(fz_unit_rect, ctm), 0);
}

/* ------------------------------------------------------------------ */
/* Resource walk: fonts and colour spaces                              */

typedef struct {
	int *nums; int len, cap;
} numset;

static int numset_add(numset *s, int num)
{
	int i;
	if (num <= 0) return 1;
	for (i = 0; i < s->len; i++) if (s->nums[i] == num) return 0;
	if (s->len == s->cap) {
		s->cap = s->cap ? s->cap * 2 : 32;
		s->nums = realloc(s->nums, (size_t)s->cap * sizeof(int));
	}
	s->nums[s->len++] = num;
	return 1;
}

typedef struct {
	char name[PPV_NAME_LEN];
	char cstype[32];
	char alternate[64];
} spot_alt;

typedef struct {
	spot_alt items[PPV_MAX_PLATES];
	int count;
} spot_alts;

static void note_alt(spot_alts *sa, const char *name, const char *cstype, const char *alt)
{
	int i;
	if (!name || !*name || is_process_name(name) || !strcmp(name, "All") || !strcmp(name, "None")) return;
	for (i = 0; i < sa->count; i++) if (!strcmp(sa->items[i].name, name)) return;
	if (sa->count >= PPV_MAX_PLATES) return;
	strncpy(sa->items[sa->count].name, name, PPV_NAME_LEN - 1);
	strncpy(sa->items[sa->count].cstype, cstype, 31);
	strncpy(sa->items[sa->count].alternate, alt, 63);
	sa->count++;
}

static const char *alt_name(fz_context *ctx, pdf_obj *alt)
{
	if (pdf_is_name(ctx, alt)) return pdf_to_name(ctx, alt);
	if (pdf_is_array(ctx, alt)) return pdf_to_name(ctx, pdf_array_get(ctx, alt, 0));
	return "?";
}

static void walk_colorspace(fz_context *ctx, pdf_obj *cs, spot_alts *sa)
{
	const char *kind;
	if (!pdf_is_array(ctx, cs)) return;
	kind = pdf_to_name(ctx, pdf_array_get(ctx, cs, 0));
	if (!strcmp(kind, "Separation")) {
		note_alt(sa, pdf_to_name(ctx, pdf_array_get(ctx, cs, 1)), "Separation", alt_name(ctx, pdf_array_get(ctx, cs, 2)));
	} else if (!strcmp(kind, "DeviceN")) {
		pdf_obj *names = pdf_array_get(ctx, cs, 1);
		int i, n = pdf_array_len(ctx, names);
		for (i = 0; i < n; i++)
			note_alt(sa, pdf_to_name(ctx, pdf_array_get(ctx, names, i)), "DeviceN", alt_name(ctx, pdf_array_get(ctx, cs, 2)));
	} else if (!strcmp(kind, "Indexed")) {
		walk_colorspace(ctx, pdf_array_get(ctx, cs, 1), sa);
	}
}

static int is_subset_name(const char *n)
{
	int i;
	if (!n || strlen(n) < 8 || n[6] != '+') return 0;
	for (i = 0; i < 6; i++) if (n[i] < 'A' || n[i] > 'Z') return 0;
	return 1;
}

static void emit_font(fz_context *ctx, fz_buffer *b, int *first, const char *resname, pdf_obj *font)
{
	const char *sub = pdf_dict_get_name(ctx, font, PDF_NAME(Subtype));
	const char *base = pdf_dict_get_name(ctx, font, PDF_NAME(BaseFont));
	pdf_obj *dfont = font, *desc, *ff1, *ff2, *ff3, *enc;
	const char *ff3sub = "", *type = sub, *dsub = "";
	char typebuf[64];
	int embedded, is_type3 = !strcmp(sub, "Type3");
	char encbuf[64];

	if (!strcmp(sub, "Type0")) {
		dfont = pdf_array_get(ctx, pdf_dict_get(ctx, font, PDF_NAME(DescendantFonts)), 0);
		dsub = pdf_dict_get_name(ctx, dfont, PDF_NAME(Subtype));
	}
	desc = pdf_dict_get(ctx, dfont, PDF_NAME(FontDescriptor));
	ff1 = pdf_dict_get(ctx, desc, PDF_NAME(FontFile));
	ff2 = pdf_dict_get(ctx, desc, PDF_NAME(FontFile2));
	ff3 = pdf_dict_get(ctx, desc, PDF_NAME(FontFile3));
	if (ff3) ff3sub = pdf_dict_get_name(ctx, ff3, PDF_NAME(Subtype));
	embedded = is_type3 || ff1 || ff2 || ff3;

	if (!strcmp(sub, "Type1") || !strcmp(sub, "MMType1")) {
		if (!strcmp(ff3sub, "Type1C")) type = "Type 1C";
		else if (!strcmp(ff3sub, "OpenType")) type = "Type 1C (OT)";
		else type = !strcmp(sub, "MMType1") ? "Type 1 (MM)" : "Type 1";
	} else if (!strcmp(sub, "TrueType")) {
		type = !strcmp(ff3sub, "OpenType") ? "TrueType (OT)" : "TrueType";
	} else if (is_type3) {
		type = "Type 3";
	} else if (!strcmp(sub, "Type0")) {
		if (!strcmp(dsub, "CIDFontType0"))
			type = !strcmp(ff3sub, "OpenType") ? "CID Type 0C (OT)" : (ff3 ? "CID Type 0C" : "CID Type 0");
		else if (!strcmp(dsub, "CIDFontType2"))
			type = !strcmp(ff3sub, "OpenType") ? "CID TrueType (OT)" : "CID TrueType";
		else { snprintf(typebuf, sizeof typebuf, "Type0/%s", dsub); type = typebuf; }
	}

	enc = pdf_dict_get(ctx, font, PDF_NAME(Encoding));
	if (pdf_is_name(ctx, enc)) snprintf(encbuf, sizeof encbuf, "%s", pdf_to_name(ctx, enc));
	else if (pdf_is_dict(ctx, enc)) {
		const char *be = pdf_dict_get_name(ctx, enc, PDF_NAME(BaseEncoding));
		snprintf(encbuf, sizeof encbuf, "%s", *be ? be : "Custom");
	} else if (pdf_is_stream(ctx, enc)) snprintf(encbuf, sizeof encbuf, "Embedded CMap");
	else snprintf(encbuf, sizeof encbuf, "Builtin");

	if (!*base) base = pdf_dict_get_name(ctx, font, PDF_NAME(Name));
	if (!*base) base = resname;

	jsep(ctx, b, first);
	jraw(ctx, b, "{\"resource\":"); jstr(ctx, b, resname);
	jraw(ctx, b, ",\"name\":"); jstr(ctx, b, base);
	jraw(ctx, b, ",\"type\":"); jstr(ctx, b, type);
	jraw(ctx, b, ",\"embedded\":"); jbool(ctx, b, embedded);
	jraw(ctx, b, ",\"subset\":"); jbool(ctx, b, embedded && is_subset_name(base));
	jraw(ctx, b, ",\"encoding\":"); jstr(ctx, b, encbuf);
	jraw(ctx, b, ",\"object\":"); jint(ctx, b, pdf_to_num(ctx, font));
	jraw(ctx, b, "}");
}

static void walk_resources(fz_context *ctx, pdf_obj *res, fz_buffer *fonts, int *ffirst, numset *seenfonts, numset *seenres, spot_alts *sa, int depth)
{
	pdf_obj *dict;
	int i, n;
	if (!res || depth > 32) return;
	if (pdf_is_indirect(ctx, res) && !numset_add(seenres, pdf_to_num(ctx, res))) return;

	dict = pdf_dict_get(ctx, res, PDF_NAME(Font));
	n = pdf_dict_len(ctx, dict);
	for (i = 0; i < n; i++) {
		pdf_obj *f = pdf_dict_get_val(ctx, dict, i);
		if (!pdf_is_dict(ctx, f)) continue;
		if (pdf_is_indirect(ctx, f) && !numset_add(seenfonts, pdf_to_num(ctx, f))) continue;
		emit_font(ctx, fonts, ffirst, pdf_to_name(ctx, pdf_dict_get_key(ctx, dict, i)), f);
		/* Type 3 glyph procedures may use further fonts */
		walk_resources(ctx, pdf_dict_get(ctx, f, PDF_NAME(Resources)), fonts, ffirst, seenfonts, seenres, sa, depth + 1);
	}

	dict = pdf_dict_get(ctx, res, PDF_NAME(ColorSpace));
	n = pdf_dict_len(ctx, dict);
	for (i = 0; i < n; i++) walk_colorspace(ctx, pdf_dict_get_val(ctx, dict, i), sa);

	dict = pdf_dict_get(ctx, res, PDF_NAME(XObject));
	n = pdf_dict_len(ctx, dict);
	for (i = 0; i < n; i++) {
		pdf_obj *x = pdf_dict_get_val(ctx, dict, i);
		const char *st = pdf_dict_get_name(ctx, x, PDF_NAME(Subtype));
		if (!strcmp(st, "Form"))
			walk_resources(ctx, pdf_dict_get(ctx, x, PDF_NAME(Resources)), fonts, ffirst, seenfonts, seenres, sa, depth + 1);
		else if (!strcmp(st, "Image"))
			walk_colorspace(ctx, pdf_dict_get(ctx, x, PDF_NAME(ColorSpace)), sa);
	}

	dict = pdf_dict_get(ctx, res, PDF_NAME(Pattern));
	n = pdf_dict_len(ctx, dict);
	for (i = 0; i < n; i++)
		walk_resources(ctx, pdf_dict_get(ctx, pdf_dict_get_val(ctx, dict, i), PDF_NAME(Resources)), fonts, ffirst, seenfonts, seenres, sa, depth + 1);

	dict = pdf_dict_get(ctx, res, PDF_NAME(Shading));
	n = pdf_dict_len(ctx, dict);
	for (i = 0; i < n; i++)
		walk_colorspace(ctx, pdf_dict_get(ctx, pdf_dict_get_val(ctx, dict, i), PDF_NAME(ColorSpace)), sa);
}

/* ------------------------------------------------------------------ */
/* Document-level spot list                                            */

typedef struct {
	char name[PPV_NAME_LEN];
	float cmyk[4];
	float rgb[3];
	unsigned char *pages; /* 1 per page */
} spot_entry;

typedef struct {
	spot_entry items[PPV_MAX_PLATES];
	int count;
	int npages;
} spot_list;

static void spot_note(spot_list *sl, const ppv_plates *pl, int page)
{
	int i, j;
	for (i = 0; i < pl->count; i++) {
		if (pl->is_process[i]) continue;
		for (j = 0; j < sl->count; j++) if (!strcmp(sl->items[j].name, pl->names[i])) break;
		if (j == sl->count) {
			if (sl->count >= PPV_MAX_PLATES) continue;
			memset(&sl->items[j], 0, sizeof sl->items[j]);
			strncpy(sl->items[j].name, pl->names[i], PPV_NAME_LEN - 1);
			memcpy(sl->items[j].cmyk, pl->cmyk[i], sizeof sl->items[j].cmyk);
			memcpy(sl->items[j].rgb, pl->rgb[i], sizeof sl->items[j].rgb);
			sl->items[j].pages = calloc((size_t)(sl->npages > 0 ? sl->npages : 1), 1);
			sl->count++;
		}
		if (page >= 0 && page < sl->npages) sl->items[j].pages[page] = 1;
	}
}

/* Find "GTS_PDFXVersion" style value in an XMP packet (attribute or element form). */
static void xmp_value(const char *xmp, size_t len, const char *key, char *out, size_t outlen)
{
	const char *p = xmp, *end = xmp + len;
	size_t klen = strlen(key);
	out[0] = 0;
	while (p && p < end) {
		const char *hit = NULL, *q;
		for (q = p; q + klen <= end; q++) if (!memcmp(q, key, klen)) { hit = q; break; }
		if (!hit) return;
		q = hit + klen;
		if (q < end && *q == '=') {
			q++;
			if (q < end && (*q == '"' || *q == '\'')) {
				char quote = *q++;
				size_t i = 0;
				while (q < end && *q != quote && i + 1 < outlen) out[i++] = *q++;
				out[i] = 0;
				return;
			}
		} else if (q < end && *q == '>') {
			size_t i = 0;
			q++;
			while (q < end && *q != '<' && i + 1 < outlen) out[i++] = *q++;
			out[i] = 0;
			return;
		}
		p = hit + klen;
	}
}

char *ppv_analyze_json(ppv_doc *d, float hairline_pt, float tac_limit, float coverage_dpi, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	pdf_document *pdf = d->pdf;
	fz_buffer *b = NULL, *fonts = NULL;
	ana_dev *dev = NULL;
	fz_page *page = NULL;
	fz_separations *seps = NULL;
	fz_pixmap *pix = NULL;
	spot_list *sl = NULL;
	spot_alts *sa = NULL;
	numset seenres = { 0 };
	char *result = NULL;

	fz_var(b); fz_var(fonts); fz_var(dev); fz_var(page); fz_var(seps); fz_var(pix);
	fz_var(sl); fz_var(sa);

	fz_try(ctx) {
		pdf_obj *trailer = pdf_trailer(ctx, pdf);
		pdf_obj *root = pdf_dict_get(ctx, trailer, PDF_NAME(Root));
		pdf_obj *info = pdf_dict_get(ctx, trailer, PDF_NAME(Info));
		pdf_obj *ois = pdf_dict_gets(ctx, root, "OutputIntents");
		pdf_obj *meta = pdf_dict_get(ctx, root, PDF_NAME(Metadata));
		int npages = fz_count_pages(ctx, d->doc), i, first;
		int ver = pdf_version(ctx, pdf);
		char pdfx[64] = "", pdfxsrc[16] = "", conf[64] = "";

		sl = calloc(1, sizeof *sl);
		sa = calloc(1, sizeof *sa);
		sl->npages = npages;

		b = fz_new_buffer(ctx, 65536);
		jraw(ctx, b, "{\"mupdf\":"); jstr(ctx, b, FZ_VERSION);
		{ char v[16]; snprintf(v, sizeof v, "%d.%d", ver / 10, ver % 10); jraw(ctx, b, ",\"pdfVersion\":"); jstr(ctx, b, v); }
		jraw(ctx, b, ",\"pageCount\":"); jint(ctx, b, npages);
		jraw(ctx, b, ",\"hairlineLimit\":"); jnum(ctx, b, hairline_pt);
		jraw(ctx, b, ",\"tacLimit\":"); jnum(ctx, b, tac_limit);
		jraw(ctx, b, ",\"coverageDpi\":"); jnum(ctx, b, coverage_dpi);
		jraw(ctx, b, ",\"creator\":"); jstr(ctx, b, pdf_dict_get_text_string(ctx, info, PDF_NAME(Creator)));
		jraw(ctx, b, ",\"producer\":"); jstr(ctx, b, pdf_dict_get_text_string(ctx, info, PDF_NAME(Producer)));

		/* PDF/X */
		{
			const char *v = pdf_to_text_string(ctx, pdf_dict_gets(ctx, info, "GTS_PDFXVersion"));
			const char *c = pdf_to_text_string(ctx, pdf_dict_gets(ctx, info, "GTS_PDFXConformance"));
			if (v && *v) { snprintf(pdfx, sizeof pdfx, "%s", v); snprintf(pdfxsrc, sizeof pdfxsrc, "Info"); }
			if (c && *c) snprintf(conf, sizeof conf, "%s", c);
			if (pdf_is_stream(ctx, meta)) {
				fz_buffer *xb = NULL;
				fz_var(xb);
				fz_try(ctx) {
					unsigned char *data; size_t len;
					char tmp[64];
					xb = pdf_load_stream(ctx, meta);
					len = fz_buffer_storage(ctx, xb, &data);
					xmp_value((const char *)data, len, "GTS_PDFXVersion", tmp, sizeof tmp);
					if (*tmp && !*pdfx) { snprintf(pdfx, sizeof pdfx, "%s", tmp); snprintf(pdfxsrc, sizeof pdfxsrc, "XMP"); }
					else if (*tmp) snprintf(pdfxsrc, sizeof pdfxsrc, "Info+XMP");
					xmp_value((const char *)data, len, "GTS_PDFXConformance", tmp, sizeof tmp);
					if (*tmp && !*conf) snprintf(conf, sizeof conf, "%s", tmp);
				}
				fz_always(ctx) fz_drop_buffer(ctx, xb);
				fz_catch(ctx) { /* ignore broken XMP */ }
			}
		}
		jraw(ctx, b, ",\"pdfx\":{\"version\":"); jstr(ctx, b, pdfx);
		jraw(ctx, b, ",\"conformance\":"); jstr(ctx, b, conf);
		jraw(ctx, b, ",\"source\":"); jstr(ctx, b, pdfxsrc); jraw(ctx, b, "}");

		/* Output intents */
		jraw(ctx, b, ",\"outputIntents\":[");
		first = 1;
		for (i = 0; i < pdf_array_len(ctx, ois); i++) {
			pdf_obj *oi = pdf_array_get(ctx, ois, i);
			pdf_obj *prof = pdf_dict_gets(ctx, oi, "DestOutputProfile");
			jsep(ctx, b, &first);
			jraw(ctx, b, "{\"subtype\":"); jstr(ctx, b, pdf_dict_get_name(ctx, oi, PDF_NAME(S)));
			jraw(ctx, b, ",\"identifier\":"); jstr(ctx, b, pdf_to_text_string(ctx, pdf_dict_gets(ctx, oi, "OutputConditionIdentifier")));
			jraw(ctx, b, ",\"condition\":"); jstr(ctx, b, pdf_to_text_string(ctx, pdf_dict_gets(ctx, oi, "OutputCondition")));
			jraw(ctx, b, ",\"info\":"); jstr(ctx, b, pdf_to_text_string(ctx, pdf_dict_gets(ctx, oi, "Info")));
			jraw(ctx, b, ",\"registry\":"); jstr(ctx, b, pdf_to_text_string(ctx, pdf_dict_gets(ctx, oi, "RegistryName")));
			jraw(ctx, b, ",\"hasProfile\":"); jbool(ctx, b, pdf_is_stream(ctx, prof));
			jraw(ctx, b, ",\"profileComponents\":"); jint(ctx, b, pdf_dict_get_int(ctx, prof, PDF_NAME(N)));
			jraw(ctx, b, "}");
		}
		jraw(ctx, b, "]");

		/* Pages */
		jraw(ctx, b, ",\"pages\":[");
		for (i = 0; i < npages; i++) {
			pdf_obj *pobj = pdf_lookup_page_obj(ctx, pdf, i);
			fz_rect media, crop, r;
			pdf_obj *o;
			numset seenfonts = { 0 };
			int ffirst = 1, k, w, h, n, x, y, over = 0;
			double sums[PPV_MAX_PLATES] = { 0 };
			int maxv[PPV_MAX_PLATES] = { 0 };
			int tacmax = 0;
			double area;
			ppv_plates pl;
			fz_matrix page_ctm;
			pdf_page *pp;
			static const char *bnames[] = { "MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox" };

			if (i) jraw(ctx, b, ",");
			jraw(ctx, b, "{\"page\":"); jint(ctx, b, i + 1);
			jraw(ctx, b, ",\"rotate\":"); jint(ctx, b, pdf_dict_get_inheritable_int(ctx, pobj, PDF_NAME(Rotate)));

			/* boxes (PDF user space, points) */
			media = pdf_dict_get_inheritable_rect(ctx, pobj, PDF_NAME(MediaBox));
			if (fz_is_empty_rect(media)) media = fz_make_rect(0, 0, 612, 792);
			o = pdf_dict_get_inheritable(ctx, pobj, PDF_NAME(CropBox));
			crop = o ? fz_intersect_rect(pdf_to_rect(ctx, o), media) : media;
			jraw(ctx, b, ",\"boxes\":{");
			for (k = 0; k < 5; k++) {
				int explicit_box = 1;
				if (k == 0) r = media;
				else if (k == 1) { r = crop; explicit_box = o != NULL; }
				else {
					pdf_obj *bo = pdf_dict_gets(ctx, pobj, bnames[k]);
					explicit_box = bo != NULL;
					r = bo ? pdf_to_rect(ctx, bo) : crop;
				}
				if (k) jraw(ctx, b, ",");
				jstr(ctx, b, bnames[k]);
				jraw(ctx, b, ":{\"rect\":"); jrect(ctx, b, r);
				jraw(ctx, b, ",\"explicit\":"); jbool(ctx, b, explicit_box); jraw(ctx, b, "}");
			}
			jraw(ctx, b, "}");

			/* fonts */
			fonts = fz_new_buffer(ctx, 1024);
			walk_resources(ctx, pdf_dict_get_inheritable(ctx, pobj, PDF_NAME(Resources)), fonts, &ffirst, &seenfonts, &seenres, sa, 0);
			/* annotation appearance streams */
			{
				pdf_obj *annots = pdf_dict_get(ctx, pobj, PDF_NAME(Annots));
				int ai;
				for (ai = 0; ai < pdf_array_len(ctx, annots); ai++) {
					pdf_obj *ap = pdf_dict_get(ctx, pdf_dict_get(ctx, pdf_array_get(ctx, annots, ai), PDF_NAME(AP)), PDF_NAME(N));
					if (pdf_is_stream(ctx, ap))
						walk_resources(ctx, pdf_dict_get(ctx, ap, PDF_NAME(Resources)), fonts, &ffirst, &seenfonts, &seenres, sa, 1);
				}
			}
			seenres.len = 0; /* resources are re-walked per page so fonts are listed per page */
			free(seenfonts.nums);
			jraw(ctx, b, ",\"fonts\":[");
			fz_append_buffer(ctx, b, fonts);
			jraw(ctx, b, "]");
			fz_drop_buffer(ctx, fonts); fonts = NULL;

			/* content analysis */
			page = fz_load_page(ctx, d->doc, i);
			pp = pdf_page_from_fz_page(ctx, page);
			pdf_page_transform(ctx, pp, NULL, &page_ctm);
			dev = fz_new_derived_device(ctx, ana_dev);
			dev->super.fill_path = a_fill_path;
			dev->super.stroke_path = a_stroke_path;
			dev->super.fill_text = a_fill_text;
			dev->super.stroke_text = a_stroke_text;
			dev->super.fill_image = a_fill_image;
			dev->super.fill_image_mask = a_fill_image_mask;
			dev->hairline_pt = hairline_pt;
			dev->to_pdf = fz_invert_matrix(page_ctm);
			dev->fh = dev->fr = dev->fi = 1;
			dev->hair = fz_new_buffer(ctx, 256);
			dev->rich = fz_new_buffer(ctx, 256);
			dev->images = fz_new_buffer(ctx, 256);
			fz_run_page(ctx, page, &dev->super, fz_identity, NULL);
			fz_close_device(ctx, &dev->super);

			jraw(ctx, b, ",\"images\":["); fz_append_buffer(ctx, b, dev->images); jraw(ctx, b, "]");
			jraw(ctx, b, ",\"imageCount\":"); jint(ctx, b, dev->nimages);
			jraw(ctx, b, ",\"hairlines\":["); fz_append_buffer(ctx, b, dev->hair); jraw(ctx, b, "]");
			jraw(ctx, b, ",\"hairlineCount\":"); jint(ctx, b, dev->nhair);
			jraw(ctx, b, ",\"richBlack\":["); fz_append_buffer(ctx, b, dev->rich); jraw(ctx, b, "]");
			jraw(ctx, b, ",\"richBlackCount\":"); jint(ctx, b, dev->nrich);
			jraw(ctx, b, ",\"overprintFill\":"); jint(ctx, b, dev->nop_fill);
			jraw(ctx, b, ",\"overprintStroke\":"); jint(ctx, b, dev->nop_stroke);
			fz_drop_buffer(ctx, dev->hair); fz_drop_buffer(ctx, dev->rich); fz_drop_buffer(ctx, dev->images);
			fz_drop_device(ctx, &dev->super); dev = NULL;

			/* coverage & TAC */
			seps = page_seps(ctx, page);
			fill_plates(ctx, seps, &pl);
			spot_note(sl, &pl, i);
			pix = render_seps_pix(ctx, page, coverage_dpi, seps, &r);
			(void)r;
			area = (double)fz_pixmap_width(ctx, pix) * fz_pixmap_height(ctx, pix);
			if (area <= 0) area = 1;
			w = fz_pixmap_width(ctx, pix); h = fz_pixmap_height(ctx, pix); n = fz_pixmap_components(ctx, pix);
			{
				unsigned char *s = fz_pixmap_samples(ctx, pix);
				ptrdiff_t stride = fz_pixmap_stride(ctx, pix);
				int limit255 = (int)(tac_limit * 255.0f / 100.0f);
				for (y = 0; y < h; y++) {
					unsigned char *row = s + (size_t)y * stride;
					for (x = 0; x < w; x++) {
						int t = 0;
						for (k = 0; k < n && k < PPV_MAX_PLATES; k++) {
							int v = row[x * n + k];
							sums[k] += v; t += v;
							if (v > maxv[k]) maxv[k] = v;
						}
						if (t > tacmax) tacmax = t;
						if (t > limit255) over++;
					}
				}
			}
			jraw(ctx, b, ",\"plates\":[");
			for (k = 0; k < pl.count && k < n; k++) {
				if (k) jraw(ctx, b, ",");
				jraw(ctx, b, "{\"name\":"); jstr(ctx, b, pl.names[k]);
				jraw(ctx, b, ",\"process\":"); jbool(ctx, b, pl.is_process[k]);
				jraw(ctx, b, ",\"coverage\":"); jnum(ctx, b, sums[k] / (area * 255.0) * 100.0);
				jraw(ctx, b, ",\"max\":"); jnum(ctx, b, maxv[k] / 255.0 * 100.0);
				jraw(ctx, b, ",\"cmyk\":["); jnum(ctx, b, pl.cmyk[k][0] * 100); jraw(ctx, b, ","); jnum(ctx, b, pl.cmyk[k][1] * 100);
				jraw(ctx, b, ","); jnum(ctx, b, pl.cmyk[k][2] * 100); jraw(ctx, b, ","); jnum(ctx, b, pl.cmyk[k][3] * 100); jraw(ctx, b, "]");
				jraw(ctx, b, "}");
			}
			jraw(ctx, b, "]");
			jraw(ctx, b, ",\"tacMax\":"); jnum(ctx, b, tacmax / 255.0 * 100.0);
			jraw(ctx, b, ",\"tacOverPct\":"); jnum(ctx, b, over * 100.0 / area);
			jraw(ctx, b, "}");
			fz_drop_pixmap(ctx, pix); pix = NULL;
			fz_drop_separations(ctx, seps); seps = NULL;
			fz_drop_page(ctx, page); page = NULL;
		}
		jraw(ctx, b, "]");

		/* document spot list */
		jraw(ctx, b, ",\"spots\":[");
		for (i = 0; i < sl->count; i++) {
			int p, pf = 1, j;
			const char *cstype = "", *alt = "";
			for (j = 0; j < sa->count; j++) if (!strcmp(sa->items[j].name, sl->items[i].name)) { cstype = sa->items[j].cstype; alt = sa->items[j].alternate; }
			if (i) jraw(ctx, b, ",");
			jraw(ctx, b, "{\"name\":"); jstr(ctx, b, sl->items[i].name);
			jraw(ctx, b, ",\"colorSpace\":"); jstr(ctx, b, cstype);
			jraw(ctx, b, ",\"alternate\":"); jstr(ctx, b, alt);
			jraw(ctx, b, ",\"cmyk\":["); jnum(ctx, b, sl->items[i].cmyk[0] * 100); jraw(ctx, b, ",");
			jnum(ctx, b, sl->items[i].cmyk[1] * 100); jraw(ctx, b, ","); jnum(ctx, b, sl->items[i].cmyk[2] * 100);
			jraw(ctx, b, ","); jnum(ctx, b, sl->items[i].cmyk[3] * 100); jraw(ctx, b, "]");
			jraw(ctx, b, ",\"rgb\":["); jnum(ctx, b, sl->items[i].rgb[0]); jraw(ctx, b, ",");
			jnum(ctx, b, sl->items[i].rgb[1]); jraw(ctx, b, ","); jnum(ctx, b, sl->items[i].rgb[2]); jraw(ctx, b, "]");
			jraw(ctx, b, ",\"pages\":[");
			for (p = 0; p < npages; p++) if (sl->items[i].pages[p]) { if (!pf) jraw(ctx, b, ","); pf = 0; jint(ctx, b, p + 1); }
			jraw(ctx, b, "]}");
		}
		jraw(ctx, b, "]}");

		{
			unsigned char *data;
			size_t len = fz_buffer_storage(ctx, b, &data);
			result = malloc(len + 1);
			memcpy(result, data, len);
			result[len] = 0;
		}
	}
	fz_always(ctx) {
		int i;
		fz_drop_buffer(ctx, b);
		fz_drop_buffer(ctx, fonts);
		fz_drop_pixmap(ctx, pix);
		fz_drop_separations(ctx, seps);
		fz_drop_page(ctx, page);
		if (sl) { for (i = 0; i < sl->count; i++) free(sl->items[i].pages); free(sl); }
		free(sa);
		free(seenres.nums);
	}
	fz_catch(ctx) {
		if (dev) fz_drop_device(ctx, &dev->super);
		seterr(err, errlen, fz_caught_message(ctx));
		free(result);
		return NULL;
	}
	return result;
}

/* ------------------------------------------------------------------ */
/* Box editing                                                         */

int ppv_set_box(ppv_doc *d, int pageno, const char *box, float x0, float y0, float x1, float y1, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	pdf_obj *val = NULL;
	int rc = 0;
	fz_var(val);
	if (strcmp(box, "MediaBox") && strcmp(box, "CropBox") && strcmp(box, "BleedBox") && strcmp(box, "TrimBox") && strcmp(box, "ArtBox")) {
		seterr(err, errlen, "unknown box name");
		return -1;
	}
	fz_try(ctx) {
		int n = pdf_count_pages(ctx, d->pdf), i;
		fz_rect r = fz_make_rect(fminf(x0, x1), fminf(y0, y1), fmaxf(x0, x1), fmaxf(y0, y1));
		if (pageno >= n) fz_throw(ctx, FZ_ERROR_GENERIC, "page out of range");
		val = pdf_new_rect(ctx, d->pdf, r);
		for (i = (pageno < 0 ? 0 : pageno); i < (pageno < 0 ? n : pageno + 1); i++) {
			pdf_obj *pobj = pdf_lookup_page_obj(ctx, d->pdf, i);
			pdf_dict_puts(ctx, pobj, box, val);
		}
	}
	fz_always(ctx) pdf_drop_obj(ctx, val);
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	return rc;
}

int ppv_save(ppv_doc *d, const char *path, int incremental, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	int rc = 0;
	fz_try(ctx) {
		pdf_write_options opts = pdf_default_write_options;
		opts.do_incremental = incremental ? 1 : 0;
		pdf_save_document(ctx, d->pdf, path, &opts);
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	return rc;
}


int ppv_page_rotation(ppv_doc *d, int page)
{
	fz_context *ctx = d->ctx;
	int rot = -1;
	fz_try(ctx) {
		pdf_obj *po = pdf_lookup_page_obj(ctx, d->pdf, page);
		rot = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, po, PDF_NAME(Rotate)));
		rot = ((rot % 360) + 360) % 360;
	}
	fz_catch(ctx) { rot = -1; }
	return rot;
}

int ppv_arrange(const char *main_path, const char **extra_paths, int n_extra,
                const ppv_arrange_item *items, int n_items, const char *out_path, char *err, int errlen)
{
	fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
	pdf_document *main = NULL;
	pdf_document **extra = NULL;
	pdf_graft_map **maps = NULL;
	int *order = NULL;
	int rc = 0, i, main_count = 0;
	if (!ctx) { seterr(err, errlen, "cannot create MuPDF context"); return -1; }
	fz_set_warning_callback(ctx, quiet_warning, NULL);
	if (n_items <= 0) { seterr(err, errlen, "a document needs at least one page"); fz_drop_context(ctx); return -1; }
	if (!strcmp(main_path, out_path)) { seterr(err, errlen, "refusing to overwrite the original"); fz_drop_context(ctx); return -1; }
	for (i = 0; i < n_extra; i++)
		if (!strcmp(extra_paths[i], out_path)) { seterr(err, errlen, "refusing to overwrite a source file"); fz_drop_context(ctx); return -1; }
	extra = calloc((size_t)(n_extra > 0 ? n_extra : 1), sizeof *extra);
	maps = calloc((size_t)(n_extra > 0 ? n_extra : 1), sizeof *maps);
	order = calloc((size_t)n_items, sizeof *order);
	fz_var(main);
	fz_try(ctx) {
		fz_register_document_handlers(ctx);
		main = pdf_open_document(ctx, main_path);
		if (pdf_needs_password(ctx, main))
			fz_throw(ctx, FZ_ERROR_GENERIC, "the PDF is password protected");
		main_count = pdf_count_pages(ctx, main);
		for (i = 0; i < n_extra; i++) {
			extra[i] = pdf_open_document(ctx, extra_paths[i]);
			if (pdf_needs_password(ctx, extra[i]))
				fz_throw(ctx, FZ_ERROR_GENERIC, "a PDF to insert is password protected");
			maps[i] = pdf_new_graft_map(ctx, main);
		}
		/* 1. graft pages from other files after the end, and pin each page's effective rotation. */
		int grafted = 0;
		for (i = 0; i < n_items; i++) {
			const ppv_arrange_item *it = &items[i];
			pdf_document *srcdoc;
			pdf_obj *po;
			int rot;
			if (it->rotate % 90 != 0)
				fz_throw(ctx, FZ_ERROR_GENERIC, "rotation must be a multiple of 90 degrees");
			if (it->src == 0) {
				if (it->page < 0 || it->page >= main_count)
					fz_throw(ctx, FZ_ERROR_GENERIC, "page %d is out of range", it->page + 1);
				order[i] = it->page;
				srcdoc = NULL;
			} else {
				if (it->src < 0 || it->src > n_extra)
					fz_throw(ctx, FZ_ERROR_GENERIC, "unknown source file %d", it->src);
				srcdoc = extra[it->src - 1];
				if (it->page < 0 || it->page >= pdf_count_pages(ctx, srcdoc))
					fz_throw(ctx, FZ_ERROR_GENERIC, "page %d of an inserted file is out of range", it->page + 1);
				pdf_graft_mapped_page(ctx, maps[it->src - 1], -1, srcdoc, it->page);
				order[i] = main_count + grafted++;
			}
			po = pdf_lookup_page_obj(ctx, main, order[i]);
			rot = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, po, PDF_NAME(Rotate)));
			rot = (((rot + it->rotate) % 360) + 360) % 360;
			if (rot != 0 || pdf_dict_get_inheritable(ctx, po, PDF_NAME(Rotate)))
				pdf_dict_put_int(ctx, po, PDF_NAME(Rotate), rot);
		}
		/* 2. keep exactly these pages, in this order. */
		pdf_rearrange_pages(ctx, main, n_items, order, PDF_CLEAN_STRUCTURE_DROP);
		/* 3. a complete new file; drop what the removed pages no longer use. */
		{
			pdf_write_options opts = pdf_default_write_options;
			opts.do_garbage = 1;
			pdf_save_document(ctx, main, out_path, &opts);
		}
	}
	fz_always(ctx) {
		for (i = 0; i < n_extra; i++) { if (maps[i]) pdf_drop_graft_map(ctx, maps[i]); if (extra[i]) pdf_drop_document(ctx, extra[i]); }
		pdf_drop_document(ctx, main);
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	free(extra); free(maps); free(order);
	fz_drop_context(ctx);
	return rc;
}
