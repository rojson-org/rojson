#ifdef HAVE_CONFIG_H
# include "config.h"
#endif

#include "php.h"
#include "Zend/zend_exceptions.h"
#include "php_rojson.h"
#include "core.h"

typedef struct reader reader;

typedef struct {
	zend_string *name;
	zend_ulong index;
	bool is_numeric;
	const bool *absent;
	reader *values;
} part;

struct reader {
	rj_view v;
	size_t i;
	size_t start;
	const rj_column *column;
	reader *child;
	part *parts;
	zval *distinct;
	size_t distinct_count;
	HashTable *long_names;
	bool string_keys;
	bool has_null_name;
};

typedef struct {
	rj_document *document;
	bool associative;
	bool found_null_name;
} context;

static zend_always_inline bool is_forbidden(const context *c, const char *p, size_t n)
{
	return !c->associative && n > 0 && p[0] == '\0';
}

static void read_next(context *c, reader *r, zval *ret);

static reader *open_reader(context *c, const rj_column *column)
{
	reader *r = ecalloc(1, sizeof(reader));
	size_t i;

	r->column = column;
	rj_column_view(c->document, column, &r->v);
	switch (r->v.type) {
		case RJ_DICTIONARY: {
			reader *u = open_reader(c, r->v.b);
			r->distinct_count = u->v.n;
			r->distinct = safe_emalloc(u->v.n, sizeof(zval), 1);
			for (i = 0; i < u->v.n; i++) {
				read_next(c, u, &r->distinct[i]);
			}
			r->child = u;
			break;
		}
		case RJ_LIST:
		case RJ_MAP:
		case RJ_NULLABLE:
			r->child = open_reader(c, r->v.b);
			break;
		case RJ_OBJECT:
			r->string_keys = true;
			r->parts = safe_emalloc(r->v.m, sizeof(part), 1);
			for (i = 0; i < r->v.m; i++) {
				part *p = &r->parts[i];
				rj_slice name;
				const rj_column *values = rj_column_field(column, i, &name, &p->absent);
				p->name = zend_string_init(name.p, name.n, false);
				zend_string_hash_val(p->name);
				p->is_numeric = c->associative && ZEND_HANDLE_NUMERIC(p->name, p->index);
				r->string_keys = r->string_keys && !p->is_numeric;
				r->has_null_name = r->has_null_name || is_forbidden(c, name.p, name.n);
				p->values = open_reader(c, values);
			}
			break;
		case RJ_MIXED:
			r->parts = safe_emalloc(r->v.m, sizeof(part), 1);
			for (i = 0; i < r->v.m; i++) {
				r->parts[i].name = NULL;
				r->parts[i].values = open_reader(c, rj_column_part(column, i));
			}
			break;
	}
	return r;
}

static void close_reader(reader *r)
{
	size_t i;

	if (r->parts) {
		for (i = 0; i < r->v.m; i++) {
			if (r->parts[i].name) {
				zend_string_release(r->parts[i].name);
			}
			close_reader(r->parts[i].values);
		}
		efree(r->parts);
	}
	if (r->long_names) {
		zend_array_destroy(r->long_names);
	}
	if (r->distinct) {
		for (i = 0; i < r->distinct_count; i++) {
			zval_ptr_dtor(&r->distinct[i]);
		}
		efree(r->distinct);
	}
	if (r->child) {
		close_reader(r->child);
	}
	efree(r);
}

static zend_always_inline rj_slice next_slice(reader *r)
{
	size_t end = ((const size_t *) r->v.b)[r->i];
	rj_slice s = {(const char *) r->v.a + r->start, end - r->start};
	r->start = end + r->v.m;
	return s;
}

static void new_object(zval *ret, zend_class_entry *ce, rj_slice s)
{
	object_init_ex(ret, ce);
	ZVAL_STRINGL(OBJ_PROP_NUM(Z_OBJ_P(ret), 0), s.p, s.n);
}

