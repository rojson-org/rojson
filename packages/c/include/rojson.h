#ifndef ROJSON_H
#define ROJSON_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32) && defined(ROJSON_SHARED)
#if defined(ROJSON_BUILD)
#define ROJSON_API __declspec(dllexport)
#else
#define ROJSON_API __declspec(dllimport)
#endif
#elif defined(__GNUC__)
#define ROJSON_API __attribute__((visibility("default")))
#else
#define ROJSON_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

/** Version of this library. */
#define ROJSON_VERSION "0.5.0"

/** Version of the format this library reads and writes. */
#define ROJSON_FORMAT "0.5"

/** Media type of a ROJSON document in HTTP. */
#define ROJSON_CONTENT_TYPE "application/vnd.rojson"

/** Value of rojson_write_options::compression that turns compression off. */
#define ROJSON_COMPRESSION_OFF (-1)

/** What went wrong. */
typedef enum rojson_status {
    /** No error. */
    ROJSON_OK = 0,
    /** The allocator returned NULL. */
    ROJSON_ERROR_MEMORY,
    /** The content is not a valid ROJSON document. */
    ROJSON_ERROR_INVALID,
    /** The content is above max_values or max_bytes. */
    ROJSON_ERROR_LIMIT,
    /** More than 128 levels of nesting. */
    ROJSON_ERROR_DEPTH,
    /** The text is not valid UTF-8. */
    ROJSON_ERROR_UTF8,
    /** The object has two members with the same key. */
    ROJSON_ERROR_DUPLICATE_KEY,
    /** The arguments or the order of the calls are wrong. */
    ROJSON_ERROR_USAGE,
    /** A stream callback failed. */
    ROJSON_ERROR_IO
} rojson_status;

/** Result of an operation. The message is a constant string and must not be freed. */
typedef struct rojson_error {
    rojson_status status;
    const char *message;
} rojson_error;

/** Type of a value. */
typedef enum rojson_type {
    /** No value: what rojson_type_of returns for a NULL pointer. */
    ROJSON_MISSING = 0,
    ROJSON_NULL,
    ROJSON_BOOL,
    /** Integer that fits in 64 bits with sign. */
    ROJSON_INT,
    /** Integer beyond 64 bits, kept as decimal digits. */
    ROJSON_BIGINT,
    ROJSON_DOUBLE,
    /** UTF-8 text. Dates and UUIDs are text. */
    ROJSON_STRING,
    /** Raw bytes. */
    ROJSON_BYTES,
    ROJSON_ARRAY,
    ROJSON_OBJECT
} rojson_type;

/** Memory functions. Both receive the context. */
typedef struct rojson_allocator {
    /** Returns memory aligned for any type, or NULL. */
    void *(*allocate)(void *context, size_t size);
    /** Frees memory from allocate. Never receives NULL. */
    void (*release)(void *context, void *pointer);
    void *context;
} rojson_allocator;

/** A document. It owns every value, text and byte reached from its root. */
typedef struct rojson_doc rojson_doc;

/** A value inside a document. It never changes, so threads can read the same document at once. */
typedef struct rojson_value rojson_value;

/** Options of rojson_parse. A structure filled with zeros has the defaults. */
typedef struct rojson_parse_options {
    /** Names to open in the outermost object, or list of objects. NULL opens all of them. */
    const char *const *fields;
    size_t field_count;
    /**
     * Total of values that can be opened. 0 is not set: the limit is rojson_default_max_values of the size.
     *
     * Raise it for a trusted document whose content is much larger than its size, such as a long constant list.
     */
    uint64_t max_values;
    /** Total of bytes that decompression can produce. 0 is not set: it is rojson_default_max_bytes of the size. */
    uint64_t max_bytes;
    /** NULL uses malloc and free. The structure is copied. */
    const rojson_allocator *allocator;
} rojson_parse_options;

/** Options of rojson_write. A structure filled with zeros has the defaults. */
typedef struct rojson_write_options {
    /** 0 is the default level, 1 to 9 are zlib levels and ROJSON_COMPRESSION_OFF turns compression off. */
    int compression;
    /** NULL uses malloc and free. */
    const rojson_allocator *allocator;
} rojson_write_options;

/** Limit of values for a document of this size when none is set: 262144 + 8 * size, up to 50 million. */
ROJSON_API uint64_t rojson_default_max_values(size_t size);

/** Limit of bytes for a document of this size when none is set: 16 MiB + 64 * size, up to 1 GiB. */
ROJSON_API uint64_t rojson_default_max_bytes(size_t size);

