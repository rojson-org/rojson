#include "writer.h"

enum { MIN_ZERO_ENDED = 48, MIN_ZERO_ENDED_AVERAGE = 6, DISTINCT_SAMPLE = 1024 };

typedef struct int_plan {
    const int64_t *values;
    size_t count;
    bool delta;
    int64_t offset;
    uint64_t largest;
    size_t size;
} int_plan;

typedef struct scalar_plan {
    unsigned type;
    size_t size;
    size_t count;
    int_plan ints;
    unsigned scale;
    const double *doubles;
    const text_ref *texts;
    uint64_t longest;
    bool zero_ended;
    date_format format;
} scalar_plan;

typedef struct dictionary {
    size_t count;
    const uint64_t *indexes;
    scalar_plan unique;
    size_t size;
} dictionary;

static uint64_t zigzag(int64_t x)
{
    return x >= 0 ? (uint64_t)x << 1 : ~((uint64_t)x << 1);
}

static bool subtract(int64_t a, int64_t b, int64_t *out)
{
    if ((b > 0 && a < INT64_MIN + b) || (b < 0 && a > INT64_MAX + b)) {
        return false;
    }
    *out = a - b;
    return true;
}

static int_plan plan_ints(const int64_t *values, size_t n)
{
    int_plan plan = {values, n, false, 0, 0, 0};
    if (n == 0) {
        return plan;
    }
    int64_t low = values[0];
    int64_t high = values[0];
    for (size_t i = 1; i < n; i++) {
        low = values[i] < low ? values[i] : low;
        high = values[i] > high ? values[i] : high;
    }
    plan.offset = low;
    plan.largest = (uint64_t)high - (uint64_t)low;
    if (n == 1) {
        plan.size = varint_size(zigzag(low));
        return plan;
    }
    plan.size = 1 + varint_size(zigzag(low)) + uints_size(n, plan.largest);
    int64_t low_step = INT64_MAX;
    int64_t high_step = INT64_MIN;
    for (size_t i = 1; i < n; i++) {
        int64_t step;
        if (!subtract(values[i], values[i - 1], &step)) {
            return plan;
        }
        low_step = step < low_step ? step : low_step;
        high_step = step > high_step ? step : high_step;
    }
    uint64_t largest = (uint64_t)high_step - (uint64_t)low_step;
    size_t size = 1 + varint_size(zigzag(values[0])) + varint_size(zigzag(low_step)) + uints_size(n - 1, largest);
    if (size < plan.size) {
        plan.delta = true;
        plan.offset = low_step;
        plan.largest = largest;
        plan.size = size;
    }
    return plan;
}

static bool put_ints(writer *w, const int_plan *plan)
{
    size_t n = plan->count;
    if (n < 2) {
        return n == 0 || put_varint(w, zigzag(plan->values[0]));
    }
    if (!put_byte(w, plan->delta) || (plan->delta && !put_varint(w, zigzag(plan->values[0]))) ||
        !put_varint(w, zigzag(plan->offset))) {
        return false;
    }
    arena_mark mark = arena_get_mark(&w->scratch);
    uint64_t *raw = writer_allocate(w, n, sizeof *raw);
    if (raw == NULL) {
        return false;
    }
    if (plan->delta) {
        for (size_t i = 1; i < n; i++) {
            raw[i - 1] = (uint64_t)plan->values[i] - (uint64_t)plan->values[i - 1] - (uint64_t)plan->offset;
        }
        n--;
    } else {
        for (size_t i = 0; i < n; i++) {
            raw[i] = (uint64_t)plan->values[i] - (uint64_t)plan->offset;
        }
    }
    bool done = put_uints(w, raw, n, plan->largest);
    arena_release(&w->scratch, mark);
    return done;
}

static bool plan_texts(writer *w, const text_ref *texts, size_t n, unsigned type, scalar_plan *plan)
{
    size_t total = 0;
    size_t longest = 0;
    for (size_t i = 0; i < n; i++) {
        if (texts[i].size > SIZE_MAX / 2 - total) {
            return fail_memory(&w->error);
        }
        total += texts[i].size;
        longest = texts[i].size > longest ? texts[i].size : longest;
    }
    plan->type = type;
    plan->texts = texts;
    plan->longest = longest;
    plan->zero_ended = w->joined && type != TAG_BYTES && n > 1 && total + n >= MIN_ZERO_ENDED &&
                       total / MIN_ZERO_ENDED_AVERAGE >= n;
    for (size_t i = 0; i < n && plan->zero_ended; i++) {
        plan->zero_ended = memchr(texts[i].data, 0, texts[i].size) == NULL;
    }
    plan->size = plan->zero_ended ? 1 + total + n : uints_size(n, longest) + total;
    return true;
}

