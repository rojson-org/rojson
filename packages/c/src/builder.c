#include "internal.h"

enum { KEY_CACHE = 64 };

typedef struct frame {
    const rojson_value *key;
    size_t start;
    bool is_object;
} frame;

struct rojson_builder {
    rojson_allocator allocator;
    rojson_doc *doc;
    vector values;
    vector members;
    vector frames;
    arena scratch;
    rojson_value root;
    rojson_error error;
    bool has_root;
    bool borrow;
    const rojson_value *cached_keys[KEY_CACHE];
};

rojson_builder *rojson_builder_new(const rojson_allocator *allocator)
{
    rojson_allocator chosen = allocator_or_default(allocator);
    rojson_builder *b = chosen.allocate(chosen.context, sizeof *b);
    if (b == NULL) {
        return NULL;
    }
    memset(b, 0, sizeof *b);
    b->allocator = chosen;
    vector_init(&b->values, &chosen, sizeof(rojson_value));
    vector_init(&b->members, &chosen, sizeof(member));
    vector_init(&b->frames, &chosen, sizeof(frame));
    arena_init(&b->scratch, &chosen);
    b->error = no_error();
    return b;
}

void rojson_builder_reset(rojson_builder *b)
{
    if (b == NULL) {
        return;
    }
    rojson_free(b->doc);
    b->doc = NULL;
    b->values.count = 0;
    b->members.count = 0;
    b->frames.count = 0;
    b->has_root = false;
    b->error = no_error();
    memset(b->cached_keys, 0, sizeof b->cached_keys);
}

void rojson_builder_free(rojson_builder *b)
{
    if (b == NULL) {
        return;
    }
    rojson_allocator allocator = b->allocator;
    rojson_free(b->doc);
    vector_free(&b->values);
    vector_free(&b->members);
    vector_free(&b->frames);
    arena_free(&b->scratch);
    allocator.release(allocator.context, b);
}

void rojson_builder_borrow(rojson_builder *b, bool borrow)
{
    if (b != NULL) {
        b->borrow = borrow;
    }
}

rojson_error rojson_builder_error(const rojson_builder *b)
{
    if (b == NULL) {
        rojson_error error = {ROJSON_ERROR_USAGE, "the builder is NULL"};
        return error;
    }
    return b->error;
}

static bool ready(rojson_builder *b)
{
    if (b == NULL || b->error.status != ROJSON_OK) {
        return false;
    }
    if (b->doc == NULL) {
        b->doc = doc_new(&b->allocator);
        if (b->doc == NULL) {
            return fail_memory(&b->error);
        }
    }
    return true;
}

static frame *innermost(const rojson_builder *b)
{
    return b->frames.count == 0 ? NULL : vector_at(&b->frames, b->frames.count - 1);
}

static bool accepts_value(rojson_builder *b)
{
    if (!ready(b)) {
        return false;
    }
    const frame *f = innermost(b);
    if (f == NULL && b->has_root) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "the document already has a root");
    }
    if (f != NULL && f->is_object && f->key == NULL) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "a value in an object needs a key");
    }
    return true;
}

static bool push(rojson_builder *b, rojson_value value)
{
    frame *f = innermost(b);
    if (f == NULL) {
        b->root = value;
        b->has_root = true;
        return true;
    }
    if (f->is_object) {
        member *slot = vector_push(&b->members);
        if (slot == NULL) {
            return fail_memory(&b->error);
        }
        slot->key = f->key;
        slot->value = value;
        f->key = NULL;
        return true;
    }
    rojson_value *slot = vector_push(&b->values);
    if (slot == NULL) {
        return fail_memory(&b->error);
    }
    *slot = value;
    return true;
}

static bool begin(rojson_builder *b, bool is_object)
{
    if (!accepts_value(b)) {
        return false;
    }
    if (b->frames.count > MAX_DEPTH) {
        return fail(&b->error, ROJSON_ERROR_DEPTH, "more than 128 levels");
    }
    frame *f = vector_push(&b->frames);
    if (f == NULL) {
        return fail_memory(&b->error);
    }
    f->key = NULL;
    f->is_object = is_object;
    f->start = is_object ? b->members.count : b->values.count;
    return true;
}

bool rojson_begin_array(rojson_builder *b)
{
    return begin(b, false);
}

bool rojson_begin_object(rojson_builder *b)
{
    return begin(b, true);
}

static bool close_object(rojson_builder *b, size_t start, bool check, rojson_value *out)
{
    size_t count = b->members.count - start;
    member *members = arena_allocate(&b->doc->memory, count, sizeof *members);
    if (members == NULL) {
        return fail_memory(&b->error);
    }
    if (count > 0) {
        memcpy(members, vector_at(&b->members, start), count * sizeof *members);
    }
    lookup duplicate =
        check ? find_duplicate_key(&b->scratch, members, sizeof *members, count) : LOOKUP_ABSENT;
    if (duplicate == LOOKUP_NO_MEMORY) {
        return fail_memory(&b->error);
    }
    if (duplicate == LOOKUP_FOUND) {
        return fail(&b->error, ROJSON_ERROR_DUPLICATE_KEY, "duplicate key");
    }
    b->members.count = start;
    out->meta = make_meta(ROJSON_OBJECT, count);
    out->as.members = members;
    return true;
}

