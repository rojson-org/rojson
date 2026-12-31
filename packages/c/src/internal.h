#ifndef ROJSON_INTERNAL_H
#define ROJSON_INTERNAL_H

#include "rojson.h"

#include <string.h>
#include <zlib.h>

enum {
    TAG_NULL,
    TAG_INT,
    TAG_DOUBLE,
    TAG_DECIMAL,
    TAG_TEXT,
    TAG_DICTIONARY,
    TAG_BOOL,
    TAG_LIST,
    TAG_OBJECT,
    TAG_MIXED,
    TAG_BIGINT,
    TAG_DATE,
    TAG_UUID,
    TAG_MAP,
    TAG_BYTES,
    TAG_RECORDS
};

enum {
    FLAG_NULLS = 0x10,
    FLAG_ABSENT = 0x20,
    FLAG_SIZED = 0x40,
    FLAG_COMPRESSED = 0x80,
    RECORD_COMPRESSED = 0x0f,
    RECORD_SIZED = 0x10,
    RECORD_END = 0x1f,
    ZERO_ENDED = 3,
    FORMAT_VERSION = 5,
    MAX_DEPTH = 128,
    MAX_DIGITS = 4300,
    MAX_SCALE = 9,
    HEADER_SIZE = 4,
    CHECKSUM_SIZE = 4,
    LONG_TEXT = 64,
    LONG_NAME = 64,
    DATE_TEXT_SIZE = 32,
    UUID_TEXT_SIZE = 36
};

#define DECIMAL_LIMIT (INT64_C(1) << 53)

struct rojson_value {
    uint64_t meta;
    union {
        bool boolean;
        int64_t integer;
        double number;
        const char *text;
        const rojson_value *items;
        const struct member *members;
    } as;
};

typedef struct member {
    const rojson_value *key;
    rojson_value value;
} member;

static inline unsigned value_type(const rojson_value *value)
{
    return (unsigned)(value->meta & 0xff);
}

static inline size_t value_size(const rojson_value *value)
{
    return (size_t)(value->meta >> 8);
}

static inline uint64_t make_meta(rojson_type type, size_t size)
{
    return (uint64_t)size << 8 | (uint64_t)type;
}

static inline bool same_text(const rojson_value *a, const rojson_value *b)
{
    return a == b || (a->meta == b->meta && memcmp(a->as.text, b->as.text, value_size(a)) == 0);
}

static inline uint64_t hash_mix(uint64_t hash, uint64_t x)
{
    hash = (hash ^ x) * UINT64_C(0x9e3779b97f4a7c15);
    return hash ^ hash >> 32;
}

static inline uint64_t hash_word(uint64_t x)
{
    return hash_mix(hash_mix(0, x), 0);
}

static inline bool same_short_text(const rojson_value *a, const rojson_value *b)
{
    return a->meta == b->meta &&
           (a->as.text == b->as.text ||
            (value_size(a) < LONG_TEXT && memcmp(a->as.text, b->as.text, value_size(a)) == 0));
}

typedef struct chunk chunk;

typedef struct arena {
    rojson_allocator allocator;
    chunk *last;
    chunk *spare;
    size_t next_capacity;
} arena;

typedef struct arena_mark {
    chunk *last;
    size_t used;
} arena_mark;

rojson_allocator allocator_or_default(const rojson_allocator *allocator);

void arena_init(arena *a, const rojson_allocator *allocator);
void arena_free(arena *a);
void *arena_allocate(arena *a, size_t count, size_t size);
arena_mark arena_get_mark(const arena *a);
void arena_release(arena *a, arena_mark mark);

struct rojson_doc {
    arena memory;
    const rojson_value *root;
};

rojson_doc *doc_new(const rojson_allocator *allocator);

typedef struct buffer {
    rojson_allocator allocator;
    uint8_t *data;
    size_t size;
    size_t capacity;
} buffer;

void buffer_init(buffer *b, const rojson_allocator *allocator);
void buffer_free(buffer *b);
bool buffer_reserve(buffer *b, size_t extra);

typedef struct vector {
    rojson_allocator allocator;
    void *items;
    size_t count;
    size_t capacity;
    size_t item_size;
} vector;

void vector_init(vector *v, const rojson_allocator *allocator, size_t item_size);
void vector_free(vector *v);
void *vector_push(vector *v);
void *vector_at(const vector *v, size_t index);

voidpf zlib_allocate(voidpf allocator, uInt items, uInt size);
void zlib_release(voidpf allocator, voidpf pointer);
uint32_t checksum(const uint8_t *data, size_t size);

typedef struct identity {
    const void *pointer;
    size_t size;
    size_t index;
    const rojson_value *value;
} identity;

typedef struct identity_map {
    arena *memory;
    identity *slots;
    size_t capacity;
    size_t count;
} identity_map;

void identity_init(identity_map *map, arena *memory);
identity *identity_get(identity_map *map, const rojson_value *text, bool *added);

typedef struct key_entry {
    uint64_t hash;
    const rojson_value *key;
    size_t order;
} key_entry;

bool utf8_is_valid(const uint8_t *text, size_t size);
bool bigint_is_valid(const char *digits, size_t size);
bool parse_int64(const char *digits, size_t size, int64_t *out);
size_t format_uint64(uint64_t value, char *out);
size_t format_int64(int64_t value, char *out);
uint64_t hash_bytes(const void *data, size_t size);
int compare_keys(const key_entry *a, const key_entry *b);
const key_entry *sort_keys(key_entry *entries, key_entry *scratch, size_t count);

typedef enum lookup { LOOKUP_ABSENT, LOOKUP_FOUND, LOOKUP_NO_MEMORY } lookup;

lookup find_duplicate_key(arena *scratch, const void *first, size_t stride, size_t count);

double divide_by_power(int64_t value, unsigned scale);
bool scale_decimals(const double *values, size_t count, int64_t *out, unsigned *scale);

typedef struct text_ref {
    const char *data;
    size_t size;
} text_ref;

typedef struct date_format {
    unsigned code;
    const char *suffix;
    size_t suffix_size;
} date_format;

typedef struct date_cache {
    int64_t day;
    char text[10];
} date_cache;

bool date_format_is_valid(const date_format *format);
bool dates_parse(const text_ref *texts, size_t count, int64_t *out, date_format *format);
bool date_in_range(int64_t value, unsigned code);
size_t date_to_text(int64_t value, const date_format *format, date_cache *cache, char *out);

static inline bool fail(rojson_error *error, rojson_status status, const char *message)
{
    error->status = status;
    error->message = message;
    return false;
}

static inline bool fail_memory(rojson_error *error)
{
    return fail(error, ROJSON_ERROR_MEMORY, "out of memory");
}

static inline void report(rojson_error *out, rojson_error error)
{
    if (out != NULL) {
        *out = error;
    }
}

static inline rojson_error no_error(void)
{
    rojson_error error = {ROJSON_OK, "no error"};
    return error;
}

#endif
