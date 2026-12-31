#include "json.h"

#include <stdlib.h>
#include <string.h>
#include <zlib.h>

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    if (size == 0) {
        return 0;
    }
    const char *names[] = {"a", "id"};
    rojson_parse_options options = {(data[0] & 1) != 0 ? names : NULL, 2, 0, 0, NULL};
    size_t total = size - 1 + 8;
    uint8_t *input = malloc(total);
    if (input == NULL) {
        return 0;
    }
    memcpy(input, "ROJ", 3);
    input[3] = (data[0] & 2) != 0 ? 0x85 : 5;
    memcpy(input + 4, data + 1, size - 1);
    uLong crc = crc32(0, input, (uInt)(total - 4));
    for (unsigned i = 0; i < 4; i++) {
        input[total - 4 + i] = (uint8_t)(crc >> (8 * i));
    }
    rojson_free(rojson_parse(input, total, &options, NULL));
    free(input);
    rojson_free(rojson_parse(data, size, NULL, NULL));
    return 0;
}
