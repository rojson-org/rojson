#include "internal.h"

#include <stdio.h>

enum { BATCH = 1000, SIGNATURE_SIZE = 4, MAX_SIZE_BYTES = 10, FIRST_READ = 1 << 16, MAX_BLOCK = 1 << 30 };

static const uint8_t SIGNATURE[SIGNATURE_SIZE] = {'R', 'O', 'J', 'S'};

struct rojson_stream_writer {
    rojson_allocator allocator;
    rojson_write_fn write;
    void *context;
    int compression;
    rojson_builder *builder;
    size_t waiting;
    rojson_error error;
};

struct rojson_stream_reader {
    rojson_allocator allocator;
    rojson_read_fn read;
    void *context;
    uint64_t max_values;
    uint64_t max_bytes;
    char **fields;
    size_t field_count;
    buffer block;
    rojson_doc *doc;
    size_t next;
    rojson_error error;
    bool finished;
};

bool rojson_file_write(void *file, const void *data, size_t size)
{
    return size == 0 || fwrite(data, 1, size, file) == size;
}

size_t rojson_file_read(void *file, void *data, size_t size)
{
    size_t count = fread(data, 1, size, file);
    return count == 0 && ferror((FILE *)file) ? SIZE_MAX : count;
}

rojson_stream_writer *rojson_stream_writer_new(rojson_write_fn write, void *context, bool append,
                                               const rojson_write_options *options, rojson_error *error)
{
    rojson_allocator allocator = allocator_or_default(options == NULL ? NULL : options->allocator);
    rojson_error problem = no_error();
    if (write == NULL) {
        fail(&problem, ROJSON_ERROR_USAGE, "the callback is NULL");
        report(error, problem);
        return NULL;
    }
    rojson_stream_writer *w = allocator.allocate(allocator.context, sizeof *w);
    rojson_builder *builder = w == NULL ? NULL : rojson_builder_new(&allocator);
    if (builder == NULL) {
        fail_memory(&problem);
    } else if (!append && !write(context, SIGNATURE, sizeof SIGNATURE)) {
        fail(&problem, ROJSON_ERROR_IO, "could not write");
    }
    report(error, problem);
    if (problem.status != ROJSON_OK) {
        rojson_builder_free(builder);
        if (w != NULL) {
            allocator.release(allocator.context, w);
        }
        return NULL;
    }
    w->allocator = allocator;
    w->write = write;
    w->context = context;
    w->compression = options == NULL ? 0 : options->compression;
    w->builder = builder;
    w->waiting = 0;
    w->error = problem;
    return w;
}

static bool write_block(rojson_stream_writer *w)
{
    rojson_write_options options = {w->compression, &w->allocator};
    size_t size = 0;
    uint8_t *data = NULL;
    if (rojson_end(w->builder)) {
        data = rojson_builder_write(w->builder, &options, &size, &w->error);
    } else {
        w->error = rojson_builder_error(w->builder);
    }
    if (data == NULL) {
        return false;
    }
    uint8_t prefix[MAX_SIZE_BYTES];
    size_t prefix_size = 0;
    size_t left = size;
    while (left > 127) {
        prefix[prefix_size++] = (uint8_t)(left | 128);
        left >>= 7;
    }
    prefix[prefix_size++] = (uint8_t)left;
    bool written = w->write(w->context, prefix, prefix_size) && w->write(w->context, data, size);
    rojson_buffer_free(data, &w->allocator);
    w->waiting = 0;
    return written || fail(&w->error, ROJSON_ERROR_IO, "could not write");
}

static bool add_record(rojson_stream_writer *w, const rojson_value *record)
{
    if (w->error.status != ROJSON_OK) {
        return false;
    }
    if (w->waiting == 0 && !rojson_begin_array(w->builder)) {
        w->error = rojson_builder_error(w->builder);
        return false;
    }
    if (!rojson_add_value(w->builder, record)) {
        w->error = rojson_builder_error(w->builder);
        return false;
    }
    w->waiting++;
    return w->waiting < BATCH || write_block(w);
}

static rojson_error missing_stream(void)
{
    rojson_error error = {ROJSON_ERROR_USAGE, "the stream is NULL"};
    return error;
}

bool rojson_stream_writer_add(rojson_stream_writer *w, const rojson_value *record, rojson_error *error)
{
    bool added = w != NULL && add_record(w, record);
    report(error, w == NULL ? missing_stream() : w->error);
    return added;
}

bool rojson_stream_writer_flush(rojson_stream_writer *w, rojson_error *error)
{
    bool flushed = w != NULL && w->error.status == ROJSON_OK && (w->waiting == 0 || write_block(w));
    report(error, w == NULL ? missing_stream() : w->error);
    return flushed;
}

void rojson_stream_writer_free(rojson_stream_writer *w)
{
    if (w != NULL) {
        rojson_allocator allocator = w->allocator;
        rojson_builder_free(w->builder);
        allocator.release(allocator.context, w);
    }
}

static bool copy_fields(rojson_stream_reader *r, const rojson_parse_options *options)
{
    if (options == NULL || options->fields == NULL) {
        return true;
    }
    size_t count = options->field_count;
    if (count >= SIZE_MAX / sizeof(char *)) {
        return fail_memory(&r->error);
    }
    r->fields = r->allocator.allocate(r->allocator.context, (count + 1) * sizeof(char *));
    if (r->fields == NULL) {
        return fail_memory(&r->error);
    }
    for (size_t i = 0; i < count; i++) {
        const char *name = options->fields[i];
        if (name == NULL) {
            return fail(&r->error, ROJSON_ERROR_USAGE, "a field name is NULL");
        }
        size_t size = strlen(name) + 1;
        char *copy = r->allocator.allocate(r->allocator.context, size);
        if (copy == NULL) {
            return fail_memory(&r->error);
        }
        memcpy(copy, name, size);
        r->fields[r->field_count++] = copy;
    }
    return true;
}

