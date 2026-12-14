/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Copyright (c) 2026 Liam Baldwin */
/*
 * edit.c - Loupe phase 2 editing on top of MuPDF: colour swap / convert to CMYK (MuPDF colour filter),
 * find/replace text with a glyph check and an installed-font fallback, and per-object recolouring.
 * Every function edits the in-memory document only; the caller saves a NEW file with ppv_save_new.
 *
 */
#include "ppv.h"
#include "ppv_internal.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <math.h>

#define seterr ppv_seterr

/* ------------------------------------------------------------------ helpers */

static void json_str(fz_context *ctx, fz_buffer *b, const char *s)
{
	fz_append_byte(ctx, b, '"');
	for (; s && *s; s++) {
		unsigned char c = (unsigned char)*s;
		if (c == '"' || c == '\\') { fz_append_byte(ctx, b, '\\'); fz_append_byte(ctx, b, c); }
		else if (c < 0x20) fz_append_printf(ctx, b, "\\u%04x", c);
		else fz_append_byte(ctx, b, c);
	}
	fz_append_byte(ctx, b, '"');
}

static char *buffer_to_cstr(fz_context *ctx, fz_buffer *b)
{
	unsigned char *data; size_t n = fz_buffer_storage(ctx, b, &data);
	char *out = malloc(n + 1);
	if (!out) fz_throw(ctx, FZ_ERROR_GENERIC, "out of memory");
	memcpy(out, data, n); out[n] = 0;
	return out;
}

static const char *clean_font_name(const char *n)
{
	/* "ABCDEF+Arial-BoldMT" -> "Arial-BoldMT" */
	if (n && strlen(n) > 7 && n[6] == '+') {
		int i; for (i = 0; i < 6; i++) if (n[i] < 'A' || n[i] > 'Z') return n;
		return n + 7;
	}
	return n ? n : "";
}

/* Kind of a PDF colour space object: 0 gray, 1 rgb, 2 cmyk, 3 separation, 4 devicen, 5 other (pattern, indexed, lab). */
static int cs_kind(fz_context *ctx, pdf_obj *cs, const char **spot)
{
	pdf_obj *o = pdf_resolve_indirect(ctx, cs);
	if (spot) *spot = NULL;
	if (pdf_is_name(ctx, o)) {
		if (pdf_name_eq(ctx, o, PDF_NAME(DeviceGray)) || pdf_name_eq(ctx, o, PDF_NAME(G)) || pdf_name_eq(ctx, o, PDF_NAME(CalGray))) return 0;
		if (pdf_name_eq(ctx, o, PDF_NAME(DeviceRGB)) || pdf_name_eq(ctx, o, PDF_NAME(RGB)) || pdf_name_eq(ctx, o, PDF_NAME(CalRGB))) return 1;
		if (pdf_name_eq(ctx, o, PDF_NAME(DeviceCMYK)) || pdf_name_eq(ctx, o, PDF_NAME(CMYK))) return 2;
		return 5;
	}
	if (pdf_is_array(ctx, o)) {
		pdf_obj *t = pdf_array_get(ctx, o, 0);
		if (pdf_name_eq(ctx, t, PDF_NAME(Separation))) { if (spot) *spot = pdf_to_name(ctx, pdf_array_get(ctx, o, 1)); return 3; }
		if (pdf_name_eq(ctx, t, PDF_NAME(DeviceN))) return 4;
		if (pdf_name_eq(ctx, t, PDF_NAME(ICCBased))) {
			int n = pdf_dict_get_int(ctx, pdf_array_get(ctx, o, 1), PDF_NAME(N));
			return n == 1 ? 0 : n == 3 ? 1 : n == 4 ? 2 : 5;
		}
		if (pdf_name_eq(ctx, t, PDF_NAME(CalGray))) return 0;
		if (pdf_name_eq(ctx, t, PDF_NAME(CalRGB))) return 1;
		return 5;
	}
	return 5;
}

/* [/Separation /Name /DeviceCMYK <<type 2 function 0 -> alternate>>] */
static pdf_obj *new_separation(fz_context *ctx, pdf_document *doc, const ppv_colour *c)
{
	pdf_obj *arr = pdf_new_array(ctx, doc, 4), *fn = NULL, *c0, *c1, *dom;
	int i;
	fz_try(ctx) {
		pdf_array_push(ctx, arr, PDF_NAME(Separation));
		pdf_array_push_drop(ctx, arr, pdf_new_name(ctx, c->name ? c->name : "Spot"));
		pdf_array_push(ctx, arr, PDF_NAME(DeviceCMYK));
		fn = pdf_new_dict(ctx, doc, 5);
		pdf_dict_put_int(ctx, fn, PDF_NAME(FunctionType), 2);
		dom = pdf_dict_put_array(ctx, fn, PDF_NAME(Domain), 2); pdf_array_push_real(ctx, dom, 0); pdf_array_push_real(ctx, dom, 1);
		c0 = pdf_dict_put_array(ctx, fn, PDF_NAME(C0), 4); for (i = 0; i < 4; i++) pdf_array_push_real(ctx, c0, 0);
		c1 = pdf_dict_put_array(ctx, fn, PDF_NAME(C1), 4); for (i = 0; i < 4; i++) pdf_array_push_real(ctx, c1, c->v[i]);
		pdf_dict_put_int(ctx, fn, PDF_NAME(N), 1);
		pdf_array_push_drop(ctx, arr, pdf_add_object(ctx, doc, fn));
	}
	fz_always(ctx) pdf_drop_obj(ctx, fn);
	fz_catch(ctx) { pdf_drop_obj(ctx, arr); fz_rethrow(ctx); }
	{ pdf_obj *ind = pdf_add_object(ctx, doc, arr); pdf_drop_obj(ctx, arr); return ind; }
}

static int page_range(fz_context *ctx, pdf_document *doc, int page, int *first, int *last)
{
	int n = pdf_count_pages(ctx, doc);
	if (page < 0) { *first = 0; *last = n - 1; }
	else { if (page >= n) fz_throw(ctx, FZ_ERROR_GENERIC, "page %d is out of range", page + 1); *first = *last = page; }
	return n;
}

/* Remove /ColorSpace resources that the (filtered) content no longer names, recursing into form XObjects.
   The colour filter registers the original space too, which would leave a swapped-out spot "defined". */
static void prune_cs_names(fz_context *ctx, pdf_document *doc, fz_stream *stm, char ***names, int *n, int *cap)
{
	pdf_lexbuf lb; pdf_token tok;
	pdf_lexbuf_init(ctx, &lb, PDF_LEXBUF_SMALL);
	fz_try(ctx) {
		while ((tok = pdf_lex(ctx, stm, &lb)) != PDF_TOK_EOF) {
			if (tok == PDF_TOK_KEYWORD && !strcmp(lb.scratch, "BI")) { int q; for (q = 0; q < *n; q++) fz_free(ctx, (*names)[q]); *n = -1; break; }   /* inline image: don't guess */
			if (tok == PDF_TOK_NAME) {
				if (*n == *cap) { *cap = *cap ? *cap * 2 : 64; *names = fz_realloc(ctx, *names, *cap * sizeof(char *)); }
				(*names)[(*n)++] = fz_strdup(ctx, lb.scratch);
			}
		}
	}
	fz_always(ctx) pdf_lexbuf_fin(ctx, &lb);
	fz_catch(ctx) fz_ignore_error(ctx);
}

static void prune_unused_cs(fz_context *ctx, pdf_document *doc, pdf_obj *owner, pdf_obj *contents, int depth)
{
	pdf_obj *res = pdf_dict_get(ctx, owner, PDF_NAME(Resources)), *csd, *xo;
	char **names = NULL; int n = 0, cap = 0, i, k;
	fz_stream *stm = NULL;
	if (!res || depth > 8) return;
	fz_var(stm);
	fz_try(ctx) {
		if (pdf_is_array(ctx, contents)) {
			for (i = 0; i < pdf_array_len(ctx, contents); i++) {
				stm = pdf_open_stream(ctx, pdf_array_get(ctx, contents, i));
				prune_cs_names(ctx, doc, stm, &names, &n, &cap); fz_drop_stream(ctx, stm); stm = NULL;
				if (n < 0) break;
			}
		} else if (pdf_is_stream(ctx, contents)) {
			stm = pdf_open_stream(ctx, contents);
			prune_cs_names(ctx, doc, stm, &names, &n, &cap);
		}
		csd = pdf_dict_get(ctx, res, PDF_NAME(ColorSpace));
		if (n >= 0 && pdf_is_dict(ctx, csd)) {
			for (k = pdf_dict_len(ctx, csd) - 1; k >= 0; k--) {
				const char *key = pdf_to_name(ctx, pdf_dict_get_key(ctx, csd, k));
				int used = 0;
				for (i = 0; i < n && !used; i++) used = !strcmp(names[i], key);
				if (!used) pdf_dict_del(ctx, csd, pdf_dict_get_key(ctx, csd, k));
			}
		}
		xo = pdf_dict_get(ctx, res, PDF_NAME(XObject));
		for (k = 0; k < pdf_dict_len(ctx, xo); k++) {
			pdf_obj *x = pdf_dict_get_val(ctx, xo, k);
			if (pdf_name_eq(ctx, pdf_dict_get(ctx, x, PDF_NAME(Subtype)), PDF_NAME(Form)) && pdf_dict_get(ctx, x, PDF_NAME(Resources)))
				prune_unused_cs(ctx, doc, x, x, depth + 1);
		}
	}
	fz_always(ctx) { fz_drop_stream(ctx, stm); for (i = 0; i < cap && names && i < n; i++) fz_free(ctx, names[i]); fz_free(ctx, names); }
	fz_catch(ctx) fz_ignore_error(ctx);
}

static void filter_pages(fz_context *ctx, pdf_document *doc, int page, pdf_filter_factory_fn *factory, void *fopts_inner)
{
	int i, first, last;
	pdf_filter_factory list[3];
	pdf_filter_options fo;
	pdf_sanitize_filter_options so;
	page_range(ctx, doc, page, &first, &last);
	memset(&fo, 0, sizeof fo); memset(&so, 0, sizeof so);
	list[0].filter = factory; list[0].options = fopts_inner;
	/* then sanitize: drops the now-redundant original colour operators (e.g. "/CS0 cs" right before the
	   rewritten "/CS3 cs"), so swapped-out spots are no longer referenced from the page resources */
	list[1].filter = pdf_new_sanitize_filter; list[1].options = &so;
	list[2].filter = NULL; list[2].options = NULL;
	fo.recurse = 1;
	fo.instance_forms = page >= 0;   /* a single page must not change forms shared with other pages */
	fo.filters = list;
	fo.newlines = 1;
	for (i = first; i <= last; i++) {
		pdf_page *p = pdf_load_page(ctx, doc, i);
		fz_try(ctx) {
			pdf_filter_page_contents(ctx, doc, p, &fo);
			/* only for single-page filtering if forms were instanced; shared forms are pruned when all pages run */
			prune_unused_cs(ctx, doc, p->obj, pdf_dict_get(ctx, p->obj, PDF_NAME(Contents)), 0);
		}
		fz_always(ctx) pdf_drop_page(ctx, p);
		fz_catch(ctx) fz_rethrow(ctx);
	}
}