static void read_big_int(zval *ret, rj_slice s)
{
	char b[sizeof("-9223372036854775808")];

	if (s.n < sizeof(b)) {
		zend_long n;
		memcpy(b, s.p, s.n);
		b[s.n] = '\0';
		errno = 0;
		n = ZEND_STRTOL(b, NULL, 10);
		if (errno != ERANGE) {
			ZVAL_LONG(ret, n);
			return;
		}
	}
	new_object(ret, rojson_ce_bigint, s);
}

static zend_always_inline void finish_object(context *c, zval *ret, HashTable *h)
{
	if (c->associative) {
		ZVAL_ARR(ret, h);
	} else {
		zend_object *o = zend_objects_new(zend_standard_class_def);
		o->properties = h;
		ZVAL_OBJ(ret, o);
	}
}

static zend_always_inline HashTable *new_table(size_t n)
{
	HashTable *h = zend_new_array(n);
	if (n) {
		zend_hash_real_init_mixed(h);
	}
	return h;
}

static void read_object(context *c, reader *r, zval *ret)
{
	size_t j, i = r->i, m = r->v.m;
	HashTable *h = new_table(m);

	for (j = 0; j < m; j++) {
		part *p = &r->parts[j];
		zval x;
		if (p->absent && p->absent[i]) {
			continue;
		}
		if (OUT_OF_MEMORY()) {
			break;
		}
		if (UNEXPECTED(r->has_null_name) && is_forbidden(c, ZSTR_VAL(p->name), ZSTR_LEN(p->name))) {
			c->found_null_name = true;
		}
		read_next(c, p->values, &x);
		if (EXPECTED(r->string_keys)) {
			_zend_hash_append(h, p->name, &x);
		} else if (p->is_numeric) {
			zend_hash_index_add_new(h, p->index, &x);
		} else {
			zend_hash_add_new(h, p->name, &x);
		}
	}
	finish_object(c, ret, h);
}

static zend_string *field_name(reader *r, rj_slice s)
{
	zend_ulong key = (zend_ulong) (uintptr_t) s.p;
	zend_string *name;
	zval *z;

	if (s.n <= 64) {
		return zend_string_init(s.p, s.n, false);
	}
	if (!r->long_names) {
		r->long_names = zend_new_array(8);
	}
	z = zend_hash_index_find(r->long_names, key);
	if (z && Z_STRLEN_P(z) == s.n) {
		return zend_string_copy(Z_STR_P(z));
	}
	name = zend_string_init(s.p, s.n, false);
	if (!z) {
		zval x;
		ZVAL_STR_COPY(&x, name);
		zend_hash_index_add_new(r->long_names, key, &x);
	}
	return name;
}

static void read_map(context *c, reader *r, zval *ret)
{
	size_t n = ((const size_t *) r->v.a)[r->i];
	HashTable *h = zend_new_array(n);

	for (; n && !OUT_OF_MEMORY(); n--) {
		rj_slice s = rj_column_name(r->column, r->start++);
		zval x;
		read_next(c, r->child, &x);
		if (!s.p) {
			zval_ptr_dtor(&x);
		} else {
			zend_string *name = field_name(r, s);
			c->found_null_name = c->found_null_name || is_forbidden(c, s.p, s.n);
			if (c->associative) {
				zend_symtable_update(h, name, &x);
			} else {
				zend_hash_update(h, name, &x);
			}
			zend_string_release(name);
		}
	}
	finish_object(c, ret, h);
}

static void read_list(context *c, reader *r, zval *ret)
{
	size_t n = ((const size_t *) r->v.a)[r->i];

	if (n == 0) {
		ZVAL_EMPTY_ARRAY(ret);
		return;
	}
	array_init_size(ret, n);
	zend_hash_real_init_packed(Z_ARRVAL_P(ret));
	ZEND_HASH_FILL_PACKED(Z_ARRVAL_P(ret)) {
		for (; n && !OUT_OF_MEMORY(); n--) {
			zval x;
			read_next(c, r->child, &x);
			ZEND_HASH_FILL_ADD(&x);
		}
	} ZEND_HASH_FILL_END();
}

