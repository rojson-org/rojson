#include "rojson.hpp"

#include <cstdlib>
#include <zlib.h>

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t *data, std::size_t size);

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t *data, std::size_t size)
{
    if (size == 0) {
        return 0;
    }
    rojson::bytes input = {'R', 'O', 'J', static_cast<std::uint8_t>((data[0] & 2) != 0 ? 0x85 : 5)};
    input.insert(input.end(), data + 1, data + size);
    const uLong crc = crc32(0, input.data(), static_cast<uInt>(input.size()));
    for (unsigned i = 0; i < 4; i++) {
        input.push_back(static_cast<std::uint8_t>(crc >> (8 * i)));
    }
    rojson::decode_options options;
    options.max_values = 20000;
    options.max_bytes = 1 << 20;
    rojson::value value;
    try {
        value = rojson::decode(input, options);
    } catch (const rojson::decode_error &) {
        return 0;
    }
    rojson::bytes encoded;
    try {
        encoded = rojson::encode(value, {(data[0] & 1) != 0, 1});
    } catch (const rojson::encode_error &error) {
        if (error.status() != ROJSON_ERROR_DEPTH) {
            std::abort();
        }
        return 0;
    }
    options.max_values = 10000000;
    options.max_bytes = 1 << 30;
    if (rojson::encode(rojson::decode(encoded, options), {(data[0] & 1) != 0, 1}) != encoded) {
        std::abort();
    }
    return 0;
}