/* ------------------------------------------------------------------ colour swap */

typedef struct {
	const ppv_colour *from, *to;
	float tol;
	int changed;
	pdf_document *doc;
	pdf_obj *to_sep;      /* cached Separation for a spot target */
	pdf_obj *dn_from[16], *dn_to[16]; int ndn;   /* DeviceN spaces rebuilt with the spot renamed */
	int skipped;          /* DeviceN uses that could not be swapped */
} swap_state;

static int is_process_name(const char *n)
{
	return !strcmp(n, "Cyan") || !strcmp(n, "Magenta") || !strcmp(n, "Yellow") || !strcmp(n, "Black");
}

/* Per-ink alternates of a DeviceN tint transform, sampled at 0 and at each unit vector. */
static void sample_tint(fz_context *ctx, pdf_obj *fnobj, int nin, int nout, float base[FZ_MAX_COLORS], float coef[FZ_MAX_COLORS][FZ_MAX_COLORS])
{
	pdf_function *fn = pdf_load_function(ctx, fnobj, nin, nout);
	fz_try(ctx) {
		float in[FZ_MAX_COLORS] = { 0 }, out[FZ_MAX_COLORS];
		int i, j;
		pdf_eval_function(ctx, fn, in, nin, base, nout);
		for (i = 0; i < nin; i++) {
			memset(in, 0, sizeof in); in[i] = 1;
			pdf_eval_function(ctx, fn, in, nin, out, nout);
			for (j = 0; j < nout; j++) coef[i][j] = out[j] - base[j];
		}
	}
	fz_always(ctx) pdf_drop_function(ctx, fn);
	fz_catch(ctx) fz_rethrow(ctx);
}

/* Type 4 (PostScript calculator) tint transform built from the sampled per-ink alternates (multiplicative ink model) */
static pdf_obj *linear_tint_fn(fz_context *ctx, pdf_document *doc, int nin, int nout, const float *base, float coef[FZ_MAX_COLORS][FZ_MAX_COLORS])
{
	fz_buffer *b = fz_new_buffer(ctx, 256);
	pdf_obj *dict = NULL, *ref = NULL, *a;
	int i, j;
	fz_try(ctx) {
		fz_append_string(ctx, b, "{ ");
		for (j = 0; j < nout; j++) {
			/* inks combine like overprinting films: out = 1 - (1 - base) * prod(1 - in_i * coef_i) */
			fz_append_printf(ctx, b, "%g ", 1 - base[j]);
			for (i = 0; i < nin; i++) if (fabsf(coef[i][j]) > 1e-5f) fz_append_printf(ctx, b, "%d index %g mul 1 exch sub mul ", (nin - 1 - i) + j + 1, coef[i][j]);
			fz_append_string(ctx, b, "1 exch sub dup 1 gt { pop 1 } if dup 0 lt { pop 0 } if ");
		}
		fz_append_printf(ctx, b, "%d %d roll ", nin + nout, nout);
		for (i = 0; i < nin; i++) fz_append_string(ctx, b, "pop ");
		fz_append_string(ctx, b, "}");
		dict = pdf_new_dict(ctx, doc, 4);
		pdf_dict_put_int(ctx, dict, PDF_NAME(FunctionType), 4);
		a = pdf_dict_put_array(ctx, dict, PDF_NAME(Domain), 2 * nin); for (i = 0; i < nin; i++) { pdf_array_push_int(ctx, a, 0); pdf_array_push_int(ctx, a, 1); }
		a = pdf_dict_put_array(ctx, dict, PDF_NAME(Range), 2 * nout); for (j = 0; j < nout; j++) { pdf_array_push_int(ctx, a, 0); pdf_array_push_int(ctx, a, 1); }
		ref = pdf_add_stream(ctx, doc, b, dict, 0);
	}
	fz_always(ctx) { fz_drop_buffer(ctx, b); pdf_drop_obj(ctx, dict); }
	fz_catch(ctx) fz_rethrow(ctx);
	return ref;
}

/* [/DeviceN [names with `from` renamed to `to`] alt <linear tint transform with the new spot's alternate>] */
static pdf_obj *renamed_devicen(fz_context *ctx, pdf_document *doc, pdf_obj *cs, int idx, const ppv_colour *to)
{
	pdf_obj *names = pdf_array_get(ctx, cs, 1), *alt = pdf_array_get(ctx, cs, 2), *fn = pdf_array_get(ctx, cs, 3);
	int nin = pdf_array_len(ctx, names), nout, i, j, altk = cs_kind(ctx, alt, NULL);
	float base[FZ_MAX_COLORS], coef[FZ_MAX_COLORS][FZ_MAX_COLORS];
	pdf_obj *arr = NULL, *nn, *fref = NULL, *ind;
	nout = altk == 0 ? 1 : altk == 1 ? 3 : altk == 2 ? 4 : 0;
	if (nout == 0 || nin > FZ_MAX_COLORS) return NULL;
	sample_tint(ctx, fn, nin, nout, base, coef);
	if (altk == 2) for (j = 0; j < 4; j++) coef[idx][j] = to->v[j];
	fz_var(arr); fz_var(fref);
	fz_try(ctx) {
		fref = linear_tint_fn(ctx, doc, nin, nout, base, coef);
		arr = pdf_new_array(ctx, doc, 4);
		pdf_array_push(ctx, arr, PDF_NAME(DeviceN));
		nn = pdf_array_push_array(ctx, arr, nin);
		for (i = 0; i < nin; i++) {
			if (i == idx) pdf_array_push_drop(ctx, nn, pdf_new_name(ctx, to->name ? to->name : "Spot"));
			else pdf_array_push(ctx, nn, pdf_array_get(ctx, names, i));
		}
		pdf_array_push(ctx, arr, alt);
		pdf_array_push(ctx, arr, fref);
		ind = pdf_add_object(ctx, doc, arr);
	}
	fz_always(ctx) { pdf_drop_obj(ctx, arr); pdf_drop_obj(ctx, fref); }
	fz_catch(ctx) fz_rethrow(ctx);
	return ind;
}

/* A spot inside a DeviceN: rename it (spot target) or fold it into the process channels (CMYK target). */
static int swap_devicen(fz_context *ctx, swap_state *st, pdf_obj **cs, int *n, float *color)
{
	pdf_obj *names = pdf_array_get(ctx, *cs, 1);
	int nin = pdf_array_len(ctx, names), idx = -1, i, j, allproc = 1;
	const ppv_colour *t = st->to;
	for (i = 0; i < nin; i++) {
		const char *nm = pdf_to_name(ctx, pdf_array_get(ctx, names, i));
		if (st->from->name && !strcmp(nm, st->from->name)) idx = i;
		else if (!is_process_name(nm)) allproc = 0;
	}
	if (idx < 0 || *n != nin) return 0;
	if (t->kind == 3) {
		pdf_obj *nw = NULL;
		for (i = 0; i < st->ndn; i++) if (!pdf_objcmp_resolve(ctx, st->dn_from[i], *cs)) { nw = st->dn_to[i]; break; }
		if (!nw) {
			nw = renamed_devicen(ctx, st->doc, *cs, idx, t);
			if (!nw) { st->skipped++; return 0; }
			if (st->ndn < 16) { st->dn_from[st->ndn] = pdf_keep_obj(ctx, *cs); st->dn_to[st->ndn] = nw; st->ndn++; }
		}
		pdf_drop_obj(ctx, *cs);
		*cs = pdf_keep_obj(ctx, nw);
		return 1;
	}
	if (t->kind == 2 && allproc) {
		float out[4] = { 0, 0, 0, 0 };
		for (i = 0; i < nin; i++) {
			const char *nm = pdf_to_name(ctx, pdf_array_get(ctx, names, i));
			if (i == idx) for (j = 0; j < 4; j++) out[j] += color[i] * t->v[j];
			else out[!strcmp(nm, "Cyan") ? 0 : !strcmp(nm, "Magenta") ? 1 : !strcmp(nm, "Yellow") ? 2 : 3] += color[i];
		}
		for (j = 0; j < 4; j++) color[j] = out[j] > 1 ? 1 : out[j];
		pdf_drop_obj(ctx, *cs);
		*cs = PDF_NAME(DeviceCMYK); *n = 4;
		return 1;
	}
	st->skipped++;
	return 0;
}

static int close_to(const float *a, const float *b, int n, float tol)
{
	int i; for (i = 0; i < n; i++) if (fabsf(a[i] - b[i]) > tol) return 0;
	return 1;
}

static void swap_rewrite(fz_context *ctx, void *opaque, pdf_obj **cs, int *n, float color[FZ_MAX_COLORS])
{
	swap_state *st = opaque;
	const char *spot = NULL;
	int k = cs_kind(ctx, *cs, &spot);
	float tint = 1;
	const ppv_colour *f = st->from, *t = st->to;
	int match = 0;
	if (f->kind == 3) {
		if (k == 3 && spot && f->name && !strcmp(spot, f->name)) { match = 1; tint = color[0]; }
		else if (k == 4) { if (swap_devicen(ctx, st, cs, n, color)) st->changed++; return; }
	} else if (f->kind == k && k <= 2) {
		int nn = k == 0 ? 1 : k == 1 ? 3 : 4;
		if (*n == nn && close_to(color, f->v, nn, st->tol)) match = 1;
	}
	if (!match) return;
	st->changed++;
	pdf_drop_obj(ctx, *cs);
	switch (t->kind) {
	case 0: *cs = PDF_NAME(DeviceGray); *n = 1; color[0] = t->v[0]; break;
	case 1: *cs = PDF_NAME(DeviceRGB); *n = 3; memcpy(color, t->v, 3 * sizeof(float)); break;
	case 2: *cs = PDF_NAME(DeviceCMYK); *n = 4; memcpy(color, t->v, 4 * sizeof(float)); break;
	default:
		if (!st->to_sep) st->to_sep = new_separation(ctx, st->doc, t);
		*cs = pdf_keep_obj(ctx, st->to_sep); *n = 1;
		color[0] = f->kind == 3 ? tint : (t->tint > 0 ? t->tint : 1);
		break;
	}
}

