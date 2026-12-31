#include "writer.h"

enum {
    MIN_FIELD_SIZE = 64,
    MIN_RECORD_FIELD_SIZE = 1024,
    MIN_BLOCK = 4096,
    DEFAULT_LEVEL = 6,
    MAX_LINEAR_FIELDS = 64,
    MIN_MAP_FIELDS = 32,
    MAX_WIDE_RECORD = 1024,
    MAX_RECORDS = 16
};

static bool write_column(writer *w, const rojson_value *values, size_t n, unsigned depth, header h);

static bool open_field(writer *w, size_t *index)
{
    *index = w->blocks.count;
    if (w->joined) {
        return true;
    }
    block *opened = vector_push(&w->blocks);
    if (opened == NULL) {
        return fail_memory(&w->error);
    }
    memset(opened, 0, sizeof *opened);
    opened->tag = w->out.size;
    return true;
}

static bool close_field(writer *w, size_t tag, size_t index, bool in_record)
{
    size_t start = tag + 1;
    size_t size = w->out.size - start;
    bool is_leaf = w->blocks.count <= index + 1;
    bool is_text = in_record && w->out.data[tag] == TAG_TEXT;
    size_t minimum = in_record ? MIN_RECORD_FIELD_SIZE : MIN_FIELD_SIZE;
    if (is_leaf && (w->joined || size < MIN_BLOCK)) {
        w->blocks.count = index;
    }
    if (!is_text && (w->joined || size < minimum)) {
        return true;
    }
    uint8_t encoded[10];
    size_t shift = store_varint(encoded, size);
    if (!writer_reserve(w, shift)) {
        return false;
    }
    uint8_t *data = w->out.data;
    data[tag] = (uint8_t)(data[tag] | (in_record ? (unsigned)RECORD_SIZED : (unsigned)FLAG_SIZED));
    memmove(data + start + shift, data + start, size);
    memcpy(data + start, encoded, shift);
    w->out.size += shift;
    if (w->blocks.count == index) {
        return true;
    }
    for (size_t i = index + 1; i < w->blocks.count; i++) {
        block *inner = vector_at(&w->blocks, i);
        inner->tag += shift;
        inner->content += shift;
        inner->end += shift;
    }
    block *closed = vector_at(&w->blocks, index);
    closed->content = start + shift;
    closed->end = w->out.size;
    closed->next = w->blocks.count;
    closed->in_record = in_record;
    return true;
}

static bool write_record_text(writer *w, const rojson_value *value, bool *written)
{
    text_ref text = {value->as.text, value_size(value)};
    date_format format;
    int64_t date;
    *written = (w->joined || text.size < MIN_RECORD_FIELD_SIZE) && memchr(text.data, 0, text.size) == NULL &&
               !is_uuid(text) && !dates_parse(&text, 1, &date, &format);
    return !*written || (put_byte(w, TAG_TEXT) && put(w, text.data, text.size) && put_byte(w, 0));
}

static bool write_record(writer *w, const rojson_value *object, unsigned depth)
{
    header none = {NULL, 0, NULL, 0};
    const member *members = object->as.members;
    for (size_t i = 0; i < value_size(object); i++) {
        const rojson_value *value = &members[i].value;
        if (depth + 1 > MAX_DEPTH) {
            return fail(&w->error, ROJSON_ERROR_DEPTH, "more than 128 levels");
        }
        if (!put(w, members[i].key->as.text, value_size(members[i].key))) {
            return false;
        }
        if (value_type(value) == ROJSON_STRING) {
            bool written;
            if (!write_record_text(w, value, &written)) {
                return false;
            }
            if (written) {
                continue;
            }
        }
        size_t tag = w->out.size;
        size_t index;
        if (!open_field(w, &index) || !write_column(w, value, 1, depth + 1, none) ||
            !close_field(w, tag, index, true)) {
            return false;
        }
    }
    return put_byte(w, RECORD_END);
}

static bool has_control(const rojson_value *key)
{
    for (size_t i = 0; i < value_size(key); i++) {
        if ((uint8_t)key->as.text[i] < 0x20) {
            return true;
        }
    }
    return false;
}

typedef struct layout {
    size_t total;
    size_t count;
    const rojson_value **keys;
    size_t *sizes;
    size_t *indexes;
    rojson_value *uniform;
} layout;