static bool read_up_to(rojson_stream_reader *r, uint8_t *out, size_t size, size_t *count)
{
    *count = 0;
    while (*count < size) {
        size_t got = r->read(r->context, out + *count, size - *count);
        if (got == 0) {
            return true;
        }
        if (got > size - *count) {
            return fail(&r->error, ROJSON_ERROR_IO, "could not read");
        }
        *count += got;
    }
    return true;
}

static bool check_signature(rojson_stream_reader *r)
{
    uint8_t start[SIGNATURE_SIZE];
    size_t count;
    if (!read_up_to(r, start, sizeof start, &count)) {
        return false;
    }
    return (count == sizeof start && memcmp(start, SIGNATURE, sizeof start) == 0) ||
           fail(&r->error, ROJSON_ERROR_INVALID, "not a ROJSON sequence");
}

rojson_stream_reader *rojson_stream_reader_new(rojson_read_fn read, void *context,
                                               const rojson_parse_options *options, rojson_error *error)
{
    rojson_allocator allocator = allocator_or_default(options == NULL ? NULL : options->allocator);
    rojson_error problem = no_error();
    if (read == NULL) {
        fail(&problem, ROJSON_ERROR_USAGE, "the callback is NULL");
        report(error, problem);
        return NULL;
    }
    rojson_stream_reader *r = allocator.allocate(allocator.context, sizeof *r);
    if (r == NULL) {
        fail_memory(&problem);
        report(error, problem);
        return NULL;
    }
    memset(r, 0, sizeof *r);
    r->allocator = allocator;
    r->read = read;
    r->context = context;
    r->max_values = options == NULL ? 0 : options->max_values;
    r->max_bytes = options == NULL ? 0 : options->max_bytes;
    r->error = problem;
    buffer_init(&r->block, &allocator);
    bool ready = copy_fields(r, options) && check_signature(r);
    report(error, r->error);
    if (!ready) {
        rojson_stream_reader_free(r);
        return NULL;
    }
    return r;
}

static bool truncated(rojson_stream_reader *r)
{
    return fail(&r->error, ROJSON_ERROR_INVALID, "truncated or invalid sequence");
}

static bool read_block_size(rojson_stream_reader *r, uint64_t *out)
{
    uint64_t x = 0;
    for (unsigned i = 0; i < MAX_SIZE_BYTES - 1; i++) {
        uint8_t byte;
        size_t count;
        if (!read_up_to(r, &byte, 1, &count)) {
            return false;
        }
        if (count == 0) {
            r->finished = i == 0;
            return i == 0 || truncated(r);
        }
        x |= (uint64_t)(byte & 127) << (7 * i);
        if (byte < 128) {
            *out = x;
            return true;
        }
    }
    return truncated(r);
}

static bool read_block(rojson_stream_reader *r)
{
    uint64_t size;
    if (!read_block_size(r, &size)) {
        return false;
    }
    if (r->finished) {
        return true;
    }
    if (size > (r->max_bytes == 0 ? (uint64_t)MAX_BLOCK : r->max_bytes) || size > SIZE_MAX / 4) {
        return fail(&r->error, ROJSON_ERROR_LIMIT, "block above the limit of bytes");
    }
    r->block.size = 0;
    while (r->block.size < size) {
        size_t left = (size_t)size - r->block.size;
        size_t step = r->block.size < FIRST_READ ? (size_t)FIRST_READ : r->block.size;
        size_t count;
        step = step > left ? left : step;
        if (!buffer_reserve(&r->block, step)) {
            return fail_memory(&r->error);
        }
        if (!read_up_to(r, r->block.data + r->block.size, step, &count)) {
            return false;
        }
        if (count < step) {
            return truncated(r);
        }
        r->block.size += step;
    }
    rojson_parse_options options = {(const char *const *)r->fields, r->field_count, r->max_values, r->max_bytes,
                                    &r->allocator};
    r->doc = rojson_parse(r->block.data == NULL ? (const uint8_t *)"" : r->block.data, r->block.size, &options,
                          &r->error);
    r->next = 0;
    if (r->doc != NULL && rojson_type_of(rojson_root(r->doc)) != ROJSON_ARRAY) {
        return fail(&r->error, ROJSON_ERROR_INVALID, "a block of a sequence must be a list");
    }
    return r->doc != NULL;
}

const rojson_value *rojson_stream_reader_next(rojson_stream_reader *r, rojson_error *error)
{
    const rojson_value *record = NULL;
    if (r == NULL) {
        report(error, missing_stream());
        return NULL;
    }
    while (record == NULL && r->error.status == ROJSON_OK && !r->finished) {
        record = rojson_at(rojson_root(r->doc), r->next);
        if (record != NULL) {
            r->next++;
        } else {
            rojson_free(r->doc);
            r->doc = NULL;
            if (!read_block(r)) {
                break;
            }
        }
    }
    report(error, r->error);
    return record;
}

void rojson_stream_reader_free(rojson_stream_reader *r)
{
    if (r == NULL) {
        return;
    }
    rojson_allocator allocator = r->allocator;
    for (size_t i = 0; i < r->field_count; i++) {
        allocator.release(allocator.context, r->fields[i]);
    }
    if (r->fields != NULL) {
        allocator.release(allocator.context, r->fields);
    }
    buffer_free(&r->block);
    rojson_free(r->doc);
    allocator.release(allocator.context, r);
}