int ppv_swap_colour(ppv_doc *d, int page, const ppv_colour *from, const ppv_colour *to, float tol, int *changed, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	swap_state st;
	pdf_color_filter_options co;
	int rc = 0;
	memset(&st, 0, sizeof st); memset(&co, 0, sizeof co);
	st.from = from; st.to = to; st.tol = tol; st.doc = d->pdf;
	co.opaque = &st; co.color_rewrite = swap_rewrite;
	fz_try(ctx) filter_pages(ctx, d->pdf, page, pdf_new_color_filter, &co);
	fz_always(ctx) {
		int i;
		pdf_drop_obj(ctx, st.to_sep);
		for (i = 0; i < st.ndn; i++) { pdf_drop_obj(ctx, st.dn_from[i]); pdf_drop_obj(ctx, st.dn_to[i]); }
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	if (changed) *changed = st.changed;
	return rc;
}

/* ------------------------------------------------------------------ convert to CMYK */

typedef struct {
	int keep_spots, neutral_to_k, images, changed, img_changed;
	fz_colorspace *dst;
} conv_state;

static void conv_rewrite(fz_context *ctx, void *opaque, pdf_obj **cs, int *n, float color[FZ_MAX_COLORS])
{
	conv_state *st = opaque;
	int k = cs_kind(ctx, *cs, NULL);
	float out[4];
	fz_colorspace *src = NULL;
	if (k == 2 || k == 5) return;                 /* already CMYK; patterns/indexed/lab untouched here */
	if ((k == 3 || k == 4) && st->keep_spots) return;
	if (st->neutral_to_k && ((k == 0 && *n == 1) || (k == 1 && *n == 3 && color[0] == color[1] && color[1] == color[2]))) {
		out[0] = out[1] = out[2] = 0; out[3] = 1 - color[0];
	} else if ((k == 3 || k == 4) && cs_kind(ctx, pdf_array_get(ctx, *cs, 2), NULL) == 2) {
		/* spot with a CMYK alternate: use the tint transform's CMYK values exactly (no ICC round trip) */
		pdf_function *fn = NULL;
		fz_var(fn);
		fz_try(ctx) {
			int j;
			fn = pdf_load_function(ctx, pdf_array_get(ctx, *cs, 3), *n, 4);
			pdf_eval_function(ctx, fn, color, *n, out, 4);
			for (j = 0; j < 4; j++) out[j] = out[j] < 0 ? 0 : out[j] > 1 ? 1 : out[j];
		}
		fz_always(ctx) pdf_drop_function(ctx, fn);
		fz_catch(ctx) { fz_ignore_error(ctx); return; }
	} else {
		fz_var(src);
		fz_try(ctx) {
			if (k == 0 && pdf_is_name(ctx, *cs)) src = fz_keep_colorspace(ctx, fz_device_gray(ctx));
			else if (k == 1 && pdf_is_name(ctx, *cs)) src = fz_keep_colorspace(ctx, fz_device_rgb(ctx));
			else src = pdf_load_colorspace(ctx, *cs);
			fz_convert_color(ctx, src, color, st->dst, out, NULL, fz_default_color_params);
		}
		fz_always(ctx) fz_drop_colorspace(ctx, src);
		fz_catch(ctx) { fz_ignore_error(ctx); return; }
	}
	pdf_drop_obj(ctx, *cs);
	*cs = PDF_NAME(DeviceCMYK); *n = 4;
	memcpy(color, out, sizeof out);
	st->changed++;
}

static void conv_image(fz_context *ctx, void *opaque, fz_image **image, fz_matrix ctm, pdf_obj *obj)
{
	conv_state *st = opaque;
	fz_image *img = *image, *nimg = NULL;
	fz_pixmap *pix = NULL, *conv = NULL;
	enum fz_colorspace_type t;
	(void)ctm; (void)obj;
	if (!st->images || !img || img->imagemask || !img->colorspace) return;
	t = fz_colorspace_type(ctx, img->colorspace);
	if (t == FZ_COLORSPACE_CMYK) return;
	if ((t == FZ_COLORSPACE_SEPARATION) && st->keep_spots) return;
	if (t == FZ_COLORSPACE_INDEXED) {
		fz_colorspace *base = img->colorspace;   /* an indexed image of spots stays as it is */
		(void)base;
	}
	fz_var(pix); fz_var(conv); fz_var(nimg);
	fz_try(ctx) {
		pix = fz_get_pixmap_from_image(ctx, img, NULL, NULL, NULL, NULL);
		conv = fz_convert_pixmap(ctx, pix, st->dst, NULL, NULL, fz_default_color_params, 1);
		nimg = fz_new_image_from_pixmap(ctx, conv, img->mask);
	}
	fz_always(ctx) { fz_drop_pixmap(ctx, pix); fz_drop_pixmap(ctx, conv); }
	fz_catch(ctx) { fz_drop_image(ctx, nimg); fz_ignore_error(ctx); return; }
	fz_drop_image(ctx, *image);
	*image = nimg;
	st->changed++; st->img_changed++;
}

static void conv_vertex(fz_context *ctx, void *opaque, fz_colorspace *dst_cs, float *d, fz_colorspace *src_cs, const float *s)
{
	(void)opaque;
	fz_convert_color(ctx, src_cs, s, dst_cs, d, NULL, fz_default_color_params);
}

static pdf_recolor_vertex *conv_shade(fz_context *ctx, void *opaque, fz_colorspace *src_cs, fz_colorspace **dst_cs)
{
	conv_state *st = opaque;
	enum fz_colorspace_type t = fz_colorspace_type(ctx, src_cs);
	if (t == FZ_COLORSPACE_CMYK) return NULL;
	if ((t == FZ_COLORSPACE_SEPARATION) && st->keep_spots) return NULL;
	*dst_cs = fz_keep_colorspace(ctx, st->dst);
	st->changed++;
	return conv_vertex;
}

int ppv_convert_cmyk(ppv_doc *d, int page, int keep_spots, int neutral_to_k, int images, int *changed, int *images_changed, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	conv_state st;
	pdf_color_filter_options co;
	int rc = 0;
	fz_colorspace *oi = NULL;
	memset(&st, 0, sizeof st); memset(&co, 0, sizeof co);
	st.keep_spots = keep_spots; st.neutral_to_k = neutral_to_k; st.images = images;
	fz_try(ctx) {
		oi = fz_document_output_intent(ctx, d->doc);
		st.dst = (oi && fz_colorspace_type(ctx, oi) == FZ_COLORSPACE_CMYK) ? oi : fz_device_cmyk(ctx);
		co.opaque = &st; co.color_rewrite = conv_rewrite; co.image_rewrite = conv_image; co.shade_rewrite = conv_shade;
		filter_pages(ctx, d->pdf, page, pdf_new_color_filter, &co);
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	if (changed) *changed = st.changed;
	if (images_changed) *images_changed = st.img_changed;
	return rc;
}

/* ------------------------------------------------------------------ content interpreter
 * A small tokenising interpreter over a page's content stream. It keeps the source bytes, so an edit replaces
 * only the bytes of the operators it changes; everything else is copied verbatim. */

typedef struct { int type; int64_t start, end; float num; char *str; int len; } ce_tok;

typedef struct {
	int kind; char spot[128]; float v[8]; int n;
	char raw[512]; int raw_ok;      /* operators that re-establish this colour */
	char csraw[160];
} ce_colour;

typedef struct {
	fz_matrix ctm;
	ce_colour fill, stroke;
	char fontraw[128]; char fontname[128];
	float fs, tc, tw, tz, tl, ts, lw;
} ce_gs;

typedef struct {
	int index; const char *kind; fz_rect bbox;
	int64_t ins, end;            /* where to insert colour ops; end of the painting operator */
	ce_colour fill, stroke;
	char *text;                  /* UTF-8, text objects only */
	/* for moving */
	fz_matrix ctm;               /* CTM when painted */
	int optok;                   /* token index of the painting operator */
	int clip;                    /* path also sets a clip (W/W*): not movable */
	fz_matrix tm0, tm1, tlm1;    /* text: matrix before / after the show, line matrix after */
	float fs, tz;
} ce_obj;

typedef struct {
	fz_context *ctx; pdf_document *doc; pdf_obj *pageobj, *res;
	unsigned char *src; size_t srclen;
	ce_tok *toks; int ntoks, captoks;
	ce_obj *objs; int nobjs, capobjs;
	ce_gs gs[64]; int gsp;
	fz_matrix tm, tlm;
	fz_rect path; int path_first; int path_empty; int path_clip;
	/* font cache */
	struct { char name[128]; pdf_font_desc *fd; } fonts[64]; int nfonts;
} ce;

static fz_buffer *page_content(fz_context *ctx, pdf_obj *page)
{
	pdf_obj *c = pdf_dict_get(ctx, page, PDF_NAME(Contents));
	fz_buffer *out = fz_new_buffer(ctx, 4096);
	fz_try(ctx) {
		if (pdf_is_array(ctx, c)) {
			int i, n = pdf_array_len(ctx, c);
			for (i = 0; i < n; i++) {
				fz_buffer *b = pdf_load_stream(ctx, pdf_array_get(ctx, c, i));
				fz_append_buffer(ctx, out, b); fz_append_byte(ctx, out, '\n');
				fz_drop_buffer(ctx, b);
			}
		} else if (pdf_is_stream(ctx, c)) {
			fz_buffer *b = pdf_load_stream(ctx, c);
			fz_append_buffer(ctx, out, b);
			fz_drop_buffer(ctx, b);
		}
	}
	fz_catch(ctx) { fz_drop_buffer(ctx, out); fz_rethrow(ctx); }
	return out;
}

static void ce_push_tok(ce *e, ce_tok t)
{
	if (e->ntoks == e->captoks) {
		e->captoks = e->captoks ? e->captoks * 2 : 1024;
		e->toks = fz_realloc(e->ctx, e->toks, e->captoks * sizeof *e->toks);
	}
	e->toks[e->ntoks++] = t;
}

static void ce_tokenise(ce *e)
{
	fz_context *ctx = e->ctx;
	fz_buffer *b = fz_new_buffer_from_shared_data(ctx, e->src, e->srclen);
	fz_stream *stm = NULL;
	pdf_lexbuf lb;
	pdf_lexbuf_init(ctx, &lb, PDF_LEXBUF_SMALL);
	fz_var(stm);
	fz_try(ctx) {
		stm = fz_open_buffer(ctx, b);
		for (;;) {
			int64_t start = fz_tell(ctx, stm);
			pdf_token tk = pdf_lex(ctx, stm, &lb);
			ce_tok t; memset(&t, 0, sizeof t);
			if (tk == PDF_TOK_EOF || tk == PDF_TOK_ERROR) break;
			t.type = tk; t.start = start; t.end = fz_tell(ctx, stm);
			if (tk == PDF_TOK_INT) t.num = (float)lb.i;
			else if (tk == PDF_TOK_REAL) t.num = lb.f;
			else if (tk == PDF_TOK_STRING || tk == PDF_TOK_NAME || tk == PDF_TOK_KEYWORD) {
				t.str = fz_malloc(ctx, lb.len + 1); memcpy(t.str, lb.scratch, lb.len); t.str[lb.len] = 0; t.len = (int)lb.len;
			}
			ce_push_tok(e, t);
			if (tk == PDF_TOK_KEYWORD && !strcmp(t.str, "ID")) {
				/* inline image data: skip one white byte, then up to whitespace EI whitespace */
				int c, p1 = 0, p2 = 0;
				fz_read_byte(ctx, stm);
				for (;;) {
					c = fz_read_byte(ctx, stm);
					if (c == EOF) break;
					if (p2 == 'E' && c == 'I') {
						int nx = fz_peek_byte(ctx, stm);
						if (nx == EOF || nx == ' ' || nx == '\n' || nx == '\r' || nx == '\t') break;
					}
					p1 = p2; p2 = c; (void)p1;
				}
				{ ce_tok ei; memset(&ei, 0, sizeof ei); ei.type = PDF_TOK_KEYWORD; ei.start = t.end; ei.end = fz_tell(ctx, stm);
				  ei.str = fz_strdup(ctx, "EI"); ei.len = 2; ce_push_tok(e, ei); }
			}
		}
	}
	fz_always(ctx) { fz_drop_stream(ctx, stm); fz_drop_buffer(ctx, b); pdf_lexbuf_fin(ctx, &lb); }
	fz_catch(ctx) fz_rethrow(ctx);
}

static pdf_obj *ce_resource(ce *e, pdf_obj *type, const char *name)
{
	return pdf_dict_gets(e->ctx, pdf_dict_get(e->ctx, e->res, type), name);
}

static pdf_font_desc *ce_font(ce *e, const char *name)
{
	int i;
	pdf_resource_stack rs;
	pdf_obj *fo;
	for (i = 0; i < e->nfonts; i++) if (!strcmp(e->fonts[i].name, name)) return e->fonts[i].fd;
	if (e->nfonts == 64) return NULL;
	fo = ce_resource(e, PDF_NAME(Font), name);
	if (!fo) return NULL;
	rs.next = NULL; rs.resources = e->res;
	fz_strlcpy(e->fonts[e->nfonts].name, name, sizeof e->fonts[0].name);
	e->fonts[e->nfonts].fd = NULL;
	fz_try(e->ctx) e->fonts[e->nfonts].fd = pdf_load_font(e->ctx, e->doc, &rs, fo);
	fz_catch(e->ctx) fz_ignore_error(e->ctx);
	return e->fonts[e->nfonts++].fd;
}

static void ce_span(ce *e, int a, int b, char *out, int outlen, int *ok)
{
	/* source text of tokens a..b (inclusive), trimmed */
	int64_t s = e->toks[a].start, t = e->toks[b].end;
	int n;
	while (s < t && (e->src[s] == ' ' || e->src[s] == '\n' || e->src[s] == '\r' || e->src[s] == '\t')) s++;
	n = (int)(t - s);
	if (n >= outlen) { if (ok) *ok = 0; n = outlen - 1; }
	memcpy(out, e->src + s, n); out[n] = 0;
}

static void colour_desc(const ce_colour *c, char *out, int outlen)
{
	switch (c->kind) {
	case 0: snprintf(out, outlen, "Gray %.0f%%", (1 - c->v[0]) * 100); break;
	case 1: snprintf(out, outlen, "RGB %.0f %.0f %.0f", c->v[0] * 255, c->v[1] * 255, c->v[2] * 255); break;
	case 2: snprintf(out, outlen, "CMYK %.0f %.0f %.0f %.0f", c->v[0] * 100, c->v[1] * 100, c->v[2] * 100, c->v[3] * 100); break;
	case 3: snprintf(out, outlen, "Spot %s %.0f%%", c->spot, c->v[0] * 100); break;
	case 4: snprintf(out, outlen, "DeviceN"); break;
	default: snprintf(out, outlen, "Other"); break;
	}
}

static void ce_add_obj(ce *e, const char *kind, fz_rect bbox, int64_t ins, int64_t end, char *text)
{
	ce_obj *o;
	if (e->nobjs == e->capobjs) {
		e->capobjs = e->capobjs ? e->capobjs * 2 : 256;
		e->objs = fz_realloc(e->ctx, e->objs, e->capobjs * sizeof *e->objs);
	}
	o = &e->objs[e->nobjs];
	o->index = e->nobjs; o->kind = kind; o->bbox = bbox; o->ins = ins; o->end = end;
	o->fill = e->gs[e->gsp].fill; o->stroke = e->gs[e->gsp].stroke; o->text = text;
	o->ctm = e->gs[e->gsp].ctm; o->optok = -1; o->clip = 0;
	o->tm0 = o->tm1 = o->tlm1 = fz_identity; o->fs = e->gs[e->gsp].fs; o->tz = e->gs[e->gsp].tz;
	e->nobjs++;
}

static void ce_path_point(ce *e, float x, float y)
{
	fz_point p = fz_transform_point_xy(x, y, e->gs[e->gsp].ctm);
	e->path = fz_include_point_in_rect(e->path, p);
}

/* Decoded glyphs of one text-showing operator. */
typedef struct {
	unsigned char code[4]; int nb; int cid; int ucs[4]; int nu; float w; float kern_before;
} ce_glyph;

typedef struct { ce_glyph *g; int n, cap; float tail_kern; } ce_run;

static void run_push(fz_context *ctx, ce_run *r, ce_glyph g)
{
	if (r->n == r->cap) { r->cap = r->cap ? r->cap * 2 : 64; r->g = fz_realloc(ctx, r->g, r->cap * sizeof *r->g); }
	r->g[r->n++] = g;
}

static void decode_string(ce *e, pdf_font_desc *fd, const unsigned char *s, int len, float *kern, ce_run *r)
{
	const unsigned char *end = s + len;
	while (s < end) {
		ce_glyph g; unsigned int cpt = 0; int nb;
		memset(&g, 0, sizeof g);
		nb = fd ? pdf_decode_cmap(fd->encoding, (unsigned char *)s, (unsigned char *)end, &cpt) : 1;
		if (nb <= 0) nb = 1;
		if (!fd) cpt = *s;
		g.nb = nb > 4 ? 4 : nb; memcpy(g.code, s, g.nb);
		g.cid = fd ? pdf_lookup_cmap(fd->encoding, cpt) : (int)cpt;
		if (g.cid < 0) g.cid = 0;
		if (fd && fd->to_unicode) g.nu = pdf_lookup_cmap_full(fd->to_unicode, g.cid, g.ucs);
		if (g.nu <= 0 && fd && fd->cid_to_ucs && (size_t)g.cid < fd->cid_to_ucs_len && fd->cid_to_ucs[g.cid]) { g.ucs[0] = fd->cid_to_ucs[g.cid]; g.nu = 1; }
		if (g.nu <= 0) { g.ucs[0] = 0xFFFD; g.nu = 1; }
		if (g.nu > 4) g.nu = 4;
		g.w = fd ? (float)pdf_lookup_hmtx(e->ctx, fd, g.cid).w : 500;
		g.kern_before = *kern; *kern = 0;
		run_push(e->ctx, r, g);
		s += nb;
	}
}

/* Glyphs of the show operator whose operands are toks[a..b-1]. */
static void ce_decode_show(ce *e, const char *op, int a, int b, ce_run *r)
{
	ce_gs *g = &e->gs[e->gsp];
	pdf_font_desc *fd = ce_font(e, g->fontname);
	float kern = 0;
	int i;
	memset(r, 0, sizeof *r);
	if (!strcmp(op, "TJ")) {
		for (i = a; i < b; i++) {
			ce_tok *t = &e->toks[i];
			if (t->type == PDF_TOK_STRING) decode_string(e, fd, (unsigned char *)t->str, t->len, &kern, r);
			else if (t->type == PDF_TOK_INT || t->type == PDF_TOK_REAL) kern += t->num;
		}
	} else {
		for (i = b - 1; i >= a; i--) if (e->toks[i].type == PDF_TOK_STRING) break;
		if (i >= a) decode_string(e, fd, (unsigned char *)e->toks[i].str, e->toks[i].len, &kern, r);
	}
	r->tail_kern = kern;
}

static float glyph_adv(ce_gs *g, ce_glyph *gl)
{
	float w = gl->w / 1000 * g->fs + g->tc + ((gl->nb == 1 && gl->code[0] == 32) ? g->tw : 0);
	return w * g->tz / 100;
}

static char *run_utf8(fz_context *ctx, ce_run *r)
{
	fz_buffer *b = fz_new_buffer(ctx, 64);
	char *out; int i, j;
	char tmp[8];
	for (i = 0; i < r->n; i++) for (j = 0; j < r->g[i].nu; j++) { int n = fz_runetochar(tmp, r->g[i].ucs[j]); fz_append_data(ctx, b, tmp, n); }
	out = buffer_to_cstr(ctx, b);
	fz_drop_buffer(ctx, b);
	return out;
}

/* Hook called for every text-showing operator (find/replace uses it). */
typedef void (ce_show_fn)(ce *e, void *opaque, const char *op, int optok, int a, int b, ce_run *r);

static void ce_set_colour(ce *e, ce_colour *c, const char *op, int a, int b, int stroke)
{
	int ok = 1, i, n = 0;
	char tmp[400];
	(void)stroke;
	if (!strcmp(op, "g") || !strcmp(op, "G")) { c->kind = 0; c->csraw[0] = 0; }
	else if (!strcmp(op, "rg") || !strcmp(op, "RG")) { c->kind = 1; c->csraw[0] = 0; }
	else if (!strcmp(op, "k") || !strcmp(op, "K")) { c->kind = 2; c->csraw[0] = 0; }
	else if (!strcmp(op, "cs") || !strcmp(op, "CS")) {
		const char *nm = (b > a && e->toks[b - 1].type == PDF_TOK_NAME) ? e->toks[b - 1].str : "DeviceGray";
		pdf_obj *cso = ce_resource(e, PDF_NAME(ColorSpace), nm);
		const char *spot = NULL;
		if (cso) c->kind = cs_kind(e->ctx, cso, &spot);
		else if (!strcmp(nm, "DeviceGray")) c->kind = 0;
		else if (!strcmp(nm, "DeviceRGB")) c->kind = 1;
		else if (!strcmp(nm, "DeviceCMYK")) c->kind = 2;
		else c->kind = 5;
		fz_strlcpy(c->spot, spot ? spot : "", sizeof c->spot);
		ce_span(e, a, b, c->csraw, sizeof c->csraw, &ok);   /* includes the cs operator itself */
		c->n = 0; memset(c->v, 0, sizeof c->v);
		if (c->kind == 3) c->v[0] = 1;
		fz_strlcpy(c->raw, c->csraw, sizeof c->raw); c->raw_ok = ok;
		return;
	}
	for (i = a; i < b && n < 8; i++) if (e->toks[i].type == PDF_TOK_INT || e->toks[i].type == PDF_TOK_REAL) c->v[n++] = e->toks[i].num;
	c->n = n;
	ce_span(e, a, b, tmp, sizeof tmp, &ok);
	if (c->csraw[0] && (op[0] == 's' || op[0] == 'S')) snprintf(c->raw, sizeof c->raw, "%s %s", c->csraw, tmp);
	else fz_strlcpy(c->raw, tmp, sizeof c->raw);
	c->raw_ok = ok && strlen(tmp) < sizeof c->raw - 170;
}

static void ce_run_content(ce *e, ce_show_fn *show, void *opaque)
{
	fz_context *ctx = e->ctx;
	int i, opstart = 0;
	ce_gs *g;
	e->gsp = 0;
	g = &e->gs[0];
	memset(g, 0, sizeof *g);
	g->ctm = fz_identity; g->tz = 100; g->lw = 1;
	g->fill.kind = 0; fz_strlcpy(g->fill.raw, "0 g", sizeof g->fill.raw); g->fill.raw_ok = 1;
	g->stroke.kind = 0; fz_strlcpy(g->stroke.raw, "0 G", sizeof g->stroke.raw); g->stroke.raw_ok = 1;
	e->path_empty = 1; e->tm = e->tlm = fz_identity;
	for (i = 0; i < e->ntoks; i++) {
		ce_tok *t = &e->toks[i];
		const char *op;
		int a = opstart, b = i;
		float *nums; int nn = 0; float nv[8];
		if (t->type != PDF_TOK_KEYWORD) continue;
		op = t->str;
		opstart = i + 1;
		g = &e->gs[e->gsp];
		{ int j; for (j = a; j < b && nn < 8; j++) if (e->toks[j].type == PDF_TOK_INT || e->toks[j].type == PDF_TOK_REAL) nv[nn++] = e->toks[j].num; }
		nums = nv;
		if (!strcmp(op, "q")) { if (e->gsp < 63) { e->gs[e->gsp + 1] = e->gs[e->gsp]; e->gsp++; } }
		else if (!strcmp(op, "Q")) { if (e->gsp > 0) e->gsp--; }
		else if (!strcmp(op, "cm") && nn == 6) { fz_matrix m = fz_make_matrix(nums[0], nums[1], nums[2], nums[3], nums[4], nums[5]); g->ctm = fz_concat(m, g->ctm); }
		else if (!strcmp(op, "w") && nn == 1) g->lw = nums[0];
		else if (!strcmp(op, "g") || !strcmp(op, "rg") || !strcmp(op, "k") || !strcmp(op, "cs") || !strcmp(op, "sc") || !strcmp(op, "scn"))
			ce_set_colour(e, &g->fill, op, a, i + 1 > b ? b : b, 0), (void)0;
		else if (!strcmp(op, "G") || !strcmp(op, "RG") || !strcmp(op, "K") || !strcmp(op, "CS") || !strcmp(op, "SC") || !strcmp(op, "SCN"))
			ce_set_colour(e, &g->stroke, op, a, b, 1);
		/* paths */
		else if (!strcmp(op, "m") || !strcmp(op, "l")) { if (e->path_empty) { e->path_first = a; e->path = fz_empty_rect; e->path_empty = 0; e->path_clip = 0; } if (nn >= 2) ce_path_point(e, nums[0], nums[1]); }
		else if (!strcmp(op, "c") || !strcmp(op, "v") || !strcmp(op, "y")) { int j; if (e->path_empty) { e->path_first = a; e->path = fz_empty_rect; e->path_empty = 0; e->path_clip = 0; } for (j = 0; j + 1 < nn; j += 2) ce_path_point(e, nums[j], nums[j + 1]); }
		else if (!strcmp(op, "re") && nn == 4) {
			if (e->path_empty) { e->path_first = a; e->path = fz_empty_rect; e->path_empty = 0; e->path_clip = 0; }
			ce_path_point(e, nums[0], nums[1]); ce_path_point(e, nums[0] + nums[2], nums[1] + nums[3]);
			ce_path_point(e, nums[0] + nums[2], nums[1]); ce_path_point(e, nums[0], nums[1] + nums[3]);
		}
		else if (!strcmp(op, "h")) { }
		else if (!strcmp(op, "W") || !strcmp(op, "W*")) { e->path_clip = 1; }
		else if (!strcmp(op, "n")) { e->path_empty = 1; }
		else if (!strcmp(op, "f") || !strcmp(op, "F") || !strcmp(op, "f*") || !strcmp(op, "S") || !strcmp(op, "s") ||
		         !strcmp(op, "B") || !strcmp(op, "B*") || !strcmp(op, "b") || !strcmp(op, "b*")) {
			const char *kind = (op[0] == 'f' || op[0] == 'F') ? "fill" : (op[0] == 'S' || op[0] == 's') ? "stroke" : "fillstroke";
			if (!e->path_empty) {
				fz_rect r = e->path;
				if (strcmp(kind, "fill")) { float ex = g->lw * fz_matrix_expansion(g->ctm) / 2; r.x0 -= ex; r.y0 -= ex; r.x1 += ex; r.y1 += ex; }
				ce_add_obj(e, kind, r, e->toks[e->path_first].start, t->end, NULL);
				e->objs[e->nobjs - 1].optok = i; e->objs[e->nobjs - 1].clip = e->path_clip;
			}
			e->path_empty = 1;
		}
		/* text */
		else if (!strcmp(op, "BT")) { e->tm = e->tlm = fz_identity; }
		else if (!strcmp(op, "Tf") && b - a >= 2) {
			int ok = 1;
			if (e->toks[a].type == PDF_TOK_NAME) { fz_strlcpy(g->fontname, e->toks[a].str, sizeof g->fontname); ce_span(e, a, a, g->fontraw, sizeof g->fontraw, &ok); }
			if (nn >= 1) g->fs = nums[nn - 1];
		}
		else if (!strcmp(op, "Tc") && nn == 1) g->tc = nums[0];
		else if (!strcmp(op, "Tw") && nn == 1) g->tw = nums[0];
		else if (!strcmp(op, "Tz") && nn == 1) g->tz = nums[0];
		else if (!strcmp(op, "TL") && nn == 1) g->tl = nums[0];
		else if (!strcmp(op, "Ts") && nn == 1) g->ts = nums[0];
		else if ((!strcmp(op, "Td") || !strcmp(op, "TD")) && nn == 2) {
			if (op[1] == 'D') g->tl = -nums[1];
			e->tlm = fz_concat(fz_translate(nums[0], nums[1]), e->tlm); e->tm = e->tlm;
		}
		else if (!strcmp(op, "Tm") && nn == 6) { e->tlm = e->tm = fz_make_matrix(nums[0], nums[1], nums[2], nums[3], nums[4], nums[5]); }
		else if (!strcmp(op, "T*")) { e->tlm = fz_concat(fz_translate(0, -g->tl), e->tlm); e->tm = e->tlm; }
		else if (!strcmp(op, "Tj") || !strcmp(op, "TJ") || !strcmp(op, "'") || !strcmp(op, "\"")) {
			ce_run r; int k; float x = 0, asc = 0.8f, desc = -0.2f;
			pdf_font_desc *fd;
			fz_matrix start;
			if (op[0] == '\'' || op[0] == '"') {
				if (op[0] == '"' && nn >= 2) { g->tw = nums[0]; g->tc = nums[1]; }
				e->tlm = fz_concat(fz_translate(0, -g->tl), e->tlm); e->tm = e->tlm;
			}
			start = e->tm;
			ce_decode_show(e, op, a, b, &r);
			fd = ce_font(e, g->fontname);
			if (fd && fd->ascent != 0) { asc = fd->ascent / 1000; desc = fd->descent / 1000; }
			for (k = 0; k < r.n; k++) { x += -r.g[k].kern_before / 1000 * g->fs * g->tz / 100; x += glyph_adv(g, &r.g[k]); }
			x += -r.tail_kern / 1000 * g->fs * g->tz / 100;
			if (show) show(e, opaque, op, i, a, b, &r);
			/* a show with no glyphs (e.g. "[-250] TJ", which only moves the pen) is not an object */
			if (r.n > 0) {
				fz_rect tr = fz_make_rect(fminf(0, x), desc * g->fs + g->ts, fmaxf(0, x), asc * g->fs + g->ts);
				ce_obj *no;
				ce_add_obj(e, "text", fz_transform_rect(tr, fz_concat(start, g->ctm)), a < b ? e->toks[a].start : t->start, t->end, run_utf8(ctx, &r));
				no = &e->objs[e->nobjs - 1];
				no->optok = i; no->tm0 = start; no->tm1 = fz_concat(fz_translate(x, 0), e->tm); no->tlm1 = e->tlm;
			}
			e->tm = fz_concat(fz_translate(x, 0), e->tm);
			fz_free(ctx, r.g);
		}
		/* images, forms, shadings */
		else if (!strcmp(op, "Do") && b > a && e->toks[b - 1].type == PDF_TOK_NAME) {
			pdf_obj *xo = ce_resource(e, PDF_NAME(XObject), e->toks[b - 1].str);
			if (pdf_name_eq(ctx, pdf_dict_get(ctx, xo, PDF_NAME(Subtype)), PDF_NAME(Form))) {
				fz_rect bb = pdf_dict_get_rect(ctx, xo, PDF_NAME(BBox));
				fz_matrix m = pdf_dict_get_matrix(ctx, xo, PDF_NAME(Matrix));
				ce_add_obj(e, "form", fz_transform_rect(bb, fz_concat(m, g->ctm)), e->toks[a].start, t->end, NULL);
			} else
				ce_add_obj(e, "image", fz_transform_rect(fz_unit_rect, g->ctm), e->toks[a].start, t->end, NULL);
			e->objs[e->nobjs - 1].optok = i;
		}
		else if (!strcmp(op, "EI")) {
			/* inline image: the object starts at its BI */
			int j = i - 1; int64_t st = t->start;
			while (j >= 0 && !(e->toks[j].type == PDF_TOK_KEYWORD && !strcmp(e->toks[j].str, "BI"))) j--;
			if (j >= 0) st = e->toks[j].start;
			ce_add_obj(e, "image", fz_transform_rect(fz_unit_rect, g->ctm), st, t->end, NULL);
			e->objs[e->nobjs - 1].optok = i;
		}
		else if (!strcmp(op, "sh")) { ce_add_obj(e, "shading", pdf_dict_get_inheritable_rect(ctx, e->pageobj, PDF_NAME(MediaBox)), b > a ? e->toks[a].start : t->start, t->end, NULL); e->objs[e->nobjs - 1].optok = i; }
	}
}

static void ce_init(ce *e, fz_context *ctx, pdf_document *doc, int page)
{
	fz_buffer *b;
	memset(e, 0, sizeof *e);
	e->ctx = ctx; e->doc = doc;
	e->pageobj = pdf_lookup_page_obj(ctx, doc, page);
	e->res = pdf_dict_get_inheritable(ctx, e->pageobj, PDF_NAME(Resources));
	b = page_content(ctx, e->pageobj);
	fz_try(ctx) {
		unsigned char *data; size_t n = fz_buffer_storage(ctx, b, &data);
		e->src = fz_malloc(ctx, n + 1); memcpy(e->src, data, n); e->src[n] = 0; e->srclen = n;
	}
	fz_always(ctx) fz_drop_buffer(ctx, b);
	fz_catch(ctx) fz_rethrow(ctx);
	ce_tokenise(e);
}

static void ce_fin(ce *e)
{
	int i;
	for (i = 0; i < e->ntoks; i++) fz_free(e->ctx, e->toks[i].str);
	for (i = 0; i < e->nobjs; i++) fz_free(e->ctx, e->objs[i].text);
	for (i = 0; i < e->nfonts; i++) pdf_drop_font(e->ctx, e->fonts[i].fd);
	fz_free(e->ctx, e->toks); fz_free(e->ctx, e->objs); fz_free(e->ctx, e->src);
}

/* Edits: replace source byte ranges [start,end) with text. */
typedef struct { int64_t start, end; char *text; } ce_patch;
typedef struct { ce_patch *p; int n, cap; } ce_patches;

static void patch_add(fz_context *ctx, ce_patches *ps, int64_t s, int64_t t, const char *text)
{
	if (ps->n == ps->cap) { ps->cap = ps->cap ? ps->cap * 2 : 16; ps->p = fz_realloc(ctx, ps->p, ps->cap * sizeof *ps->p); }
	ps->p[ps->n].start = s; ps->p[ps->n].end = t; ps->p[ps->n].text = fz_strdup(ctx, text); ps->n++;
}

static int patch_cmp(const void *a, const void *b)
{
	const ce_patch *x = a, *y = b;
	return x->start < y->start ? -1 : x->start > y->start ? 1 : (x->end < y->end ? -1 : x->end > y->end);
}

/* Writes the patched content as the page's single content stream. */
static void ce_commit(ce *e, ce_patches *ps)
{
	fz_context *ctx = e->ctx;
	fz_buffer *out = fz_new_buffer(ctx, e->srclen + 1024);
	int64_t pos = 0;
	int i;
	fz_try(ctx) {
		qsort(ps->p, ps->n, sizeof *ps->p, patch_cmp);
		for (i = 0; i < ps->n; i++) {
			if (ps->p[i].start < pos) continue;          /* overlapping edit: skip (should not happen) */
			fz_append_data(ctx, out, e->src + pos, ps->p[i].start - pos);
			fz_append_string(ctx, out, ps->p[i].text);
			pos = ps->p[i].end;
		}
		fz_append_data(ctx, out, e->src + pos, e->srclen - pos);
		{
			pdf_obj *stm = pdf_add_stream(ctx, e->doc, out, NULL, 0);
			pdf_dict_put_drop(ctx, e->pageobj, PDF_NAME(Contents), stm);
		}
	}
	fz_always(ctx) fz_drop_buffer(ctx, out);
	fz_catch(ctx) fz_rethrow(ctx);
}

static void patches_fin(fz_context *ctx, ce_patches *ps)
{
	int i; for (i = 0; i < ps->n; i++) fz_free(ctx, ps->p[i].text);
	fz_free(ctx, ps->p);
}

/* A resource name not yet used in /Resources/<type>. */
static void unique_res_name(fz_context *ctx, pdf_obj *res, pdf_obj *type, const char *prefix, char *out, int outlen)
{
	pdf_obj *dict = pdf_dict_get(ctx, res, type);
	int i;
	for (i = 1; i < 10000; i++) { snprintf(out, outlen, "%s%d", prefix, i); if (!pdf_dict_gets(ctx, dict, out)) return; }
}

static void put_resource(fz_context *ctx, pdf_document *doc, pdf_obj *pageobj, pdf_obj *type, const char *name, pdf_obj *val)
{
	pdf_obj *res = pdf_dict_get(ctx, pageobj, PDF_NAME(Resources));
	pdf_obj *dict;
	if (!res) {
		/* inherited (or missing): give the page its own copy, so other pages are not touched */
		pdf_obj *inh = pdf_dict_get_inheritable(ctx, pageobj, PDF_NAME(Resources));
		res = inh ? pdf_copy_dict(ctx, inh) : pdf_new_dict(ctx, doc, 4);
		pdf_dict_put_drop(ctx, pageobj, PDF_NAME(Resources), res);
	}
	dict = pdf_dict_get(ctx, res, type);
	if (!dict) dict = pdf_dict_put_dict(ctx, res, type, 4);
	pdf_dict_puts(ctx, dict, name, val);
}

/* ------------------------------------------------------------------ list / recolour objects */

static int obj_movable(const ce_obj *o)
{
	if (o->optok < 0 || o->clip) return 0;
	if (!strcmp(o->kind, "shading")) return 0;
	if (!strcmp(o->kind, "text") && o->fs == 0) return 0;
	return 1;
}

char *ppv_list_objects(ppv_doc *d, int page, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	ce e;
	fz_buffer *b = NULL;
	char *out = NULL;
	int i;
	char fill[200], stroke[200];
	memset(&e, 0, sizeof e);
	fz_var(b);
	fz_try(ctx) {
		ce_init(&e, ctx, d->pdf, page);
		ce_run_content(&e, NULL, NULL);
		b = fz_new_buffer(ctx, 4096);
		fz_append_byte(ctx, b, '[');
		for (i = 0; i < e.nobjs; i++) {
			ce_obj *o = &e.objs[i];
			colour_desc(&o->fill, fill, sizeof fill); colour_desc(&o->stroke, stroke, sizeof stroke);
			if (i) fz_append_byte(ctx, b, ',');
			fz_append_printf(ctx, b, "{\"i\":%d,\"kind\":", o->index); json_str(ctx, b, o->kind);
			fz_append_printf(ctx, b, ",\"mov\":%d", obj_movable(o) ? 1 : 0);
			fz_append_printf(ctx, b, ",\"bbox\":[%.3f,%.3f,%.3f,%.3f],\"fill\":", o->bbox.x0, o->bbox.y0, o->bbox.x1, o->bbox.y1);
			json_str(ctx, b, fill); fz_append_string(ctx, b, ",\"stroke\":"); json_str(ctx, b, stroke);
			if (o->text) { fz_append_string(ctx, b, ",\"text\":"); json_str(ctx, b, o->text); }
			fz_append_byte(ctx, b, '}');
		}
		fz_append_byte(ctx, b, ']');
		out = buffer_to_cstr(ctx, b);
	}
	fz_always(ctx) { fz_drop_buffer(ctx, b); ce_fin(&e); }
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); return NULL; }
	return out;
}

