#ifndef ROJSON_TESTS_JSON_H
#define ROJSON_TESTS_JSON_H

#include "rojson.h"

typedef struct text_buffer {
    char *data;
    size_t size;
    size_t capacity;
} text_buffer;

bool json_add(rojson_builder *builder, const char *text, size_t size);
rojson_doc *json_parse(const char *text, size_t size);
void json_print(const rojson_value *value, text_buffer *out);

void text_append(text_buffer *out, const char *data, size_t size);
void text_clear(text_buffer *out);
void text_free(text_buffer *out);
void hex_print(const uint8_t *data, size_t size, text_buffer *out);
uint8_t *hex_parse(const char *text, size_t size, size_t *out_size);
char *read_all(const char *path, size_t *size);
bool same_value(const rojson_value *a, const rojson_value *b);

#endif