static bool plan_uniform(writer *w, const rojson_value *objects, size_t n, layout *out, bool *matches)
{
    size_t count = value_size(&objects[0]);
    const member *first = objects[0].as.members;
    *matches = false;
    for (size_t i = 1; i < n; i++) {
        if (value_size(&objects[i]) != count) {
            return true;
        }
    }
    arena_mark mark = arena_get_mark(&w->scratch);
    out->keys = writer_allocate(w, count, sizeof *out->keys);
    out->sizes = out->keys == NULL ? NULL : writer_allocate(w, count, sizeof *out->sizes);
    out->uniform = out->sizes == NULL ? NULL : writer_allocate(w, out->total, sizeof *out->uniform);
    if (out->uniform == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        const member *members = objects[i].as.members;
        for (size_t j = 0; j < count; j++) {
            if (members[j].key != first[j].key && !same_short_text(members[j].key, first[j].key)) {
                out->uniform = NULL;
                arena_release(&w->scratch, mark);
                return true;
            }
            out->uniform[j * n + i] = members[j].value;
        }
    }
    for (size_t j = 0; j < count; j++) {
        out->keys[j] = first[j].key;
        out->sizes[j] = n;
    }
    out->count = count;
    *matches = true;
    return true;
}

static bool match_fields(const rojson_value *objects, size_t n, layout *out)
{
    size_t position = 0;
    for (size_t i = 0; i < n; i++) {
        size_t next = 0;
        for (size_t j = 0; j < value_size(&objects[i]); j++) {
            const rojson_value *key = objects[i].as.members[j].key;
            if (value_size(key) >= LONG_TEXT) {
                return false;
            }
            size_t field = next;
            size_t tried = 0;
            while (tried < out->count) {
                field = field >= out->count ? 0 : field;
                if (same_text(out->keys[field], key)) {
                    break;
                }
                field++;
                tried++;
            }
            if (tried == out->count) {
                if (out->count == MAX_LINEAR_FIELDS) {
                    return false;
                }
                field = out->count++;
                out->keys[field] = key;
                out->sizes[field] = 0;
            }
            out->sizes[field]++;
            out->indexes[position++] = field;
            next = field + 1;
        }
    }
    return true;
}

static bool sort_fields(writer *w, const rojson_value *objects, size_t n, layout *out)
{
    size_t total = out->total;
    out->keys = writer_allocate(w, total, sizeof *out->keys);
    out->sizes = out->keys == NULL ? NULL : writer_allocate(w, total, sizeof *out->sizes);
    if (out->sizes == NULL) {
        return false;
    }
    arena_mark mark = arena_get_mark(&w->scratch);
    key_entry *entries = writer_allocate(w, total, 2 * sizeof *entries);
    size_t *groups = entries == NULL ? NULL : writer_allocate(w, total, sizeof *groups);
    size_t *numbers = groups == NULL ? NULL : writer_allocate(w, total, sizeof *numbers);
    if (numbers == NULL) {
        return false;
    }
    identity_map known;
    identity_init(&known, &w->scratch);
    size_t distinct = 0;
    size_t position = 0;
    for (size_t i = 0; i < n; i++) {
        for (size_t j = 0; j < value_size(&objects[i]); j++) {
            const rojson_value *key = objects[i].as.members[j].key;
            bool added;
            identity *found = identity_get(&known, key, &added);
            if (found == NULL) {
                return fail_memory(&w->error);
            }
            if (added) {
                found->index = distinct;
                entries[distinct].key = key;
                entries[distinct].hash = hash_bytes(key->as.text, value_size(key));
                entries[distinct].order = distinct;
                distinct++;
            }
            out->indexes[position++] = found->index;
        }
    }
    const key_entry *sorted = sort_keys(entries, entries + total, distinct);
    size_t group = 0;
    for (size_t i = 0; i < distinct; i++) {
        group += i > 0 && compare_keys(&sorted[i - 1], &sorted[i]) != 0;
        groups[sorted[i].order] = group;
        numbers[i] = SIZE_MAX;
    }
    out->count = 0;
    position = 0;
    for (size_t i = 0; i < n; i++) {
        for (size_t j = 0; j < value_size(&objects[i]); j++, position++) {
            size_t *number = &numbers[groups[out->indexes[position]]];
            if (*number == SIZE_MAX) {
                *number = out->count;
                out->keys[out->count] = objects[i].as.members[j].key;
                out->sizes[out->count++] = 0;
            }
            out->sizes[*number]++;
            out->indexes[position] = *number;
        }
    }
    arena_release(&w->scratch, mark);
    return true;
}