/**
 * Opens a document.
 *
 * The data can be freed after the call. Returns NULL on failure and fills error, which can be NULL.
 */
ROJSON_API rojson_doc *rojson_parse(const void *data, size_t size, const rojson_parse_options *options,
                                    rojson_error *error);

/** Frees a document and all its values. Accepts NULL. */
ROJSON_API void rojson_free(rojson_doc *doc);

/** The outermost value of a document. */
ROJSON_API const rojson_value *rojson_root(const rojson_doc *doc);

/** The type of a value, or ROJSON_MISSING for NULL. */
ROJSON_API rojson_type rojson_type_of(const rojson_value *value);

/** Reads a boolean. Returns false, and leaves out as it is, for any other type. */
ROJSON_API bool rojson_as_bool(const rojson_value *value, bool *out);

/** Reads an integer that fits in int64_t. Returns false, and leaves out as it is, for anything else. */
ROJSON_API bool rojson_as_int64(const rojson_value *value, int64_t *out);

/** Reads an integer that fits in uint64_t. Returns false, and leaves out as it is, for anything else. */
ROJSON_API bool rojson_as_uint64(const rojson_value *value, uint64_t *out);

/** Reads a double, or an integer that a double represents exactly. Returns false for anything else. */
ROJSON_API bool rojson_as_double(const rojson_value *value, double *out);

/** The decimal digits of a ROJSON_BIGINT, ending in zero, or NULL. size can be NULL. */
ROJSON_API const char *rojson_as_bigint(const rojson_value *value, size_t *size);

/** The UTF-8 text of a string, ending in zero, or NULL. size can be NULL. */
ROJSON_API const char *rojson_as_string(const rojson_value *value, size_t *size);

/** The content of a ROJSON_BYTES, or NULL. Never NULL for bytes of size 0. */
ROJSON_API const void *rojson_as_bytes(const rojson_value *value, size_t *size);

/** Items of an array, members of an object, bytes of a text, of digits or of raw bytes. 0 for other types. */
ROJSON_API size_t rojson_size(const rojson_value *value);

/** An item of an array, or NULL. */
ROJSON_API const rojson_value *rojson_at(const rojson_value *array, size_t index);

/** The member of an object with this key, or NULL. The search is linear: to visit every member, use rojson_member. */
ROJSON_API const rojson_value *rojson_get(const rojson_value *object, const char *key);

/** Like rojson_get, for a key of known size. */
ROJSON_API const rojson_value *rojson_get_n(const rojson_value *object, const char *key, size_t key_size);

/** A member of an object by position, or NULL. key and key_size can be NULL. */
ROJSON_API const rojson_value *rojson_member(const rojson_value *object, size_t index, const char **key,
                                             size_t *key_size);

/**
 * Writes a value as a document.
 *
 * Free the result with rojson_buffer_free. Returns NULL on failure and fills error, which can be NULL.
 */
ROJSON_API uint8_t *rojson_write(const rojson_value *value, const rojson_write_options *options, size_t *size,
                                 rojson_error *error);

/** Frees what rojson_write returned. The allocator is the one from its options. Accepts a NULL buffer. */
ROJSON_API void rojson_buffer_free(uint8_t *buffer, const rojson_allocator *allocator);

/**
 * Builds a document value by value.
 *
 * Every function returns false on failure. The first error stays until rojson_builder_reset, so it is enough
 * to check the result of rojson_builder_finish or rojson_builder_write.
 */
typedef struct rojson_builder rojson_builder;

/** Creates a builder, or returns NULL without memory. NULL as allocator uses malloc and free. */
ROJSON_API rojson_builder *rojson_builder_new(const rojson_allocator *allocator);

/** Frees a builder. Documents already finished stay valid. Accepts NULL. */
ROJSON_API void rojson_builder_free(rojson_builder *builder);

/** Discards the values and the error. */
ROJSON_API void rojson_builder_reset(rojson_builder *builder);

/**
 * While on, texts, keys and bytes are referenced and not copied.
 *
 * They must stay valid until the document is freed. rojson_as_string then ends in zero only if the original does.
 */
ROJSON_API void rojson_builder_borrow(rojson_builder *builder, bool borrow);

/** The first error since the builder was created or reset. */
ROJSON_API rojson_error rojson_builder_error(const rojson_builder *builder);

ROJSON_API bool rojson_begin_array(rojson_builder *builder);
ROJSON_API bool rojson_begin_object(rojson_builder *builder);

