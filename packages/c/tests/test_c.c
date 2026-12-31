#include "json.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>

static int failures;

#define CHECK(expression) check((expression), #expression, __LINE__)

static bool check(bool passed, const char *expression, int line)
{
    if (!passed) {
        fprintf(stderr, "test_c.c:%d: %s\n", line, expression);
        failures++;
    }
    return passed;
}

typedef struct tracker {
    size_t live;
    size_t peak;
    size_t count;
    size_t fail_at;
} tracker;

static void *tracked_allocate(void *context, size_t size)
{
    tracker *t = context;
    if (++t->count == t->fail_at || size > SIZE_MAX - 16) {
        return NULL;
    }
    size_t *block = malloc(size + 16);
    if (block == NULL) {
        return NULL;
    }
    *block = size;
    t->live += size;
    t->peak = t->live > t->peak ? t->live : t->peak;
    return (char *)block + 16;
}

static void tracked_release(void *context, void *pointer)
{
    tracker *t = context;
    void *block = (char *)pointer - 16;
    t->live -= *(size_t *)block;
    free(block);
}

static rojson_allocator tracked(tracker *t)
{
    memset(t, 0, sizeof *t);
    rojson_allocator allocator = {tracked_allocate, tracked_release, t};
    return allocator;
}

typedef struct raw {
    uint8_t *data;
    size_t size;
    size_t capacity;
} raw;

static void raw_bytes(raw *r, const void *data, size_t size)
{
    if (size > r->capacity - r->size) {
        r->capacity = (r->size + size) * 2;
        r->data = realloc(r->data, r->capacity);
        if (r->data == NULL) {
            abort();
        }
    }
    if (size > 0) {
        memcpy(r->data + r->size, data, size);
        r->size += size;
    }
}

static void raw_byte(raw *r, unsigned byte)
{
    uint8_t b = (uint8_t)byte;
    raw_bytes(r, &b, 1);
}

static void raw_varint(raw *r, uint64_t x)
{
    for (; x > 127; x >>= 7) {
        raw_byte(r, (unsigned)(x & 127) | 128);
    }
    raw_byte(r, (unsigned)x);
}

static void raw_checksum(raw *r)
{
    uLong crc = crc32(0, r->data, (uInt)r->size);
    for (unsigned i = 0; i < 4; i++) {
        raw_byte(r, (unsigned)(crc >> (8 * i)) & 255);
    }
}

static raw raw_open(void)
{
    raw r = {0};
    raw_bytes(&r, "ROJ\5", 4);
    return r;
}

static raw raw_deflate(const raw *body, uint64_t declared)
{
    raw r = {0};
    raw_bytes(&r, "ROJ\x85", 4);
    raw_varint(&r, declared);
    z_stream z;
    memset(&z, 0, sizeof z);
    if (deflateInit2(&z, 9, Z_DEFLATED, -15, 9, Z_DEFAULT_STRATEGY) != Z_OK) {
        abort();
    }
    uLong bound = deflateBound(&z, (uLong)body->size);
    uint8_t *out = malloc(bound);
    if (out == NULL) {
        abort();
    }
    z.next_in = body->data;
    z.avail_in = (uInt)body->size;
    z.next_out = out;
    z.avail_out = (uInt)bound;
    CHECK(deflate(&z, Z_FINISH) == Z_STREAM_END);
    raw_bytes(&r, out, (size_t)(bound - z.avail_out));
    deflateEnd(&z);
    free(out);
    raw_checksum(&r);
    return r;
}

static rojson_doc *build(const char *json)
{
    rojson_doc *doc = json_parse(json, strlen(json));
    CHECK(doc != NULL);
    return doc;
}

static void check_round_trip(const rojson_value *value, const char *name)
{
    static const int levels[] = {0, ROJSON_COMPRESSION_OFF, 1, 9};
    for (size_t i = 0; i < sizeof levels / sizeof *levels; i++) {
        rojson_write_options options = {levels[i], NULL};
        rojson_error error;
        size_t size = 0;
        uint8_t *data = rojson_write(value, &options, &size, &error);
        rojson_doc *back = rojson_parse(data, size, NULL, &error);
        if (!CHECK(same_value(value, rojson_root(back)))) {
            fprintf(stderr, "  %s: %s\n", name, error.message);
        }
        rojson_free(back);
        rojson_buffer_free(data, NULL);
    }
}

