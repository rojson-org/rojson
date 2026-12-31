#ifdef HAVE_CONFIG_H
# include "config.h"
#endif

#include "php.h"
#include "Zend/zend_closures.h"
#include "Zend/zend_enum.h"
#include "Zend/zend_exceptions.h"
#include "Zend/zend_generators.h"
#include "Zend/zend_interfaces.h"
#include "ext/date/php_date.h"
#include "ext/json/php_json.h"
#include "php_rojson.h"
#include "core.h"

#define MAX_DEPTH 128
#define MANY_VALUES 2000

typedef struct {
	size_t values;
	zend_string **names;
	size_t name_count, name_capacity;
	rj_builder *builder;
	rj_record *record;
} context;

static bool encode(context *c, rj_builder *out, zval *x, int depth);

static ZEND_COLD bool reject_type(const char *type)
{
	zend_throw_exception_ex(rojson_ce_exception, 0, "unsupported type: %s", type);
	return false;
}

static ZEND_COLD bool reject_text(void)
{
	zend_throw_exception(rojson_ce_exception,
		"text is not valid UTF-8. To store bytes, use new Rojson\\Bytes($content)", 0);
	return false;
}

static zend_always_inline bool encode_text(rj_builder *out, zend_string *s)
{
	bool verified = ZSTR_IS_INTERNED(s) ? false : (GC_FLAGS(s) & IS_STR_VALID_UTF8) != 0;
	return EXPECTED(rj_builder_text(out, ZSTR_VAL(s), ZSTR_LEN(s), verified)) || reject_text();
}

static zend_always_inline rj_builder *add_field(context *c, rj_row *row, zend_string *name, zend_ulong index)
{
	bool stored = false;
	rj_builder *out;

	if (UNEXPECTED(!name)) {
		char b[MAX_LENGTH_OF_LONG + 1];
		char *end = b + sizeof(b) - 1, *p = zend_print_long_to_buf(end, (zend_long) index);
		return rj_row_field(row, p, end - p, 0, &stored);
	}
	out = rj_row_field(row, ZSTR_VAL(name), ZSTR_LEN(name), (size_t) name, &stored);
	if (UNEXPECTED(!out)) {
		reject_text();
	} else if (stored && !ZSTR_IS_INTERNED(name)) {
		if (c->name_count == c->name_capacity) {
			c->name_capacity = c->name_capacity ? 2 * c->name_capacity : 32;
			c->names = safe_erealloc(c->names, c->name_capacity, sizeof(zend_string *), 0);
		}
		c->names[c->name_count++] = zend_string_copy(name);
	}
	return out;
}

static bool encode_array(context *c, rj_builder *out, HashTable *h, int depth)
{
	bool ok = true;
	zval *x;

	GC_TRY_ADDREF(h);
	if (zend_array_is_list(h)) {
		rj_builder *items = rj_builder_list(out, zend_hash_num_elements(h));
		ZEND_HASH_FOREACH_VAL(h, x) {
			if (UNEXPECTED(!encode(c, items, x, depth + 1))) {
				ok = false;
				break;
			}
		} ZEND_HASH_FOREACH_END();
	} else {
		rj_row row;
		zend_string *name;
		zend_ulong index;
		rj_builder_object(out, zend_hash_num_elements(h), &row);
		ZEND_HASH_FOREACH_KEY_VAL(h, index, name, x) {
			rj_builder *column = add_field(c, &row, name, index);
			if (UNEXPECTED(!column || !encode(c, column, x, depth + 1))) {
				ok = false;
				break;
			}
		} ZEND_HASH_FOREACH_END();
	}
	zend_release_properties(h);
	return ok;
}

static zend_always_inline bool only_declared_properties(zend_object *o)
{
	return o->properties == NULL
		&& o->handlers->get_properties_for == NULL
		&& o->handlers->get_properties == zend_std_get_properties
#if PHP_VERSION_ID >= 80400
		&& o->ce->num_hooked_props == 0
		&& !zend_object_is_lazy(o)
#endif
		;
}

static bool encode_declared(context *c, rj_builder *out, zend_object *o, int depth)
{
	zend_class_entry *ce = o->ce;
	rj_row row;
	int i;

	rj_builder_object(out, ce->default_properties_count, &row);
	for (i = 0; i < ce->default_properties_count; i++) {
		zend_property_info *p = ce->properties_info_table[i];
		zval *x;
		rj_builder *column;

		if (!p || !(p->flags & ZEND_ACC_PUBLIC)) {
			continue;
		}
		x = OBJ_PROP(o, p->offset);
		if (Z_TYPE_P(x) == IS_UNDEF) {
			continue;
		}
		column = add_field(c, &row, p->name, 0);
		if (UNEXPECTED(!column || !encode(c, column, x, depth + 1))) {
			return false;
		}
	}
	return true;
}

