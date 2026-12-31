#ifdef HAVE_CONFIG_H
# include "config.h"
#endif

#include "php.h"
#include "Zend/zend_exceptions.h"
#include "Zend/zend_interfaces.h"
#include "ext/json/php_json.h"
#include "ext/spl/spl_exceptions.h"
#include "ext/standard/base64.h"
#include "ext/standard/info.h"
#include "php_rojson.h"

#define MAX_VALUES 5000000
#define MAX_BYTES (1 << 27)
#define MAX_DIGITS 4300

zend_class_entry *rojson_ce_exception;
zend_class_entry *rojson_ce_bytes;
zend_class_entry *rojson_ce_bigint;

ZEND_BEGIN_ARG_WITH_RETURN_TYPE_INFO_EX(arginfo_rojson_encode, 0, 1, IS_STRING, 0)
	ZEND_ARG_TYPE_INFO(0, value, IS_MIXED, 0)
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, compress, _IS_BOOL, 0, "true")
ZEND_END_ARG_INFO()

ZEND_BEGIN_ARG_WITH_RETURN_TYPE_INFO_EX(arginfo_rojson_decode, 0, 1, IS_MIXED, 0)
	ZEND_ARG_TYPE_INFO(0, data, IS_STRING, 0)
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, associative, _IS_BOOL, 0, "false")
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, fields, IS_ARRAY, 1, "null")
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, maxValues, IS_LONG, 1, "null")
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, maxBytes, IS_LONG, 1, "null")
ZEND_END_ARG_INFO()

ZEND_BEGIN_ARG_INFO_EX(arginfo_bytes_construct, 0, 0, 1)
	ZEND_ARG_TYPE_INFO(0, data, IS_STRING, 0)
ZEND_END_ARG_INFO()

ZEND_BEGIN_ARG_INFO_EX(arginfo_bigint_construct, 0, 0, 1)
	ZEND_ARG_TYPE_INFO(0, value, IS_STRING, 0)
ZEND_END_ARG_INFO()

ZEND_BEGIN_ARG_WITH_RETURN_TYPE_INFO_EX(arginfo_string, 0, 0, IS_STRING, 0)
ZEND_END_ARG_INFO()

PHP_FUNCTION(rojson_encode)
{
	zval *value;
	bool compress = true;
	zend_string *s;

	ZEND_PARSE_PARAMETERS_START(1, 2)
		Z_PARAM_ZVAL(value)
		Z_PARAM_OPTIONAL
		Z_PARAM_BOOL(compress)
	ZEND_PARSE_PARAMETERS_END();

	s = rojson_encode_value(value, compress);
	if (!s) {
		RETURN_THROWS();
	}
	RETURN_STR(s);
}

PHP_FUNCTION(rojson_decode)
{
	zend_string *data;
	bool associative = false;
	HashTable *fields = NULL;
	zend_long max_values = 0, max_bytes = 0;
	bool default_values = true, default_bytes = true;

	ZEND_PARSE_PARAMETERS_START(1, 5)
		Z_PARAM_STR(data)
		Z_PARAM_OPTIONAL
		Z_PARAM_BOOL(associative)
		Z_PARAM_ARRAY_HT_OR_NULL(fields)
		Z_PARAM_LONG_OR_NULL(max_values, default_values)
		Z_PARAM_LONG_OR_NULL(max_bytes, default_bytes)
	ZEND_PARSE_PARAMETERS_END();

	if (default_values) {
		max_values = MIN(MAX_VALUES, 262144 + 8 * (uint64_t) ZSTR_LEN(data));
	}
	if (default_bytes) {
		max_bytes = MIN(MAX_BYTES, (1 << 24) + 64 * (uint64_t) ZSTR_LEN(data));
	}

	rojson_decode_value(return_value, data, associative, fields, max_values, max_bytes);
}

static void set_content(zval *obj, zend_class_entry *ce, const char *name, zend_string *s)
{
	zval x;
	ZVAL_STR(&x, s);
	zend_update_property(ce, Z_OBJ_P(obj), name, strlen(name), &x);
}

static zend_string *get_content(zval *obj)
{
	zval *v = OBJ_PROP_NUM(Z_OBJ_P(obj), 0);
	if (Z_TYPE_P(v) != IS_STRING) {
		zend_throw_error(NULL, "%s has not been initialized", ZSTR_VAL(Z_OBJCE_P(obj)->name));
		return NULL;
	}
	return Z_STR_P(v);
}

PHP_METHOD(Rojson_Bytes, __construct)
{
	zend_string *s;

	ZEND_PARSE_PARAMETERS_START(1, 1)
		Z_PARAM_STR(s)
	ZEND_PARSE_PARAMETERS_END();
	set_content(ZEND_THIS, rojson_ce_bytes, "data", s);
}

PHP_METHOD(Rojson_Bytes, jsonSerialize)
{
	zend_string *s;

	ZEND_PARSE_PARAMETERS_NONE();
	if (!(s = get_content(ZEND_THIS))) {
		RETURN_THROWS();
	}
	RETURN_STR(php_base64_encode((const unsigned char *) ZSTR_VAL(s), ZSTR_LEN(s)));
}