static const rojson_value *text_member(const rojson_value *object, const char *key, size_t *size)
{
    const rojson_value *member = rojson_get(object, key);
    *size = rojson_size(member);
    return member;
}

static void test_conformance(const rojson_value *kit)
{
    const rojson_value *valid = rojson_get(kit, "valid");
    const rojson_value *invalid = rojson_get(kit, "invalid");
    size_t size;
    size_t hex_size;
    CHECK(rojson_size(valid) > 0 && rojson_size(invalid) > 0);
    for (size_t i = 0; i < rojson_size(valid); i++) {
        const rojson_value *item = rojson_at(valid, i);
        const char *name = rojson_as_string(rojson_get(item, "name"), NULL);
        const char *json = rojson_as_string(text_member(item, "json", &size), NULL);
        rojson_doc *expected = json_parse(json, size);
        const char *hex = rojson_as_string(text_member(item, "hex", &hex_size), NULL);
        uint8_t *data = hex_parse(hex, hex_size, &size);
        rojson_doc *doc = rojson_parse(data, size, NULL, NULL);
        if (!CHECK(doc != NULL && same_value(rojson_root(doc), rojson_root(expected)))) {
            fprintf(stderr, "  %s\n", name);
        }
        check_round_trip(rojson_root(expected), name);
        rojson_free(doc);
        rojson_free(expected);
        free(data);
    }
    for (size_t i = 0; i < rojson_size(invalid); i++) {
        const rojson_value *item = rojson_at(invalid, i);
        const char *hex = rojson_as_string(text_member(item, "hex", &hex_size), NULL);
        uint8_t *data = hex_parse(hex, hex_size, &size);
        rojson_error error = {ROJSON_OK, NULL};
        rojson_doc *doc = rojson_parse(data, size, NULL, &error);
        if (!CHECK(doc == NULL && error.status != ROJSON_OK && error.status != ROJSON_ERROR_MEMORY)) {
            fprintf(stderr, "  %s\n", rojson_as_string(rojson_get(item, "name"), NULL));
        }
        rojson_free(doc);
        free(data);
    }
    printf("OK: %zu valid cases, %zu invalid cases\n", rojson_size(valid), rojson_size(invalid));
}

static bool add_row(rojson_builder *b, int i)
{
    char text[40];
    snprintf(text, sizeof text, "text %d", i % 9);
    rojson_begin_object(b);
    rojson_key(b, "id");
    rojson_add_int64(b, i);
    rojson_key(b, "text");
    rojson_add_string(b, text);
    rojson_key(b, "v");
    rojson_add_double(b, i / 4.0);
    rojson_key(b, "customer");
    rojson_begin_object(b);
    rojson_key(b, "name");
    snprintf(text, sizeof text, "customer %d", i * 7919 % 10007);
    rojson_add_string(b, text);
    rojson_end(b);
    rojson_key(b, "items");
    rojson_begin_array(b);
    for (int j = 0; j < i % 4; j++) {
        rojson_begin_object(b);
        rojson_key(b, "sku");
        rojson_add_int64(b, j * i);
        rojson_end(b);
    }
    rojson_end(b);
    if (i % 3 == 0) {
        rojson_key(b, "sometimes");
        rojson_add_bytes(b, text, 8);
    }
    return rojson_end(b);
}

static rojson_doc *table(int rows)
{
    rojson_builder *b = rojson_builder_new(NULL);
    rojson_error error;
    rojson_begin_array(b);
    for (int i = 0; i < rows; i++) {
        add_row(b, i);
    }
    rojson_end(b);
    rojson_doc *doc = rojson_builder_finish(b, &error);
    CHECK(doc != NULL && error.status == ROJSON_OK);
    rojson_builder_free(b);
    return doc;
}

