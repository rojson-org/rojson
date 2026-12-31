#ifndef PHP_ROJSON_H
#define PHP_ROJSON_H

#define PHP_ROJSON_VERSION "0.5.0"
#define PHP_ROJSON_FORMAT "0.5"

#ifdef ZEND_HAS_OOM
# define OUT_OF_MEMORY() UNEXPECTED(ZEND_HAS_OOM())
#else
# define OUT_OF_MEMORY() 0
#endif

extern zend_module_entry rojson_module_entry;
#define phpext_rojson_ptr &rojson_module_entry

extern zend_class_entry *rojson_ce_exception;
extern zend_class_entry *rojson_ce_bytes;
extern zend_class_entry *rojson_ce_bigint;

zend_string *rojson_encode_value(zval *value, bool compress);

void rojson_decode_value(zval *ret, zend_string *data, bool associative, HashTable *fields,
	zend_long max_values, zend_long max_bytes);

#endif