static bool close_array(rojson_builder *b, size_t start, rojson_value *out)
{
    size_t count = b->values.count - start;
    rojson_value *items = arena_allocate(&b->doc->memory, count, sizeof *items);
    if (items == NULL) {
        return fail_memory(&b->error);
    }
    if (count > 0) {
        memcpy(items, vector_at(&b->values, start), count * sizeof *items);
    }
    b->values.count = start;
    out->meta = make_meta(ROJSON_ARRAY, count);
    out->as.items = items;
    return true;
}

static bool close_innermost(rojson_builder *b, bool check)
{
    const frame *f = innermost(b);
    if (f == NULL) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "no array or object to close");
    }
    if (f->key != NULL) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "a key has no value");
    }
    rojson_value closed;
    if (!(f->is_object ? close_object(b, f->start, check, &closed) : close_array(b, f->start, &closed))) {
        return false;
    }
    b->frames.count--;
    return push(b, closed);
}

bool rojson_end(rojson_builder *b)
{
    return ready(b) && close_innermost(b, true);
}

static bool store_text(rojson_builder *b, const char *text, size_t size, rojson_type type, rojson_value *out)
{
    out->meta = make_meta(type, size);
    out->as.text = size == 0 ? "" : text;
    if (b->borrow) {
        return true;
    }
    char *copy = arena_allocate(&b->doc->memory, size + 1, 1);
    if (copy == NULL) {
        return fail_memory(&b->error);
    }
    if (size > 0) {
        memcpy(copy, text, size);
    }
    copy[size] = '\0';
    out->as.text = copy;
    return true;
}

static bool check_text(rojson_builder *b, const char *text, size_t size)
{
    if (text == NULL && size > 0) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "the text is NULL");
    }
    if (size > 0 && !utf8_is_valid((const uint8_t *)text, size)) {
        return fail(&b->error, ROJSON_ERROR_UTF8, "invalid UTF-8");
    }
    return true;
}

bool rojson_key(rojson_builder *b, const char *key)
{
    return rojson_key_n(b, key, key == NULL ? 1 : strlen(key));
}

bool rojson_key_n(rojson_builder *b, const char *key, size_t size)
{
    if (!ready(b)) {
        return false;
    }
    frame *f = innermost(b);
    if (f == NULL || !f->is_object || f->key != NULL) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "a key is only valid in an object, before its value");
    }
    if (key == NULL && size > 0) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "the text is NULL");
    }
    const rojson_value **cached = &b->cached_keys[hash_bytes(key, size) % KEY_CACHE];
    if (*cached != NULL && value_size(*cached) == size &&
        (size == 0 || memcmp((*cached)->as.text, key, size) == 0)) {
        f->key = *cached;
        return true;
    }
    if (!check_text(b, key, size)) {
        return false;
    }
    rojson_value *stored = arena_allocate(&b->doc->memory, 1, sizeof *stored);
    if (stored == NULL) {
        return fail_memory(&b->error);
    }
    if (!store_text(b, key, size, ROJSON_STRING, stored)) {
        return false;
    }
    *cached = stored;
    f->key = stored;
    return true;
}

bool rojson_add_null(rojson_builder *b)
{
    rojson_value value = {make_meta(ROJSON_NULL, 0), {.integer = 0}};
    return accepts_value(b) && push(b, value);
}

bool rojson_add_bool(rojson_builder *b, bool x)
{
    rojson_value value = {make_meta(ROJSON_BOOL, 0), {.boolean = x}};
    return accepts_value(b) && push(b, value);
}

bool rojson_add_int64(rojson_builder *b, int64_t x)
{
    rojson_value value = {make_meta(ROJSON_INT, 0), {.integer = x}};
    return accepts_value(b) && push(b, value);
}

bool rojson_add_uint64(rojson_builder *b, uint64_t x)
{
    if (x <= INT64_MAX) {
        return rojson_add_int64(b, (int64_t)x);
    }
    char digits[20];
    return rojson_add_bigint(b, digits, format_uint64(x, digits));
}

bool rojson_add_double(rojson_builder *b, double x)
{
    rojson_value value = {make_meta(ROJSON_DOUBLE, 0), {.number = x}};
    return accepts_value(b) && push(b, value);
}