static void test_table(void)
{
    rojson_doc *doc = table(5000);
    const rojson_value *rows = rojson_root(doc);
    check_round_trip(rows, "table");
    for (int level = ROJSON_COMPRESSION_OFF; level <= 0; level++) {
        rojson_write_options write_options = {level, NULL};
        size_t size = 0;
        uint8_t *data = rojson_write(rows, &write_options, &size, NULL);
        const char *names[] = {"v", "customer", "absent"};
        rojson_parse_options options = {names, 3, 0, 0, NULL};
        rojson_error error;
        rojson_doc *part = rojson_parse(data, size, &options, &error);
        CHECK(part != NULL && rojson_size(rojson_root(part)) == 5000);
        for (size_t i = 0; i < 5000; i++) {
            const rojson_value *row = rojson_at(rojson_root(part), i);
            if (!CHECK(rojson_size(row) == 2 && same_value(rojson_get(row, "v"), rojson_get(rojson_at(rows, i), "v")) &&
                       rojson_get(rojson_get(row, "customer"), "name") != NULL)) {
                break;
            }
        }
        rojson_free(part);
        options.field_count = 0;
        part = rojson_parse(data, size, &options, NULL);
        CHECK(rojson_size(rojson_root(part)) == 5000 && rojson_size(rojson_at(rojson_root(part), 0)) == 0);
        rojson_free(part);
        rojson_parse_options few_values = {NULL, 0, 100, 0, NULL};
        CHECK(rojson_parse(data, size, &few_values, &error) == NULL && error.status == ROJSON_ERROR_LIMIT);
        rojson_parse_options few_bytes = {NULL, 0, 0, 100, NULL};
        part = rojson_parse(data, size, &few_bytes, &error);
        CHECK((part == NULL) == (level == 0));
        rojson_free(part);
        for (size_t cut = 0; cut < size; cut += cut < 500 ? 1 : 997) {
            CHECK(rojson_parse(data, cut, NULL, NULL) == NULL);
        }
        rojson_buffer_free(data, NULL);
    }
    rojson_free(doc);
}

static void test_values(void)
{
    rojson_doc *doc = build("{\"i\":-5,\"u\":18446744073709551615,\"b\":true,\"d\":1.5,\"s\":\"a\\u0000b\",\"n\":null,"
                            "\"big\":123456789012345678901234567890,\"x\":{\"$bytes\":\"00ff\"},\"l\":[1,2],"
                            "\"p\":9007199254740993}");
    const rojson_value *v = rojson_root(doc);
    int64_t i = 0;
    uint64_t u = 0;
    double d = 0;
    bool b = false;
    size_t size = 0;
    CHECK(rojson_as_int64(rojson_get(v, "i"), &i) && i == -5);
    CHECK(!rojson_as_uint64(rojson_get(v, "i"), &u));
    CHECK(rojson_as_uint64(rojson_get(v, "u"), &u) && u == UINT64_MAX);
    CHECK(!rojson_as_int64(rojson_get(v, "u"), &i) && !rojson_as_uint64(rojson_get(v, "big"), &u));
    CHECK(rojson_as_bool(rojson_get(v, "b"), &b) && b);
    CHECK(rojson_as_double(rojson_get(v, "d"), &d) && d == 1.5);
    CHECK(rojson_as_double(rojson_get(v, "i"), &d) && d == -5);
    CHECK(!rojson_as_double(rojson_get(v, "p"), &d) && !rojson_as_double(rojson_get(v, "s"), &d));
    CHECK(memcmp(rojson_as_string(rojson_get(v, "s"), &size), "a\0b", 4) == 0 && size == 3);
    CHECK(memcmp(rojson_as_bytes(rojson_get(v, "x"), &size), "\0\xff", 2) == 0 && size == 2);
    CHECK(strcmp(rojson_as_bigint(rojson_get(v, "big"), NULL), "123456789012345678901234567890") == 0);
    CHECK(rojson_type_of(rojson_get(v, "n")) == ROJSON_NULL && rojson_type_of(rojson_get(v, "z")) == ROJSON_MISSING);
    CHECK(rojson_at(rojson_get(v, "l"), 2) == NULL && rojson_at(v, 0) == NULL && rojson_get(rojson_at(v, 0), "a") == NULL);
    CHECK(rojson_member(v, 10, NULL, NULL) == NULL && rojson_size(v) == 10 && rojson_root(NULL) == NULL);
    CHECK(rojson_as_string(v, NULL) == NULL && rojson_as_string(NULL, NULL) == NULL);
    rojson_free(doc);
    rojson_free(NULL);
}

static void expect_builder(rojson_builder *b, rojson_status status, int line)
{
    rojson_error error;
    rojson_doc *doc = rojson_builder_finish(b, &error);
    if (doc != NULL || error.status != status) {
        fprintf(stderr, "test_c.c:%d: expected status %d, got %d\n", line, (int)status, (int)error.status);
        failures++;
    }
    rojson_free(doc);
    rojson_builder_reset(b);
}