static void read_next(context *c, reader *r, zval *ret)
{
	size_t i = r->i;

	switch (r->v.type) {
		case RJ_NULL:
			ZVAL_NULL(ret);
			break;
		case RJ_BOOL:
			ZVAL_BOOL(ret, ((const bool *) r->v.a)[i]);
			break;
		case RJ_INT:
			ZVAL_LONG(ret, ((const int64_t *) r->v.a)[i]);
			break;
		case RJ_FLOAT:
			ZVAL_DOUBLE(ret, ((const double *) r->v.a)[i]);
			break;
		case RJ_TEXT: {
			rj_slice s = next_slice(r);
			ZVAL_STR(ret, zend_string_init_fast(s.p, s.n));
			if (Z_REFCOUNTED_P(ret)) {
				GC_ADD_FLAGS(Z_STR_P(ret), IS_STR_VALID_UTF8);
			}
			break;
		}
		case RJ_BIG_INT:
			read_big_int(ret, next_slice(r));
			break;
		case RJ_BYTES:
			new_object(ret, rojson_ce_bytes, next_slice(r));
			break;
		case RJ_DICTIONARY:
			ZVAL_COPY(ret, &r->distinct[((const uint32_t *) r->v.a)[i]]);
			break;
		case RJ_LIST:
			read_list(c, r, ret);
			break;
		case RJ_OBJECT:
			read_object(c, r, ret);
			break;
		case RJ_MAP:
			read_map(c, r, ret);
			break;
		case RJ_RECORDS: {
			reader *record = open_reader(c, rj_column_part(r->column, i));
			read_next(c, record, ret);
			close_reader(record);
			break;
		}
		case RJ_MIXED:
			read_next(c, r->parts[((const uint32_t *) r->v.a)[i]].values, ret);
			break;
		case RJ_NULLABLE:
			if (((const bool *) r->v.a)[i]) {
				ZVAL_NULL(ret);
			} else {
				read_next(c, r->child, ret);
			}
			break;
	}
	r->i = i + 1;
}

static bool run_tape(context *c, const rj_step *p, size_t n, zval *ret)
{
	zval fixed[32], *stack = n <= 32 ? fixed : safe_emalloc(n, sizeof(zval), 0), *top = stack;
	const rj_step *end = p + n;
	bool ok = true;

	for (; p < end; p++) {
		switch (p->type) {
			case RJ_STEP_INT:
				ZVAL_LONG(top, p->x.i);
				top++;
				break;
			case RJ_STEP_FLOAT:
				ZVAL_DOUBLE(top, p->x.f);
				top++;
				break;
			case RJ_STEP_TEXT:
				ZVAL_STR(top, zend_string_init_fast(p->x.p, p->n));
				top++;
				break;
			case RJ_STEP_NULL:
				ZVAL_NULL(top);
				top++;
				break;
			case RJ_STEP_BOOL:
				ZVAL_BOOL(top, p->x.i);
				top++;
				break;
			case RJ_STEP_LIST: {
				zval list, *x;
				array_init_size(&list, p->n);
				zend_hash_real_init_packed(Z_ARRVAL(list));
				ZEND_HASH_FILL_PACKED(Z_ARRVAL(list)) {
					for (x = top - p->n; x < top; x++) {
						ZEND_HASH_FILL_ADD(x);
					}
				} ZEND_HASH_FILL_END();
				top -= p->n;
				ZVAL_COPY_VALUE(top, &list);
				top++;
				break;
			}
			case RJ_STEP_COLUMN: {
				reader *r = open_reader(c, p->x.p);
				read_next(c, r, top);
				top++;
				close_reader(r);
				break;
			}
			case RJ_STEP_OPEN:
				finish_object(c, top, new_table(p->n));
				top++;
				break;
			case RJ_STEP_FIELD: {
				zval *obj = top - 2;
				HashTable *h = c->associative ? Z_ARRVAL_P(obj) : Z_OBJ_P(obj)->properties;
				zend_string *name = zend_string_init_fast(p->x.p, p->n);
				zend_ulong index;
				c->found_null_name = c->found_null_name || is_forbidden(c, p->x.p, p->n);
				bool added = c->associative && ZEND_HANDLE_NUMERIC(name, index)
					? zend_hash_index_add(h, index, top - 1) != NULL
					: zend_hash_add(h, name, top - 1) != NULL;
				if (UNEXPECTED(!added)) {
					zend_throw_exception_ex(rojson_ce_exception, 0, "repeated field: \"%s\"", ZSTR_VAL(name));
					ok = false;
				} else {
					top--;
				}
				zend_string_release(name);
				break;
			}
		}
		if (UNEXPECTED(!ok)) {
			while (top > stack) {
				zval_ptr_dtor(--top);
			}
			break;
		}
	}
	if (ok) {
		ZVAL_COPY_VALUE(ret, stack);
	}
	if (stack != fixed) {
		efree(stack);
	}
	return ok;
}