static bool encode_properties(context *c, rj_builder *out, zval *obj, int depth)
{
	bool ok = true, is_std = Z_OBJCE_P(obj) == zend_standard_class_def;
	HashTable *h = zend_get_properties_for(obj, ZEND_PROP_PURPOSE_JSON);
	rj_row row;
	zend_string *name;
	zend_ulong index;
	zval *x;

	if (UNEXPECTED(EG(exception))) {
		zend_release_properties(h);
		return false;
	}
	rj_builder_object(out, h ? zend_hash_num_elements(h) : 0, &row);
	if (!h) {
		return true;
	}
	ZEND_HASH_FOREACH_KEY_VAL_IND(h, index, name, x) {
		zval hooked;
		rj_builder *column;

		if (name && ZSTR_VAL(name)[0] == '\0' && ZSTR_LEN(name) > 0 && !is_std) {
			continue;
		}
		ZVAL_UNDEF(&hooked);
#if PHP_VERSION_ID >= 80400
		if (UNEXPECTED(Z_TYPE_P(x) == IS_PTR)) {
			zend_property_info *p = Z_PTR_P(x);
			if ((p->flags & ZEND_ACC_VIRTUAL) && !p->hooks[ZEND_PROPERTY_HOOK_GET]) {
				continue;
			}
			x = zend_read_property_ex(p->ce, Z_OBJ_P(obj), p->name, true, &hooked);
			if (UNEXPECTED(EG(exception))) {
				zval_ptr_dtor(&hooked);
				ok = false;
				break;
			}
		}
#endif
		column = add_field(c, &row, name, index);
		ok = column && encode(c, column, x, depth + 1);
		zval_ptr_dtor(&hooked);
		if (UNEXPECTED(!ok)) {
			break;
		}
	} ZEND_HASH_FOREACH_END();
	zend_release_properties(h);
	return ok;
}

static void format_date(zval *ret, zval *x)
{
	zval format;
	char *dot, *offset;

	ZVAL_STRING(&format, "Y-m-d\\TH:i:s.uP");
	zend_call_method_with_1_params(Z_OBJ_P(x), Z_OBJCE_P(x), NULL, "format", ret, &format);
	zval_ptr_dtor(&format);
	if (EG(exception) || Z_TYPE_P(ret) != IS_STRING || !(dot = strrchr(Z_STRVAL_P(ret), '.'))
			|| strlen(dot) < 7) {
		return;
	}
	offset = dot + 7;
	{
		size_t fraction = !memcmp(dot + 1, "000000", 6) ? 0 : !memcmp(dot + 4, "000", 3) ? 4 : 7;
		zend_string *s = zend_strpprintf(0, "%.*s%s", (int) (dot - Z_STRVAL_P(ret) + fraction), Z_STRVAL_P(ret),
			strcmp(offset, "+00:00") ? offset : "Z");
		zval_ptr_dtor(ret);
		ZVAL_STR(ret, s);
	}
}

static bool is_xml(zend_class_entry *ce)
{
	while (ce->parent) {
		ce = ce->parent;
	}
	return zend_string_equals_literal(ce->name, "SimpleXMLElement");
}

static bool simplify(zval *ret, zval *x)
{
	zend_class_entry *ce = Z_OBJCE_P(x);

	ZVAL_UNDEF(ret);
	if (instanceof_function(ce, php_json_serializable_ce)) {
		zend_call_method_with_0_params(Z_OBJ_P(x), ce, NULL, "jsonserialize", ret);
	} else if (instanceof_function(ce, php_date_get_interface_ce())) {
		format_date(ret, x);
	} else if (ce->ce_flags & ZEND_ACC_ENUM) {
		if (ce->enum_backing_type == IS_UNDEF) {
			return reject_type(ZSTR_VAL(ce->name));
		}
		ZVAL_COPY(ret, zend_enum_fetch_case_value(Z_OBJ_P(x)));
	} else if (ce == zend_ce_closure || ce == zend_ce_generator) {
		return reject_type(ZSTR_VAL(ce->name));
	} else {
		zval function;
		ZVAL_STRING(&function, "iterator_to_array");
		call_user_function(NULL, NULL, &function, ret, 1, x);
		zval_ptr_dtor(&function);
	}
	if (UNEXPECTED(EG(exception))) {
		zval_ptr_dtor(ret);
		return false;
	}
	return true;
}