static void colour_ops(fz_context *ctx, pdf_document *doc, pdf_obj *pageobj, const ppv_colour *c, int stroke, char *out, int outlen)
{
	switch (c->kind) {
	case 0: snprintf(out, outlen, "%g %s", c->v[0], stroke ? "G" : "g"); break;
	case 1: snprintf(out, outlen, "%g %g %g %s", c->v[0], c->v[1], c->v[2], stroke ? "RG" : "rg"); break;
	case 2: snprintf(out, outlen, "%g %g %g %g %s", c->v[0], c->v[1], c->v[2], c->v[3], stroke ? "K" : "k"); break;
	default: {
		char name[32];
		pdf_obj *res = pdf_dict_get_inheritable(ctx, pageobj, PDF_NAME(Resources));
		pdf_obj *sep = NULL, *csd = pdf_dict_get(ctx, res, PDF_NAME(ColorSpace));
		int i, n = pdf_dict_len(ctx, csd);
		name[0] = 0;
		for (i = 0; i < n; i++) {     /* reuse the document's own Separation of that name on this page */
			const char *spot = NULL;
			if (cs_kind(ctx, pdf_dict_get_val(ctx, csd, i), &spot) == 3 && spot && c->name && !strcmp(spot, c->name)) {
				fz_strlcpy(name, pdf_to_name(ctx, pdf_dict_get_key(ctx, csd, i)), sizeof name); break;
			}
		}
		if (!name[0]) {
			unique_res_name(ctx, res, PDF_NAME(ColorSpace), "LpCS", name, sizeof name);
			sep = new_separation(ctx, doc, c);
			fz_try(ctx) put_resource(ctx, doc, pageobj, PDF_NAME(ColorSpace), name, sep);
			fz_always(ctx) pdf_drop_obj(ctx, sep);
			fz_catch(ctx) fz_rethrow(ctx);
		}
		snprintf(out, outlen, "/%s %s %g %s", name, stroke ? "CS" : "cs", c->tint > 0 ? c->tint : 1, stroke ? "SCN" : "scn");
	}
	}
}