static void test_builder(void)
{
    rojson_builder *b = rojson_builder_new(NULL);
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    rojson_begin_array(b);
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(!rojson_end(b));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    rojson_begin_object(b);
    CHECK(!rojson_add_null(b) && !rojson_key(b, "a"));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    rojson_begin_object(b);
    CHECK(rojson_key(b, "a") && !rojson_end(b));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(rojson_add_int64(b, 1) && !rojson_add_int64(b, 2));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(!rojson_key(b, "a"));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(!rojson_add_string(b, "\xc3") && !rojson_add_string_n(b, "x", 1));
    expect_builder(b, ROJSON_ERROR_UTF8, __LINE__);
    CHECK(!rojson_add_string(b, "\xed\xa0\x80"));
    expect_builder(b, ROJSON_ERROR_UTF8, __LINE__);
    CHECK(!rojson_add_string(b, NULL));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(!rojson_add_bigint(b, "-0", 2));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(!rojson_add_value(b, NULL));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    for (int count = 2; count <= 200; count += 99) {
        char key[20];
        rojson_begin_object(b);
        for (int i = 0; i < count; i++) {
            snprintf(key, sizeof key, "k%d", i == count - 1 ? 0 : i);
            rojson_key(b, key);
            rojson_add_null(b);
        }
        CHECK(!rojson_end(b));
        expect_builder(b, ROJSON_ERROR_DUPLICATE_KEY, __LINE__);
    }
    for (int i = 0; i < 200; i++) {
        rojson_begin_array(b);
    }
    expect_builder(b, ROJSON_ERROR_DEPTH, __LINE__);
    char digits[4302];
    memset(digits, '9', sizeof digits);
    CHECK(!rojson_add_bigint(b, digits, 4301));
    expect_builder(b, ROJSON_ERROR_USAGE, __LINE__);
    CHECK(rojson_add_bigint(b, digits, 4300));
    rojson_doc *doc = rojson_builder_finish(b, NULL);
    check_round_trip(rojson_root(doc), "4300 digits");
    rojson_free(doc);

    rojson_doc *source = table(200);
    char text[] = "borrowed";
    rojson_builder_borrow(b, true);
    rojson_begin_array(b);
    rojson_add_string_n(b, text, 4);
    rojson_add_value(b, rojson_root(source));
    rojson_builder_borrow(b, false);
    rojson_add_value(b, rojson_root(source));
    rojson_end(b);
    doc = rojson_builder_finish(b, NULL);
    CHECK(rojson_as_string(rojson_at(rojson_root(doc), 0), NULL) == text);
    CHECK(same_value(rojson_at(rojson_root(doc), 1), rojson_at(rojson_root(doc), 2)));
    check_round_trip(rojson_root(doc), "copies");
    rojson_free(doc);
    rojson_free(source);
    rojson_builder_free(b);
    rojson_builder_free(NULL);
    CHECK(!rojson_add_null(NULL) && rojson_builder_finish(NULL, NULL) == NULL);
    size_t size;
    rojson_error error;
    CHECK(rojson_write(NULL, NULL, &size, &error) == NULL && error.status == ROJSON_ERROR_USAGE);
    CHECK(rojson_parse(NULL, 0, NULL, &error) == NULL && error.status == ROJSON_ERROR_USAGE);
}

static void check_nested(const char *open, const char *middle, const char *close, int depth, bool fits)
{
    text_buffer json = {0};
    for (int i = 0; i < depth; i++) {
        text_append(&json, open, strlen(open));
    }
    text_append(&json, middle, strlen(middle));
    for (int i = 0; i < depth; i++) {
        text_append(&json, close, strlen(close));
    }
    rojson_doc *doc = json_parse(json.data, json.size);
    size_t size = 0;
    uint8_t *data = doc == NULL ? NULL : rojson_write(rojson_root(doc), NULL, &size, NULL);
    CHECK((data != NULL) == fits);
    if (data != NULL) {
        check_round_trip(rojson_root(doc), open);
    }
    rojson_buffer_free(data, NULL);
    rojson_free(doc);
    text_free(&json);
}