static bool encode_object(context *c, rj_builder *out, zval *x, int depth)
{
	zval current;
	bool ok;
	int steps = 0;

	ZVAL_COPY(&current, x);
	for (;; steps++) {
		zend_class_entry *ce = Z_OBJCE(current);
		zval next;

		if (ce == rojson_ce_bytes || ce == rojson_ce_bigint) {
			zval *v = OBJ_PROP_NUM(Z_OBJ(current), 0);
			if (Z_TYPE_P(v) != IS_STRING) {
				ok = reject_type(ZSTR_VAL(ce->name));
			} else if (ce == rojson_ce_bytes) {
				rj_builder_bytes(out, Z_STRVAL_P(v), Z_STRLEN_P(v));
				ok = true;
			} else {
				ok = rj_builder_integer(out, Z_STRVAL_P(v), Z_STRLEN_P(v)) || reject_type(ZSTR_VAL(ce->name));
			}
			break;
		}
		if (zend_string_equals_literal(ce->name, "GMP")) {
			zend_string *s = zval_get_string(&current);
			ok = !EG(exception) && (rj_builder_integer(out, ZSTR_VAL(s), ZSTR_LEN(s)) || reject_type("GMP"));
			zend_string_release(s);
			break;
		}
		if (instanceof_function(ce, zend_standard_class_def)
				|| !(instanceof_function(ce, php_json_serializable_ce)
					|| (instanceof_function(ce, zend_ce_traversable) && !is_xml(ce))
					|| instanceof_function(ce, php_date_get_interface_ce())
					|| (ce->ce_flags & ZEND_ACC_ENUM) || ce == zend_ce_closure)) {
			ok = only_declared_properties(Z_OBJ(current)) ? encode_declared(c, out, Z_OBJ(current), depth)
				: encode_properties(c, out, &current, depth);
			break;
		}
		if (steps > MAX_DEPTH) {
			zend_throw_exception_ex(rojson_ce_exception, 0, "endless jsonSerialize() in %s", ZSTR_VAL(ce->name));
			ok = false;
			break;
		}
		if (!simplify(&next, &current)) {
			ok = false;
			break;
		}
		zval_ptr_dtor(&current);
		if (Z_ISREF(next)) {
			ZVAL_COPY(&current, Z_REFVAL(next));
			zval_ptr_dtor(&next);
		} else {
			ZVAL_COPY_VALUE(&current, &next);
		}
		if (Z_TYPE(current) != IS_OBJECT) {
			ok = encode(c, out, &current, depth);
			break;
		}
	}
	zval_ptr_dtor(&current);
	return ok;
}

static bool encode(context *c, rj_builder *out, zval *x, int depth)
{
	c->values++;
	ZVAL_DEREF(x);
	switch (Z_TYPE_P(x)) {
		case IS_STRING:
			return encode_text(out, Z_STR_P(x));
		case IS_LONG:
			rj_builder_int(out, Z_LVAL_P(x));
			return true;
		case IS_DOUBLE:
			rj_builder_float(out, Z_DVAL_P(x));
			return true;
		case IS_UNDEF:
		case IS_NULL:
			rj_builder_null(out);
			return true;
		case IS_FALSE:
		case IS_TRUE:
			rj_builder_bool(out, Z_TYPE_P(x) == IS_TRUE);
			return true;
		case IS_ARRAY:
		case IS_OBJECT:
			if (UNEXPECTED(depth > MAX_DEPTH)) {
				zend_throw_exception_ex(rojson_ce_exception, 0, "more than %d levels", MAX_DEPTH);
				return false;
			}
			return Z_TYPE_P(x) == IS_ARRAY ? encode_array(c, out, Z_ARRVAL_P(x), depth) : encode_object(c, out, x, depth);
		default:
			return reject_type("resource");
	}
}

static bool fits_record(HashTable *h)
{
	zend_string *name;

	if (zend_hash_num_elements(h) > RJ_MAX_FIELDS || zend_array_is_list(h)) {
		return false;
	}
	ZEND_HASH_FOREACH_STR_KEY(h, name) {
		if (name) {
			const unsigned char *p = (const unsigned char *) ZSTR_VAL(name), *end = p + ZSTR_LEN(name);
			for (; p < end; p++) {
				if (*p < 0x20) {
					return false;
				}
			}
		}
	} ZEND_HASH_FOREACH_END();
	return true;
}