/** Closes the innermost array or object. */
ROJSON_API bool rojson_end(rojson_builder *builder);

/** Sets the key of the next value of an object. */
ROJSON_API bool rojson_key(rojson_builder *builder, const char *key);
ROJSON_API bool rojson_key_n(rojson_builder *builder, const char *key, size_t size);

ROJSON_API bool rojson_add_null(rojson_builder *builder);
ROJSON_API bool rojson_add_bool(rojson_builder *builder, bool value);
ROJSON_API bool rojson_add_int64(rojson_builder *builder, int64_t value);
ROJSON_API bool rojson_add_uint64(rojson_builder *builder, uint64_t value);
ROJSON_API bool rojson_add_double(rojson_builder *builder, double value);

/** Adds an integer of any size from its decimal digits, up to 4300 characters, without leading zeros. */
ROJSON_API bool rojson_add_bigint(rojson_builder *builder, const char *digits, size_t size);

/** Adds a UTF-8 text that ends in zero. */
ROJSON_API bool rojson_add_string(rojson_builder *builder, const char *text);

/** Adds a UTF-8 text of known size, which can contain zeros. */
ROJSON_API bool rojson_add_string_n(rojson_builder *builder, const char *text, size_t size);
ROJSON_API bool rojson_add_bytes(rojson_builder *builder, const void *data, size_t size);

/** Adds a copy of a value from any document. A long text that the document shares stays shared in the copy. */
ROJSON_API bool rojson_add_value(rojson_builder *builder, const rojson_value *value);

/** Returns the document and leaves the builder empty. Returns NULL on failure and fills error, which can be NULL. */
ROJSON_API rojson_doc *rojson_builder_finish(rojson_builder *builder, rojson_error *error);

/** Writes the document, as rojson_write does, and leaves the builder empty. */
ROJSON_API uint8_t *rojson_builder_write(rojson_builder *builder, const rojson_write_options *options, size_t *size,
                                         rojson_error *error);

/** Receives a piece of the output. Returns false on failure. */
typedef bool (*rojson_write_fn)(void *context, const void *data, size_t size);

/** Fills data with up to size bytes and returns how many. 0 is the end, SIZE_MAX is a failure. */
typedef size_t (*rojson_read_fn)(void *context, void *data, size_t size);

/** A rojson_write_fn whose context is a FILE pointer. */
ROJSON_API bool rojson_file_write(void *file, const void *data, size_t size);

/** A rojson_read_fn whose context is a FILE pointer. */
ROJSON_API size_t rojson_file_read(void *file, void *data, size_t size);

/** Writes a sequence of records in blocks, without keeping all of them in memory. */
typedef struct rojson_stream_writer rojson_stream_writer;

/** Starts a sequence. append continues one that already exists and does not write the signature again. */
ROJSON_API rojson_stream_writer *rojson_stream_writer_new(rojson_write_fn write, void *context, bool append,
                                                          const rojson_write_options *options, rojson_error *error);

/** Adds a copy of a record. A block is written every 1000 records. */
ROJSON_API bool rojson_stream_writer_add(rojson_stream_writer *writer, const rojson_value *record,
                                         rojson_error *error);

/** Writes the records that are still waiting. Call it before rojson_stream_writer_free. */
ROJSON_API bool rojson_stream_writer_flush(rojson_stream_writer *writer, rojson_error *error);

/** Frees a writer. Records that were not flushed are lost. Accepts NULL. */
ROJSON_API void rojson_stream_writer_free(rojson_stream_writer *writer);

/** Reads a sequence of records with one block in memory at a time. */
typedef struct rojson_stream_reader rojson_stream_reader;

/**
 * Starts reading a sequence.
 *
 * The limits are applied to each block, and a block larger than max_bytes, or than 1 GiB when it is not set, is
 * refused. The names in options are copied.
 */
ROJSON_API rojson_stream_reader *rojson_stream_reader_new(rojson_read_fn read, void *context,
                                                          const rojson_parse_options *options, rojson_error *error);

/**
 * The next record, valid until the next call.
 *
 * Returns NULL at the end, with ROJSON_OK in error, or on failure, with the reason in error.
 */
ROJSON_API const rojson_value *rojson_stream_reader_next(rojson_stream_reader *reader, rojson_error *error);

/** Frees a reader. Accepts NULL. */
ROJSON_API void rojson_stream_reader_free(rojson_stream_reader *reader);

#ifdef __cplusplus
}
#endif

#endif