static void test_depth(void)
{
    check_nested("[", "1", "]", 128, true);
    check_nested("[", "1", "]", 129, false);
    check_nested("{\"a\":", "\"x\"", "}", 128, true);
    check_nested("{\"a\":", "\"x\"", "}", 129, false);
    check_nested("[1,", "[]", "]", 63, true);
    check_nested("[1,", "[]", "]", 64, false);
}

static size_t parse_peak(const raw *input, const rojson_parse_options *base, rojson_status expected, int line)
{
    tracker t;
    rojson_allocator allocator = tracked(&t);
    rojson_parse_options options = {NULL, 0, 0, 0, NULL};
    if (base != NULL) {
        options = *base;
    }
    options.allocator = &allocator;
    rojson_error error;
    clock_t start = clock();
    rojson_doc *doc = rojson_parse(input->data, input->size, &options, &error);
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    if (error.status != expected || (doc != NULL) != (expected == ROJSON_OK)) {
        fprintf(stderr, "test_c.c:%d: expected status %d, got %d: %s\n", line, (int)expected, (int)error.status,
                error.message);
        failures++;
    }
    if (doc != NULL) {
        size_t size;
        uint8_t *again = rojson_write(rojson_root(doc), NULL, &size, NULL);
        CHECK(again != NULL);
        rojson_buffer_free(again, NULL);
    }
    rojson_free(doc);
    CHECK(t.live == 0);
    if (seconds > 5) {
        fprintf(stderr, "test_c.c:%d: %.1f seconds\n", line, seconds);
        failures++;
    }
    return t.peak;
}

static void test_amplification(void)
{
    enum { MEGABYTE = 1 << 20 };
    raw r = raw_open();
    raw_byte(&r, 7);
    raw_varint(&r, 40000000);
    raw_byte(&r, 0);
    raw_checksum(&r);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_LIMIT, __LINE__) < MEGABYTE);
    free(r.data);

    r = raw_open();
    raw_byte(&r, 7);
    raw_varint(&r, UINT64_MAX);
    raw_byte(&r, 0);
    raw_checksum(&r);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_LIMIT, __LINE__) < MEGABYTE);
    free(r.data);

    r = raw_open();
    raw_byte(&r, 7);
    raw_byte(&r, 0);
    raw_byte(&r, 8);
    raw_varint(&r, 300000);
    for (int i = 0; i < 1000; i++) {
        raw_bytes(&r, "\1a\0", 3);
    }
    raw_checksum(&r);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_LIMIT, __LINE__) < MEGABYTE);
    const char *none[] = {"other"};
    rojson_parse_options fields = {none, 1, 0, 0, NULL};
    CHECK(parse_peak(&r, &fields, ROJSON_ERROR_LIMIT, __LINE__) < MEGABYTE);
    free(r.data);

    raw body = {0};
    uint8_t *zeros = calloc(1, 64 * MEGABYTE);
    raw_bytes(&body, zeros, 64 * MEGABYTE);
    free(zeros);
    r = raw_deflate(&body, body.size);
    CHECK(r.size < 80000);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_LIMIT, __LINE__) < MEGABYTE);
    free(r.data);
    r = raw_deflate(&body, 100);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_INVALID, __LINE__) < MEGABYTE);
    free(r.data);
    body.size = 100;
    r = raw_deflate(&body, 15 * MEGABYTE);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_INVALID, __LINE__) < MEGABYTE);
    free(r.data);
    free(body.data);
}

static void repeated_keys(raw *body, size_t keys, size_t key_size, size_t rows, bool duplicate)
{
    char *key = malloc(key_size);
    if (key == NULL) {
        abort();
    }
    memset(key, 'k', key_size);
    memset(body, 0, sizeof *body);
    raw_byte(body, 7);
    raw_varint(body, rows);
    raw_byte(body, 13);
    raw_byte(body, 8);
    for (size_t i = 0; i < rows; i++) {
        raw_byte(body, (unsigned)keys);
    }
    raw_byte(body, 5);
    raw_varint(body, keys);
    raw_byte(body, 4);
    raw_byte(body, 3);
    for (size_t i = 0; i < keys; i++) {
        size_t number = duplicate && i == keys - 1 ? 0 : i;
        key[key_size - 1] = (char)('0' + number % 64);
        raw_bytes(body, key, key_size);
        raw_byte(body, 0);
    }
    raw_byte(body, 8);
    for (size_t i = 0; i < rows * keys; i++) {
        raw_byte(body, (unsigned)(i % keys));
    }
    raw_byte(body, 0);
    free(key);
}

