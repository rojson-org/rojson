#include "json.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct parser {
    const char *text;
    size_t position;
    size_t size;
    rojson_builder *builder;
} parser;

static void *checked(void *pointer)
{
    if (pointer == NULL) {
        abort();
    }
    return pointer;
}

void text_append(text_buffer *out, const char *data, size_t size)
{
    if (size > out->capacity - out->size) {
        out->capacity = (out->size + size) * 2;
        out->data = checked(realloc(out->data, out->capacity));
    }
    if (size > 0) {
        memcpy(out->data + out->size, data, size);
        out->size += size;
    }
}

void text_clear(text_buffer *out)
{
    out->size = 0;
}

void text_free(text_buffer *out)
{
    free(out->data);
    memset(out, 0, sizeof *out);
}

static void skip_spaces(parser *p)
{
    while (p->position < p->size && strchr(" \t\r\n", p->text[p->position]) != NULL) {
        p->position++;
    }
}

static bool accept(parser *p, char c)
{
    skip_spaces(p);
    if (p->position < p->size && p->text[p->position] == c) {
        p->position++;
        return true;
    }
    return false;
}

static bool accept_word(parser *p, const char *word)
{
    size_t size = strlen(word);
    if (p->size - p->position < size || memcmp(p->text + p->position, word, size) != 0) {
        return false;
    }
    p->position += size;
    return true;
}

static bool parse_unit(parser *p, unsigned long *out)
{
    char digits[5] = {0};
    if (p->size - p->position < 4) {
        return false;
    }
    memcpy(digits, p->text + p->position, 4);
    p->position += 4;
    char *end;
    *out = strtoul(digits, &end, 16);
    return *end == '\0';
}

static void append_code_point(text_buffer *out, unsigned long code)
{
    char bytes[4];
    if (code < 0x80) {
        bytes[0] = (char)code;
        text_append(out, bytes, 1);
    } else if (code < 0x800) {
        bytes[0] = (char)(0xc0 | code >> 6);
        bytes[1] = (char)(0x80 | (code & 63));
        text_append(out, bytes, 2);
    } else if (code < 0x10000) {
        bytes[0] = (char)(0xe0 | code >> 12);
        bytes[1] = (char)(0x80 | (code >> 6 & 63));
        bytes[2] = (char)(0x80 | (code & 63));
        text_append(out, bytes, 3);
    } else {
        bytes[0] = (char)(0xf0 | code >> 18);
        bytes[1] = (char)(0x80 | (code >> 12 & 63));
        bytes[2] = (char)(0x80 | (code >> 6 & 63));
        bytes[3] = (char)(0x80 | (code & 63));
        text_append(out, bytes, 4);
    }
}

static bool parse_text(parser *p, text_buffer *out)
{
    static const char escapes[] = "\"\\/bfnrt";
    static const char meanings[] = "\"\\/\b\f\n\r\t";
    if (!accept(p, '"')) {
        return false;
    }
    while (p->position < p->size) {
        char c = p->text[p->position++];
        if (c == '"') {
            return true;
        }
        if (c != '\\') {
            text_append(out, &c, 1);
            continue;
        }
        if (p->position == p->size) {
            return false;
        }
        c = p->text[p->position++];
        const char *found = c == '\0' ? NULL : strchr(escapes, c);
        if (found != NULL) {
            text_append(out, &meanings[found - escapes], 1);
            continue;
        }
        unsigned long code;
        unsigned long low;
        if (c != 'u' || !parse_unit(p, &code)) {
            return false;
        }
        if (code >= 0xd800 && code < 0xdc00) {
            if (!accept_word(p, "\\u") || !parse_unit(p, &low)) {
                return false;
            }
            code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        }
        append_code_point(out, code);
    }
    return false;
}

static bool parse_number(parser *p)
{
    size_t start = p->position;
    while (p->position < p->size && strchr("+-0123456789.eE", p->text[p->position]) != NULL) {
        p->position++;
    }
    size_t size = p->position - start;
    char *copy = checked(malloc(size + 1));
    memcpy(copy, p->text + start, size);
    copy[size] = '\0';
    bool added = strpbrk(copy, ".eE") == NULL ? rojson_add_bigint(p->builder, copy, size)
                                             : rojson_add_double(p->builder, strtod(copy, NULL));
    free(copy);
    return added;
}

static bool parse_value(parser *p);