PHP_METHOD(Rojson_Bytes, __toString)
{
	zend_string *s;

	ZEND_PARSE_PARAMETERS_NONE();
	if (!(s = get_content(ZEND_THIS))) {
		RETURN_THROWS();
	}
	RETURN_STR_COPY(s);
}

static bool is_valid_integer(const char *p, size_t n)
{
	const char *end = p + n;

	if (n == 1 && *p == '0') {
		return true;
	}
	if (n == 0 || n > MAX_DIGITS || (*p == '-' && ++p == end) || *p == '0') {
		return false;
	}
	for (; p < end; p++) {
		if (*p < '0' || *p > '9') {
			return false;
		}
	}
	return true;
}

PHP_METHOD(Rojson_BigInt, __construct)
{
	zend_string *s;

	ZEND_PARSE_PARAMETERS_START(1, 1)
		Z_PARAM_STR(s)
	ZEND_PARSE_PARAMETERS_END();
	if (!is_valid_integer(ZSTR_VAL(s), ZSTR_LEN(s))) {
		zend_throw_exception(rojson_ce_exception, "invalid big integer", 0);
		RETURN_THROWS();
	}
	set_content(ZEND_THIS, rojson_ce_bigint, "value", s);
}

static const zend_function_entry functions[] = {
	PHP_FE(rojson_encode, arginfo_rojson_encode)
	PHP_FE(rojson_decode, arginfo_rojson_decode)
	PHP_FE_END
};

static const zend_function_entry bytes_methods[] = {
	PHP_ME(Rojson_Bytes, __construct, arginfo_bytes_construct, ZEND_ACC_PUBLIC)
	PHP_ME(Rojson_Bytes, __toString, arginfo_string, ZEND_ACC_PUBLIC)
	PHP_ME(Rojson_Bytes, jsonSerialize, arginfo_string, ZEND_ACC_PUBLIC)
	PHP_FE_END
};

static const zend_function_entry bigint_methods[] = {
	PHP_ME(Rojson_BigInt, __construct, arginfo_bigint_construct, ZEND_ACC_PUBLIC)
	PHP_MALIAS(Rojson_Bytes, __toString, __toString, arginfo_string, ZEND_ACC_PUBLIC)
	PHP_FE_END
};

static void declare_property(zend_class_entry *ce, const char *name)
{
	zval undef;
	zend_string *s = zend_string_init(name, strlen(name), true);
	ZVAL_UNDEF(&undef);
	zend_declare_typed_property(ce, s, &undef, ZEND_ACC_PUBLIC | ZEND_ACC_READONLY, NULL,
		(zend_type) ZEND_TYPE_INIT_MASK(MAY_BE_STRING));
	zend_string_release(s);
}

PHP_MINIT_FUNCTION(rojson)
{
	zend_class_entry ce;

	INIT_NS_CLASS_ENTRY(ce, "Rojson", "RojsonException", NULL);
	rojson_ce_exception = zend_register_internal_class_ex(&ce, spl_ce_RuntimeException);
	rojson_ce_exception->ce_flags |= ZEND_ACC_FINAL;

	INIT_NS_CLASS_ENTRY(ce, "Rojson", "Bytes", bytes_methods);
	rojson_ce_bytes = zend_register_internal_class_ex(&ce, NULL);
	rojson_ce_bytes->ce_flags |= ZEND_ACC_FINAL | ZEND_ACC_NO_DYNAMIC_PROPERTIES;
	zend_class_implements(rojson_ce_bytes, 1, php_json_serializable_ce);
	declare_property(rojson_ce_bytes, "data");

	INIT_NS_CLASS_ENTRY(ce, "Rojson", "BigInt", bigint_methods);
	rojson_ce_bigint = zend_register_internal_class_ex(&ce, NULL);
	rojson_ce_bigint->ce_flags |= ZEND_ACC_FINAL | ZEND_ACC_NO_DYNAMIC_PROPERTIES;
	declare_property(rojson_ce_bigint, "value");

	REGISTER_STRING_CONSTANT("ROJSON_VERSION", PHP_ROJSON_VERSION, CONST_CS | CONST_PERSISTENT);
	REGISTER_STRING_CONSTANT("ROJSON_FORMAT", PHP_ROJSON_FORMAT, CONST_CS | CONST_PERSISTENT);
	return SUCCESS;
}

PHP_MINFO_FUNCTION(rojson)
{
	php_info_print_table_start();
	php_info_print_table_row(2, "ROJSON", "enabled");
	php_info_print_table_row(2, "Version", PHP_ROJSON_VERSION);
	php_info_print_table_row(2, "Format", PHP_ROJSON_FORMAT);
	php_info_print_table_end();
}

static const zend_module_dep dependencies[] = {
	ZEND_MOD_REQUIRED("date")
	ZEND_MOD_REQUIRED("json")
	ZEND_MOD_REQUIRED("spl")
	ZEND_MOD_END
};

zend_module_entry rojson_module_entry = {
	STANDARD_MODULE_HEADER_EX, NULL, dependencies,
	"rojson",
	functions,
	PHP_MINIT(rojson),
	NULL,
	NULL,
	NULL,
	PHP_MINFO(rojson),
	PHP_ROJSON_VERSION,
	STANDARD_MODULE_PROPERTIES
};

#ifdef COMPILE_DL_ROJSON
ZEND_GET_MODULE(rojson)
#endif