static bool put_texts(writer *w, const scalar_plan *plan)
{
    size_t n = plan->count;
    if (!writer_reserve(w, plan->size)) {
        return false;
    }
    if (!plan->zero_ended) {
        arena_mark mark = arena_get_mark(&w->scratch);
        uint64_t *sizes = writer_allocate(w, n, sizeof *sizes);
        if (sizes == NULL) {
            return false;
        }
        for (size_t i = 0; i < n; i++) {
            sizes[i] = plan->texts[i].size;
        }
        if (!put_uints(w, sizes, n, plan->longest)) {
            return false;
        }
        arena_release(&w->scratch, mark);
    } else {
        w->out.data[w->out.size++] = ZERO_ENDED;
    }
    uint8_t *out = w->out.data + w->out.size;
    for (size_t i = 0; i < n; i++) {
        memcpy(out, plan->texts[i].data, plan->texts[i].size);
        out += plan->texts[i].size;
        if (plan->zero_ended) {
            *out++ = 0;
        }
    }
    w->out.size = (size_t)(out - w->out.data);
    return true;
}

static int hex_digit(char c)
{
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    return c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

bool is_uuid(text_ref text)
{
    if (text.size != UUID_TEXT_SIZE) {
        return false;
    }
    for (size_t i = 0; i < UUID_TEXT_SIZE; i++) {
        bool is_dash = i == 8 || i == 13 || i == 18 || i == 23;
        if (is_dash ? text.data[i] != '-' : hex_digit(text.data[i]) < 0) {
            return false;
        }
    }
    return true;
}

static bool put_uuids(writer *w, const scalar_plan *plan)
{
    if (!writer_reserve(w, plan->size)) {
        return false;
    }
    uint8_t *out = w->out.data + w->out.size;
    for (size_t i = 0; i < plan->count; i++) {
        const char *text = plan->texts[i].data;
        for (size_t j = 0; j < UUID_TEXT_SIZE; j += 2) {
            if (text[j] == '-') {
                j++;
            }
            *out++ = (uint8_t)(hex_digit(text[j]) << 4 | hex_digit(text[j + 1]));
        }
    }
    w->out.size += plan->size;
    return true;
}

static bool put_doubles(writer *w, const scalar_plan *plan)
{
    if (!writer_reserve(w, plan->size)) {
        return false;
    }
    size_t n = plan->count;
    uint8_t *out = w->out.data + w->out.size;
    for (size_t i = 0; i < n; i++) {
        uint64_t bits;
        memcpy(&bits, &plan->doubles[i], sizeof bits);
        for (unsigned j = 0; j < 8; j++) {
            out[j * n + i] = (uint8_t)(bits >> (j * 8));
        }
    }
    w->out.size += plan->size;
    return true;
}

static bool plan_doubles(writer *w, const rojson_value *values, size_t n, scalar_plan *plan)
{
    double *doubles = writer_allocate(w, n, sizeof *doubles);
    int64_t *ints = doubles == NULL ? NULL : writer_allocate(w, n, sizeof *ints);
    if (ints == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        doubles[i] = values[i].as.number;
    }
    plan->doubles = doubles;
    if (scale_decimals(doubles, n, ints, &plan->scale)) {
        plan->type = TAG_DECIMAL;
        plan->ints = plan_ints(ints, n);
        plan->size = 1 + plan->ints.size;
        return true;
    }
    plan->type = TAG_DOUBLE;
    if (n > SIZE_MAX / 16) {
        return fail_memory(&w->error);
    }
    plan->size = 8 * n;
    return true;
}

static bool plan_integers(writer *w, const rojson_value *values, size_t n, scalar_plan *plan)
{
    size_t bigints = 0;
    for (size_t i = 0; i < n; i++) {
        bigints += value_type(&values[i]) == ROJSON_BIGINT;
    }
    if (bigints == 0) {
        int64_t *ints = writer_allocate(w, n, sizeof *ints);
        if (ints == NULL) {
            return false;
        }
        for (size_t i = 0; i < n; i++) {
            ints[i] = values[i].as.integer;
        }
        plan->type = TAG_INT;
        plan->ints = plan_ints(ints, n);
        plan->size = plan->ints.size;
        return true;
    }
    text_ref *texts = writer_allocate(w, n, sizeof *texts);
    char *digits = texts == NULL ? NULL : writer_allocate(w, n - bigints, 20);
    if (digits == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (value_type(&values[i]) == ROJSON_BIGINT) {
            texts[i].data = values[i].as.text;
            texts[i].size = value_size(&values[i]);
        } else {
            texts[i].data = digits;
            texts[i].size = format_int64(values[i].as.integer, digits);
            digits += 20;
        }
    }
    return plan_texts(w, texts, n, TAG_BIGINT, plan);
}

static bool plan_strings(writer *w, const rojson_value *values, size_t n, scalar_plan *plan)
{
    text_ref *texts = writer_allocate(w, n, sizeof *texts);
    if (texts == NULL) {
        return false;
    }
    bool uuids = true;
    for (size_t i = 0; i < n; i++) {
        texts[i].data = values[i].as.text;
        texts[i].size = value_size(&values[i]);
        uuids = uuids && is_uuid(texts[i]);
    }
    if (uuids) {
        if (n > SIZE_MAX / 32) {
            return fail_memory(&w->error);
        }
        plan->type = TAG_UUID;
        plan->texts = texts;
        plan->size = 16 * n;
        return true;
    }
    arena_mark mark = arena_get_mark(&w->scratch);
    int64_t *dates = writer_allocate(w, n, sizeof *dates);
    if (dates == NULL) {
        return false;
    }
    if (dates_parse(texts, n, dates, &plan->format)) {
        plan->type = TAG_DATE;
        plan->ints = plan_ints(dates, n);
        plan->size = 1 + varint_size(plan->format.suffix_size) + plan->format.suffix_size + plan->ints.size;
        return true;
    }
    arena_release(&w->scratch, mark);
    return plan_texts(w, texts, n, TAG_TEXT, plan);
}

static bool plan_bytes(writer *w, const rojson_value *values, size_t n, scalar_plan *plan)
{
    text_ref *texts = writer_allocate(w, n, sizeof *texts);
    if (texts == NULL) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        texts[i].data = values[i].as.text;
        texts[i].size = value_size(&values[i]);
    }
    return plan_texts(w, texts, n, TAG_BYTES, plan);
}

