/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Copyright (c) 2026 Liam Baldwin */
/* Private to the shim: shared between ppv.c and edit.c. */
#ifndef PPV_INTERNAL_H
#define PPV_INTERNAL_H
#include <mupdf/fitz.h>
#include <mupdf/pdf.h>
struct ppv_doc {
	fz_context *ctx;
	fz_document *doc;
	pdf_document *pdf;
	char *path;
};
void ppv_seterr(char *err, int errlen, const char *msg);
#endif