static bool plan_layout(writer *w, const rojson_value *objects, size_t n, layout *out)
{
    memset(out, 0, sizeof *out);
    for (size_t i = 0; i < n; i++) {
        size_t size = value_size(&objects[i]);
        if (size > SIZE_MAX / 128 - out->total) {
            return fail_memory(&w->error);
        }
        out->total += size;
    }
    bool matches;
    if (!plan_uniform(w, objects, n, out, &matches)) {
        return false;
    }
    if (matches) {
        return true;
    }
    out->keys = writer_allocate(w, MAX_LINEAR_FIELDS, sizeof *out->keys);
    out->sizes = out->keys == NULL ? NULL : writer_allocate(w, MAX_LINEAR_FIELDS, sizeof *out->sizes);
    if (out->sizes == NULL) {
        return false;
    }
    out->indexes = writer_allocate(w, out->total, sizeof *out->indexes);
    return out->indexes != NULL && (match_fields(objects, n, out) || sort_fields(w, objects, n, out));
}

static unsigned class_of(const rojson_value *value)
{
    unsigned type = value_type(value);
    return type == ROJSON_BIGINT ? (unsigned)ROJSON_INT : type;
}

static bool has_mixed_values(const rojson_value *objects, size_t n)
{
    unsigned found = ROJSON_NULL;
    for (size_t i = 0; i < n; i++) {
        for (size_t j = 0; j < value_size(&objects[i]); j++) {
            unsigned type = class_of(&objects[i].as.members[j].value);
            if (type != ROJSON_NULL && found != ROJSON_NULL && type != found) {
                return true;
            }
            found = type == ROJSON_NULL ? found : type;
        }
    }
    return false;
}

static bool is_better_as_map(const rojson_value *objects, size_t n, const layout *l)
{
    if (l->count <= MIN_MAP_FIELDS) {
        return false;
    }
    if ((uint64_t)l->count * n > (uint64_t)l->total * 8) {
        return true;
    }
    return l->total / 4 < l->count && (l->count > MAX_WIDE_RECORD || !has_mixed_values(objects, n));
}

static bool write_map(writer *w, const rojson_value *objects, size_t n, unsigned depth, size_t total, header h)
{
    header none = {NULL, 0, NULL, 0};
    uint64_t *sizes = writer_allocate(w, n, sizeof *sizes);
    rojson_value *keys = sizes == NULL ? NULL : writer_allocate(w, total, sizeof *keys);
    rojson_value *values = keys == NULL ? NULL : writer_allocate(w, total, sizeof *values);
    if (values == NULL) {
        return false;
    }
    size_t position = 0;
    for (size_t i = 0; i < n; i++) {
        sizes[i] = value_size(&objects[i]);
        for (size_t j = 0; j < value_size(&objects[i]); j++) {
            keys[position] = *objects[i].as.members[j].key;
            values[position++] = objects[i].as.members[j].value;
        }
    }
    return put_header(w, TAG_MAP, h) && put_uints(w, sizes, n, largest_of(sizes, n)) &&
           write_scalars(w, keys, total, none) && write_column(w, values, total, depth + 1, none);
}

static bool write_table_field(writer *w, const rojson_value *key, const rojson_value *values, size_t count,
                              unsigned depth, const uint8_t *absent, size_t n)
{
    header h = {absent, absent == NULL ? 0 : bitmap_size(n), NULL, 0};
    if (!put_varint(w, value_size(key)) || !put(w, key->as.text, value_size(key))) {
        return false;
    }
    size_t tag = w->out.size;
    size_t index;
    return open_field(w, &index) && write_column(w, values, count, depth + 1, h) &&
           close_field(w, tag, index, false);
}

static bool write_uniform_table(writer *w, size_t n, unsigned depth, const layout *l)
{
    for (size_t field = 0; field < l->count; field++) {
        if (!write_table_field(w, l->keys[field], l->uniform + field * n, n, depth, NULL, n)) {
            return false;
        }
    }
    return true;
}

static bool write_sparse_table(writer *w, const rojson_value *objects, size_t n, unsigned depth, const layout *l)
{
    rojson_value *values = writer_allocate(w, l->total, sizeof *values);
    size_t *ends = values == NULL ? NULL : writer_allocate(w, l->count, sizeof *ends);
    uint8_t **absent = ends == NULL ? NULL : writer_allocate(w, l->count, sizeof *absent);
    if (absent == NULL) {
        return false;
    }
    size_t position = 0;
    for (size_t field = 0; field < l->count; field++) {
        ends[field] = position;
        position += l->sizes[field];
        absent[field] = NULL;
        if (l->sizes[field] < n) {
            absent[field] = writer_allocate(w, bitmap_size(n), 1);
            if (absent[field] == NULL) {
                return false;
            }
            memset(absent[field], 0xff, bitmap_size(n));
            if (n % 8 != 0) {
                absent[field][n / 8] = (uint8_t)((1u << (n % 8)) - 1);
            }
        }
    }
    position = 0;
    for (size_t i = 0; i < n; i++) {
        for (size_t j = 0; j < value_size(&objects[i]); j++) {
            size_t field = l->indexes[position++];
            values[ends[field]++] = objects[i].as.members[j].value;
            if (absent[field] != NULL) {
                absent[field][i / 8] = (uint8_t)(absent[field][i / 8] & ~(1u << (i % 8)));
            }
        }
    }
    for (size_t field = 0; field < l->count; field++) {
        size_t count = l->sizes[field];
        if (!write_table_field(w, l->keys[field], values + ends[field] - count, count, depth, absent[field], n)) {
            return false;
        }
    }
    return true;
}

