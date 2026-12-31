#ifndef ROJSON_CORE_H
#define ROJSON_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct rj_builder rj_builder;
typedef struct rj_record rj_record;
typedef struct rj_options rj_options;
typedef struct rj_document rj_document;
typedef struct rj_column rj_column;
typedef struct { size_t slot[2]; } rj_row;
typedef struct { char *p; size_t n; } rj_buffer;
typedef struct { const char *p; size_t n; } rj_slice;

void rj_buffer_free(rj_buffer buffer);

rj_builder *rj_builder_new(void);
void rj_builder_free(rj_builder *b);
void rj_builder_null(rj_builder *b);
void rj_builder_bool(rj_builder *b, bool x);
void rj_builder_int(rj_builder *b, int64_t x);
void rj_builder_float(rj_builder *b, double x);
bool rj_builder_text(rj_builder *b, const char *p, size_t n, bool verified);
void rj_builder_bytes(rj_builder *b, const char *p, size_t n);
bool rj_builder_integer(rj_builder *b, const char *p, size_t n);
rj_builder *rj_builder_list(rj_builder *b, size_t n);
void rj_builder_object(rj_builder *b, size_t expected, rj_row *row);
rj_builder *rj_row_field(rj_row *row, const char *p, size_t n, size_t tag, bool *stored);
rj_buffer rj_builder_finish(const rj_builder *b, bool compress, bool large, bool *ok);

extern const size_t RJ_MAX_FIELDS;
rj_record *rj_record_new(bool compress);
void rj_record_free(rj_record *r);
bool rj_record_field(rj_record *r, const char *p, size_t n);
void rj_record_null(rj_record *r);
void rj_record_bool(rj_record *r, bool x);
void rj_record_int(rj_record *r, int64_t x);
void rj_record_float(rj_record *r, double x);
bool rj_record_text(rj_record *r, const char *p, size_t n);
void rj_record_open(rj_record *r);
void rj_record_close(rj_record *r);
bool rj_record_value(rj_record *r, const rj_builder *b, bool large, rj_buffer *error);
rj_buffer rj_record_finish(rj_record *r, bool compress, bool large, bool *ok);

rj_options *rj_options_new(uint64_t max_values, uint64_t max_bytes);
void rj_options_field(rj_options *options, const char *p, size_t n);
void rj_options_free(rj_options *options);
rj_document *rj_document_open(const char *p, size_t n, const rj_options *options, rj_buffer *error);
void rj_document_free(rj_document *d);
const rj_column *rj_document_root(const rj_document *d);

enum {
	RJ_STEP_INT,
	RJ_STEP_FLOAT,
	RJ_STEP_TEXT,
	RJ_STEP_NULL,
	RJ_STEP_BOOL,
	RJ_STEP_LIST,
	RJ_STEP_COLUMN,
	RJ_STEP_OPEN,
	RJ_STEP_FIELD
};

typedef struct {
	uint32_t type;
	uint32_t n;
	union { int64_t i; double f; const void *p; } x;
} rj_step;

const rj_step *rj_document_tape(const rj_document *d, size_t *n);

enum {
	RJ_NULL,
	RJ_BOOL,
	RJ_INT,
	RJ_FLOAT,
	RJ_TEXT,
	RJ_BIG_INT,
	RJ_BYTES,
	RJ_DICTIONARY,
	RJ_LIST,
	RJ_OBJECT,
	RJ_MAP,
	RJ_RECORDS,
	RJ_MIXED,
	RJ_NULLABLE
};

typedef struct {
	uint32_t type;
	size_t n;
	const void *a;
	const void *b;
	size_t m;
} rj_view;

void rj_column_view(const rj_document *d, const rj_column *c, rj_view *v);
const rj_column *rj_column_field(const rj_column *c, size_t i, rj_slice *name, const bool **absent);
const rj_column *rj_column_part(const rj_column *c, size_t i);
rj_slice rj_column_name(const rj_column *c, size_t i);

#endif
