#include "writer.h"

#include <limits.h>

enum { MIN_COMPRESSED = 48, MIN_AVERAGE_BLOCK = 32768, MIN_SAMPLED = 65536, SHORT_SAMPLE = 8192, LONG_SAMPLE = 32768 };

void end_deflater(writer *w)
{
    if (w->deflater_window != 0) {
        deflateEnd(&w->deflater);
        w->deflater_window = 0;
    }
}

static bool prepare_deflater(writer *w, size_t size)
{
    int window = 9;
    while (window < MAX_WBITS && (size_t)1 << window < size + 262) {
        window++;
    }
    if (w->deflater_window == window) {
        return deflateReset(&w->deflater) == Z_OK;
    }
    end_deflater(w);
    memset(&w->deflater, 0, sizeof w->deflater);
    w->deflater.zalloc = zlib_allocate;
    w->deflater.zfree = zlib_release;
    w->deflater.opaque = &w->out.allocator;
    int memory = window < 13 ? window - 6 : 8;
    if (deflateInit2(&w->deflater, w->level, Z_DEFLATED, -window, memory, Z_DEFAULT_STRATEGY) != Z_OK) {
        return fail_memory(&w->error);
    }
    w->deflater_window = window;
    return true;
}

static bool deflate_into(writer *w, const uint8_t *data, size_t size, buffer *out, size_t most, bool *smaller)
{
    if (!prepare_deflater(w, w->out.size) || (!buffer_reserve(out, most) && !fail_memory(&w->error))) {
        return false;
    }
    z_stream *z = &w->deflater;
    size_t left = size;
    size_t room = most;
    int status = Z_OK;
    while (status == Z_OK && room > 0) {
        uInt input_step = left > UINT_MAX ? UINT_MAX : (uInt)left;
        uInt output_step = room > UINT_MAX ? UINT_MAX : (uInt)room;
        z->next_in = (z_const Bytef *)(uintptr_t)(data + (size - left));
        z->avail_in = input_step;
        z->next_out = out->data + out->size + (most - room);
        z->avail_out = output_step;
        status = deflate(z, input_step == left ? Z_FINISH : Z_NO_FLUSH);
        left -= input_step - z->avail_in;
        room -= output_step - z->avail_out;
    }
    *smaller = status == Z_STREAM_END;
    if (*smaller) {
        out->size += most - room;
    }
    return true;
}

static bool sample_resists(writer *w, const uint8_t *data, size_t size, buffer *scratch, bool *resists)
{
    bool smaller;
    scratch->size = 0;
    if (!deflate_into(w, data, size, scratch, size / 100 * 99, &smaller)) {
        return false;
    }
    *resists = !smaller;
    return true;
}

static bool is_incompressible(writer *w, const uint8_t *data, size_t size, bool *result)
{
    *result = size >= MIN_SAMPLED;
    if (!*result) {
        return true;
    }
    buffer scratch;
    buffer_init(&scratch, &w->out.allocator);
    bool done = true;
    for (size_t i = 0; i < 5 && done && *result; i++) {
        done = sample_resists(w, data + (size - SHORT_SAMPLE) / 4 * i, SHORT_SAMPLE, &scratch, result);
    }
    if (done && *result) {
        done = sample_resists(w, data + (size - LONG_SAMPLE) / 2, LONG_SAMPLE, &scratch, result);
    }
    buffer_free(&scratch);
    return done;
}

static bool compress_block(writer *w, const uint8_t *data, size_t size, buffer *out, bool *smaller)
{
    bool incompressible;
    *smaller = false;
    if (!is_incompressible(w, data, size, &incompressible)) {
        return false;
    }
    size_t prefix = varint_size(size);
    if (incompressible || size <= prefix + 1) {
        return true;
    }
    if (!buffer_reserve(out, prefix)) {
        return fail_memory(&w->error);
    }
    size_t start = out->size;
    out->size += store_varint(out->data + out->size, size);
    if (!deflate_into(w, data, size, out, size - prefix - 1, smaller)) {
        return false;
    }
    if (!*smaller) {
        out->size = start;
    }
    return true;
}

