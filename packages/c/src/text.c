#include "internal.h"

enum { MAX_PAIRWISE = 16 };

static uint64_t load64(const uint8_t *p)
{
    uint64_t x;
    memcpy(&x, p, sizeof x);
    return x;
}

static bool is_continuation(uint8_t byte)
{
    return (byte & 0xc0) == 0x80;
}

bool utf8_is_valid(const uint8_t *text, size_t size)
{
    const uint64_t high_bits = UINT64_C(0x8080808080808080);
    size_t i = 0;
    while (i < size) {
        if (size - i >= 8 && (load64(text + i) & high_bits) == 0) {
            i += 8;
            continue;
        }
        uint8_t byte = text[i];
        size_t left = size - i;
        if (byte < 0x80) {
            i++;
        } else if (byte >= 0xc2 && byte <= 0xdf) {
            if (left < 2 || !is_continuation(text[i + 1])) {
                return false;
            }
            i += 2;
        } else if (byte >= 0xe0 && byte <= 0xef) {
            if (left < 3 || !is_continuation(text[i + 1]) || !is_continuation(text[i + 2]) ||
                (byte == 0xe0 && text[i + 1] < 0xa0) || (byte == 0xed && text[i + 1] > 0x9f)) {
                return false;
            }
            i += 3;
        } else if (byte >= 0xf0 && byte <= 0xf4) {
            if (left < 4 || !is_continuation(text[i + 1]) || !is_continuation(text[i + 2]) ||
                !is_continuation(text[i + 3]) || (byte == 0xf0 && text[i + 1] < 0x90) ||
                (byte == 0xf4 && text[i + 1] > 0x8f)) {
                return false;
            }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

bool bigint_is_valid(const char *digits, size_t size)
{
    if (size == 0 || size > MAX_DIGITS) {
        return false;
    }
    if (size == 1 && digits[0] == '0') {
        return true;
    }
    size_t i = digits[0] == '-' ? 1 : 0;
    if (i == size || digits[i] == '0') {
        return false;
    }
    for (; i < size; i++) {
        if (digits[i] < '0' || digits[i] > '9') {
            return false;
        }
    }
    return true;
}

bool parse_int64(const char *digits, size_t size, int64_t *out)
{
    bool negative = size > 0 && digits[0] == '-';
    size_t first = negative ? 1 : 0;
    if (size - first == 0 || size - first > 19) {
        return false;
    }
    uint64_t x = 0;
    for (size_t i = first; i < size; i++) {
        x = x * 10 + (uint64_t)(digits[i] - '0');
    }
    if (x > (uint64_t)INT64_MAX + (negative ? 1 : 0)) {
        return false;
    }
    if (!negative) {
        *out = (int64_t)x;
    } else {
        *out = x == 0 ? 0 : -(int64_t)(x - 1) - 1;
    }
    return true;
}

size_t format_uint64(uint64_t value, char *out)
{
    char reversed[20];
    size_t count = 0;
    do {
        reversed[count++] = (char)('0' + value % 10);
        value /= 10;
    } while (value != 0);
    for (size_t i = 0; i < count; i++) {
        out[i] = reversed[count - 1 - i];
    }
    return count;
}

size_t format_int64(int64_t value, char *out)
{
    if (value >= 0) {
        return format_uint64((uint64_t)value, out);
    }
    out[0] = '-';
    return 1 + format_uint64((uint64_t)0 - (uint64_t)value, out + 1);
}

uint64_t hash_bytes(const void *data, size_t size)
{
    const uint8_t *p = data;
    uint64_t hash = hash_mix(UINT64_C(0x243f6a8885a308d3), size);
    size_t left = size;
    while (left >= 8) {
        hash = hash_mix(hash, load64(p));
        p += 8;
        left -= 8;
    }
    if (left > 0) {
        uint64_t last = 0;
        memcpy(&last, p, left);
        hash = hash_mix(hash, last);
    }
    return hash_mix(hash, 0);
}

int compare_keys(const key_entry *a, const key_entry *b)
{
    if (a->hash != b->hash) {
        return a->hash < b->hash ? -1 : 1;
    }
    size_t a_size = value_size(a->key);
    size_t b_size = value_size(b->key);
    if (a_size != b_size) {
        return a_size < b_size ? -1 : 1;
    }
    return a->key == b->key ? 0 : memcmp(a->key->as.text, b->key->as.text, a_size);
}

const key_entry *sort_keys(key_entry *entries, key_entry *scratch, size_t count)
{
    for (size_t width = 1; width < count; width *= 2) {
        for (size_t start = 0; start < count;) {
            size_t middle = count - start > width ? start + width : count;
            size_t end = count - middle > width ? middle + width : count;
            size_t a = start;
            size_t b = middle;
            for (size_t i = start; i < end; i++) {
                bool take_a = a < middle && (b == end || compare_keys(&entries[a], &entries[b]) <= 0);
                scratch[i] = take_a ? entries[a++] : entries[b++];
            }
            start = end;
        }
        key_entry *swap = entries;
        entries = scratch;
        scratch = swap;
    }
    return entries;
}

static const rojson_value *key_at(const void *first, size_t stride, size_t index)
{
    const void *slot = (const uint8_t *)first + stride * index;
    return *(const rojson_value *const *)slot;
}

lookup find_duplicate_key(arena *scratch, const void *first, size_t stride, size_t count)
{
    if (count <= MAX_PAIRWISE) {
        for (size_t i = 1; i < count; i++) {
            const rojson_value *key = key_at(first, stride, i);
            for (size_t j = 0; j < i; j++) {
                if (same_text(key, key_at(first, stride, j))) {
                    return LOOKUP_FOUND;
                }
            }
        }
        return LOOKUP_ABSENT;
    }
    arena_mark mark = arena_get_mark(scratch);
    key_entry *entries = arena_allocate(scratch, count, 2 * sizeof *entries);
    if (entries == NULL) {
        return LOOKUP_NO_MEMORY;
    }
    for (size_t i = 0; i < count; i++) {
        const rojson_value *key = key_at(first, stride, i);
        entries[i].key = key;
        entries[i].hash = hash_bytes(key->as.text, value_size(key));
        entries[i].order = i;
    }
    const key_entry *sorted = sort_keys(entries, entries + count, count);
    lookup result = LOOKUP_ABSENT;
    for (size_t i = 1; i < count && result == LOOKUP_ABSENT; i++) {
        if (compare_keys(&sorted[i - 1], &sorted[i]) == 0) {
            result = LOOKUP_FOUND;
        }
    }
    arena_release(scratch, mark);
    return result;
}