static rj_options *build_options(HashTable *fields,
	zend_long max_values, zend_long max_bytes)
{
	rj_options *options = rj_options_new(MAX(max_values, 0), MAX(max_bytes, 0));
	zval *x;

	if (fields) {
		rj_options_field(options, NULL, 0);
		ZEND_HASH_FOREACH_VAL(fields, x) {
			ZVAL_DEREF(x);
			if (Z_TYPE_P(x) != IS_STRING && Z_TYPE_P(x) != IS_LONG) {
				rj_options_free(options);
				zend_type_error("fields must be a list of field names");
				return NULL;
			}
			if (Z_TYPE_P(x) == IS_STRING) {
				rj_options_field(options, Z_STRVAL_P(x), Z_STRLEN_P(x));
			} else {
				char b[MAX_LENGTH_OF_LONG + 1];
				char *end = b + sizeof(b) - 1, *p = zend_print_long_to_buf(end, Z_LVAL_P(x));
				rj_options_field(options, p, end - p);
			}
		} ZEND_HASH_FOREACH_END();
	}
	return options;
}

void rojson_decode_value(zval *ret, zend_string *data, bool associative, HashTable *fields,
	zend_long max_values, zend_long max_bytes)
{
	context c = {.associative = associative};
	rj_options *options;
	rj_buffer error;
	volatile bool fatal = false;

	if (ZSTR_LEN(data) > 3 && !memcmp(ZSTR_VAL(data), "ROJS", 4)) {
		zend_throw_exception(rojson_ce_exception, "this is a stream: use Rojson\\Rojson::readStream", 0);
		return;
	}
	if (!(options = build_options(fields, max_values, max_bytes))) {
		return;
	}
	c.document = rj_document_open(ZSTR_VAL(data), ZSTR_LEN(data), options, &error);
	rj_options_free(options);
	if (!c.document) {
		zend_throw_exception_ex(rojson_ce_exception, 0, "%.*s", (int) error.n, error.p);
		rj_buffer_free(error);
		return;
	}
	ZVAL_NULL(ret);
	zend_try {
		size_t n;
		const rj_step *tape = rj_document_tape(c.document, &n);
		if (tape) {
			run_tape(&c, tape, n, ret);
		} else {
			reader *r = open_reader(&c, rj_document_root(c.document));
			read_next(&c, r, ret);
			close_reader(r);
		}
	} zend_catch {
		fatal = true;
	} zend_end_try();
	rj_document_free(c.document);
	if (UNEXPECTED(fatal)) {
		zend_bailout();
	}
	if (OUT_OF_MEMORY()) {
		zval_ptr_dtor(ret);
		ZVAL_NULL(ret);
	} else if (UNEXPECTED(c.found_null_name) && !EG(exception)) {
		zval_ptr_dtor(ret);
		ZVAL_NULL(ret);
		zend_throw_exception(rojson_ce_exception, "field name starts with a null character: decode with associative: true", 0);
	}
}
