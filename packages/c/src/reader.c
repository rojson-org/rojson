#include "internal.h"

#include <limits.h>

enum { MAX_DEFLATE_RATIO = 1032 };

typedef struct column {
    const rojson_value *key;
    const rojson_value *values;
    const uint8_t *absent;
    size_t next;
    bool kept;
    rojson_value single;
} column;

typedef struct field_set {
    const key_entry *names;
    size_t count;
} field_set;

typedef struct context {
    arena *memory;
    arena scratch;
    vector columns;
    uint64_t values_left;
    uint64_t bytes_left;
    z_stream inflater;
    bool has_inflater;
    rojson_error error;
} context;

typedef struct cursor {
    context *shared;
    const uint8_t *data;
    size_t position;
    size_t end;
    bool inflated;
} cursor;

static bool read_column(cursor *c, unsigned type, size_t n, unsigned depth, const field_set *fields,
                        rojson_value *out);
static bool read_payload(cursor *c, unsigned type, size_t n, unsigned depth, const field_set *fields,
                         rojson_value *out);

static bool invalid(const cursor *c, const char *message)
{
    return fail(&c->shared->error, ROJSON_ERROR_INVALID, message);
}

static bool truncated(const cursor *c)
{
    return invalid(c, "truncated content");
}

static void *allocate(const cursor *c, arena *from, size_t count, size_t size)
{
    void *pointer = arena_allocate(from, count, size);
    if (pointer == NULL) {
        fail_memory(&c->shared->error);
    }
    return pointer;
}

static bool too_many_values(const cursor *c)
{
    return fail(&c->shared->error, ROJSON_ERROR_LIMIT, "too many values");
}

static bool spend(const cursor *c, uint64_t count)
{
    if (count > c->shared->values_left) {
        return too_many_values(c);
    }
    c->shared->values_left -= count;
    return true;
}

static bool take(cursor *c, uint64_t size, const uint8_t **out)
{
    if (size > c->end - c->position) {
        return truncated(c);
    }
    *out = c->data + c->position;
    c->position += (size_t)size;
    return true;
}

static bool read_byte(cursor *c, unsigned *out)
{
    if (c->position == c->end) {
        return truncated(c);
    }
    *out = c->data[c->position++];
    return true;
}

static bool read_varint(cursor *c, uint64_t *out)
{
    uint64_t x = 0;
    for (unsigned shift = 0; shift < 70; shift += 7) {
        unsigned byte;
        if (!read_byte(c, &byte)) {
            return false;
        }
        if (shift == 63 && byte > 1) {
            break;
        }
        x |= (uint64_t)(byte & 127) << shift;
        if (byte < 128) {
            *out = x;
            return true;
        }
    }
    return invalid(c, "varint above 64 bits");
}

static int64_t to_signed(uint64_t x)
{
    return x <= INT64_MAX ? (int64_t)x : -(int64_t)(UINT64_MAX - x) - 1;
}

static bool read_zigzag(cursor *c, int64_t *out)
{
    uint64_t x;
    if (!read_varint(c, &x)) {
        return false;
    }
    *out = to_signed((x >> 1) ^ ((uint64_t)0 - (x & 1)));
    return true;
}

static void unpack_bits(const uint8_t *data, unsigned width, size_t n, uint64_t *out)
{
    unsigned per_byte = 8 / width;
    unsigned mask = (1u << width) - 1;
    for (size_t i = 0; i < n; i++) {
        out[i] = (unsigned)data[i / per_byte] >> (i % per_byte * width) & mask;
    }
}

static void join_planes(const uint8_t *data, unsigned bytes, size_t n, uint64_t *out)
{
    const uint8_t *p1 = data + n;
    if (bytes == 1) {
        for (size_t i = 0; i < n; i++) {
            out[i] = data[i];
        }
        return;
    }
    if (bytes == 2) {
        for (size_t i = 0; i < n; i++) {
            out[i] = (uint64_t)data[i] | (uint64_t)p1[i] << 8;
        }
        return;
    }
    const uint8_t *p2 = p1 + n;
    const uint8_t *p3 = p2 + n;
    for (size_t i = 0; i < n; i++) {
        out[i] = (uint64_t)data[i] | (uint64_t)p1[i] << 8 | (uint64_t)p2[i] << 16 | (uint64_t)p3[i] << 24;
    }
    if (bytes == 8) {
        const uint8_t *p4 = p3 + n;
        const uint8_t *p5 = p4 + n;
        const uint8_t *p6 = p5 + n;
        const uint8_t *p7 = p6 + n;
        for (size_t i = 0; i < n; i++) {
            out[i] |= (uint64_t)p4[i] << 32 | (uint64_t)p5[i] << 40 | (uint64_t)p6[i] << 48 | (uint64_t)p7[i] << 56;
        }
    }
}

static bool read_uints(cursor *c, size_t n, uint64_t *out)
{
    if (n < 2) {
        return n == 0 || read_varint(c, out);
    }
    unsigned width;
    if (!read_byte(c, &width)) {
        return false;
    }
    if (width > 64 || (width & (width - 1)) != 0) {
        return invalid(c, "invalid width");
    }
    if (width == 0) {
        memset(out, 0, n * sizeof *out);
        return true;
    }
    const uint8_t *data;
    if (!take(c, ((uint64_t)n * width + 7) / 8, &data)) {
        return false;
    }
    if (width < 8) {
        unpack_bits(data, width, n, out);
    } else {
        join_planes(data, width / 8, n, out);
    }
    return true;
}

static bool bit_at(const uint8_t *bits, size_t index)
{
    return (bits[index / 8] >> (index % 8) & 1) != 0;
}