int ppv_recolour_object(ppv_doc *d, int page, int index, int which, const ppv_colour *to, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	ce e;
	ce_patches ps;
	int rc = 0;
	memset(&e, 0, sizeof e); memset(&ps, 0, sizeof ps);
	fz_try(ctx) {
		ce_obj *o;
		ce_colour *old;
		char set[400], buf[1200];
		ce_init(&e, ctx, d->pdf, page);
		ce_run_content(&e, NULL, NULL);
		if (index < 0 || index >= e.nobjs) fz_throw(ctx, FZ_ERROR_GENERIC, "object %d is not on page %d", index, page + 1);
		o = &e.objs[index];
		if (!strcmp(o->kind, "image") || !strcmp(o->kind, "form") || !strcmp(o->kind, "shading"))
			fz_throw(ctx, FZ_ERROR_GENERIC, "this object is a%s %s; only paths and text can be recoloured", o->kind[0] == 'i' ? "n" : "", o->kind);
		if (which == 0 && !strcmp(o->kind, "stroke")) fz_throw(ctx, FZ_ERROR_GENERIC, "this object has no fill, only a stroke");
		if (which == 1 && !strcmp(o->kind, "fill")) fz_throw(ctx, FZ_ERROR_GENERIC, "this object has no stroke, only a fill");
		old = which ? &o->stroke : &o->fill;
		if (!old->raw_ok) fz_throw(ctx, FZ_ERROR_GENERIC, "can't restore the colour after this object safely");
		colour_ops(ctx, d->pdf, e.pageobj, to, which, set, sizeof set);
		snprintf(buf, sizeof buf, "\n%s\n", set);
		patch_add(ctx, &ps, o->ins, o->ins, buf);
		snprintf(buf, sizeof buf, "\n%s\n", old->raw);
		patch_add(ctx, &ps, o->end, o->end, buf);
		ce_commit(&e, &ps);
	}
	fz_always(ctx) { patches_fin(ctx, &ps); ce_fin(&e); }
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	return rc;
}

