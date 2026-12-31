#include "writer.h"

void *writer_allocate(writer *w, size_t count, size_t size)
{
    void *pointer = arena_allocate(&w->scratch, count, size);
    if (pointer == NULL) {
        fail_memory(&w->error);
    }
    return pointer;
}

bool writer_reserve(writer *w, size_t size)
{
    return buffer_reserve(&w->out, size) || fail_memory(&w->error);
}

bool put(writer *w, const void *data, size_t size)
{
    if (!writer_reserve(w, size)) {
        return false;
    }
    if (size > 0) {
        memcpy(w->out.data + w->out.size, data, size);
        w->out.size += size;
    }
    return true;
}

bool put_byte(writer *w, unsigned byte)
{
    if (!writer_reserve(w, 1)) {
        return false;
    }
    w->out.data[w->out.size++] = (uint8_t)byte;
    return true;
}

size_t varint_size(uint64_t x)
{
    size_t size = 1;
    while (x > 127) {
        x >>= 7;
        size++;
    }
    return size;
}

size_t store_varint(uint8_t *out, uint64_t x)
{
    size_t size = 0;
    while (x > 127) {
        out[size++] = (uint8_t)(x | 128);
        x >>= 7;
    }
    out[size++] = (uint8_t)x;
    return size;
}

bool put_varint(writer *w, uint64_t x)
{
    if (!writer_reserve(w, 10)) {
        return false;
    }
    w->out.size += store_varint(w->out.data + w->out.size, x);
    return true;
}

static unsigned width_of(uint64_t largest)
{
    if (largest == 0) {
        return 0;
    }
    unsigned width = 1;
    while (width < 64 && largest >> width != 0) {
        width *= 2;
    }
    return width;
}

size_t uints_size(size_t n, uint64_t largest)
{
    if (n == 0) {
        return 0;
    }
    if (n == 1) {
        return varint_size(largest);
    }
    return 1 + (size_t)(((uint64_t)n * width_of(largest) + 7) / 8);
}

bool put_uints(writer *w, const uint64_t *values, size_t n, uint64_t largest)
{
    if (n < 2) {
        return n == 0 || put_varint(w, values[0]);
    }
    if (!writer_reserve(w, uints_size(n, largest))) {
        return false;
    }
    unsigned width = width_of(largest);
    uint8_t *out = w->out.data + w->out.size;
    *out++ = (uint8_t)width;
    if (width >= 8) {
        for (unsigned shift = 0; shift < width; shift += 8) {
            for (size_t i = 0; i < n; i++) {
                out[i] = (uint8_t)(values[i] >> shift);
            }
            out += n;
        }
    } else if (width > 0) {
        size_t per_byte = 8 / width;
        for (size_t i = 0; i < n; i += per_byte) {
            unsigned packed = 0;
            for (size_t j = 0; j < per_byte && i + j < n; j++) {
                packed |= (unsigned)values[i + j] << (j * width);
            }
            *out++ = (uint8_t)packed;
        }
    }
    w->out.size = (size_t)(out - w->out.data);
    return true;
}

uint64_t largest_of(const uint64_t *values, size_t n)
{
    uint64_t largest = 0;
    for (size_t i = 0; i < n; i++) {
        largest = values[i] > largest ? values[i] : largest;
    }
    return largest;
}

void set_bit(uint8_t *bits, size_t index)
{
    bits[index / 8] = (uint8_t)(bits[index / 8] | 1u << (index % 8));
}

size_t bitmap_size(size_t n)
{
    return n / 8 + (n % 8 != 0);
}

uint8_t *new_bitmap(writer *w, size_t n)
{
    uint8_t *bits = writer_allocate(w, bitmap_size(n), 1);
    if (bits != NULL) {
        memset(bits, 0, bitmap_size(n));
    }
    return bits;
}

bool put_header(writer *w, unsigned type, header h)
{
    unsigned flags = (h.absent != NULL ? (unsigned)FLAG_ABSENT : 0u) | (h.nulls != NULL ? (unsigned)FLAG_NULLS : 0u);
    return put_byte(w, type | flags) && (h.absent == NULL || put(w, h.absent, h.absent_size)) &&
           (h.nulls == NULL || put(w, h.nulls, h.nulls_size));
}