static bool plan_scalars(writer *w, const rojson_value *values, size_t n, scalar_plan *plan)
{
    memset(plan, 0, sizeof *plan);
    plan->count = n;
    switch (value_type(&values[0])) {
    case ROJSON_DOUBLE:
        return plan_doubles(w, values, n, plan);
    case ROJSON_STRING:
        return plan_strings(w, values, n, plan);
    case ROJSON_BYTES:
        return plan_bytes(w, values, n, plan);
    default:
        return plan_integers(w, values, n, plan);
    }
}

static bool put_scalars(writer *w, const scalar_plan *plan)
{
    switch (plan->type) {
    case TAG_INT:
        return put_ints(w, &plan->ints);
    case TAG_DECIMAL:
        return put_byte(w, plan->scale) && put_ints(w, &plan->ints);
    case TAG_DOUBLE:
        return put_doubles(w, plan);
    case TAG_UUID:
        return put_uuids(w, plan);
    case TAG_DATE:
        return put_byte(w, plan->format.code) && put_varint(w, plan->format.suffix_size) &&
               put(w, plan->format.suffix, plan->format.suffix_size) && put_ints(w, &plan->ints);
    default:
        return put_texts(w, plan);
    }
}

static uint64_t hash_scalar(const rojson_value *value)
{
    uint64_t bits;
    switch (value_type(value)) {
    case ROJSON_INT:
        return hash_word((uint64_t)value->as.integer);
    case ROJSON_DOUBLE:
        memcpy(&bits, &value->as.number, sizeof bits);
        return hash_word(bits);
    default:
        return hash_bytes(value->as.text, value_size(value));
    }
}

static bool same_scalar(const rojson_value *a, const rojson_value *b)
{
    if (a->meta != b->meta) {
        return false;
    }
    switch (value_type(a)) {
    case ROJSON_INT:
        return a->as.integer == b->as.integer;
    case ROJSON_DOUBLE:
        return memcmp(&a->as.number, &b->as.number, sizeof a->as.number) == 0;
    default:
        return a->as.text == b->as.text || memcmp(a->as.text, b->as.text, value_size(a)) == 0;
    }
}

typedef struct distinct_set {
    size_t *slots;
    size_t capacity;
    rojson_value *values;
    uint64_t *hashes;
    size_t count;
    size_t probes_left;
} distinct_set;