/* ------------------------------------------------------------------ text find / replace */

typedef struct { char font[128]; char path[1024]; int index; char ps[128]; fz_font *f; pdf_obj *ref; char res[32]; } fallback;

typedef struct {
	int *find; int nfind; int *repl; int nrepl;
	int keep, apply;
	fallback fb[16]; int nfb;
	ce_patches ps;
	fz_buffer *rep;   /* JSON entries */
	int nrep, replaced, page;
	/* fonts that need a fallback (report mode) */
	char need[32][128]; char needchars[32][64]; int nneed;
	char needinfo[32][256];
	int only_index;   /* >= 0: change only the text object with this index (whole run) */
} tr_state;

static int utf8_to_runes(const char *s, int *out, int max)
{
	int n = 0;
	while (s && *s && n < max) { int r; s += fz_chartorune(&r, s); out[n++] = r; }
	return n;
}

/* Code for unicode u in font fd, or -1. Sets *w (glyph-space width) and code bytes. */
static int font_code_for(fz_context *ctx, pdf_font_desc *fd, int simple, int u, unsigned char *code, int *nb, float *w)
{
	int cid, maxcid = simple ? 256 : 65536;
	for (cid = 0; cid < maxcid; cid++) {
		int ucs[8], nu = 0, match = 0;
		if (fd->to_unicode) nu = pdf_lookup_cmap_full(fd->to_unicode, cid, ucs);
		if (nu == 1 && ucs[0] == u) match = 1;
		else if (nu <= 0 && fd->cid_to_ucs && (size_t)cid < fd->cid_to_ucs_len && fd->cid_to_ucs[cid] == u) match = 1;
		if (!match) continue;
		{
			int gid = pdf_font_cid_to_gid(ctx, fd, cid);
			int present = 0;
			if (gid > 0 && fd->font) {
				fz_rect r = fz_bound_glyph(ctx, fd->font, gid, fz_identity);
				present = (u == ' ' || u == 0xA0) || !fz_is_empty_rect(r);
			}
			if (!present) continue;
		}
		*w = (float)pdf_lookup_hmtx(ctx, fd, cid).w;
		if (simple) { code[0] = (unsigned char)cid; *nb = 1; }
		else { code[0] = (unsigned char)(cid >> 8); code[1] = (unsigned char)cid; *nb = 2; }
		return cid;
	}
	return -1;
}

