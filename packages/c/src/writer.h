#ifndef ROJSON_WRITER_H
#define ROJSON_WRITER_H

#include "internal.h"

enum { MAX_JOINED = 65536 };

typedef struct block {
    size_t tag;
    size_t content;
    size_t end;
    size_t next;
    bool in_record;
} block;

typedef struct writer {
    buffer out;
    arena scratch;
    vector blocks;
    bool joined;
    int level;
    z_stream deflater;
    int deflater_window;
    rojson_error error;
} writer;

typedef struct header {
    const uint8_t *absent;
    size_t absent_size;
    const uint8_t *nulls;
    size_t nulls_size;
} header;

void *writer_allocate(writer *w, size_t count, size_t size);
bool writer_reserve(writer *w, size_t size);
bool put(writer *w, const void *data, size_t size);
bool put_byte(writer *w, unsigned byte);
bool put_varint(writer *w, uint64_t x);
bool put_uints(writer *w, const uint64_t *values, size_t n, uint64_t largest);
bool put_header(writer *w, unsigned type, header h);
size_t varint_size(uint64_t x);
size_t store_varint(uint8_t *out, uint64_t x);
size_t uints_size(size_t n, uint64_t largest);
uint64_t largest_of(const uint64_t *values, size_t n);
size_t bitmap_size(size_t n);
uint8_t *new_bitmap(writer *w, size_t n);
void set_bit(uint8_t *bits, size_t index);

bool is_uuid(text_ref text);
bool write_scalars(writer *w, const rojson_value *values, size_t n, header h);

bool compress_document(writer *w);
void end_deflater(writer *w);

#endif