static bool encode_record(context *c, rj_record *r, HashTable *h, int depth)
{
	bool ok = true;
	zend_string *name;
	zend_ulong index;
	zval *x;

	GC_TRY_ADDREF(h);
	ZEND_HASH_FOREACH_KEY_VAL(h, index, name, x) {
		if (EXPECTED(name)) {
			ok = rj_record_field(r, ZSTR_VAL(name), ZSTR_LEN(name)) || reject_text();
		} else {
			char b[MAX_LENGTH_OF_LONG + 1];
			char *end = b + sizeof(b) - 1, *p = zend_print_long_to_buf(end, (zend_long) index);
			rj_record_field(r, p, end - p);
		}
		if (UNEXPECTED(!ok)) {
			break;
		}
		ZVAL_DEREF(x);
		switch (Z_TYPE_P(x)) {
			case IS_STRING:
				ok = rj_record_text(r, Z_STRVAL_P(x), Z_STRLEN_P(x)) || reject_text();
				break;
			case IS_LONG:
				rj_record_int(r, Z_LVAL_P(x));
				break;
			case IS_DOUBLE:
				rj_record_float(r, Z_DVAL_P(x));
				break;
			case IS_NULL:
				rj_record_null(r);
				break;
			case IS_FALSE:
			case IS_TRUE:
				rj_record_bool(r, Z_TYPE_P(x) == IS_TRUE);
				break;
			default:
				if (Z_TYPE_P(x) == IS_ARRAY && depth + 1 < MAX_DEPTH && fits_record(Z_ARRVAL_P(x))) {
					rj_record_open(r);
					ok = encode_record(c, r, Z_ARRVAL_P(x), depth + 1);
					rj_record_close(r);
				} else {
					rj_builder *out = c->builder = rj_builder_new();
					rj_buffer error;
					ok = encode(c, out, x, depth + 1);
					if (ok && UNEXPECTED(!rj_record_value(r, out, c->values >= MANY_VALUES, &error))) {
						zend_throw_exception_ex(rojson_ce_exception, 0, "%.*s", (int) error.n, error.p);
						rj_buffer_free(error);
						ok = false;
					}
					c->builder = NULL;
					rj_builder_free(out);
				}
		}
		if (UNEXPECTED(!ok)) {
			break;
		}
	} ZEND_HASH_FOREACH_END();
	zend_release_properties(h);
	return ok;
}

static void release(context *c)
{
	if (c->builder) {
		rj_builder_free(c->builder);
	}
	if (c->record) {
		rj_record_free(c->record);
	}
}

zend_string *rojson_encode_value(zval *value, bool compress)
{
	context c = {0};
	zend_string *volatile s = NULL;
	volatile bool ok = false, fatal = false;
	rj_buffer b;

	zend_try {
		if (Z_TYPE_P(value) == IS_ARRAY && fits_record(Z_ARRVAL_P(value))) {
			c.record = rj_record_new(compress);
			ok = encode_record(&c, c.record, Z_ARRVAL_P(value), 0);
		} else {
			c.builder = rj_builder_new();
			ok = encode(&c, c.builder, value, 0);
		}
	} zend_catch {
		fatal = true;
	} zend_end_try();
	if (UNEXPECTED(fatal)) {
		release(&c);
		zend_bailout();
	}
	while (c.name_count) {
		zend_string_release(c.names[--c.name_count]);
	}
	if (c.names) {
		efree(c.names);
	}
	if (!ok) {
		release(&c);
		return NULL;
	}
	{
		bool finished;
		if (c.record) {
			b = rj_record_finish(c.record, compress, c.values >= MANY_VALUES, &finished);
		} else {
			b = rj_builder_finish(c.builder, compress, c.values >= MANY_VALUES, &finished);
			rj_builder_free(c.builder);
		}
		if (UNEXPECTED(!finished)) {
			zend_throw_exception_ex(rojson_ce_exception, 0, "%.*s", (int) b.n, b.p);
			rj_buffer_free(b);
			return NULL;
		}
	}
	zend_try {
		s = zend_string_init(b.p, b.n, false);
	} zend_catch {
		fatal = true;
	} zend_end_try();
	rj_buffer_free(b);
	if (UNEXPECTED(fatal)) {
		zend_bailout();
	}
	return s;
}