static void test_repeated_keys(void)
{
    raw body;
    repeated_keys(&body, 17, 200000, 7000, false);
    raw r = raw_deflate(&body, body.size);
    CHECK(r.size < 20000);
    CHECK(parse_peak(&r, NULL, ROJSON_ERROR_LIMIT, __LINE__) < (size_t)64 << 20);
    const uint64_t enough = UINT64_C(1) << 40;
    rojson_parse_options large = {NULL, 0, 0, enough, NULL};
    CHECK(parse_peak(&r, &large, ROJSON_OK, __LINE__) < (size_t)64 << 20);
    const char *names[] = {"other"};
    rojson_parse_options fields = {names, 1, 0, enough, NULL};
    CHECK(parse_peak(&r, &fields, ROJSON_OK, __LINE__) < (size_t)64 << 20);

    rojson_doc *doc = rojson_parse(r.data, r.size, &large, NULL);
    tracker t;
    rojson_allocator allocator = tracked(&t);
    rojson_builder *b = rojson_builder_new(&allocator);
    CHECK(rojson_add_value(b, rojson_root(doc)));
    rojson_doc *copy = rojson_builder_finish(b, NULL);
    CHECK(copy != NULL && t.peak < (size_t)64 << 20);
    rojson_free(copy);
    rojson_free(doc);
    rojson_builder_free(b);
    CHECK(t.live == 0);
    free(r.data);
    free(body.data);
    repeated_keys(&body, 17, 40, 2, true);
    r = raw_deflate(&body, body.size);
    parse_peak(&r, NULL, ROJSON_ERROR_DUPLICATE_KEY, __LINE__);
    free(r.data);
    free(body.data);
}

static uint32_t next_random(uint32_t *state)
{
    *state ^= *state << 13;
    *state ^= *state >> 17;
    *state ^= *state << 5;
    return *state;
}

static void parse_hostile(const uint8_t *data, size_t size, tracker *t, const rojson_allocator *allocator, bool skip)
{
    const char *names[] = {"v"};
    rojson_parse_options options = {skip ? names : NULL, 1, 0, 0, allocator};
    rojson_error error;
    rojson_doc *doc = rojson_parse(data, size, &options, &error);
    if (doc != NULL) {
        size_t written;
        uint8_t *again = rojson_write(rojson_root(doc), NULL, &written, NULL);
        rojson_doc *back = rojson_parse(again, written, &options, NULL);
        if (again != NULL && !skip) {
            CHECK(back == NULL || same_value(rojson_root(doc), rojson_root(back)));
        }
        rojson_free(back);
        rojson_buffer_free(again, NULL);
    } else {
        CHECK(error.status != ROJSON_OK && error.status != ROJSON_ERROR_MEMORY);
    }
    rojson_free(doc);
    CHECK(t->live == 0);
}

static void test_hostile(const rojson_value *kit, int rounds)
{
    const rojson_value *valid = rojson_get(kit, "valid");
    uint32_t state = 2463534242u;
    tracker t;
    rojson_allocator allocator = tracked(&t);
    size_t count = 0;
    rojson_doc *rows = table(60);
    for (int round = 0; round < rounds; round++) {
        size_t kind = next_random(&state) % (rojson_size(valid) + 20);
        size_t size = 0;
        rojson_write_options options = {round % 2 == 0 ? 0 : ROJSON_COMPRESSION_OFF, NULL};
        const rojson_value *item = rojson_at(valid, kind);
        const char *json = rojson_as_string(rojson_get(item, "json"), NULL);
        rojson_doc *doc = json == NULL ? NULL : json_parse(json, strlen(json));
        uint8_t *data = rojson_write(doc == NULL ? rojson_root(rows) : rojson_root(doc), &options, &size, NULL);
        rojson_free(doc);
        for (int i = 0; i < 20 && data != NULL; i++) {
            raw r = {0};
            size_t body = size - 4;
            raw_bytes(&r, data, i % 4 == 3 ? 4 + next_random(&state) % (body - 3) : body);
            for (uint32_t changes = next_random(&state) % 3 + 1; changes > 0 && r.size > 4; changes--) {
                r.data[4 + next_random(&state) % (r.size - 4)] = (uint8_t)next_random(&state);
            }
            raw_checksum(&r);
            parse_hostile(r.data, r.size, &t, &allocator, i % 5 == 0);
            free(r.data);
            count++;
        }
        rojson_buffer_free(data, NULL);
    }
    rojson_free(rows);
    CHECK(t.peak < (size_t)256 << 20);
    printf("OK: %zu hostile documents, at most %zu KiB of memory\n", count, t.peak >> 10);
}

