#include "internal.h"

#include <stdlib.h>

#if defined(__SANITIZE_ADDRESS__)
#define ROJSON_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define ROJSON_ASAN 1
#endif
#endif

#ifdef ROJSON_ASAN
#include <sanitizer/asan_interface.h>
#define POISON(pointer, size) ASAN_POISON_MEMORY_REGION(pointer, size)
#define UNPOISON(pointer, size) ASAN_UNPOISON_MEMORY_REGION(pointer, size)
enum { GUARD = 16 };
#else
#define POISON(pointer, size) ((void)(pointer), (void)(size))
#define UNPOISON(pointer, size) ((void)(pointer), (void)(size))
enum { GUARD = 0 };
#endif

enum { ALIGNMENT = 8, FIRST_CHUNK = 1024, LAST_CHUNK = 1 << 20 };

struct chunk {
    chunk *previous;
    size_t capacity;
    size_t used;
    size_t padding;
};

static uint8_t *chunk_data(chunk *c)
{
    return (uint8_t *)(c + 1);
}

static void *default_allocate(void *context, size_t size)
{
    (void)context;
    return malloc(size);
}

static void default_release(void *context, void *pointer)
{
    (void)context;
    free(pointer);
}

rojson_allocator allocator_or_default(const rojson_allocator *allocator)
{
    if (allocator != NULL) {
        return *allocator;
    }
    rojson_allocator standard = {default_allocate, default_release, NULL};
    return standard;
}

void arena_init(arena *a, const rojson_allocator *allocator)
{
    a->allocator = *allocator;
    a->last = NULL;
    a->spare = NULL;
    a->next_capacity = FIRST_CHUNK;
}

static void chunk_free(arena *a, chunk *c)
{
    UNPOISON(chunk_data(c), c->capacity);
    a->allocator.release(a->allocator.context, c);
}

void arena_free(arena *a)
{
    while (a->last != NULL) {
        chunk *previous = a->last->previous;
        chunk_free(a, a->last);
        a->last = previous;
    }
    if (a->spare != NULL) {
        chunk_free(a, a->spare);
        a->spare = NULL;
    }
}

static chunk *chunk_new(arena *a, size_t needed)
{
    chunk *c = a->spare;
    if (c != NULL && c->capacity >= needed) {
        a->spare = NULL;
        return c;
    }
    size_t capacity = needed > a->next_capacity ? needed : a->next_capacity;
    if (capacity > SIZE_MAX - sizeof(chunk)) {
        return NULL;
    }
    c = a->allocator.allocate(a->allocator.context, sizeof(chunk) + capacity);
    if (c == NULL) {
        return NULL;
    }
    c->capacity = capacity;
    if (a->next_capacity < LAST_CHUNK) {
        a->next_capacity *= 2;
    }
    POISON(chunk_data(c), capacity);
    return c;
}

void *arena_allocate(arena *a, size_t count, size_t size)
{
    if (count > (SIZE_MAX / 2) / size) {
        return NULL;
    }
    size_t bytes = count * size;
    size_t used = bytes == 0 ? 1 : bytes;
    size_t needed = ((used + ALIGNMENT - 1) & ~(size_t)(ALIGNMENT - 1)) + GUARD;
    chunk *c = a->last;
    if (c == NULL || c->capacity - c->used < needed) {
        c = chunk_new(a, needed);
        if (c == NULL) {
            return NULL;
        }
        c->previous = a->last;
        c->used = 0;
        a->last = c;
    }
    uint8_t *pointer = chunk_data(c) + c->used;
    c->used += needed;
    UNPOISON(pointer, bytes);
    return pointer;
}

arena_mark arena_get_mark(const arena *a)
{
    arena_mark mark = {a->last, a->last == NULL ? 0 : a->last->used};
    return mark;
}

void arena_release(arena *a, arena_mark mark)
{
    while (a->last != mark.last) {
        chunk *c = a->last;
        a->last = c->previous;
        if (c->capacity <= LAST_CHUNK && (a->spare == NULL || a->spare->capacity < c->capacity)) {
            chunk *old = a->spare;
            POISON(chunk_data(c), c->capacity);
            a->spare = c;
            c = old;
        }
        if (c != NULL) {
            chunk_free(a, c);
        }
    }
    if (a->last != NULL) {
        POISON(chunk_data(a->last) + mark.used, a->last->capacity - mark.used);
        a->last->used = mark.used;
    }
}