static bool write_objects(writer *w, const rojson_value *objects, size_t n, unsigned depth, header h)
{
    layout l;
    if (!plan_layout(w, objects, n, &l)) {
        return false;
    }
    bool control = false;
    for (size_t i = 0; i < l.count && !control; i++) {
        control = has_control(l.keys[i]);
    }
    if (is_better_as_map(objects, n, &l) || (n == 1 && control)) {
        return write_map(w, objects, n, depth, l.total, h);
    }
    if (n == 1) {
        return put_header(w, TAG_OBJECT, h) && write_record(w, &objects[0], depth);
    }
    if (n <= MAX_RECORDS && l.total > 0 && l.count * n >= 2 * l.total && !control) {
        if (!put_header(w, TAG_RECORDS, h)) {
            return false;
        }
        for (size_t i = 0; i < n; i++) {
            if (!write_record(w, &objects[i], depth)) {
                return false;
            }
        }
        return true;
    }
    if (!put_header(w, TAG_OBJECT, h) || !put_varint(w, l.count)) {
        return false;
    }
    return l.uniform != NULL ? write_uniform_table(w, n, depth, &l) : write_sparse_table(w, objects, n, depth, &l);
}

static bool write_lists(writer *w, const rojson_value *lists, size_t n, unsigned depth, header h)
{
    header none = {NULL, 0, NULL, 0};
    uint64_t *sizes = writer_allocate(w, n, sizeof *sizes);
    if (sizes == NULL) {
        return false;
    }
    size_t total = 0;
    for (size_t i = 0; i < n; i++) {
        sizes[i] = value_size(&lists[i]);
        if (sizes[i] > SIZE_MAX / 128 - total) {
            return fail_memory(&w->error);
        }
        total += (size_t)sizes[i];
    }
    const rojson_value *items = lists[0].as.items;
    if (n > 1) {
        rojson_value *joined = writer_allocate(w, total, sizeof *joined);
        if (joined == NULL) {
            return false;
        }
        items = joined;
        for (size_t i = 0; i < n; i++) {
            for (size_t j = 0; j < value_size(&lists[i]); j++) {
                *joined++ = lists[i].as.items[j];
            }
        }
    }
    return put_header(w, TAG_LIST, h) && put_uints(w, sizes, n, largest_of(sizes, n)) &&
           write_column(w, items, total, depth + 1, none);
}

static bool write_bools(writer *w, const rojson_value *values, size_t n, header h)
{
    uint8_t *bits = new_bitmap(w, n);
    if (bits == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (values[i].as.boolean) {
            set_bit(bits, i);
        }
    }
    return put_header(w, TAG_BOOL, h) && put(w, bits, bitmap_size(n));
}

static bool write_mixed(writer *w, const rojson_value *values, size_t n, unsigned depth, header h)
{
    enum { CLASSES = ROJSON_OBJECT + 1 };
    header none = {NULL, 0, NULL, 0};
    size_t sizes[CLASSES] = {0};
    unsigned order[CLASSES];
    uint64_t number[CLASSES] = {0};
    unsigned count = 0;
    uint64_t *tags = writer_allocate(w, n, sizeof *tags);
    rojson_value *part = tags == NULL ? NULL : writer_allocate(w, n, sizeof *part);
    if (part == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        unsigned kind = class_of(&values[i]);
        if (sizes[kind]++ == 0) {
            number[kind] = count;
            order[count++] = kind;
        }
        tags[i] = number[kind];
    }
    if (!put_header(w, TAG_MIXED, h) || !put_varint(w, count) || !put_uints(w, tags, n, count - 1)) {
        return false;
    }
    for (unsigned k = 0; k < count; k++) {
        size_t size = 0;
        for (size_t i = 0; i < n; i++) {
            if (tags[i] == k) {
                part[size++] = values[i];
            }
        }
        if (size != sizes[order[k]] || !write_column(w, part, size, depth + 1, none)) {
            return false;
        }
    }
    return true;
}

