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
    size_t total = size - 1 + 8;
    uint8_t *input = malloc(total);
    if (input == NULL) {
        return 0;
    }
    memcpy(input, "ROJ\5", 4);
    memcpy(input + 4, data + 1, size - 1);
    uLong crc = crc32(0, input, (uInt)(total - 4));
    for (unsigned i = 0; i < 4; i++) {
        input[total - 4 + i] = (uint8_t)(crc >> (8 * i));
    }
    rojson_parse_options read_options = {NULL, 0, 20000, 1 << 20, NULL};
    rojson_doc *doc = rojson_parse(input, total, &read_options, NULL);
    free(input);
    if (doc == NULL) {
        return 0;
    }
    rojson_write_options options = {(data[0] & 1) != 0 ? 1 : ROJSON_COMPRESSION_OFF, NULL};
    rojson_error error;
    size_t written = 0;
    uint8_t *encoded = rojson_write(rojson_root(doc), &options, &written, &error);
    if (encoded == NULL && error.status != ROJSON_ERROR_DEPTH) {
        abort();
    }
    if (encoded != NULL) {
        rojson_parse_options wide = {NULL, 0, 10000000, 1 << 30, NULL};
        rojson_doc *back = rojson_parse(encoded, written, &wide, NULL);
        if (back == NULL || !same_value(rojson_root(doc), rojson_root(back))) {
            abort();
        }
        rojson_free(back);
    }
    rojson_buffer_free(encoded, NULL);
    rojson_free(doc);
    return 0;
}