static bool append(writer *w, buffer *out, const uint8_t *data, size_t size)
{
    if (!buffer_reserve(out, size)) {
        return fail_memory(&w->error);
    }
    if (size > 0) {
        memcpy(out->data + out->size, data, size);
        out->size += size;
    }
    return true;
}

static bool insert_varint(writer *w, buffer *out, size_t start)
{
    uint8_t encoded[10];
    size_t size = out->size - start;
    size_t shift = store_varint(encoded, size);
    if (!buffer_reserve(out, shift)) {
        return fail_memory(&w->error);
    }
    memmove(out->data + start + shift, out->data + start, size);
    memcpy(out->data + start, encoded, shift);
    out->size += shift;
    return true;
}

static const block *block_at(const writer *w, size_t index)
{
    return vector_at(&w->blocks, index);
}

static bool rebuild_leaf(writer *w, buffer *out, const block *leaf)
{
    const uint8_t *data = w->out.data;
    size_t start = out->size;
    uint8_t tags[2] = {(uint8_t)(data[leaf->tag] | FLAG_COMPRESSED), 0};
    if (leaf->in_record) {
        tags[0] = RECORD_COMPRESSED;
        tags[1] = (uint8_t)(data[leaf->tag] & ~RECORD_SIZED);
    }
    if (!append(w, out, tags, leaf->in_record ? 2 : 1)) {
        return false;
    }
    size_t content = out->size;
    bool smaller;
    if (!compress_block(w, data + leaf->content, leaf->end - leaf->content, out, &smaller)) {
        return false;
    }
    if (smaller) {
        return insert_varint(w, out, content);
    }
    out->size = start;
    return append(w, out, data + leaf->tag, leaf->end - leaf->tag);
}

static bool rebuild(writer *w, buffer *out, size_t position, size_t end, size_t first, size_t last)
{
    for (size_t i = first; i < last;) {
        block b = *block_at(w, i);
        if (!append(w, out, w->out.data + position, b.tag - position)) {
            return false;
        }
        if (b.next == i + 1) {
            if (!rebuild_leaf(w, out, &b)) {
                return false;
            }
        } else {
            if (!append(w, out, w->out.data + b.tag, 1)) {
                return false;
            }
            size_t content = out->size;
            if (!rebuild(w, out, b.content, b.end, i + 1, b.next) || !insert_varint(w, out, content)) {
                return false;
            }
        }
        position = b.end;
        i = b.next;
    }
    return append(w, out, w->out.data + position, end - position);
}

static bool suits_blocks(const writer *w)
{
    size_t body = w->out.size - HEADER_SIZE;
    size_t leaves = 0;
    size_t total = 0;
    for (size_t i = 0; i < w->blocks.count; i++) {
        const block *b = block_at(w, i);
        if (b->next == i + 1) {
            leaves++;
            total += b->end - b->content;
        }
    }
    return body >= MAX_JOINED && leaves >= 2 && total >= body / 8 * 7 && total / MIN_AVERAGE_BLOCK >= leaves;
}

bool compress_document(writer *w)
{
    size_t body = w->out.size - HEADER_SIZE;
    if (w->level == 0 || body < MIN_COMPRESSED) {
        return true;
    }
    buffer packed;
    buffer_init(&packed, &w->out.allocator);
    bool smaller = true;
    bool done = append(w, &packed, w->out.data, HEADER_SIZE);
    if (done && suits_blocks(w)) {
        done = rebuild(w, &packed, HEADER_SIZE, w->out.size, 0, w->blocks.count);
    } else if (done) {
        packed.data[HEADER_SIZE - 1] |= FLAG_COMPRESSED;
        done = compress_block(w, w->out.data + HEADER_SIZE, body, &packed, &smaller);
    }
    if (!done || !smaller) {
        buffer_free(&packed);
        return done;
    }
    buffer_free(&w->out);
    w->out = packed;
    return true;
}
