#include "json.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool write_line(const char *line, size_t size, bool compress, text_buffer *out)
{
    rojson_write_options options = {compress ? 0 : ROJSON_COMPRESSION_OFF, NULL};
    rojson_error error;
    size_t encoded_size;
    rojson_doc *doc = json_parse(line, size);
    uint8_t *encoded = rojson_write(rojson_root(doc), &options, &encoded_size, &error);
    if (encoded == NULL) {
        fprintf(stderr, "%s: %.*s\n", error.message, (int)(size > 200 ? 200 : size), line);
    } else {
        hex_print(encoded, encoded_size, out);
    }
    rojson_buffer_free(encoded, NULL);
    rojson_free(doc);
    return encoded != NULL;
}

static void read_line(const char *line, size_t size, text_buffer *out)
{
    size_t encoded_size = 0;
    uint8_t *encoded = hex_parse(line, size, &encoded_size);
    rojson_doc *doc = rojson_parse(encoded, encoded_size, NULL, NULL);
    if (doc == NULL) {
        text_append(out, "ERROR", strlen("ERROR"));
    } else {
        json_print(rojson_root(doc), out);
    }
    rojson_free(doc);
    free(encoded);
}

int main(int argc, char **argv)
{
    const char *mode = argc > 1 ? argv[1] : "";
    bool reads = strcmp(mode, "read") == 0;
    if (!reads && strcmp(mode, "write") != 0 && strcmp(mode, "write-plain") != 0) {
        fprintf(stderr, "cross read | write | write-plain\n");
        return 2;
    }
    size_t size = 0;
    char *input = read_all(NULL, &size);
    text_buffer out = {0};
    bool done = input != NULL;
    for (size_t start = 0; done && start <= size;) {
        const char *end = memchr(input + start, '\n', size - start);
        size_t line = end == NULL ? size - start : (size_t)(end - (input + start));
        text_clear(&out);
        if (reads) {
            read_line(input + start, line, &out);
        } else {
            done = write_line(input + start, line, strcmp(mode, "write") == 0, &out);
        }
        text_append(&out, "\n", 1);
        fwrite(out.data, 1, out.size, stdout);
        start += line + 1;
    }
    text_free(&out);
    free(input);
    return done ? 0 : 1;
}