static bool parse_mark(parser *p, bool *found)
{
    text_buffer text = {0};
    size_t start = p->position;
    bool is_bytes = accept_word(p, "$bytes\"");
    bool is_double = !is_bytes && accept_word(p, "$float\"");
    bool valid = true;
    *found = false;
    if (is_bytes || is_double) {
        valid = accept(p, ':') && parse_text(p, &text) && accept(p, '}');
        *found = valid;
    }
    if (*found && is_bytes) {
        size_t size;
        uint8_t *bytes = hex_parse(text.data, text.size, &size);
        valid = bytes != NULL && rojson_add_bytes(p->builder, bytes, size);
        free(bytes);
    } else if (*found) {
        double x = text.size == 3 && text.data[0] == 'N' ? NAN : text.data[0] == '-' ? -INFINITY : INFINITY;
        valid = rojson_add_double(p->builder, x);
    }
    text_free(&text);
    if (!*found) {
        p->position = start;
        return true;
    }
    return valid;
}

static bool parse_object(parser *p)
{
    if (accept(p, '"')) {
        bool found;
        if (!parse_mark(p, &found)) {
            return false;
        }
        if (found) {
            return true;
        }
        p->position--;
    }
    if (!rojson_begin_object(p->builder)) {
        return false;
    }
    if (accept(p, '}')) {
        return rojson_end(p->builder);
    }
    do {
        text_buffer key = {0};
        bool valid = parse_text(p, &key) && accept(p, ':') && rojson_key_n(p->builder, key.data, key.size);
        text_free(&key);
        if (!valid || !parse_value(p)) {
            return false;
        }
    } while (accept(p, ','));
    return accept(p, '}') && rojson_end(p->builder);
}

static bool parse_value(parser *p)
{
    skip_spaces(p);
    if (p->position == p->size) {
        return false;
    }
    if (accept(p, '{')) {
        return parse_object(p);
    }
    if (accept(p, '[')) {
        if (!rojson_begin_array(p->builder)) {
            return false;
        }
        if (accept(p, ']')) {
            return rojson_end(p->builder);
        }
        do {
            if (!parse_value(p)) {
                return false;
            }
        } while (accept(p, ','));
        return accept(p, ']') && rojson_end(p->builder);
    }
    if (p->text[p->position] == '"') {
        text_buffer text = {0};
        bool added = parse_text(p, &text) && rojson_add_string_n(p->builder, text.data, text.size);
        text_free(&text);
        return added;
    }
    if (accept_word(p, "null")) {
        return rojson_add_null(p->builder);
    }
    if (accept_word(p, "true")) {
        return rojson_add_bool(p->builder, true);
    }
    if (accept_word(p, "false")) {
        return rojson_add_bool(p->builder, false);
    }
    return parse_number(p);
}

bool json_add(rojson_builder *builder, const char *text, size_t size)
{
    parser p = {text, 0, size, builder};
    if (!parse_value(&p)) {
        return false;
    }
    skip_spaces(&p);
    return p.position == p.size;
}

rojson_doc *json_parse(const char *text, size_t size)
{
    rojson_builder *builder = checked(rojson_builder_new(NULL));
    rojson_doc *doc = json_add(builder, text, size) ? rojson_builder_finish(builder, NULL) : NULL;
    rojson_builder_free(builder);
    return doc;
}

static void print_text(const char *text, size_t size, text_buffer *out)
{
    text_append(out, "\"", 1);
    for (size_t i = 0; i < size; i++) {
        unsigned char c = (unsigned char)text[i];
        if (c == '"' || c == '\\') {
            text_append(out, "\\", 1);
        }
        if (c < 0x20 || c == 0x7f) {
            char escaped[7];
            snprintf(escaped, sizeof escaped, "\\u%04x", (unsigned)c);
            text_append(out, escaped, 6);
        } else {
            text_append(out, &text[i], 1);
        }
    }
    text_append(out, "\"", 1);
}

static void print_string(const char *text, text_buffer *out)
{
    text_append(out, text, strlen(text));
}

static void print_double(double x, text_buffer *out)
{
    char digits[40];
    if (isnan(x)) {
        print_string("{\"$float\":\"NaN\"}", out);
    } else if (isinf(x)) {
        print_string(x < 0 ? "{\"$float\":\"-inf\"}" : "{\"$float\":\"inf\"}", out);
    } else {
        snprintf(digits, sizeof digits, "%.17g", x);
        print_string(digits, out);
        if (strpbrk(digits, ".e") == NULL) {
            print_string(".0", out);
        }
    }
}