typedef struct memory_file {
    raw content;
    size_t position;
    bool fails;
} memory_file;

static bool memory_write(void *context, const void *data, size_t size)
{
    memory_file *f = context;
    if (f->fails) {
        return false;
    }
    raw_bytes(&f->content, data, size);
    return true;
}

static size_t memory_read(void *context, void *data, size_t size)
{
    memory_file *f = context;
    if (f->fails) {
        return SIZE_MAX;
    }
    size_t left = f->content.size - f->position;
    size = size > left ? left : size;
    size = size > 1000 ? 1000 : size;
    if (size > 0) {
        memcpy(data, f->content.data + f->position, size);
        f->position += size;
    }
    return size;
}

static size_t count_records(memory_file *f, const rojson_parse_options *options, rojson_error *error)
{
    size_t count = 0;
    f->position = 0;
    rojson_stream_reader *reader = rojson_stream_reader_new(memory_read, f, options, error);
    while (reader != NULL && rojson_stream_reader_next(reader, error) != NULL) {
        count++;
    }
    if (reader != NULL) {
        rojson_error again;
        CHECK(rojson_stream_reader_next(reader, &again) == NULL && again.status == error->status);
    }
    rojson_stream_reader_free(reader);
    return count;
}

static void write_records(memory_file *f, const rojson_value *rows, size_t from, size_t to, bool append)
{
    rojson_error error;
    rojson_stream_writer *writer = rojson_stream_writer_new(memory_write, f, append, NULL, &error);
    for (size_t i = from; i < to; i++) {
        CHECK(rojson_stream_writer_add(writer, rojson_at(rows, i), &error));
    }
    CHECK(rojson_stream_writer_flush(writer, &error) && error.status == ROJSON_OK);
    rojson_stream_writer_free(writer);
}

static void test_stream(void)
{
    rojson_doc *doc = table(2500);
    memory_file f = {{0}, 0, false};
    rojson_error error;
    write_records(&f, rojson_root(doc), 0, 2100, false);
    write_records(&f, rojson_root(doc), 2100, 2500, true);
    CHECK(count_records(&f, NULL, &error) == 2500 && error.status == ROJSON_OK);
    f.position = 0;
    rojson_stream_reader *reader = rojson_stream_reader_new(memory_read, &f, NULL, &error);
    for (size_t i = 0; i < 2500; i++) {
        if (!CHECK(same_value(rojson_at(rojson_root(doc), i), rojson_stream_reader_next(reader, &error)))) {
            break;
        }
    }
    rojson_stream_reader_free(reader);
    rojson_parse_options small = {NULL, 0, 0, 1000, NULL};
    CHECK(count_records(&f, &small, &error) == 0 && error.status == ROJSON_ERROR_LIMIT);
    size_t size = f.content.size;
    for (size_t cut = 0; cut < size; cut += 1 + cut / 50) {
        f.content.size = cut;
        count_records(&f, NULL, &error);
        CHECK(cut == 4 || error.status == ROJSON_ERROR_INVALID);
    }
    f.content.size = 4;
    CHECK(count_records(&f, NULL, &error) == 0 && error.status == ROJSON_OK);
    raw_varint(&f.content, 900 << 20);
    raw_bytes(&f.content, "ROJ", 3);
    tracker t;
    rojson_allocator allocator = tracked(&t);
    rojson_parse_options options = {NULL, 0, 0, 0, &allocator};
    CHECK(count_records(&f, &options, &error) == 0 && error.status == ROJSON_ERROR_INVALID);
    CHECK(t.peak < 1 << 20 && t.live == 0);
    f.fails = true;
    CHECK(count_records(&f, NULL, &error) == 0 && error.status == ROJSON_ERROR_IO);
    CHECK(rojson_stream_writer_new(memory_write, &f, false, NULL, &error) == NULL && error.status == ROJSON_ERROR_IO);
    free(f.content.data);
    rojson_free(doc);
}