static bool write_values(writer *w, const rojson_value *values, size_t n, unsigned depth, header h)
{
    unsigned kind = class_of(&values[0]);
    for (size_t i = 1; i < n; i++) {
        if (class_of(&values[i]) != kind) {
            return write_mixed(w, values, n, depth, h);
        }
    }
    switch (kind) {
    case ROJSON_BOOL:
        return write_bools(w, values, n, h);
    case ROJSON_ARRAY:
        return write_lists(w, values, n, depth, h);
    case ROJSON_OBJECT:
        return write_objects(w, values, n, depth, h);
    default:
        return write_scalars(w, values, n, h);
    }
}

static bool write_column(writer *w, const rojson_value *values, size_t n, unsigned depth, header h)
{
    if (depth > MAX_DEPTH) {
        return fail(&w->error, ROJSON_ERROR_DEPTH, "more than 128 levels");
    }
    size_t null_count = 0;
    for (size_t i = 0; i < n; i++) {
        null_count += value_type(&values[i]) == ROJSON_NULL;
    }
    if (null_count == n) {
        return put_header(w, TAG_NULL, h);
    }
    arena_mark mark = arena_get_mark(&w->scratch);
    if (null_count > 0) {
        uint8_t *nulls = new_bitmap(w, n);
        rojson_value *present = nulls == NULL ? NULL : writer_allocate(w, n - null_count, sizeof *present);
        if (present == NULL) {
            return false;
        }
        size_t count = 0;
        for (size_t i = 0; i < n; i++) {
            if (value_type(&values[i]) == ROJSON_NULL) {
                set_bit(nulls, i);
            } else {
                present[count++] = values[i];
            }
        }
        h.nulls = nulls;
        h.nulls_size = bitmap_size(n);
        values = present;
        n = count;
    }
    if (!write_values(w, values, n, depth, h)) {
        return false;
    }
    arena_release(&w->scratch, mark);
    return true;
}

static bool count_down(const rojson_value *value, size_t *left)
{
    size_t size = value_size(value);
    unsigned type = value_type(value);
    size_t cost = type == ROJSON_ARRAY || type == ROJSON_OBJECT || size == 0 ? 1 : size;
    if (cost > *left) {
        return false;
    }
    *left -= cost;
    if (type == ROJSON_ARRAY) {
        for (size_t i = 0; i < size; i++) {
            if (!count_down(&value->as.items[i], left)) {
                return false;
            }
        }
    } else if (type == ROJSON_OBJECT) {
        for (size_t i = 0; i < size; i++) {
            if (!count_down(&value->as.members[i].value, left)) {
                return false;
            }
        }
    }
    return true;
}

static bool write_document(writer *w, const rojson_value *value)
{
    const uint8_t signature[HEADER_SIZE] = {'R', 'O', 'J', FORMAT_VERSION};
    header none = {NULL, 0, NULL, 0};
    size_t left = MAX_JOINED;
    w->joined = w->level != 0 && count_down(value, &left);
    if (!put(w, signature, sizeof signature) || !write_column(w, value, 1, 0, none) || !compress_document(w)) {
        return false;
    }
    uint32_t crc = checksum(w->out.data, w->out.size);
    uint8_t stored[CHECKSUM_SIZE];
    for (unsigned i = 0; i < CHECKSUM_SIZE; i++) {
        stored[i] = (uint8_t)(crc >> (8 * i));
    }
    return put(w, stored, sizeof stored);
}

uint8_t *rojson_write(const rojson_value *value, const rojson_write_options *options, size_t *size,
                      rojson_error *error)
{
    rojson_allocator allocator = allocator_or_default(options == NULL ? NULL : options->allocator);
    int compression = options == NULL ? 0 : options->compression;
    writer w;
    memset(&w, 0, sizeof w);
    w.error = no_error();
    if (value == NULL || size == NULL || compression < ROJSON_COMPRESSION_OFF || compression > 9) {
        fail(&w.error, ROJSON_ERROR_USAGE, "invalid argument");
        report(error, w.error);
        return NULL;
    }
    w.level = compression == 0 ? DEFAULT_LEVEL : compression == ROJSON_COMPRESSION_OFF ? 0 : compression;
    buffer_init(&w.out, &allocator);
    arena_init(&w.scratch, &allocator);
    vector_init(&w.blocks, &allocator, sizeof(block));
    bool written = write_document(&w, value);
    end_deflater(&w);
    arena_free(&w.scratch);
    vector_free(&w.blocks);
    report(error, w.error);
    if (!written) {
        buffer_free(&w.out);
        return NULL;
    }
    *size = w.out.size;
    return w.out.data;
}
