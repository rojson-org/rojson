#include "internal.h"

static bool is_type(const rojson_value *value, rojson_type type)
{
    return value != NULL && value_type(value) == (unsigned)type;
}

const rojson_value *rojson_root(const rojson_doc *doc)
{
    return doc == NULL ? NULL : doc->root;
}

rojson_type rojson_type_of(const rojson_value *value)
{
    return value == NULL ? ROJSON_MISSING : (rojson_type)value_type(value);
}

bool rojson_as_bool(const rojson_value *value, bool *out)
{
    if (!is_type(value, ROJSON_BOOL)) {
        return false;
    }
    *out = value->as.boolean;
    return true;
}

bool rojson_as_int64(const rojson_value *value, int64_t *out)
{
    if (!is_type(value, ROJSON_INT)) {
        return false;
    }
    *out = value->as.integer;
    return true;
}

bool rojson_as_uint64(const rojson_value *value, uint64_t *out)
{
    if (is_type(value, ROJSON_INT) && value->as.integer >= 0) {
        *out = (uint64_t)value->as.integer;
        return true;
    }
    if (!is_type(value, ROJSON_BIGINT) || value->as.text[0] == '-' || value_size(value) > 20) {
        return false;
    }
    uint64_t x = 0;
    for (size_t i = 0; i < value_size(value); i++) {
        uint64_t digit = (uint64_t)(value->as.text[i] - '0');
        if (x > (UINT64_MAX - digit) / 10) {
            return false;
        }
        x = x * 10 + digit;
    }
    *out = x;
    return true;
}

bool rojson_as_double(const rojson_value *value, double *out)
{
    if (is_type(value, ROJSON_DOUBLE)) {
        *out = value->as.number;
        return true;
    }
    if (is_type(value, ROJSON_INT) && value->as.integer >= -DECIMAL_LIMIT && value->as.integer <= DECIMAL_LIMIT) {
        *out = (double)value->as.integer;
        return true;
    }
    return false;
}

static const char *content(const rojson_value *value, rojson_type type, size_t *size)
{
    if (!is_type(value, type)) {
        return NULL;
    }
    if (size != NULL) {
        *size = value_size(value);
    }
    return value->as.text;
}

const char *rojson_as_bigint(const rojson_value *value, size_t *size)
{
    return content(value, ROJSON_BIGINT, size);
}

const char *rojson_as_string(const rojson_value *value, size_t *size)
{
    return content(value, ROJSON_STRING, size);
}

const void *rojson_as_bytes(const rojson_value *value, size_t *size)
{
    return content(value, ROJSON_BYTES, size);
}

size_t rojson_size(const rojson_value *value)
{
    return value == NULL ? 0 : value_size(value);
}

const rojson_value *rojson_at(const rojson_value *array, size_t index)
{
    if (!is_type(array, ROJSON_ARRAY) || index >= value_size(array)) {
        return NULL;
    }
    return &array->as.items[index];
}

const rojson_value *rojson_get(const rojson_value *object, const char *key)
{
    return key == NULL ? NULL : rojson_get_n(object, key, strlen(key));
}

const rojson_value *rojson_get_n(const rojson_value *object, const char *key, size_t key_size)
{
    if (!is_type(object, ROJSON_OBJECT) || key == NULL) {
        return NULL;
    }
    const member *members = object->as.members;
    for (size_t i = 0; i < value_size(object); i++) {
        if (value_size(members[i].key) == key_size && memcmp(members[i].key->as.text, key, key_size) == 0) {
            return &members[i].value;
        }
    }
    return NULL;
}

const rojson_value *rojson_member(const rojson_value *object, size_t index, const char **key, size_t *key_size)
{
    if (!is_type(object, ROJSON_OBJECT) || index >= value_size(object)) {
        return NULL;
    }
    const member *found = &object->as.members[index];
    if (key != NULL) {
        *key = found->key->as.text;
    }
    if (key_size != NULL) {
        *key_size = value_size(found->key);
    }
    return &found->value;
}