static bool use_everything(const char *json, const rojson_allocator *allocator, bool *out_of_memory)
{
    rojson_error error = {ROJSON_OK, NULL};
    rojson_builder *b = rojson_builder_new(allocator);
    rojson_doc *doc = NULL;
    rojson_doc *back = NULL;
    uint8_t *data = NULL;
    size_t size = 0;
    size_t records = 0;
    memory_file f = {{0}, 0, false};
    bool done = false;
    if (b == NULL) {
        error.status = ROJSON_ERROR_MEMORY;
    } else {
        json_add(b, json, strlen(json));
        doc = rojson_builder_finish(b, &error);
    }
    if (doc != NULL) {
        rojson_write_options options = {0, allocator};
        data = rojson_write(rojson_root(doc), &options, &size, &error);
    }
    if (data != NULL) {
        const char *names[] = {"a", "name"};
        rojson_parse_options options = {names, 2, 0, 0, allocator};
        rojson_free(rojson_parse(data, size, &options, &error));
        if (error.status == ROJSON_OK) {
            options.fields = NULL;
            back = rojson_parse(data, size, &options, &error);
        }
    }
    if (back != NULL) {
        CHECK(same_value(rojson_root(doc), rojson_root(back)));
        rojson_write_options options = {0, allocator};
        rojson_stream_writer *writer = rojson_stream_writer_new(memory_write, &f, false, &options, &error);
        if (writer != NULL && rojson_stream_writer_add(writer, rojson_root(back), &error) &&
            rojson_stream_writer_flush(writer, &error)) {
            rojson_parse_options read_options = {NULL, 0, 0, 0, allocator};
            records = count_records(&f, &read_options, &error);
            done = records == 1;
        }
        rojson_stream_writer_free(writer);
    }
    free(f.content.data);
    rojson_buffer_free(data, allocator);
    rojson_free(back);
    rojson_free(doc);
    rojson_builder_free(b);
    *out_of_memory = error.status == ROJSON_ERROR_MEMORY;
    return done;
}

static void test_allocation_failures(const rojson_value *kit)
{
    const rojson_value *valid = rojson_get(kit, "valid");
    size_t injected = 0;
    for (size_t i = 0; i <= rojson_size(valid); i++) {
        text_buffer json = {0};
        if (i < rojson_size(valid)) {
            size_t size;
            const char *text = rojson_as_string(rojson_get(rojson_at(valid, i), "json"), &size);
            text_append(&json, text, size);
            if (strstr(rojson_as_string(rojson_get(rojson_at(valid, i), "name"), NULL), "128") != NULL) {
                text_free(&json);
                continue;
            }
        } else {
            rojson_doc *rows = table(3000);
            json_print(rojson_root(rows), &json);
            rojson_free(rows);
        }
        text_append(&json, "", 1);
        for (size_t fail_at = 1;; fail_at++) {
            tracker t;
            rojson_allocator allocator = tracked(&t);
            bool out_of_memory;
            t.fail_at = fail_at;
            bool done = use_everything(json.data, &allocator, &out_of_memory);
            if (!CHECK(t.live == 0) || !CHECK(done != out_of_memory)) {
                break;
            }
            if (done) {
                break;
            }
            injected++;
        }
        text_free(&json);
    }
    printf("OK: %zu allocation failures\n", injected);
}

int main(int argc, char **argv)
{
    size_t size = 0;
    char *text = argc > 1 ? read_all(argv[1], &size) : NULL;
    rojson_doc *kit = text == NULL ? NULL : json_parse(text, size);
    free(text);
    test_values();
    test_builder();
    test_depth();
    test_table();
    test_amplification();
    test_repeated_keys();
    test_stream();
    if (kit != NULL) {
        test_conformance(rojson_root(kit));
        test_hostile(rojson_root(kit), argc > 2 ? atoi(argv[2]) : 2000);
        test_allocation_failures(rojson_root(kit));
    } else {
        printf("conformance cases not found: only the other tests were run\n");
    }
    rojson_free(kit);
    if (failures > 0) {
        return 1;
    }
    printf("OK: C API\n");
    return 0;
}