bool rojson_add_bigint(rojson_builder *b, const char *digits, size_t size)
{
    if (!accepts_value(b)) {
        return false;
    }
    if (digits == NULL || !bigint_is_valid(digits, size)) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "invalid integer");
    }
    int64_t small;
    if (parse_int64(digits, size, &small)) {
        return rojson_add_int64(b, small);
    }
    bool borrow = b->borrow;
    rojson_value value;
    b->borrow = false;
    bool stored = store_text(b, digits, size, ROJSON_BIGINT, &value);
    b->borrow = borrow;
    return stored && push(b, value);
}

bool rojson_add_string(rojson_builder *b, const char *text)
{
    return rojson_add_string_n(b, text, text == NULL ? 1 : strlen(text));
}

bool rojson_add_string_n(rojson_builder *b, const char *text, size_t size)
{
    rojson_value value;
    return accepts_value(b) && check_text(b, text, size) && store_text(b, text, size, ROJSON_STRING, &value) &&
           push(b, value);
}

bool rojson_add_bytes(rojson_builder *b, const void *data, size_t size)
{
    if (!accepts_value(b)) {
        return false;
    }
    if (data == NULL && size > 0) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "the data is NULL");
    }
    rojson_value value;
    return store_text(b, data, size, ROJSON_BYTES, &value) && push(b, value);
}

static const rojson_value *copy_text(rojson_builder *b, identity_map *copies, const rojson_value *source)
{
    identity *known = NULL;
    if (value_size(source) >= LONG_TEXT) {
        bool added;
        known = identity_get(copies, source, &added);
        if (known == NULL) {
            fail_memory(&b->error);
            return NULL;
        }
        if (!added) {
            return known->value;
        }
    }
    rojson_value *copy = arena_allocate(&b->doc->memory, 1, sizeof *copy);
    if (copy == NULL) {
        fail_memory(&b->error);
        return NULL;
    }
    if (!store_text(b, source->as.text, value_size(source), (rojson_type)value_type(source), copy)) {
        return NULL;
    }
    if (known != NULL) {
        known->value = copy;
    }
    return copy;
}

static bool copy_value(rojson_builder *b, identity_map *copies, const rojson_value *source)
{
    size_t size = value_size(source);
    switch (value_type(source)) {
    case ROJSON_STRING:
    case ROJSON_BIGINT:
    case ROJSON_BYTES: {
        const rojson_value *copy = copy_text(b, copies, source);
        return copy != NULL && push(b, *copy);
    }
    case ROJSON_ARRAY:
        if (!rojson_begin_array(b)) {
            return false;
        }
        for (size_t i = 0; i < size; i++) {
            if (!copy_value(b, copies, &source->as.items[i])) {
                return false;
            }
        }
        return close_innermost(b, false);
    case ROJSON_OBJECT:
        if (!rojson_begin_object(b)) {
            return false;
        }
        for (size_t i = 0; i < size; i++) {
            const member *m = &source->as.members[i];
            if (value_size(m->key) < LONG_TEXT) {
                if (!rojson_key_n(b, m->key->as.text, value_size(m->key))) {
                    return false;
                }
            } else {
                const rojson_value *key = copy_text(b, copies, m->key);
                if (key == NULL) {
                    return false;
                }
                innermost(b)->key = key;
            }
            if (!copy_value(b, copies, &m->value)) {
                return false;
            }
        }
        return close_innermost(b, false);
    default:
        return push(b, *source);
    }
}

bool rojson_add_value(rojson_builder *b, const rojson_value *value)
{
    if (!accepts_value(b)) {
        return false;
    }
    if (value == NULL) {
        return fail(&b->error, ROJSON_ERROR_USAGE, "the value is NULL");
    }
    arena_mark mark = arena_get_mark(&b->scratch);
    identity_map copies;
    identity_init(&copies, &b->scratch);
    bool copied = copy_value(b, &copies, value);
    arena_release(&b->scratch, mark);
    return copied;
}

rojson_doc *rojson_builder_finish(rojson_builder *b, rojson_error *error)
{
    if (ready(b)) {
        rojson_value *root = NULL;
        if (b->frames.count > 0) {
            fail(&b->error, ROJSON_ERROR_USAGE, "an array or object was not closed");
        } else if (!b->has_root) {
            fail(&b->error, ROJSON_ERROR_USAGE, "the document has no value");
        } else {
            root = arena_allocate(&b->doc->memory, 1, sizeof *root);
            if (root == NULL) {
                fail_memory(&b->error);
            }
        }
        if (root != NULL) {
            *root = b->root;
            rojson_doc *doc = b->doc;
            doc->root = root;
            b->doc = NULL;
            rojson_builder_reset(b);
            report(error, no_error());
            return doc;
        }
    }
    report(error, rojson_builder_error(b));
    return NULL;
}

uint8_t *rojson_builder_write(rojson_builder *b, const rojson_write_options *options, size_t *size,
                              rojson_error *error)
{
    rojson_doc *doc = rojson_builder_finish(b, error);
    if (doc == NULL) {
        return NULL;
    }
    uint8_t *data = rojson_write(doc->root, options, size, error);
    rojson_free(doc);
    return data;
}
