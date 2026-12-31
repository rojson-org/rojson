#include "internal.h"

enum { FIRST_SLOTS = 64 };

void identity_init(identity_map *map, arena *memory)
{
    map->memory = memory;
    map->slots = NULL;
    map->capacity = 0;
    map->count = 0;
}

static identity *find_slot(identity *slots, size_t capacity, const void *pointer, size_t size)
{
    size_t slot = (size_t)hash_mix(hash_word((uintptr_t)pointer), size) & (capacity - 1);
    while (slots[slot].pointer != NULL && (slots[slot].pointer != pointer || slots[slot].size != size)) {
        slot = (slot + 1) & (capacity - 1);
    }
    return &slots[slot];
}

static bool grow_map(identity_map *map)
{
    size_t capacity = map->capacity == 0 ? (size_t)FIRST_SLOTS : map->capacity * 2;
    identity *slots = arena_allocate(map->memory, capacity, sizeof *slots);
    if (slots == NULL) {
        return false;
    }
    memset(slots, 0, capacity * sizeof *slots);
    for (size_t i = 0; i < map->capacity; i++) {
        const identity *old = &map->slots[i];
        if (old->pointer != NULL) {
            *find_slot(slots, capacity, old->pointer, old->size) = *old;
        }
    }
    map->slots = slots;
    map->capacity = capacity;
    return true;
}

identity *identity_get(identity_map *map, const rojson_value *text, bool *added)
{
    if (map->count >= map->capacity / 2 && !grow_map(map)) {
        return NULL;
    }
    identity *found = find_slot(map->slots, map->capacity, text->as.text, value_size(text));
    *added = found->pointer == NULL;
    if (*added) {
        found->pointer = text->as.text;
        found->size = value_size(text);
        map->count++;
    }
    return found;
}
