# ROJSON for C and C++

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires C11 or C++17, and `zlib`.

```cmake
find_package(rojson 0.5 REQUIRED)
target_link_libraries(shop PRIVATE rojson::rojson)
```

## C++

```cpp
#include <rojson.hpp>

struct order {
    std::int64_t id;
    std::string customer;
};
ROJSON_DEFINE_TYPE(order, id, customer)

rojson::bytes data = rojson::encode(std::vector<order>{{1, "Kelly"}, {2, "Lucas"}});

rojson::value orders = rojson::decode(data);
std::string customer = orders[0]["customer"].get<std::string>();

auto list = rojson::decode<std::vector<order>>(data);

rojson::decode_options options;
options.fields = {"id"};
rojson::value ids = rojson::decode(data, options);
```

- Bytes, such as images: `rojson::bytes`. Text must be UTF-8.
- Integers beyond 64 bits: `rojson::bigint`. A number that does not fit in the requested type throws `rojson::out_of_range`.
- Other types: `to_value` and `from_value` in the namespace of the type.
- Streaming: `rojson::stream_writer` and `rojson::stream_reader`.
- Errors: `rojson::error`, derived from `std::runtime_error`.

## C

```c
#include <rojson.h>

rojson_error error;
rojson_doc *doc = rojson_parse(data, size, NULL, &error);
if (doc == NULL) {
    fprintf(stderr, "%s\n", error.message);
    return 1;
}
const rojson_value *order = rojson_at(rojson_root(doc), 0);
const char *customer = rojson_as_string(rojson_get(order, "customer"), NULL);
puts(customer != NULL ? customer : "no customer");
rojson_free(doc);
```

- Values belong to the document and are valid until `rojson_free`. Several threads can read the same document.
- To write: `rojson_builder_new`, `rojson_begin_object`, `rojson_key`, `rojson_add_string` and `rojson_builder_write`.
- Streaming: `rojson_stream_writer_new` and `rojson_stream_reader_new`.
- Custom allocator: `rojson_allocator`, in the read and write options.

## Limits

Without `max_values` and `max_bytes`, the limits depend on the size of the input. Very repetitive data can exceed them: in that case, set a higher limit.

## Building and testing

```sh
cmake -S . -B build
cmake --build build
ctest --test-dir build
```

With sanitizers: `-DROJSON_SANITIZE=address,undefined`. Fuzzing, with Clang: `-DROJSON_SANITIZE=address,undefined,fuzzer-no-link -DROJSON_BUILD_FUZZERS=ON`.

Recipes for vcpkg and Conan: [packaging](https://github.com/rojson-org/rojson/tree/main/packages/c/packaging).

## License

[MIT](LICENSE)