void json_print(const rojson_value *value, text_buffer *out)
{
    size_t size = rojson_size(value);
    char digits[24];
    bool boolean = false;
    int64_t integer = 0;
    double number = 0;
    switch (rojson_type_of(value)) {
    case ROJSON_BOOL:
        rojson_as_bool(value, &boolean);
        print_string(boolean ? "true" : "false", out);
        break;
    case ROJSON_INT:
        rojson_as_int64(value, &integer);
        snprintf(digits, sizeof digits, "%lld", (long long)integer);
        print_string(digits, out);
        break;
    case ROJSON_BIGINT:
        print_string(rojson_as_bigint(value, NULL), out);
        break;
    case ROJSON_DOUBLE:
        rojson_as_double(value, &number);
        print_double(number, out);
        break;
    case ROJSON_STRING:
        print_text(rojson_as_string(value, NULL), size, out);
        break;
    case ROJSON_BYTES:
        print_string("{\"$bytes\":\"", out);
        hex_print(rojson_as_bytes(value, NULL), size, out);
        print_string("\"}", out);
        break;
    case ROJSON_ARRAY:
        print_string("[", out);
        for (size_t i = 0; i < size; i++) {
            print_string(i == 0 ? "" : ",", out);
            json_print(rojson_at(value, i), out);
        }
        print_string("]", out);
        break;
    case ROJSON_OBJECT:
        print_string("{", out);
        for (size_t i = 0; i < size; i++) {
            const char *key;
            size_t key_size;
            const rojson_value *item = rojson_member(value, i, &key, &key_size);
            print_string(i == 0 ? "" : ",", out);
            print_text(key, key_size, out);
            print_string(":", out);
            json_print(item, out);
        }
        print_string("}", out);
        break;
    default:
        print_string("null", out);
        break;
    }
}

void hex_print(const uint8_t *data, size_t size, text_buffer *out)
{
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < size; i++) {
        text_append(out, &digits[data[i] >> 4], 1);
        text_append(out, &digits[data[i] & 15], 1);
    }
}

static int hex_value(char c)
{
    static const char digits[] = "0123456789abcdef";
    const char *found = c == '\0' ? NULL : strchr(digits, c);
    return found == NULL ? -1 : (int)(found - digits);
}

uint8_t *hex_parse(const char *text, size_t size, size_t *out_size)
{
    uint8_t *out = checked(malloc(size / 2 + 1));
    for (size_t i = 0; i + 1 < size; i += 2) {
        int high = hex_value(text[i]);
        int low = hex_value(text[i + 1]);
        if (high < 0 || low < 0) {
            free(out);
            return NULL;
        }
        out[i / 2] = (uint8_t)(high << 4 | low);
    }
    *out_size = size / 2;
    return out;
}

char *read_all(const char *path, size_t *size)
{
    FILE *file = path == NULL ? stdin : fopen(path, "rb");
    text_buffer out = {0};
    char piece[65536];
    if (file == NULL) {
        return NULL;
    }
    for (size_t count = fread(piece, 1, sizeof piece, file); count > 0;
         count = fread(piece, 1, sizeof piece, file)) {
        text_append(&out, piece, count);
    }
    if (file != stdin) {
        fclose(file);
    }
    *size = out.size;
    text_append(&out, "", 1);
    return out.data;
}

bool same_value(const rojson_value *a, const rojson_value *b)
{
    size_t size = rojson_size(a);
    if (rojson_type_of(a) != rojson_type_of(b) || size != rojson_size(b)) {
        return false;
    }
    bool booleans[2] = {false, false};
    int64_t integers[2] = {0, 0};
    double numbers[2] = {0, 0};
    switch (rojson_type_of(a)) {
    case ROJSON_BOOL:
        return rojson_as_bool(a, &booleans[0]) && rojson_as_bool(b, &booleans[1]) && booleans[0] == booleans[1];
    case ROJSON_INT:
        return rojson_as_int64(a, &integers[0]) && rojson_as_int64(b, &integers[1]) && integers[0] == integers[1];
    case ROJSON_DOUBLE:
        rojson_as_double(a, &numbers[0]);
        rojson_as_double(b, &numbers[1]);
        return (isnan(numbers[0]) && isnan(numbers[1])) || memcmp(&numbers[0], &numbers[1], sizeof numbers[0]) == 0;
    case ROJSON_BIGINT:
        return memcmp(rojson_as_bigint(a, NULL), rojson_as_bigint(b, NULL), size) == 0;
    case ROJSON_STRING:
        return memcmp(rojson_as_string(a, NULL), rojson_as_string(b, NULL), size) == 0;
    case ROJSON_BYTES:
        return size == 0 || memcmp(rojson_as_bytes(a, NULL), rojson_as_bytes(b, NULL), size) == 0;
    case ROJSON_ARRAY:
        for (size_t i = 0; i < size; i++) {
            if (!same_value(rojson_at(a, i), rojson_at(b, i))) {
                return false;
            }
        }
        return true;
    case ROJSON_OBJECT:
        for (size_t i = 0; i < size; i++) {
            const char *key;
            const char *other_key;
            size_t key_size;
            size_t other_size;
            const rojson_value *item = rojson_member(a, i, &key, &key_size);
            const rojson_value *other = rojson_member(b, i, &other_key, &other_size);
            if (key_size != other_size || memcmp(key, other_key, key_size) != 0) {
                other = rojson_get_n(b, key, key_size);
            }
            if (!same_value(item, other)) {
                return false;
            }
        }
        return true;
    default:
        return true;
    }
}