static fallback *find_fallback(tr_state *st, const char *font)
{
	int i; for (i = 0; i < st->nfb; i++) if (!strcmp(st->fb[i].font, font)) return &st->fb[i];
	return NULL;
}

typedef struct { int fb; unsigned char code[4]; int nb; float w; float kern; } out_glyph;   /* fb = -1: original font */

static void emit_runs(fz_context *ctx, fz_buffer *b, out_glyph *og, int n, float tail, tr_state *st, ce_gs *g)
{
	int i = 0;
	while (i < n) {
		int f = og[i].fb, j;
		if (f >= 0) fz_append_printf(ctx, b, " /%s %g Tf", st->fb[f].res, g->fs);
		fz_append_string(ctx, b, " [");
		for (j = i; j < n && og[j].fb == f; j++) {
			int k;
			if (og[j].kern != 0) fz_append_printf(ctx, b, " %g ", og[j].kern);
			fz_append_byte(ctx, b, '<');
			for (k = 0; k < og[j].nb; k++) fz_append_printf(ctx, b, "%02X", og[j].code[k]);
			fz_append_byte(ctx, b, '>');
		}
		if (j == n && tail != 0) fz_append_printf(ctx, b, " %g", tail);
		fz_append_string(ctx, b, "] TJ");
		if (f >= 0) fz_append_printf(ctx, b, " %s %g Tf", g->fontraw, g->fs);
		i = j;
	}
}

static void tr_show(ce *e, void *opaque, const char *op, int optok, int a, int b, ce_run *r)
{
	fz_context *ctx = e->ctx;
	tr_state *st = opaque;
	ce_gs *g = &e->gs[e->gsp];
	pdf_font_desc *fd = ce_font(e, g->fontname);
	pdf_obj *fobj = ce_resource(e, PDF_NAME(Font), g->fontname);
	const char *base = clean_font_name(pdf_dict_get_name(ctx, fobj, PDF_NAME(BaseFont)));
	int simple = !pdf_name_eq(ctx, pdf_dict_get(ctx, fobj, PDF_NAME(Subtype)), PDF_NAME(Type0));
	int *chars, *cg, nch = 0, i, k, m, any = 0;
	out_glyph *og; int nog = 0;
	char reason[200]; reason[0] = 0;
	if (!fd || r->n == 0 || st->nfind == 0) return;
	if (st->only_index >= 0 && e->nobjs != st->only_index) return;   /* the object this show becomes is objs[nobjs] */
	/* flatten to characters with glyph index */
	for (i = 0; i < r->n; i++) nch += r->g[i].nu;
	chars = fz_malloc(ctx, (nch + 1) * sizeof(int)); cg = fz_malloc(ctx, (nch + 1) * sizeof(int));
	og = fz_malloc(ctx, (r->n + st->nrepl * (nch / (st->nfind ? st->nfind : 1) + 1) + 8) * sizeof *og);
	nch = 0;
	for (i = 0; i < r->n; i++) for (k = 0; k < r->g[i].nu; k++) { chars[nch] = r->g[i].ucs[k]; cg[nch] = i; nch++; }
	if (!simple && fd->encoding && strncmp(fd->encoding->cmap_name, "Identity", 8))
		snprintf(reason, sizeof reason, "font %s uses the %s encoding, which Loupe can't write to", base, fd->encoding->cmap_name);
	i = 0;
	while (i < r->n) {
		/* character index of glyph i */
		int ci = 0, gi, g1, matched = 0;
		for (gi = 0; gi < i; gi++) ci += r->g[gi].nu;
		if (ci + st->nfind <= nch) {
			matched = 1;
			for (m = 0; m < st->nfind; m++) if (chars[ci + m] != st->find[m]) { matched = 0; break; }
			if (matched) {
				g1 = cg[ci + st->nfind - 1] + 1;
				/* match must end on a glyph boundary */
				{ int cend = 0; for (gi = 0; gi < g1; gi++) cend += r->g[gi].nu; if (cend != ci + st->nfind) matched = 0; }
			}
		}
		if (!matched) {
			og[nog].fb = -1; memcpy(og[nog].code, r->g[i].code, 4); og[nog].nb = r->g[i].nb; og[nog].w = r->g[i].w; og[nog].kern = r->g[i].kern_before; nog++;
			i++; continue;
		}
		{
			float units = 0, a_old = 0, a_new = 0, tcu = g->fs != 0 ? g->tc * 1000 / g->fs : 0;
			char missing[64]; int nmiss = 0;
			const char *fbname = NULL;
			int first_new = nog;
			missing[0] = 0;
			for (gi = i; gi < g1; gi++) { a_old += r->g[gi].w + tcu; if (gi > i) a_old -= r->g[gi].kern_before; }
			for (m = 0; m < st->nrepl; m++) {
				unsigned char code[4]; int nb = 0; float w = 0;
				out_glyph o; memset(&o, 0, sizeof o);
				if (!reason[0] && font_code_for(ctx, fd, simple, st->repl[m], code, &nb, &w) >= 0) {
					o.fb = -1; memcpy(o.code, code, 4); o.nb = nb; o.w = w;
				} else {
					fallback *f = find_fallback(st, base);
					char tmp[8]; int tn = fz_runetochar(tmp, st->repl[m]);
					{ size_t L = strlen(missing); if ((int)L + tn < (int)sizeof missing - 1) { memcpy(missing + L, tmp, tn); missing[L + tn] = 0; } }
					nmiss++;
					if (f && st->apply) {
						int gid;
						if (!f->f) {
							f->f = fz_new_font_from_file(ctx, f->ps[0] ? f->ps : NULL, f->path, f->index, 0);
							f->ref = pdf_add_cid_font(ctx, e->doc, f->f);
							unique_res_name(ctx, pdf_dict_get_inheritable(ctx, e->pageobj, PDF_NAME(Resources)), PDF_NAME(Font), "LpFb", f->res, sizeof f->res);
							put_resource(ctx, e->doc, e->pageobj, PDF_NAME(Font), f->res, f->ref);
						}
						gid = fz_encode_character(ctx, f->f, st->repl[m]);
						if (gid <= 0) { snprintf(reason, sizeof reason, "the installed font %s has no glyph for one of the new characters either", f->font); }
						o.fb = (int)(f - st->fb); o.code[0] = (unsigned char)(gid >> 8); o.code[1] = (unsigned char)gid; o.nb = 2;
						o.w = fz_advance_glyph(ctx, f->f, gid, 0) * 1000;
						fbname = f->path;
					} else if (!f) {
						if (!reason[0] && !st->apply) { /* report mode: just record */ }
					}
				}
				a_new += o.w + tcu;
				og[nog++] = o;
			}
			if (nog > first_new) og[first_new].kern = r->g[i].kern_before;
			if (nmiss && !find_fallback(st, base) && st->apply && !reason[0])
				snprintf(reason, sizeof reason, "no installed font was given for the missing glyphs");
			/* report entry */
			if (st->nrep) fz_append_byte(ctx, st->rep, ',');
			fz_append_printf(ctx, st->rep, "{\"page\":%d,\"font\":", st->page + 1); json_str(ctx, st->rep, base);
			fz_append_string(ctx, st->rep, ",\"missing\":"); json_str(ctx, st->rep, missing);
			units = a_new - a_old;
			{
				fz_matrix trm = fz_concat(e->tm, g->ctm);
				float mm = units / 1000 * g->fs * g->tz / 100 * fz_matrix_expansion(trm) * 25.4f / 72;
				fz_append_printf(ctx, st->rep, ",\"widthChangeMM\":%.2f", mm);
			}
			if (fbname) { fz_append_string(ctx, st->rep, ",\"fallbackFile\":"); json_str(ctx, st->rep, fbname); }
			if (reason[0]) { fz_append_string(ctx, st->rep, ",\"problem\":"); json_str(ctx, st->rep, reason); }
			fz_append_byte(ctx, st->rep, '}');
			st->nrep++;
			if (nmiss && !find_fallback(st, base)) {
				int q, found = -1;
				for (q = 0; q < st->nneed; q++) if (!strcmp(st->need[q], base)) found = q;
				if (found < 0 && st->nneed < 32) {
					pdf_obj *desc = pdf_dict_get(ctx, fobj, PDF_NAME(FontDescriptor));
					if (!desc) desc = pdf_dict_get(ctx, pdf_array_get(ctx, pdf_dict_get(ctx, fobj, PDF_NAME(DescendantFonts)), 0), PDF_NAME(FontDescriptor));
					found = st->nneed++;
					fz_strlcpy(st->need[found], base, sizeof st->need[0]); st->needchars[found][0] = 0;
					snprintf(st->needinfo[found], sizeof st->needinfo[0], "\"family\":\"%s\",\"weight\":%d,\"italic\":%d",
						pdf_to_text_string(ctx, pdf_dict_gets(ctx, desc, "FontFamily")), pdf_to_int(ctx, pdf_dict_gets(ctx, desc, "FontWeight")),
						(pdf_dict_get_int(ctx, desc, PDF_NAME(Flags)) & PDF_FD_ITALIC) ? 1 : 0);
				}
				if (found >= 0 && strlen(st->needchars[found]) + strlen(missing) < sizeof st->needchars[0] - 1) strcat(st->needchars[found], missing);
			}
			if (!reason[0] && (!nmiss || find_fallback(st, base))) {
				any = 1;
				/* the rest of the run keeps its place: a TJ adjustment before the next original glyph */
				if (st->keep && g1 < r->n) r->g[g1].kern_before += units;
			}
			else { /* keep the original glyphs */
				nog = first_new;
				for (gi = i; gi < g1; gi++) { og[nog].fb = -1; memcpy(og[nog].code, r->g[gi].code, 4); og[nog].nb = r->g[gi].nb; og[nog].w = r->g[gi].w; og[nog].kern = r->g[gi].kern_before; nog++; }
			}
			reason[0] = 0;
			i = g1;
		}
	}
	if (any && st->apply) {
		fz_buffer *nb = fz_new_buffer(ctx, 256);
		char *txt;
		if (op[0] == '\'') fz_append_string(ctx, nb, " T*");
		else if (op[0] == '"' && b - a >= 3) {
			char aw[64], ac[64]; int ok = 1;
			ce_span(e, a, a, aw, sizeof aw, &ok); ce_span(e, a + 1, a + 1, ac, sizeof ac, &ok);
			fz_append_printf(ctx, nb, " %s Tw %s Tc T*", aw, ac);
		}
		emit_runs(ctx, nb, og, nog, r->tail_kern, st, g);
		fz_append_byte(ctx, nb, '\n');
		txt = buffer_to_cstr(ctx, nb);
		patch_add(ctx, &st->ps, a < b ? e->toks[a].start : e->toks[optok].start, e->toks[optok].end, txt);
		free(txt);
		fz_drop_buffer(ctx, nb);
		st->replaced++;
	}
	fz_free(ctx, chars); fz_free(ctx, cg); fz_free(ctx, og);
}