static bool grow_set(writer *w, distinct_set *set, size_t capacity)
{
    size_t *slots = writer_allocate(w, capacity, sizeof *slots);
    if (slots == NULL) {
        return false;
    }
    memset(slots, 0, capacity * sizeof *slots);
    for (size_t i = 0; i < set->count; i++) {
        size_t slot = (size_t)set->hashes[i] & (capacity - 1);
        while (slots[slot] != 0 && set->probes_left > 0) {
            slot = (slot + 1) & (capacity - 1);
            set->probes_left--;
        }
        slots[slot] = i + 1;
    }
    set->slots = slots;
    set->capacity = capacity;
    return true;
}

static size_t find_or_add(distinct_set *set, const rojson_value *value)
{
    uint64_t hash = hash_scalar(value);
    size_t slot = (size_t)hash & (set->capacity - 1);
    while (set->slots[slot] != 0) {
        size_t index = set->slots[slot] - 1;
        size_t cost = 1;
        if (set->hashes[index] == hash) {
            if (same_scalar(&set->values[index], value)) {
                return index;
            }
            cost += value_size(value) / LONG_TEXT;
        }
        if (set->probes_left < cost) {
            return SIZE_MAX;
        }
        set->probes_left -= cost;
        slot = (slot + 1) & (set->capacity - 1);
    }
    set->slots[slot] = set->count + 1;
    set->values[set->count] = *value;
    set->hashes[set->count] = hash;
    return set->count++;
}

static bool index_of(writer *w, distinct_set *set, identity_map *known, const rojson_value *value, size_t *index)
{
    unsigned type = value_type(value);
    if (type == ROJSON_INT || type == ROJSON_DOUBLE || value_size(value) < LONG_TEXT) {
        *index = find_or_add(set, value);
        return true;
    }
    bool added;
    identity *found = identity_get(known, value, &added);
    if (found == NULL) {
        return fail_memory(&w->error);
    }
    if (added) {
        found->index = find_or_add(set, value);
    }
    *index = found->index;
    return true;
}

static bool plan_dictionary(writer *w, const rojson_value *values, size_t n, dictionary *out, bool *useful)
{
    size_t most = n / 2;
    distinct_set set;
    memset(&set, 0, sizeof set);
    set.probes_left = 4 * n + 1024;
    set.values = writer_allocate(w, most + 1, sizeof *set.values);
    set.hashes = set.values == NULL ? NULL : writer_allocate(w, most + 1, sizeof *set.hashes);
    uint64_t *indexes = set.hashes == NULL ? NULL : writer_allocate(w, n, sizeof *indexes);
    *useful = false;
    if (indexes == NULL || !grow_set(w, &set, 64)) {
        return false;
    }
    identity_map known;
    identity_init(&known, &w->scratch);
    for (size_t i = 0; i < n; i++) {
        size_t index;
        if (!index_of(w, &set, &known, &values[i], &index)) {
            return false;
        }
        if (index == SIZE_MAX || set.count > most || (i + 1 == DISTINCT_SAMPLE && n > i + 1 && set.count == i + 1)) {
            return true;
        }
        indexes[i] = index;
        if (set.count > set.capacity / 2 && !grow_set(w, &set, set.capacity * 4)) {
            return false;
        }
    }
    if (!plan_scalars(w, set.values, set.count, &out->unique)) {
        return false;
    }
    out->count = set.count;
    out->indexes = indexes;
    out->size = varint_size(set.count) + 1 + out->unique.size + uints_size(n, set.count - 1);
    *useful = true;
    return true;
}

bool write_scalars(writer *w, const rojson_value *values, size_t n, header h)
{
    arena_mark mark = arena_get_mark(&w->scratch);
    scalar_plan plan;
    dictionary dic;
    bool useful = false;
    if (!plan_scalars(w, values, n, &plan)) {
        return false;
    }
    if (n > 1 && plan.size > n && !plan_dictionary(w, values, n, &dic, &useful)) {
        return false;
    }
    bool done;
    if (useful && dic.size < plan.size) {
        done = put_header(w, TAG_DICTIONARY, h) && put_varint(w, dic.count) && put_byte(w, dic.unique.type) &&
               put_scalars(w, &dic.unique) && put_uints(w, dic.indexes, n, dic.count - 1);
    } else {
        done = put_header(w, plan.type, h) && put_scalars(w, &plan);
    }
    arena_release(&w->scratch, mark);
    return done;
}