static bool read_bitmap(cursor *c, size_t n, const uint8_t **bits, size_t *count)
{
    static const uint8_t nibbles[16] = {0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4};
    if (!take(c, n / 8 + (n % 8 != 0), bits)) {
        return false;
    }
    size_t total = 0;
    for (size_t i = 0; i < n / 8; i++) {
        total += (size_t)nibbles[(*bits)[i] & 15] + nibbles[(*bits)[i] >> 4];
    }
    for (size_t i = n / 8 * 8; i < n; i++) {
        total += bit_at(*bits, i);
    }
    *count = total;
    return true;
}

static bool out_of_range(const cursor *c)
{
    return invalid(c, "integer out of range");
}

static bool add_offset(uint64_t position, int64_t offset, uint64_t x, uint64_t *out)
{
    uint64_t sum = position + x;
    bool carried = sum < position;
    if (offset >= 0) {
        uint64_t total = sum + (uint64_t)offset;
        *out = total;
        return !carried && total >= sum;
    }
    uint64_t distance = (uint64_t)0 - (uint64_t)offset;
    *out = sum - distance;
    return carried == (sum < distance);
}

static bool read_ints(cursor *c, size_t n, int64_t *out)
{
    const uint64_t zero = UINT64_C(1) << 63;
    if (n < 2) {
        return n == 0 || read_zigzag(c, out);
    }
    unsigned mode;
    int64_t first = 0;
    int64_t offset;
    if (!read_byte(c, &mode)) {
        return false;
    }
    if (mode > 1) {
        return invalid(c, "invalid integer mode");
    }
    if ((mode == 1 && !read_zigzag(c, &first)) || !read_zigzag(c, &offset)) {
        return false;
    }
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    size_t count = n - mode;
    uint64_t *raw = allocate(c, scratch, count, sizeof *raw);
    if (raw == NULL || !read_uints(c, count, raw)) {
        return false;
    }
    uint64_t position = zero;
    if (mode == 1) {
        position = (uint64_t)first + zero;
        *out++ = first;
    }
    for (size_t i = 0; i < count; i++) {
        uint64_t next;
        if (!add_offset(position, offset, raw[i], &next)) {
            return out_of_range(c);
        }
        out[i] = to_signed(next - zero);
        if (mode == 1) {
            position = next;
        }
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_int_values(cursor *c, size_t n, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    int64_t *ints = allocate(c, scratch, n, sizeof *ints);
    if (ints == NULL || !read_ints(c, n, ints)) {
        return false;
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        out[i].meta = make_meta(ROJSON_INT, 0);
        out[i].as.integer = ints[i];
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_double_values(cursor *c, size_t n, rojson_value *out)
{
    const uint8_t *data;
    if (!take(c, (uint64_t)n * 8, &data)) {
        return false;
    }
    if (out == NULL) {
        return true;
    }
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t *raw = allocate(c, scratch, n, sizeof *raw);
    if (raw == NULL) {
        return false;
    }
    join_planes(data, 8, n, raw);
    for (size_t i = 0; i < n; i++) {
        out[i].meta = make_meta(ROJSON_DOUBLE, 0);
        memcpy(&out[i].as.number, &raw[i], sizeof raw[i]);
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_decimal_values(cursor *c, size_t n, rojson_value *out)
{
    unsigned scale;
    if (!read_byte(c, &scale)) {
        return false;
    }
    if (scale > MAX_SCALE) {
        return invalid(c, "invalid scale");
    }
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    int64_t *ints = allocate(c, scratch, n, sizeof *ints);
    if (ints == NULL || !read_ints(c, n, ints)) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (ints[i] <= -DECIMAL_LIMIT || ints[i] >= DECIMAL_LIMIT) {
            return out_of_range(c);
        }
        if (out != NULL) {
            out[i].meta = make_meta(ROJSON_DOUBLE, 0);
            out[i].as.number = divide_by_power(ints[i], scale);
        }
    }
    arena_release(scratch, mark);
    return true;
}

static bool check_utf8(const cursor *c, const uint8_t *text, size_t size)
{
    return utf8_is_valid(text, size) || fail(&c->shared->error, ROJSON_ERROR_UTF8, "invalid UTF-8");
}

static bool read_zero_ended(cursor *c, size_t n, rojson_value *out)
{
    size_t start = c->position;
    for (size_t i = 0; i < n; i++) {
        const uint8_t *text = c->data + c->position;
        const uint8_t *zero = c->position == c->end ? NULL : memchr(text, 0, c->end - c->position);
        if (zero == NULL) {
            return truncated(c);
        }
        size_t size = (size_t)(zero - text);
        if (out != NULL) {
            out[i].meta = make_meta(ROJSON_STRING, size);
            out[i].as.text = (const char *)text;
        }
        c->position += size + 1;
    }
    return check_utf8(c, c->data + start, c->position - start);
}

static bool read_sizes(cursor *c, size_t n, uint64_t *sizes, size_t *total)
{
    if (!read_uints(c, n, sizes)) {
        return false;
    }
    size_t left = c->end - c->position;
    size_t sum = 0;
    for (size_t i = 0; i < n; i++) {
        if (sizes[i] > left - sum) {
            return truncated(c);
        }
        sum += (size_t)sizes[i];
    }
    *total = sum;
    return true;
}

static bool read_texts(cursor *c, size_t n, rojson_value *out)
{
    if (n > 1 && c->position < c->end && c->data[c->position] == ZERO_ENDED) {
        c->position++;
        return read_zero_ended(c, n, out);
    }
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t *sizes = allocate(c, scratch, n, sizeof *sizes);
    size_t total;
    const uint8_t *text;
    if (sizes == NULL || !read_sizes(c, n, sizes, &total) || !take(c, total, &text) || !check_utf8(c, text, total)) {
        return false;
    }
    if (total > SIZE_MAX / 2 - n) {
        return fail_memory(&c->shared->error);
    }
    char *copy = NULL;
    if (out != NULL) {
        copy = allocate(c, c->shared->memory, total + n, 1);
        if (copy == NULL) {
            return false;
        }
    }
    for (size_t i = 0; i < n; i++) {
        size_t size = (size_t)sizes[i];
        if (size > 0 && (text[0] & 0xc0) == 0x80) {
            return check_utf8(c, text, 1);
        }
        if (copy != NULL) {
            memcpy(copy, text, size);
            copy[size] = '\0';
            out[i].meta = make_meta(ROJSON_STRING, size);
            out[i].as.text = copy;
            copy += size + 1;
        }
        text += size;
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_bytes_values(cursor *c, size_t n, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t *sizes = allocate(c, scratch, n, sizeof *sizes);
    size_t total;
    const uint8_t *data;
    if (sizes == NULL || !read_sizes(c, n, sizes, &total) || !take(c, total, &data)) {
        return false;
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        out[i].meta = make_meta(ROJSON_BYTES, (size_t)sizes[i]);
        out[i].as.text = (const char *)data;
        data += (size_t)sizes[i];
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_bigint_values(cursor *c, size_t n, rojson_value *out)
{
    arena_mark mark = arena_get_mark(&c->shared->scratch);
    if (out == NULL) {
        out = allocate(c, &c->shared->scratch, n, sizeof *out);
        if (out == NULL) {
            return false;
        }
    }
    if (!read_texts(c, n, out)) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        size_t size = value_size(&out[i]);
        int64_t small;
        if (!bigint_is_valid(out[i].as.text, size)) {
            return invalid(c, "invalid big integer");
        }
        if (parse_int64(out[i].as.text, size, &small)) {
            out[i].meta = make_meta(ROJSON_INT, 0);
            out[i].as.integer = small;
        } else {
            out[i].meta = make_meta(ROJSON_BIGINT, size);
        }
    }
    arena_release(&c->shared->scratch, mark);
    return true;
}

static bool read_date_values(cursor *c, size_t n, rojson_value *out)
{
    date_format format;
    uint64_t suffix_size;
    const uint8_t *suffix;
    if (!read_byte(c, &format.code) || !read_varint(c, &suffix_size) || !take(c, suffix_size, &suffix)) {
        return false;
    }
    format.suffix = (const char *)suffix;
    format.suffix_size = (size_t)suffix_size;
    if (!date_format_is_valid(&format)) {
        return invalid(c, "invalid date format");
    }
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    int64_t *dates = allocate(c, scratch, n, sizeof *dates);
    if (dates == NULL || !read_ints(c, n, dates)) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (!date_in_range(dates[i], format.code)) {
            return invalid(c, "date out of range");
        }
    }
    if (out == NULL) {
        arena_release(scratch, mark);
        return true;
    }
    size_t slot = format.code == 0 ? 11 : DATE_TEXT_SIZE + 1;
    char *text = allocate(c, c->shared->memory, n, slot);
    if (text == NULL) {
        return false;
    }
    date_cache cache = {INT64_MIN, {0}};
    for (size_t i = 0; i < n; i++) {
        size_t size = date_to_text(dates[i], &format, &cache, text);
        text[size] = '\0';
        out[i].meta = make_meta(ROJSON_STRING, size);
        out[i].as.text = text;
        text += size + 1;
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_uuid_values(cursor *c, size_t n, rojson_value *out)
{
    static const char digits[] = "0123456789abcdef";
    const uint8_t *data;
    if (!take(c, (uint64_t)n * 16, &data)) {
        return false;
    }
    if (out == NULL) {
        return true;
    }
    char *text = allocate(c, c->shared->memory, n, UUID_TEXT_SIZE + 1);
    if (text == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        out[i].meta = make_meta(ROJSON_STRING, UUID_TEXT_SIZE);
        out[i].as.text = text;
        for (unsigned j = 0; j < 16; j++) {
            if (j == 4 || j == 6 || j == 8 || j == 10) {
                *text++ = '-';
            }
            *text++ = digits[*data >> 4];
            *text++ = digits[*data++ & 15];
        }
        *text++ = '\0';
    }
    return true;
}

static bool read_bool_values(cursor *c, size_t n, rojson_value *out)
{
    const uint8_t *bits;
    size_t count;
    if (!read_bitmap(c, n, &bits, &count)) {
        return false;
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        out[i].meta = make_meta(ROJSON_BOOL, 0);
        out[i].as.boolean = bit_at(bits, i);
    }
    return true;
}

static bool is_scalar(unsigned type)
{
    const unsigned scalars = 1u << TAG_INT | 1u << TAG_DOUBLE | 1u << TAG_DECIMAL | 1u << TAG_TEXT | 1u << TAG_BIGINT |
                             1u << TAG_DATE | 1u << TAG_UUID | 1u << TAG_BYTES;
    return type < 16 && (scalars >> type & 1) != 0;
}

typedef struct dictionary {
    size_t count;
    rojson_value *unique;
    uint64_t *indexes;
} dictionary;

static bool read_dictionary_parts(cursor *c, size_t n, unsigned depth, arena *memory, dictionary *out)
{
    uint64_t count;
    unsigned type;
    if (!read_varint(c, &count)) {
        return false;
    }
    if (count > n) {
        return invalid(c, "dictionary larger than the column");
    }
    if (!spend(c, count) || !read_byte(c, &type)) {
        return false;
    }
    if (!is_scalar(type)) {
        return invalid(c, "a dictionary only holds scalar values");
    }
    out->count = (size_t)count;
    out->unique = NULL;
    if (memory != NULL) {
        out->unique = allocate(c, memory, out->count, sizeof *out->unique);
        if (out->unique == NULL) {
            return false;
        }
    }
    out->indexes = allocate(c, &c->shared->scratch, n, sizeof *out->indexes);
    if (out->indexes == NULL || !read_payload(c, type, out->count, depth, NULL, out->unique) ||
        !read_uints(c, n, out->indexes)) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (out->indexes[i] >= count) {
            return invalid(c, "index outside the dictionary");
        }
    }
    return true;
}

static bool read_dictionary(cursor *c, size_t n, unsigned depth, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    dictionary parts;
    if (!read_dictionary_parts(c, n, depth, out == NULL ? NULL : scratch, &parts)) {
        return false;
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        out[i] = parts.unique[(size_t)parts.indexes[i]];
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_counts(cursor *c, size_t n, uint64_t *counts, size_t *total)
{
    if (!read_uints(c, n, counts)) {
        return false;
    }
    uint64_t left = c->shared->values_left;
    for (size_t i = 0; i < n; i++) {
        if (counts[i] > left) {
            return too_many_values(c);
        }
        left -= counts[i];
    }
    *total = (size_t)(c->shared->values_left - left);
    return true;
}

static bool read_list(cursor *c, size_t n, unsigned depth, const field_set *fields, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t *counts = allocate(c, scratch, n, sizeof *counts);
    size_t total;
    unsigned type;
    if (counts == NULL || !read_counts(c, n, counts, &total) || !read_byte(c, &type)) {
        return false;
    }
    rojson_value *items = NULL;
    if (out != NULL) {
        items = allocate(c, c->shared->memory, total, sizeof *items);
        if (items == NULL) {
            return false;
        }
    }
    if (!read_column(c, type, total, depth + 1, fields, items)) {
        return false;
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        size_t count = (size_t)counts[i];
        out[i].meta = make_meta(ROJSON_ARRAY, count);
        out[i].as.items = items;
        items += count;
    }
    arena_release(scratch, mark);
    return true;
}

static bool is_requested(const field_set *fields, const rojson_value *key)
{
    if (fields == NULL) {
        return true;
    }
    key_entry wanted = {hash_bytes(key->as.text, value_size(key)), key, 0};
    size_t low = 0;
    size_t high = fields->count;
    while (low < high) {
        size_t middle = low + (high - low) / 2;
        int order = compare_keys(&fields->names[middle], &wanted);
        if (order == 0) {
            return true;
        }
        if (order < 0) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return false;
}

static const rojson_value *store_key(cursor *c, const uint8_t *text, size_t size)
{
    if (!check_utf8(c, text, size)) {
        return NULL;
    }
    rojson_value *key = allocate(c, c->shared->memory, 1, sizeof *key);
    char *copy = key == NULL ? NULL : allocate(c, c->shared->memory, size + 1, 1);
    if (copy == NULL) {
        return NULL;
    }
    memcpy(copy, text, size);
    copy[size] = '\0';
    key->meta = make_meta(ROJSON_STRING, size);
    key->as.text = copy;
    return key;
}

static bool spend_name(const cursor *c, const rojson_value *name, uint64_t uses)
{
    uint64_t size = value_size(name);
    if (size <= LONG_NAME) {
        return true;
    }
    if (uses > c->shared->bytes_left / size) {
        return fail(&c->shared->error, ROJSON_ERROR_LIMIT, "keys above the limit of bytes");
    }
    c->shared->bytes_left -= size * uses;
    return true;
}

static bool check_duplicates(const cursor *c, const void *first, size_t stride, size_t count)
{
    switch (find_duplicate_key(&c->shared->scratch, first, stride, count)) {
    case LOOKUP_FOUND:
        return fail(&c->shared->error, ROJSON_ERROR_DUPLICATE_KEY, "duplicate key");
    case LOOKUP_NO_MEMORY:
        return fail_memory(&c->shared->error);
    default:
        return true;
    }
}

static bool check_unique_texts(cursor *c, const rojson_value *texts, size_t count)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    const rojson_value **keys = allocate(c, scratch, count, sizeof *keys);
    if (keys == NULL) {
        return false;
    }
    for (size_t i = 0; i < count; i++) {
        keys[i] = &texts[i];
    }
    bool unique = check_duplicates(c, keys, sizeof *keys, count);
    arena_release(scratch, mark);
    return unique;
}

static bool prepare_inflater(context *shared)
{
    if (shared->has_inflater) {
        return inflateReset(&shared->inflater) == Z_OK;
    }
    memset(&shared->inflater, 0, sizeof shared->inflater);
    shared->inflater.zalloc = zlib_allocate;
    shared->inflater.zfree = zlib_release;
    shared->inflater.opaque = &shared->memory->allocator;
    shared->has_inflater = inflateInit2(&shared->inflater, -MAX_WBITS) == Z_OK;
    return shared->has_inflater;
}

static bool inflate_rest(cursor *c)
{
    context *shared = c->shared;
    uint64_t size;
    if (!read_varint(c, &size)) {
        return false;
    }
    if (size > shared->bytes_left) {
        return fail(&shared->error, ROJSON_ERROR_LIMIT, "decompressed content above the limit of bytes");
    }
    shared->bytes_left -= size;
    size_t left = c->end - c->position;
    if (size / MAX_DEFLATE_RATIO > left) {
        return invalid(c, "invalid compressed block");
    }
    uint8_t *data = allocate(c, shared->memory, (size_t)size + 1, 1);
    if (data == NULL) {
        return false;
    }
    if (!prepare_inflater(shared)) {
        return fail_memory(&shared->error);
    }
    z_stream *z = &shared->inflater;
    const uint8_t *input = c->data + c->position;
    size_t produced = 0;
    size_t room = (size_t)size + 1;
    int status = Z_OK;
    while (status == Z_OK) {
        uInt input_step = left > UINT_MAX ? UINT_MAX : (uInt)left;
        uInt output_step = room - produced > UINT_MAX ? UINT_MAX : (uInt)(room - produced);
        z->next_in = (z_const Bytef *)(uintptr_t)input;
        z->avail_in = input_step;
        z->next_out = data + produced;
        z->avail_out = output_step;
        status = inflate(z, Z_NO_FLUSH);
        input += input_step - z->avail_in;
        left -= input_step - z->avail_in;
        produced += output_step - z->avail_out;
        if (status == Z_OK && (produced == room || (z->avail_in == input_step && z->avail_out == output_step))) {
            break;
        }
    }
    if (status == Z_MEM_ERROR) {
        return fail_memory(&shared->error);
    }
    if (status != Z_STREAM_END || left != 0 || produced != size) {
        return invalid(c, "invalid compressed block");
    }
    c->data = data;
    c->position = 0;
    c->end = (size_t)size;
    c->inflated = true;
    return true;
}

static bool check_end(const cursor *c)
{
    return c->position == c->end || invalid(c, "bytes left at the end");
}

static bool read_field(cursor *c, unsigned type, size_t n, unsigned depth, bool build, column *out)
{
    unsigned plain = type & ~(unsigned)(FLAG_ABSENT | FLAG_SIZED | FLAG_COMPRESSED);
    size_t present = n;
    if ((type & FLAG_ABSENT) != 0) {
        size_t absent;
        if (!spend(c, (uint64_t)(n / 8 + (n % 8 != 0))) || !read_bitmap(c, n, &out->absent, &absent)) {
            return false;
        }
        present -= absent;
    }
    out->next = present;
    if (!build) {
        return read_column(c, plain, present, depth + 1, NULL, NULL);
    }
    if (n == 1) {
        return read_column(c, plain, present, depth + 1, NULL, &out->single);
    }
    if (present > c->shared->values_left) {
        return too_many_values(c);
    }
    rojson_value *values = allocate(c, &c->shared->scratch, present, sizeof *values);
    out->values = values;
    return values != NULL && read_column(c, plain, present, depth + 1, NULL, values);
}

static bool read_sized_field(cursor *c, unsigned type, size_t n, unsigned depth, bool build, column *out)
{
    cursor block = *c;
    uint64_t size;
    const uint8_t *data;
    if (!read_varint(c, &size) || !take(c, size, &data)) {
        return false;
    }
    if (!out->kept) {
        return true;
    }
    block.data = data;
    block.position = 0;
    block.end = (size_t)size;
    if ((type & FLAG_COMPRESSED) != 0) {
        if (c->inflated) {
            return invalid(c, "compressed block inside another");
        }
        if (!inflate_rest(&block)) {
            return false;
        }
    }
    return read_field(&block, type, n, depth, build, out) && check_end(&block);
}

static bool push_column(cursor *c, const column *added)
{
    column *slot = vector_push(&c->shared->columns);
    if (slot == NULL) {
        return fail_memory(&c->shared->error);
    }
    *slot = *added;
    return true;
}

static bool read_table_field(cursor *c, size_t n, unsigned depth, const field_set *fields, bool build)
{
    uint64_t size;
    const uint8_t *name;
    unsigned type;
    column field;
    memset(&field, 0, sizeof field);
    if (!read_varint(c, &size) || !take(c, size, &name) || !read_byte(c, &type)) {
        return false;
    }
    field.key = store_key(c, name, (size_t)size);
    if (field.key == NULL || (n > 1 && !spend_name(c, field.key, n))) {
        return false;
    }
    field.kept = is_requested(fields, field.key);
    arena_mark mark = arena_get_mark(c->shared->memory);
    bool done;
    if ((type & FLAG_SIZED) != 0) {
        done = read_sized_field(c, type, n, depth, build, &field);
    } else if ((type & FLAG_COMPRESSED) != 0) {
        done = invalid(c, "compressed block without a size");
    } else {
        done = read_field(c, type, n, depth, build && field.kept, &field);
    }
    if (!done) {
        return false;
    }
    if (!build || !field.kept) {
        arena_release(c->shared->memory, mark);
    }
    return push_column(c, &field);
}

static size_t fill_row(column *columns, size_t count, size_t row, member *out)
{
    size_t size = 0;
    for (size_t i = 0; i < count; i++) {
        column *field = &columns[i];
        if (field->absent != NULL && bit_at(field->absent, row)) {
            continue;
        }
        out[size].key = field->key;
        out[size].value = field->values[field->next++];
        size++;
    }
    return size;
}

static bool read_table(cursor *c, size_t n, unsigned depth, const field_set *fields, rojson_value *out)
{
    context *shared = c->shared;
    arena_mark mark = arena_get_mark(&shared->scratch);
    size_t base = shared->columns.count;
    uint64_t declared;
    if (!read_varint(c, &declared) || !spend(c, declared)) {
        return false;
    }
    for (uint64_t i = 0; i < declared; i++) {
        if (!read_table_field(c, n, depth, fields, out != NULL)) {
            return false;
        }
    }
    size_t count = shared->columns.count - base;
    column *columns = count == 0 ? NULL : vector_at(&shared->columns, base);
    if (!check_duplicates(c, columns, sizeof *columns, count)) {
        return false;
    }
    if (out == NULL) {
        shared->columns.count = base;
        arena_release(&shared->scratch, mark);
        return true;
    }
    size_t kept = 0;
    size_t total = 0;
    for (size_t i = 0; i < count; i++) {
        if (columns[i].kept) {
            total += columns[i].next;
            columns[kept] = columns[i];
            columns[kept++].next = 0;
        }
    }
    member *members = allocate(c, shared->memory, total, sizeof *members);
    if (members == NULL) {
        return false;
    }
    for (size_t row = 0; row < n; row++) {
        size_t size = fill_row(columns, kept, row, members);
        out[row].meta = make_meta(ROJSON_OBJECT, size);
        out[row].as.members = members;
        members += size;
    }
    shared->columns.count = base;
    arena_release(&shared->scratch, mark);
    return true;
}

static bool read_record_field(cursor *c, unsigned type, unsigned depth, bool build, column *field)
{
    if (type == RECORD_COMPRESSED) {
        if (!read_byte(c, &type)) {
            return false;
        }
        if (type >= RECORD_COMPRESSED) {
            return invalid(c, "unknown type");
        }
        type |= FLAG_SIZED | FLAG_COMPRESSED;
    } else if ((type & RECORD_SIZED) != 0) {
        type = (type & ~(unsigned)RECORD_SIZED) | FLAG_SIZED;
    }
    if ((type & FLAG_SIZED) != 0) {
        return read_sized_field(c, type, 1, depth, build, field);
    }
    build = build && field->kept;
    if (type == TAG_TEXT) {
        return spend(c, 1) && read_zero_ended(c, 1, build ? &field->single : NULL);
    }
    return read_field(c, type, 1, depth, build, field);
}

static bool read_record(cursor *c, unsigned depth, const field_set *fields, rojson_value *out)
{
    context *shared = c->shared;
    size_t base = shared->columns.count;
    size_t kept = 0;
    for (;;) {
        size_t start = c->position;
        while (c->position < c->end && c->data[c->position] >= 0x20) {
            c->position++;
        }
        size_t size = c->position - start;
        unsigned type;
        if (!read_byte(c, &type)) {
            return false;
        }
        if (type == RECORD_END) {
            if (size != 0) {
                return invalid(c, "a key has no value");
            }
            break;
        }
        column field;
        memset(&field, 0, sizeof field);
        field.key = store_key(c, c->data + start, size);
        if (field.key == NULL) {
            return false;
        }
        field.kept = is_requested(fields, field.key);
        arena_mark mark = arena_get_mark(shared->memory);
        if (!read_record_field(c, type, depth, out != NULL, &field) || !push_column(c, &field)) {
            return false;
        }
        if (out == NULL || !field.kept) {
            arena_release(shared->memory, mark);
        }
        kept += field.kept;
    }
    size_t count = shared->columns.count - base;
    const column *columns = count == 0 ? NULL : vector_at(&shared->columns, base);
    if (!check_duplicates(c, columns, sizeof *columns, count)) {
        return false;
    }
    if (out == NULL) {
        shared->columns.count = base;
        return true;
    }
    member *members = allocate(c, shared->memory, kept, sizeof *members);
    if (members == NULL) {
        return false;
    }
    out->meta = make_meta(ROJSON_OBJECT, kept);
    out->as.members = members;
    for (size_t i = 0; i < count; i++) {
        if (columns[i].kept) {
            members->key = columns[i].key;
            members->value = columns[i].single;
            members++;
        }
    }
    shared->columns.count = base;
    return true;
}

typedef struct map_keys {
    const rojson_value *keys;
    const uint64_t *indexes;
    const uint64_t *ranks;
    const bool *requested;
    size_t *last_seen;
    size_t count;
} map_keys;

static bool rank_keys(cursor *c, map_keys *k)
{
    arena *scratch = &c->shared->scratch;
    key_entry *entries = allocate(c, scratch, k->count, 2 * sizeof *entries);
    uint64_t *ranks = entries == NULL ? NULL : allocate(c, scratch, k->count, sizeof *ranks);
    k->last_seen = ranks == NULL ? NULL : allocate(c, scratch, k->count, sizeof *k->last_seen);
    if (k->last_seen == NULL) {
        return false;
    }
    for (size_t i = 0; i < k->count; i++) {
        entries[i].key = &k->keys[i];
        entries[i].hash = hash_bytes(k->keys[i].as.text, value_size(&k->keys[i]));
        entries[i].order = i;
        k->last_seen[i] = 0;
    }
    const key_entry *sorted = sort_keys(entries, entries + k->count, k->count);
    uint64_t rank = 0;
    for (size_t i = 0; i < k->count; i++) {
        rank += i > 0 && compare_keys(&sorted[i - 1], &sorted[i]) != 0;
        ranks[sorted[i].order] = rank;
    }
    k->ranks = ranks;
    return true;
}

static bool read_map_keys(cursor *c, size_t total, unsigned depth, const field_set *fields, map_keys *out)
{
    const unsigned textual = 1u << TAG_TEXT | 1u << TAG_DICTIONARY | 1u << TAG_DATE | 1u << TAG_UUID;
    arena *memory = c->shared->memory;
    unsigned type;
    memset(out, 0, sizeof *out);
    if (!read_byte(c, &type)) {
        return false;
    }
    if (type > 15 || (textual >> type & 1) == 0) {
        return invalid(c, "a key must be text");
    }
    if (type == TAG_DICTIONARY) {
        dictionary parts;
        if (!read_dictionary_parts(c, total, depth, memory, &parts)) {
            return false;
        }
        out->count = parts.count;
        out->keys = parts.unique;
        out->indexes = parts.indexes;
    } else {
        rojson_value *keys = allocate(c, memory, total, sizeof *keys);
        if (keys == NULL || !read_payload(c, type, total, depth, NULL, keys)) {
            return false;
        }
        out->count = total;
        out->keys = keys;
    }
    if (total == 0) {
        return true;
    }
    bool *requested = allocate(c, &c->shared->scratch, out->count, sizeof *requested);
    if (requested == NULL) {
        return false;
    }
    for (size_t i = 0; i < out->count; i++) {
        if (value_type(&out->keys[i]) != ROJSON_STRING) {
            return invalid(c, "a key must be text");
        }
        requested[i] = is_requested(fields, &out->keys[i]);
    }
    for (size_t i = 0; i < total; i++) {
        if (!spend_name(c, &out->keys[out->indexes == NULL ? i : (size_t)out->indexes[i]], 1)) {
            return false;
        }
    }
    out->requested = requested;
    return out->indexes == NULL || rank_keys(c, out);
}

static bool check_map_keys(cursor *c, map_keys *k, size_t row, size_t first, size_t count)
{
    if (k->indexes == NULL) {
        return check_unique_texts(c, k->keys + first, count);
    }
    for (size_t i = first; i < first + count; i++) {
        size_t rank = (size_t)k->ranks[(size_t)k->indexes[i]];
        if (k->last_seen[rank] == row + 1) {
            return fail(&c->shared->error, ROJSON_ERROR_DUPLICATE_KEY, "duplicate key");
        }
        k->last_seen[rank] = row + 1;
    }
    return true;
}

static bool read_map(cursor *c, size_t n, unsigned depth, const field_set *fields, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t *counts = allocate(c, scratch, n, sizeof *counts);
    size_t total;
    unsigned type;
    map_keys keys;
    if (counts == NULL || !read_counts(c, n, counts, &total) || !spend(c, total) ||
        !read_map_keys(c, total, depth, fields, &keys)) {
        return false;
    }
    size_t first = 0;
    for (size_t i = 0; i < n; i++) {
        if (!check_map_keys(c, &keys, i, first, (size_t)counts[i])) {
            return false;
        }
        first += (size_t)counts[i];
    }
    if (total > c->shared->values_left) {
        return too_many_values(c);
    }
    rojson_value *values = NULL;
    member *members = NULL;
    if (out != NULL) {
        values = allocate(c, scratch, total, sizeof *values);
        members = values == NULL ? NULL : allocate(c, c->shared->memory, total, sizeof *members);
        if (members == NULL) {
            return false;
        }
    }
    if (!read_byte(c, &type) || !read_column(c, type, total, depth + 1, NULL, values)) {
        return false;
    }
    first = 0;
    for (size_t i = 0; i < n && out != NULL; i++) {
        size_t kept = 0;
        for (size_t end = first + (size_t)counts[i]; first < end; first++) {
            size_t index = keys.indexes == NULL ? first : (size_t)keys.indexes[first];
            if (keys.requested[index]) {
                members[kept].key = &keys.keys[index];
                members[kept++].value = values[first];
            }
        }
        out[i].meta = make_meta(ROJSON_OBJECT, kept);
        out[i].as.members = members;
        members += kept;
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_mixed(cursor *c, size_t n, unsigned depth, const field_set *fields, rojson_value *out)
{
    arena *scratch = &c->shared->scratch;
    arena_mark mark = arena_get_mark(scratch);
    uint64_t declared;
    if (!read_varint(c, &declared)) {
        return false;
    }
    if (declared > n) {
        return invalid(c, "too many types in a mixed column");
    }
    size_t count = (size_t)declared;
    uint64_t *tags = allocate(c, scratch, n, sizeof *tags);
    size_t *starts = tags == NULL ? NULL : allocate(c, scratch, count + 1, sizeof *starts);
    if (starts == NULL || !read_uints(c, n, tags)) {
        return false;
    }
    rojson_value *values = NULL;
    if (out != NULL) {
        values = allocate(c, scratch, n, sizeof *values);
        if (values == NULL) {
            return false;
        }
    }
    memset(starts, 0, (count + 1) * sizeof *starts);
    for (size_t i = 0; i < n; i++) {
        if (tags[i] >= declared) {
            return invalid(c, "index outside the mixed column");
        }
        starts[(size_t)tags[i] + 1]++;
    }
    for (size_t i = 0; i < count; i++) {
        size_t size = starts[i + 1];
        unsigned type;
        starts[i + 1] += starts[i];
        if (!read_byte(c, &type) || !read_column(c, type, size, depth + 1, fields, values == NULL ? NULL : values + starts[i])) {
            return false;
        }
    }
    for (size_t i = 0; i < n && out != NULL; i++) {
        out[i] = values[starts[(size_t)tags[i]]++];
    }
    arena_release(scratch, mark);
    return true;
}

static bool read_payload(cursor *c, unsigned type, size_t n, unsigned depth, const field_set *fields,
                         rojson_value *out)
{
    switch (type) {
    case TAG_NULL:
        for (size_t i = 0; i < n && out != NULL; i++) {
            out[i].meta = make_meta(ROJSON_NULL, 0);
            out[i].as.integer = 0;
        }
        return true;
    case TAG_INT:
        return read_int_values(c, n, out);
    case TAG_DOUBLE:
        return read_double_values(c, n, out);
    case TAG_DECIMAL:
        return read_decimal_values(c, n, out);
    case TAG_TEXT:
        return read_texts(c, n, out);
    case TAG_DICTIONARY:
        return read_dictionary(c, n, depth, out);
    case TAG_BOOL:
        return read_bool_values(c, n, out);
    case TAG_LIST:
        return read_list(c, n, depth, fields, out);
    case TAG_OBJECT:
        return n == 1 ? read_record(c, depth, fields, out) : read_table(c, n, depth, fields, out);
    case TAG_MIXED:
        return read_mixed(c, n, depth, fields, out);
    case TAG_BIGINT:
        return read_bigint_values(c, n, out);
    case TAG_DATE:
        return read_date_values(c, n, out);
    case TAG_UUID:
        return read_uuid_values(c, n, out);
    case TAG_MAP:
        return read_map(c, n, depth, fields, out);
    case TAG_BYTES:
        return read_bytes_values(c, n, out);
    case TAG_RECORDS:
        if (n < 2) {
            break;
        }
        for (size_t i = 0; i < n; i++) {
            if (!read_record(c, depth, fields, out == NULL ? NULL : &out[i])) {
                return false;
            }
        }
        return true;
    default:
        break;
    }
    return invalid(c, "unknown type");
}

static bool read_column(cursor *c, unsigned type, size_t n, unsigned depth, const field_set *fields,
                        rojson_value *out)
{
    if (depth > MAX_DEPTH) {
        return fail(&c->shared->error, ROJSON_ERROR_DEPTH, "more than 128 levels");
    }
    if (!spend(c, n)) {
        return false;
    }
    if ((type & FLAG_NULLS) == 0) {
        return read_payload(c, type, n, depth, fields, out);
    }
    const uint8_t *nulls;
    size_t null_count;
    if (!read_bitmap(c, n, &nulls, &null_count) ||
        !read_payload(c, type & ~(unsigned)FLAG_NULLS, n - null_count, depth, fields, out)) {
        return false;
    }
    size_t next = n - null_count;
    for (size_t i = n; i-- > 0 && out != NULL;) {
        if (bit_at(nulls, i)) {
            out[i].meta = make_meta(ROJSON_NULL, 0);
            out[i].as.integer = 0;
        } else {
            out[i] = out[--next];
        }
    }
    return true;
}

static bool prepare_fields(context *shared, const rojson_parse_options *options, field_set *out)
{
    size_t count = options->field_count;
    if (count > SIZE_MAX / sizeof(key_entry) / 4) {
        return fail_memory(&shared->error);
    }
    key_entry *entries = arena_allocate(&shared->scratch, count, 2 * sizeof *entries);
    rojson_value *keys = entries == NULL ? NULL : arena_allocate(&shared->scratch, count, sizeof *keys);
    if (keys == NULL) {
        return fail_memory(&shared->error);
    }
    for (size_t i = 0; i < count; i++) {
        const char *name = options->fields[i];
        if (name == NULL) {
            return fail(&shared->error, ROJSON_ERROR_USAGE, "a field name is NULL");
        }
        size_t size = strlen(name);
        keys[i].meta = make_meta(ROJSON_STRING, size);
        keys[i].as.text = name;
        entries[i].hash = hash_bytes(name, size);
        entries[i].key = &keys[i];
        entries[i].order = i;
    }
    out->names = sort_keys(entries, entries + count, count);
    out->count = count;
    return true;
}

static bool open_document(cursor *c, const uint8_t *data, size_t size)
{
    if (size < 3 || memcmp(data, "ROJ", 3) != 0) {
        return invalid(c, "not a ROJSON document");
    }
    if (size > 3 && data[3] == 'S') {
        return invalid(c, "this is a sequence: use a stream reader");
    }
    if (size < HEADER_SIZE || (data[3] & ~FLAG_COMPRESSED) != FORMAT_VERSION) {
        return invalid(c, "unsupported version");
    }
    if (size < HEADER_SIZE + 1 + CHECKSUM_SIZE) {
        return truncated(c);
    }
    size_t end = size - CHECKSUM_SIZE;
    uint32_t stored = (uint32_t)data[end] | (uint32_t)data[end + 1] << 8 | (uint32_t)data[end + 2] << 16 |
                      (uint32_t)data[end + 3] << 24;
    if (stored != checksum(data, end)) {
        return invalid(c, "wrong checksum: truncated or corrupted content");
    }
    c->data = data;
    c->position = HEADER_SIZE;
    c->end = end;
    if ((data[3] & FLAG_COMPRESSED) != 0) {
        return inflate_rest(c);
    }
    uint8_t *copy = allocate(c, c->shared->memory, end, 1);
    if (copy == NULL) {
        return false;
    }
    memcpy(copy, data, end);
    c->data = copy;
    return true;
}

static uint64_t default_limit(size_t size, uint64_t base, uint64_t factor, uint64_t highest)
{
    if (size >= (highest - base) / factor) {
        return highest;
    }
    return base + factor * size;
}

uint64_t rojson_default_max_values(size_t size)
{
    return default_limit(size, 262144, 8, 50000000);
}

uint64_t rojson_default_max_bytes(size_t size)
{
    return default_limit(size, UINT64_C(16) << 20, 64, UINT64_C(1) << 30);
}

static uint64_t limit_or_default(uint64_t limit, uint64_t standard, uint64_t highest)
{
    uint64_t chosen = limit == 0 ? standard : limit;
    return chosen > highest ? highest : chosen;
}

static bool parse_into(rojson_doc *doc, context *shared, const uint8_t *data, size_t size,
                       const rojson_parse_options *options)
{
    cursor c = {shared, data, 0, 0, false};
    field_set fields = {NULL, 0};
    bool filtered = options != NULL && options->fields != NULL;
    if (filtered && !prepare_fields(shared, options, &fields)) {
        return false;
    }
    unsigned type;
    rojson_value *root = allocate(&c, &doc->memory, 1, sizeof *root);
    if (root == NULL || !open_document(&c, data, size) || !read_byte(&c, &type) ||
        !read_column(&c, type, 1, 0, filtered ? &fields : NULL, root)) {
        return false;
    }
    doc->root = root;
    return check_end(&c);
}

rojson_doc *rojson_parse(const void *data, size_t size, const rojson_parse_options *options, rojson_error *error)
{
    rojson_allocator allocator = allocator_or_default(options == NULL ? NULL : options->allocator);
    context shared;
    shared.error = no_error();
    if (data == NULL) {
        fail(&shared.error, ROJSON_ERROR_USAGE, "the data is NULL");
        report(error, shared.error);
        return NULL;
    }
    rojson_doc *doc = doc_new(&allocator);
    if (doc == NULL) {
        fail_memory(&shared.error);
        report(error, shared.error);
        return NULL;
    }
    shared.memory = &doc->memory;
    arena_init(&shared.scratch, &allocator);
    vector_init(&shared.columns, &allocator, sizeof(column));
    shared.values_left =
        limit_or_default(options == NULL ? 0 : options->max_values, rojson_default_max_values(size),
                         SIZE_MAX / 128);
    shared.bytes_left =
        limit_or_default(options == NULL ? 0 : options->max_bytes, rojson_default_max_bytes(size), SIZE_MAX / 4);
    shared.has_inflater = false;
    bool parsed = parse_into(doc, &shared, data, size, options);
    if (shared.has_inflater) {
        inflateEnd(&shared.inflater);
    }
    vector_free(&shared.columns);
    arena_free(&shared.scratch);
    report(error, shared.error);
    if (!parsed) {
        rojson_free(doc);
        return NULL;
    }
    return doc;
}