static char *text_edit(ppv_doc *d, int page, const char *find, const char *repl, const char *fallbacks, int keep_in_place, int apply, int only_index, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	tr_state st;
	char *out = NULL;
	int first, last, p, found = 0, i;
	ce e;
	memset(&st, 0, sizeof st);
	st.only_index = only_index;
	memset(&e, 0, sizeof e);
	st.find = calloc(1024, sizeof(int)); st.repl = calloc(1024, sizeof(int));
	st.nfind = utf8_to_runes(find, st.find, 1024); st.nrepl = utf8_to_runes(repl, st.repl, 1024);
	st.keep = keep_in_place; st.apply = apply;
	/* fallbacks: "Font\tpath\tindex[\tPostScriptName]\n" */
	if (fallbacks) {
		const char *s = fallbacks;
		while (*s && st.nfb < 16) {
			const char *t1 = strchr(s, '\t'), *t2 = t1 ? strchr(t1 + 1, '\t') : NULL, *nl = strchr(s, '\n');
			if (!t1 || !t2) break;
			if (!nl) nl = s + strlen(s);
			snprintf(st.fb[st.nfb].font, sizeof st.fb[0].font, "%.*s", (int)(t1 - s), s);
			snprintf(st.fb[st.nfb].path, sizeof st.fb[0].path, "%.*s", (int)(t2 - t1 - 1), t1 + 1);
			st.fb[st.nfb].index = atoi(t2 + 1);
			{ const char *t3 = strchr(t2 + 1, '\t'); if (t3 && t3 < nl) snprintf(st.fb[st.nfb].ps, sizeof st.fb[0].ps, "%.*s", (int)(nl - t3 - 1), t3 + 1); }
			st.nfb++;
			s = *nl ? nl + 1 : nl;
		}
	}
	fz_var(out);
	fz_try(ctx) {
		if (st.nfind == 0) fz_throw(ctx, FZ_ERROR_GENERIC, "nothing to find");
		st.rep = fz_new_buffer(ctx, 1024);
		page_range(ctx, d->pdf, page, &first, &last);
		for (p = first; p <= last; p++) {
			fz_quad q[64];
			found += fz_search_page_number(ctx, d->doc, p, find, NULL, q, 64);
			st.page = p;
			memset(&st.ps, 0, sizeof st.ps);
			ce_init(&e, ctx, d->pdf, p);
			ce_run_content(&e, tr_show, &st);
			if (st.ps.n) ce_commit(&e, &st.ps);
			patches_fin(ctx, &st.ps); memset(&st.ps, 0, sizeof st.ps);
			ce_fin(&e); memset(&e, 0, sizeof e);
		}
		{
			fz_buffer *b = fz_new_buffer(ctx, 1024);
			fz_append_printf(ctx, b, "{\"foundInPageText\":%d,\"replaced\":%d,\"matches\":[", found, st.replaced);
			{ unsigned char *data; size_t n = fz_buffer_storage(ctx, st.rep, &data); fz_append_data(ctx, b, data, n); }
			fz_append_string(ctx, b, "],\"needFallback\":[");
			for (i = 0; i < st.nneed; i++) {
				if (i) fz_append_byte(ctx, b, ',');
				fz_append_string(ctx, b, "{\"font\":"); json_str(ctx, b, st.need[i]);
				fz_append_string(ctx, b, ",\"chars\":"); json_str(ctx, b, st.needchars[i]);
				fz_append_printf(ctx, b, ",%s}", st.needinfo[i]);
			}
			fz_append_string(ctx, b, "]}");
			out = buffer_to_cstr(ctx, b);
			fz_drop_buffer(ctx, b);
		}
	}
	fz_always(ctx) {
		fz_drop_buffer(ctx, st.rep);
		patches_fin(ctx, &st.ps);
		ce_fin(&e);
		for (i = 0; i < st.nfb; i++) { fz_drop_font(ctx, st.fb[i].f); pdf_drop_obj(ctx, st.fb[i].ref); }
		free(st.find); free(st.repl);
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); free(out); return NULL; }
	return out;
}

char *ppv_text_replace(ppv_doc *d, int page, const char *find, const char *repl, const char *fallbacks, int keep_in_place, int apply, char *err, int errlen)
{
	return text_edit(d, page, find, repl, fallbacks, keep_in_place, apply, -1, err, errlen);
}

char *ppv_text_set_object(ppv_doc *d, int page, int index, const char *text, const char *fallbacks, int apply, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	ce e;
	char *old = NULL, *out;
	memset(&e, 0, sizeof e);
	fz_var(old);
	fz_try(ctx) {
		ce_init(&e, ctx, d->pdf, page);
		ce_run_content(&e, NULL, NULL);
		if (index < 0 || index >= e.nobjs) fz_throw(ctx, FZ_ERROR_GENERIC, "object %d is not on page %d", index, page + 1);
		if (strcmp(e.objs[index].kind, "text") || !e.objs[index].text || !e.objs[index].text[0])
			fz_throw(ctx, FZ_ERROR_GENERIC, "this object is not text");
		if (!text || !text[0]) fz_throw(ctx, FZ_ERROR_GENERIC, "the new text is empty");
		old = fz_strdup(ctx, e.objs[index].text);
	}
	fz_always(ctx) ce_fin(&e);
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); return NULL; }
	out = text_edit(d, page, old, text, fallbacks, 0, apply, index, err, errlen);
	fz_free(ctx, old);
	return out;
}

/* ------------------------------------------------------------------ move */

static void fmt_matrix(char *out, int outlen, fz_matrix m)
{
	snprintf(out, outlen, "%.6g %.6g %.6g %.6g %.6g %.6g", m.a, m.b, m.c, m.d, m.e, m.f);
}

/* Moves an object by dx, dy (page space): a translation through ppv_transform_object. */
int ppv_move_object(ppv_doc *d, int page, int index, float dx, float dy, char *err, int errlen)
{
	return ppv_transform_object(d, page, index, 1, 0, 0, 1, dx, dy, err, errlen);
}

int ppv_transform_object(ppv_doc *d, int page, int index, float pa, float pb, float pc, float pd, float pe, float pf, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	ce e;
	ce_patches ps;
	int rc = 0;
	memset(&e, 0, sizeof e); memset(&ps, 0, sizeof ps);
	fz_try(ctx) {
		ce_obj *o;
		fz_matrix m;
		char cm[200], buf[1600];
		ce_init(&e, ctx, d->pdf, page);
		ce_run_content(&e, NULL, NULL);
		if (index < 0 || index >= e.nobjs) fz_throw(ctx, FZ_ERROR_GENERIC, "object %d is not on page %d", index, page + 1);
		o = &e.objs[index];
		if (!obj_movable(o)) fz_throw(ctx, FZ_ERROR_GENERIC, "this %s can't be moved or resized", o->kind);
		if (fabsf(fz_matrix_expansion(o->ctm)) < 1e-9f) fz_throw(ctx, FZ_ERROR_GENERIC, "this object has no size");
		{
			fz_matrix pm = { pa, pb, pc, pd, pe, pf };
			if (fabsf(pa * pd - pb * pc) < 1e-6f) fz_throw(ctx, FZ_ERROR_GENERIC, "the object can't be scaled to nothing");
			/* transform in page space: p * M * ctm = p * ctm * P  =>  M = ctm * P * ctm^-1 */
			m = fz_concat(fz_concat(o->ctm, pm), fz_invert_matrix(o->ctm));
		}
		fmt_matrix(cm, sizeof cm, m);
		if (strcmp(o->kind, "text")) {
			snprintf(buf, sizeof buf, "\nq %s cm\n", cm);
			patch_add(ctx, &ps, o->ins, o->ins, buf);
			patch_add(ctx, &ps, o->end, o->end, "\nQ\n");
		} else {
			/* Inside a text object q/cm are not allowed: close it, move, reopen at the same text position,
			 * then restore and put the pen back where the original show left it. */
			const char *op = e.toks[o->optok].str;
			char t0[200], tl[200], pre[600], post[600], strsrc[1];
			fz_matrix delta = fz_concat(o->tm1, fz_invert_matrix(o->tlm1));
			(void)strsrc;
			fmt_matrix(t0, sizeof t0, o->tm0);
			fmt_matrix(tl, sizeof tl, o->tlm1);
			if (op[0] == '\'' || op[0] == '"') {
				/* rewrite the line-advancing show as a plain Tj (the line move is already in tm0) */
				int a = -1, j, ok = 1;
				char sbuf[1200], aw[64] = "", ac[64] = "";
				for (j = o->optok - 1; j >= 0 && e.toks[j].type != PDF_TOK_KEYWORD; j--) a = j;
				if (a < 0) fz_throw(ctx, FZ_ERROR_GENERIC, "can't move this text");
				ce_span(&e, o->optok - 1, o->optok - 1, sbuf, sizeof sbuf, &ok);
				if (!ok) fz_throw(ctx, FZ_ERROR_GENERIC, "this text run is too long to move");
				if (op[0] == '"') { ce_span(&e, a, a, aw, sizeof aw, &ok); ce_span(&e, a + 1, a + 1, ac, sizeof ac, &ok); }
				snprintf(pre, sizeof pre, "%s%s%s%s", op[0] == '"' ? aw : "", op[0] == '"' ? " Tw " : "", op[0] == '"' ? ac : "", op[0] == '"' ? " Tc " : "");
				snprintf(buf, sizeof buf, "\n%sET q %s cm BT %s Tm %s Tj ", pre, cm, t0, sbuf);
				patch_add(ctx, &ps, e.toks[a].start, e.toks[o->optok].end, buf);
			} else {
				snprintf(buf, sizeof buf, "\nET q %s cm BT %s Tm\n", cm, t0);
				patch_add(ctx, &ps, o->ins, o->ins, buf);
			}
			if (fabsf(delta.a - 1) < 1e-4f && fabsf(delta.d - 1) < 1e-4f && fabsf(delta.b) < 1e-4f && fabsf(delta.c) < 1e-4f && fabsf(delta.f) < 1e-3f && o->fs != 0 && o->tz != 0) {
				float k = -delta.e * 1000 / (o->fs * o->tz / 100);
				if (fabsf(delta.e) > 1e-4f) snprintf(post, sizeof post, "\nET Q BT %s Tm [%.6g] TJ\n", tl, k);
				else snprintf(post, sizeof post, "\nET Q BT %s Tm\n", tl);
			} else {
				char t1[200]; fmt_matrix(t1, sizeof t1, o->tm1);
				snprintf(post, sizeof post, "\nET Q BT %s Tm\n", t1);
			}
			patch_add(ctx, &ps, o->end, o->end, post);
		}
		ce_commit(&e, &ps);
	}
	fz_always(ctx) { patches_fin(ctx, &ps); ce_fin(&e); }
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	return rc;
}

/* ------------------------------------------------------------------ save */

int ppv_save_new(ppv_doc *d, const char *path, char *err, int errlen)
{
	fz_context *ctx = d->ctx;
	int rc = 0;
	if (d->path && !strcmp(d->path, path)) { seterr(err, errlen, "refusing to overwrite the original"); return -1; }
	fz_try(ctx) {
		pdf_write_options opts = pdf_default_write_options;
		opts.do_incremental = 0;
		opts.do_garbage = 1;
		opts.do_compress = 1;
		pdf_save_document(ctx, d->pdf, path, &opts);
	}
	fz_catch(ctx) { seterr(err, errlen, fz_caught_message(ctx)); rc = -1; }
	return rc;
}