rojson_doc *doc_new(const rojson_allocator *allocator)
{
    rojson_doc *doc = allocator->allocate(allocator->context, sizeof *doc);
    if (doc != NULL) {
        arena_init(&doc->memory, allocator);
        doc->root = NULL;
    }
    return doc;
}

void rojson_free(rojson_doc *doc)
{
    if (doc != NULL) {
        rojson_allocator allocator = doc->memory.allocator;
        arena_free(&doc->memory);
        allocator.release(allocator.context, doc);
    }
}

void rojson_buffer_free(uint8_t *data, const rojson_allocator *allocator)
{
    if (data != NULL) {
        rojson_allocator chosen = allocator_or_default(allocator);
        chosen.release(chosen.context, data);
    }
}

void buffer_init(buffer *b, const rojson_allocator *allocator)
{
    b->allocator = *allocator;
    b->data = NULL;
    b->size = 0;
    b->capacity = 0;
}

void buffer_free(buffer *b)
{
    if (b->data != NULL) {
        b->allocator.release(b->allocator.context, b->data);
        b->data = NULL;
    }
    b->size = 0;
    b->capacity = 0;
}

static void *grow(const rojson_allocator *allocator, void *old, size_t used, size_t capacity)
{
    void *data = allocator->allocate(allocator->context, capacity);
    if (data != NULL && old != NULL) {
        memcpy(data, old, used);
        allocator->release(allocator->context, old);
    }
    return data;
}

bool buffer_reserve(buffer *b, size_t extra)
{
    if (extra <= b->capacity - b->size) {
        return true;
    }
    if (extra > SIZE_MAX / 4 || b->size > SIZE_MAX / 4) {
        return false;
    }
    size_t capacity = b->capacity < 128 ? 256 : b->capacity * 2;
    if (capacity < b->size + extra) {
        capacity = b->size + extra;
    }
    uint8_t *data = grow(&b->allocator, b->data, b->size, capacity);
    if (data == NULL) {
        return false;
    }
    b->data = data;
    b->capacity = capacity;
    return true;
}

void vector_init(vector *v, const rojson_allocator *allocator, size_t item_size)
{
    v->allocator = *allocator;
    v->items = NULL;
    v->count = 0;
    v->capacity = 0;
    v->item_size = item_size;
}

void vector_free(vector *v)
{
    if (v->items != NULL) {
        v->allocator.release(v->allocator.context, v->items);
        v->items = NULL;
    }
    v->count = 0;
    v->capacity = 0;
}

void *vector_push(vector *v)
{
    if (v->count == v->capacity) {
        if (v->capacity > SIZE_MAX / 4 / v->item_size) {
            return NULL;
        }
        size_t capacity = v->capacity == 0 ? 16 : v->capacity * 2;
        void *items = grow(&v->allocator, v->items, v->count * v->item_size, capacity * v->item_size);
        if (items == NULL) {
            return NULL;
        }
        v->items = items;
        v->capacity = capacity;
    }
    return vector_at(v, v->count++);
}

void *vector_at(const vector *v, size_t index)
{
    return (uint8_t *)v->items + index * v->item_size;
}

voidpf zlib_allocate(voidpf allocator, uInt items, uInt size)
{
    const rojson_allocator *a = allocator;
    if (size != 0 && items > SIZE_MAX / size) {
        return Z_NULL;
    }
    return a->allocate(a->context, (size_t)items * size);
}

void zlib_release(voidpf allocator, voidpf pointer)
{
    const rojson_allocator *a = allocator;
    a->release(a->context, pointer);
}

uint32_t checksum(const uint8_t *data, size_t size)
{
    enum { STEP = 1 << 30 };
    uLong crc = crc32(0, Z_NULL, 0);
    while (size > 0) {
        uInt step = size > STEP ? (uInt)STEP : (uInt)size;
        crc = crc32(crc, data, step);
        data += step;
        size -= step;
    }
    return (uint32_t)crc;
}
