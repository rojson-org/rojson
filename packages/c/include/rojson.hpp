#ifndef ROJSON_HPP
#define ROJSON_HPP

#include "rojson.h"

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <initializer_list>
#include <istream>
#include <limits>
#include <map>
#include <memory>
#include <new>
#include <optional>
#include <ostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>
#include <variant>
#include <vector>

namespace rojson {

/// Version of the format this library reads and writes.
inline constexpr const char *format = ROJSON_FORMAT;

/// Media type of a ROJSON document in HTTP.
inline constexpr const char *content_type = ROJSON_CONTENT_TYPE;

/// Base of every exception of this library. Lack of memory throws std::bad_alloc.
class error : public std::runtime_error {
public:
    error(rojson_status status, const std::string &message) : std::runtime_error(message), status_(status) {}

    rojson_status status() const noexcept { return status_; }

private:
    rojson_status status_;
};

/// The content is invalid, corrupted or above the limits.
class decode_error : public error {
public:
    using error::error;
};

/// The value has no representation in ROJSON, such as text that is not UTF-8.
class encode_error : public error {
public:
    using error::error;
};

/// The value does not have the requested type.
class type_error : public error {
public:
    explicit type_error(const std::string &message) : error(ROJSON_ERROR_USAGE, message) {}
};

/// The key or index does not exist, or the number does not fit in the requested type.
class out_of_range : public error {
public:
    explicit out_of_range(const std::string &message) : error(ROJSON_ERROR_USAGE, message) {}
};

/// Type of a value.
enum class type { null, boolean, integer, bigint, real, string, bytes, array, object };

class value;

/// Raw bytes, also the result of encode.
using bytes = std::vector<std::uint8_t>;
using array = std::vector<value>;
/// Members of an object, ordered by key.
using object = std::map<std::string, value, std::less<>>;

/// Integer of any size, up to 4300 decimal characters.
class bigint {
public:
    /// Throws out_of_range if the text is not a decimal integer without leading zeros.
    explicit bigint(std::string digits) : digits_(std::move(digits))
    {
        const std::size_t first = !digits_.empty() && digits_[0] == '-' ? 1 : 0;
        const bool valid = digits_.size() > first && digits_.size() <= 4300 &&
                           std::all_of(digits_.begin() + static_cast<std::ptrdiff_t>(first), digits_.end(),
                                       [](char c) { return c >= '0' && c <= '9'; });
        if (!valid || (digits_[first] == '0' && digits_.size() > 1)) {
            throw out_of_range("invalid integer");
        }
    }

    const std::string &digits() const noexcept { return digits_; }

    friend bool operator==(const bigint &a, const bigint &b) noexcept { return a.digits_ == b.digits_; }
    friend bool operator!=(const bigint &a, const bigint &b) noexcept { return !(a == b); }

private:
    std::string digits_;
};

namespace detail {

template <class T>
class box {
public:
    box() : held_(std::make_unique<T>()) {}
    explicit box(T held) : held_(std::make_unique<T>(std::move(held))) {}
    box(const box &other) : held_(std::make_unique<T>(*other.held_)) {}
    box(box &&other) noexcept = default;
    ~box() = default;

    box &operator=(const box &other)
    {
        if (this != &other) {
            held_ = std::make_unique<T>(*other.held_);
        }
        return *this;
    }

    box &operator=(box &&other) noexcept = default;

    const T &operator*() const noexcept { return *held_; }

    friend bool operator==(const box &a, const box &b) { return *a == *b; }

private:
    std::unique_ptr<T> held_;
};

class item;

template <class T, class = void>
struct has_to_value : std::false_type {};
template <class T>
struct has_to_value<T, std::void_t<decltype(to_value(std::declval<value &>(), std::declval<const T &>()))>>
    : std::true_type {};

template <class T, class = void>
struct has_from_value : std::false_type {};
template <class T>
struct has_from_value<T, std::void_t<decltype(from_value(std::declval<const value &>(), std::declval<T &>()))>>
    : std::true_type {};

template <class T>
struct is_optional : std::false_type {};
template <class T>
struct is_optional<std::optional<T>> : std::true_type {};

template <class T, class = void>
struct is_map : std::false_type {};
template <class T>
struct is_map<T, std::void_t<typename T::key_type, typename T::mapped_type, typename T::const_iterator>>
    : std::is_convertible<const typename T::key_type &, std::string_view> {};

template <class T, class = void>
struct is_range : std::false_type {};
template <class T>
struct is_range<T, std::void_t<typename T::value_type, typename T::const_iterator>> : std::true_type {};

template <class T, class = void>
struct has_push_back : std::false_type {};
template <class T>
struct has_push_back<
    T, std::void_t<decltype(std::declval<T &>().push_back(std::declval<typename T::value_type>()))>>
    : std::true_type {};

template <class T, class = void>
struct has_insert : std::false_type {};
template <class T>
struct has_insert<T, std::void_t<decltype(std::declval<T &>().insert(std::declval<typename T::value_type>()))>>
    : std::true_type {};

template <class T>
inline constexpr bool is_text = std::is_convertible_v<const T &, std::string_view> && !std::is_null_pointer_v<T>;

template <class T>
inline constexpr bool is_direct =
    std::is_same_v<T, value> || std::is_null_pointer_v<T> || std::is_arithmetic_v<T> || std::is_same_v<T, bytes> ||
    std::is_same_v<T, bigint> || std::is_same_v<T, array> || std::is_same_v<T, object> || is_text<T>;

template <class T, class = void>
struct is_encodable : std::bool_constant<is_direct<T> || has_to_value<T>::value> {};
template <class T>
struct is_encodable<std::optional<T>, void> : is_encodable<T> {};
template <class T>
struct is_encodable<T, std::enable_if_t<!is_direct<T> && !has_to_value<T>::value && is_map<T>::value>>
    : is_encodable<typename T::mapped_type> {};
template <class T>
struct is_encodable<
    T, std::enable_if_t<!is_direct<T> && !has_to_value<T>::value && !is_map<T>::value && is_range<T>::value>>
    : is_encodable<typename T::value_type> {};

template <class T>
using plain = std::remove_cv_t<std::remove_reference_t<T>>;

}

/**
 * Any value of the data model.
 *
 * @code
 * rojson::value order = {{"id", 1}, {"customer", {{"name", "Kelly"}}}, {"tags", {"a", "b"}}};
 * order["total"] = 59.9;
 * std::string name = order["customer"]["name"].get<std::string>();
 * @endcode
 */
class value {
public:
    value() noexcept = default;
    value(const value &other) = default;
    value(value &&other) noexcept : data_(std::move(other.data_)) { other.data_ = nullptr; }
    ~value() = default;

    value &operator=(const value &other)
    {
        value copy(other);
        return *this = std::move(copy);
    }

    value &operator=(value &&other) noexcept
    {
        storage taken = std::move(other.data_);
        other.data_ = nullptr;
        data_ = std::move(taken);
        return *this;
    }

    /// Converts numbers, text, bytes, containers, std::optional and types with to_value(value &, const T &).
    template <class T, std::enable_if_t<!std::is_same_v<detail::plain<T>, value> &&
                                            !std::is_same_v<detail::plain<T>, detail::item> &&
                                            detail::is_encodable<std::decay_t<T>>::value,
                                        int> = 0>
    value(T &&from)
    {
        assign(std::forward<T>(from));
    }

    /// An object if every item is a pair that starts with a text, an array otherwise.
    value(std::initializer_list<detail::item> items);

    /// An array, also when the items look like members of an object.
    static value make_array(std::initializer_list<detail::item> items = {});
    static value make_object() { return value(object()); }

    rojson::type type() const noexcept
    {
        constexpr rojson::type types[] = {rojson::type::null,   rojson::type::boolean, rojson::type::integer,
                                          rojson::type::real,   rojson::type::string,  rojson::type::bytes,
                                          rojson::type::bigint, rojson::type::array,   rojson::type::object};
        return types[data_.index()];
    }

    bool is_null() const noexcept { return holds<std::nullptr_t>(); }
    bool is_boolean() const noexcept { return holds<bool>(); }
    /// True for integers of any size.
    bool is_integer() const noexcept { return holds<std::int64_t>() || holds<detail::box<bigint>>(); }
    bool is_real() const noexcept { return holds<double>(); }
    bool is_string() const noexcept { return holds<std::string>(); }
    bool is_bytes() const noexcept { return holds<detail::box<bytes>>(); }
    bool is_array() const noexcept { return holds<array>(); }
    bool is_object() const noexcept { return holds<detail::box<object>>(); }

    /**
     * Converts to a number, text, bytes, container, std::optional or type with from_value(const value &, T &).
     *
     * Throws type_error if the types differ and out_of_range if an integer does not fit without loss.
     */
    template <class T>
    T get() const
    {
        if constexpr (std::is_same_v<T, value>) {
            return *this;
        } else {
            T out{};
            get_to(out);
            return out;
        }
    }

    template <class T>
    T &get_to(T &out) const;

    const std::string &as_string() const { return expect<std::string>("text"); }
    const bytes &as_bytes() const { return *expect<detail::box<bytes>>("bytes"); }
    const bigint &as_bigint() const { return *expect<detail::box<bigint>>("a big integer"); }
    const array &as_array() const { return expect<array>("an array"); }
    array &as_array() { return const_cast<array &>(std::as_const(*this).as_array()); }
    const object &as_object() const { return *expect<detail::box<object>>("an object"); }
    object &as_object() { return const_cast<object &>(std::as_const(*this).as_object()); }

    /// The member with this key. Creates it if it does not exist. A null value becomes an object.
    value &operator[](std::string_view key)
    {
        if (is_null()) {
            data_ = detail::box<object>();
        }
        object &members = as_object();
        const auto found = members.find(key);
        return found != members.end() ? found->second : members.emplace(std::string(key), value()).first->second;
    }

    const value &operator[](std::string_view key) const { return at(key); }
    value &operator[](std::size_t index) { return at(index); }
    const value &operator[](std::size_t index) const { return at(index); }

    /// The member with this key. Throws out_of_range if it does not exist.
    const value &at(std::string_view key) const
    {
        const value *found = find(key);
        if (found == nullptr) {
            throw out_of_range("no member with the key: " + std::string(key));
        }
        return *found;
    }

    value &at(std::string_view key) { return const_cast<value &>(std::as_const(*this).at(key)); }

    /// An item of an array. Throws out_of_range if it does not exist.
    const value &at(std::size_t index) const
    {
        const array &held = as_array();
        if (index >= held.size()) {
            throw out_of_range("index out of range");
        }
        return held[index];
    }

    value &at(std::size_t index) { return const_cast<value &>(std::as_const(*this).at(index)); }

    /// The member with this key, or nullptr. Throws type_error if the value is not an object.
    const value *find(std::string_view key) const
    {
        const object &members = as_object();
        const auto found = members.find(key);
        return found == members.end() ? nullptr : &found->second;
    }

    bool contains(std::string_view key) const { return is_object() && find(key) != nullptr; }

    /// The member with this key, or the fallback if it does not exist.
    template <class T>
    T value_or(std::string_view key, T fallback) const
    {
        const value *found = find(key);
        return found == nullptr ? std::move(fallback) : found->template get<T>();
    }

    /// Items of an array or members of an object. 0 for null and 1 for other types.
    std::size_t size() const noexcept
    {
        if (const auto *held = std::get_if<array>(&data_)) {
            return held->size();
        }
        if (const auto *members = std::get_if<detail::box<object>>(&data_)) {
            return (**members).size();
        }
        return is_null() ? 0 : 1;
    }

    bool empty() const noexcept { return size() == 0; }

    /// Adds an item. A null value becomes an array.
    void push_back(value added)
    {
        if (is_null()) {
            data_ = array();
        }
        as_array().push_back(std::move(added));
    }

    array::const_iterator begin() const { return as_array().begin(); }
    array::const_iterator end() const { return as_array().end(); }
    array::iterator begin() { return as_array().begin(); }
    array::iterator end() { return as_array().end(); }

    /// Members of an object, for use as: for (const auto &[key, member] : v.items())
    const object &items() const { return as_object(); }
    object &items() { return as_object(); }

    /// Equality of type and content: 1 and 1.0 are different.
    friend bool operator==(const value &a, const value &b) { return a.data_ == b.data_; }
    friend bool operator!=(const value &a, const value &b) { return !(a == b); }

private:
    using storage = std::variant<std::nullptr_t, bool, std::int64_t, double, std::string, detail::box<bytes>,
                                 detail::box<bigint>, array, detail::box<object>>;

    template <class T>
    bool holds() const noexcept
    {
        return std::holds_alternative<T>(data_);
    }

    template <class T>
    const T &expect(const char *name) const
    {
        const T *held = std::get_if<T>(&data_);
        if (held == nullptr) {
            throw type_error(std::string("the value is not ") + name);
        }
        return *held;
    }

    template <class T>
    void assign(T &&from);

    template <class T>
    T to_integer() const;

    template <class T>
    T to_real() const;

    storage data_;
};

namespace detail {

class item {
public:
    template <class T,
              std::enable_if_t<!std::is_same_v<plain<T>, item> && std::is_constructible_v<value, T &&>, int> = 0>
    item(T &&from) : held_(std::forward<T>(from))
    {
    }
    item(std::initializer_list<item> items) : held_(items) {}

    value take() const { return std::move(held_); }
    const value &peek() const noexcept { return held_; }

private:
    mutable value held_;
};

template <class T>
inline constexpr bool always_false = false;

}

inline value value::make_array(std::initializer_list<detail::item> items)
{
    array out;
    out.reserve(items.size());
    for (const detail::item &x : items) {
        out.push_back(x.take());
    }
    return value(std::move(out));
}

inline value::value(std::initializer_list<detail::item> items)
{
    const bool pairs = std::all_of(items.begin(), items.end(), [](const detail::item &x) {
        const value &v = x.peek();
        return v.is_array() && v.size() == 2 && v.as_array().front().is_string();
    });
    if (!pairs) {
        *this = make_array(items);
        return;
    }
    object members;
    for (const detail::item &x : items) {
        value pair = x.take();
        if (!members.emplace(pair.as_array().front().as_string(), std::move(pair.as_array().back())).second) {
            throw encode_error(ROJSON_ERROR_DUPLICATE_KEY, "duplicate key");
        }
    }
    data_ = detail::box<object>(std::move(members));
}

template <class T>
void value::assign(T &&from)
{
    using source = std::decay_t<T>;
    if constexpr (std::is_null_pointer_v<source>) {
        data_ = nullptr;
    } else if constexpr (std::is_same_v<source, bool>) {
        data_ = from;
    } else if constexpr (std::is_floating_point_v<source>) {
        data_ = static_cast<double>(from);
    } else if constexpr (std::is_arithmetic_v<source>) {
        if constexpr (std::is_unsigned_v<source> && sizeof(source) >= sizeof(std::int64_t)) {
            if (from > static_cast<source>(std::numeric_limits<std::int64_t>::max())) {
                data_ = detail::box<bigint>(bigint(std::to_string(from)));
                return;
            }
        }
        data_ = static_cast<std::int64_t>(from);
    } else if constexpr (std::is_same_v<source, bytes>) {
        data_ = detail::box<bytes>(std::forward<T>(from));
    } else if constexpr (std::is_same_v<source, bigint>) {
        data_ = detail::box<bigint>(std::forward<T>(from));
    } else if constexpr (std::is_same_v<source, array>) {
        data_ = std::forward<T>(from);
    } else if constexpr (std::is_same_v<source, object>) {
        data_ = detail::box<object>(std::forward<T>(from));
    } else if constexpr (std::is_same_v<source, std::string>) {
        data_ = std::forward<T>(from);
    } else if constexpr (detail::is_text<source>) {
        data_ = std::string(std::string_view(from));
    } else if constexpr (detail::is_optional<source>::value) {
        if (from.has_value()) {
            *this = value(*std::forward<T>(from));
        }
    } else if constexpr (detail::has_to_value<source>::value) {
        to_value(*this, from);
    } else if constexpr (detail::is_map<source>::value) {
        object members;
        for (const auto &[key, member] : from) {
            members.emplace(std::string_view(key), member);
        }
        data_ = detail::box<object>(std::move(members));
    } else {
        array items;
        for (auto &&element : from) {
            const typename source::value_type &x = element;
            items.emplace_back(x);
        }
        data_ = std::move(items);
    }
}

template <class T>
T value::to_integer() const
{
    if (const auto *held = std::get_if<detail::box<bigint>>(&data_)) {
        const std::string &digits = (**held).digits();
        if constexpr (std::is_unsigned_v<T> && sizeof(T) >= sizeof(std::uint64_t)) {
            if (digits[0] != '-' && digits.size() <= 20) {
                std::uint64_t x = 0;
                bool fits = true;
                for (const char c : digits) {
                    const auto digit = static_cast<std::uint64_t>(c - '0');
                    fits = fits && x <= (std::numeric_limits<std::uint64_t>::max() - digit) / 10;
                    x = x * 10 + digit;
                }
                if (fits) {
                    return static_cast<T>(x);
                }
            }
        }
        throw out_of_range("the integer does not fit in the requested type");
    }
    const std::int64_t x = expect<std::int64_t>("an integer");
    bool fits = false;
    if constexpr (std::is_unsigned_v<T>) {
        fits = x >= 0 && static_cast<std::uint64_t>(x) <= std::numeric_limits<T>::max();
    } else {
        fits = x >= std::numeric_limits<T>::min() && x <= std::numeric_limits<T>::max();
    }
    if (!fits) {
        throw out_of_range("the integer does not fit in the requested type");
    }
    return static_cast<T>(x);
}

template <class T>
T value::to_real() const
{
    if (const auto *x = std::get_if<double>(&data_)) {
        return static_cast<T>(*x);
    }
    if (holds<detail::box<bigint>>()) {
        throw out_of_range("the integer does not fit in the requested type");
    }
    const std::int64_t x = expect<std::int64_t>("a number");
    constexpr int digits = std::numeric_limits<T>::digits;
    if constexpr (digits < 63) {
        constexpr std::int64_t limit = std::int64_t{1} << digits;
        if (x < -limit || x > limit) {
            throw out_of_range("the integer does not fit in the requested type");
        }
    }
    return static_cast<T>(x);
}

template <class T>
T &value::get_to(T &out) const
{
    if constexpr (std::is_same_v<T, value>) {
        out = *this;
    } else if constexpr (std::is_same_v<T, bool>) {
        out = expect<bool>("a boolean");
    } else if constexpr (std::is_floating_point_v<T>) {
        out = to_real<T>();
    } else if constexpr (std::is_arithmetic_v<T>) {
        out = to_integer<T>();
    } else if constexpr (std::is_same_v<T, std::string>) {
        out = as_string();
    } else if constexpr (std::is_same_v<T, bytes>) {
        out = as_bytes();
    } else if constexpr (std::is_same_v<T, array>) {
        out = as_array();
    } else if constexpr (std::is_same_v<T, object>) {
        out = as_object();
    } else if constexpr (detail::is_optional<T>::value) {
        if (is_null()) {
            out.reset();
        } else {
            out = get<typename T::value_type>();
        }
    } else if constexpr (detail::has_from_value<T>::value) {
        from_value(*this, out);
    } else if constexpr (detail::is_map<T>::value) {
        out.clear();
        for (const auto &[key, member] : as_object()) {
            out.emplace(key, member.template get<typename T::mapped_type>());
        }
    } else if constexpr (detail::has_push_back<T>::value) {
        out.clear();
        for (const value &x : as_array()) {
            out.push_back(x.get<typename T::value_type>());
        }
    } else if constexpr (detail::has_insert<T>::value) {
        out.clear();
        for (const value &x : as_array()) {
            out.insert(x.get<typename T::value_type>());
        }
    } else if constexpr (detail::is_range<T>::value) {
        const array &from = as_array();
        if (from.size() != out.size()) {
            throw out_of_range("the array has another size");
        }
        auto next = from.begin();
        for (auto &x : out) {
            (next++)->get_to(x);
        }
    } else {
        static_assert(detail::always_false<T>, "define from_value(const rojson::value &, T &) next to T");
    }
    return out;
}

/// Options of encode.
struct encode_options {
    /// Compress when it makes the output smaller.
    bool compress = true;
    /// zlib level, from 1 to 9. 0 is the default level.
    int level = 0;
};

/// Options of decode.
struct decode_options {
    /// Names to open in the outermost object, or list of objects. All of them if not set.
    std::optional<std::vector<std::string>> fields = std::nullopt;
    /// Total of values that can be opened. 0 is not set: the limit is rojson_default_max_values of the size.
    std::uint64_t max_values = 0;
    /// Bytes that decompression can produce, and also bytes that can be copied to texts longer than 64 bytes, because
    /// a small document can repeat a large text. 0 is not set: the limit is rojson_default_max_bytes of the size.
    std::uint64_t max_bytes = 0;
};

namespace detail {

struct deleter {
    void operator()(rojson_doc *p) const noexcept { rojson_free(p); }
    void operator()(rojson_builder *p) const noexcept { rojson_builder_free(p); }
    void operator()(rojson_stream_writer *p) const noexcept { rojson_stream_writer_free(p); }
    void operator()(rojson_stream_reader *p) const noexcept { rojson_stream_reader_free(p); }
    void operator()(std::uint8_t *p) const noexcept { rojson_buffer_free(p, nullptr); }
};

template <class T>
using handle = std::unique_ptr<T, deleter>;

template <class Error>
[[noreturn]] void raise(const rojson_error &problem)
{
    if (problem.status == ROJSON_ERROR_MEMORY) {
        throw std::bad_alloc();
    }
    throw Error(problem.status, problem.message);
}

inline bool add(rojson_builder *builder, const value &from)
{
    switch (from.type()) {
    case type::null:
        return rojson_add_null(builder);
    case type::boolean:
        return rojson_add_bool(builder, from.get<bool>());
    case type::integer:
        return rojson_add_int64(builder, from.get<std::int64_t>());
    case type::bigint:
        return rojson_add_bigint(builder, from.as_bigint().digits().data(), from.as_bigint().digits().size());
    case type::real:
        return rojson_add_double(builder, from.get<double>());
    case type::string:
        return rojson_add_string_n(builder, from.as_string().data(), from.as_string().size());
    case type::bytes:
        return rojson_add_bytes(builder, from.as_bytes().data(), from.as_bytes().size());
    case type::array:
        return rojson_begin_array(builder) &&
               std::all_of(from.begin(), from.end(), [&](const value &x) { return add(builder, x); }) &&
               rojson_end(builder);
    default:
        return rojson_begin_object(builder) &&
               std::all_of(from.items().begin(), from.items().end(),
                           [&](const auto &member) {
                               return rojson_key_n(builder, member.first.data(), member.first.size()) &&
                                      add(builder, member.second);
                           }) &&
               rojson_end(builder);
    }
}

inline handle<rojson_builder> build(const value &from)
{
    handle<rojson_builder> builder(rojson_builder_new(nullptr));
    if (builder == nullptr) {
        throw std::bad_alloc();
    }
    rojson_builder_borrow(builder.get(), true);
    add(builder.get(), from);
    return builder;
}

inline rojson_write_options to_c(const encode_options &options)
{
    rojson_write_options out{};
    out.compression = options.compress ? options.level : ROJSON_COMPRESSION_OFF;
    return out;
}

class c_options {
public:
    explicit c_options(const decode_options &options) : options_{}
    {
        options_.max_values = options.max_values;
        options_.max_bytes = options.max_bytes;
        if (options.fields.has_value()) {
            names_.reserve(options.fields->size() + 1);
            for (const std::string &name : *options.fields) {
                if (name.find('\0') != std::string::npos) {
                    throw decode_error(ROJSON_ERROR_USAGE, "a field name contains a zero");
                }
                names_.push_back(name.c_str());
            }
            names_.push_back(nullptr);
            options_.fields = names_.data();
            options_.field_count = names_.size() - 1;
        }
    }

    c_options(const c_options &) = delete;
    c_options &operator=(const c_options &) = delete;

    const rojson_parse_options *get() const noexcept { return &options_; }

private:
    std::vector<const char *> names_;
    rojson_parse_options options_;
};

class converter {
public:
    explicit converter(std::uint64_t limit) noexcept : left_(limit) {}

    value read(const rojson_value *from)
    {
        const std::size_t size = rojson_size(from);
        bool boolean = false;
        std::int64_t integer = 0;
        double number = 0;
        switch (rojson_type_of(from)) {
        case ROJSON_BOOL:
            rojson_as_bool(from, &boolean);
            return value(boolean);
        case ROJSON_INT:
            rojson_as_int64(from, &integer);
            return value(integer);
        case ROJSON_DOUBLE:
            rojson_as_double(from, &number);
            return value(number);
        case ROJSON_BIGINT:
            return value(bigint(text(rojson_as_bigint(from, nullptr), size)));
        case ROJSON_STRING:
            return value(text(rojson_as_string(from, nullptr), size));
        case ROJSON_BYTES: {
            charge(size);
            const auto *data = static_cast<const std::uint8_t *>(rojson_as_bytes(from, nullptr));
            return value(bytes(data, data + size));
        }
        case ROJSON_ARRAY: {
            array items;
            items.reserve(size);
            for (std::size_t i = 0; i < size; i++) {
                items.push_back(read(rojson_at(from, i)));
            }
            return value(std::move(items));
        }
        case ROJSON_OBJECT: {
            object members;
            for (std::size_t i = 0; i < size; i++) {
                const char *key = nullptr;
                std::size_t key_size = 0;
                const rojson_value *member = rojson_member(from, i, &key, &key_size);
                std::string name = text(key, key_size);
                members.emplace(std::move(name), read(member));
            }
            return value(std::move(members));
        }
        default:
            return value();
        }
    }

private:
    void charge(std::size_t size)
    {
        constexpr std::size_t short_text = 64;
        if (size <= short_text) {
            return;
        }
        if (size > left_) {
            throw decode_error(ROJSON_ERROR_LIMIT, "the texts pass the limit of bytes");
        }
        left_ -= size;
    }

    std::string text(const char *data, std::size_t size)
    {
        charge(size);
        return std::string(data, size);
    }

    std::uint64_t left_;
};

}

/// Converts a value, or any type that rojson::value accepts, to a ROJSON document. Throws encode_error.
inline bytes encode(const value &from, const encode_options &options = {})
{
    const detail::handle<rojson_builder> builder = detail::build(from);
    const rojson_write_options chosen = detail::to_c(options);
    rojson_error problem{};
    std::size_t size = 0;
    const detail::handle<std::uint8_t> data(rojson_builder_write(builder.get(), &chosen, &size, &problem));
    if (data == nullptr) {
        detail::raise<encode_error>(problem);
    }
    return bytes(data.get(), data.get() + size);
}

/// Opens a ROJSON document as T, by default rojson::value. Throws decode_error.
template <class T = value>
T decode(const void *data, std::size_t size, const decode_options &options = {})
{
    const detail::c_options chosen(options);
    rojson_error problem{};
    detail::handle<rojson_doc> doc(rojson_parse(data == nullptr ? "" : data, size, chosen.get(), &problem));
    if (doc == nullptr) {
        detail::raise<decode_error>(problem);
    }
    detail::converter from(options.max_bytes == 0 ? rojson_default_max_bytes(size) : options.max_bytes);
    value out = from.read(rojson_root(doc.get()));
    doc.reset();
    if constexpr (std::is_same_v<T, value>) {
        return out;
    } else {
        return out.template get<T>();
    }
}

/// Opens a document held in std::vector, std::string or any container of bytes with data and size.
template <class T = value, class Buffer,
          std::enable_if_t<sizeof(*std::declval<const Buffer &>().data()) == 1 &&
                               std::is_convertible_v<decltype(std::declval<const Buffer &>().size()), std::size_t>,
                           int> = 0>
T decode(const Buffer &buffer, const decode_options &options = {})
{
    return decode<T>(static_cast<const void *>(buffer.data()), buffer.size(), options);
}

/// Writes a sequence of records in blocks of 1000.
class stream_writer {
public:
    /// The stream must outlive the writer. append continues a sequence that already exists.
    explicit stream_writer(std::ostream &out, bool append = false, const encode_options &options = {})
    {
        const rojson_write_options chosen = detail::to_c(options);
        rojson_error problem{};
        writer_.reset(rojson_stream_writer_new(&stream_writer::send, &out, append, &chosen, &problem));
        if (writer_ == nullptr) {
            detail::raise<encode_error>(problem);
        }
    }

    stream_writer(stream_writer &&) noexcept = default;
    stream_writer &operator=(stream_writer &&) = delete;

    /// Writes the records that are still waiting and ignores errors. Call flush to see them.
    ~stream_writer()
    {
        if (writer_ != nullptr) {
            rojson_stream_writer_flush(writer_.get(), nullptr);
        }
    }

    void write(const value &record)
    {
        const detail::handle<rojson_builder> builder = detail::build(record);
        rojson_error problem{};
        const detail::handle<rojson_doc> doc(rojson_builder_finish(builder.get(), &problem));
        if (doc == nullptr || !rojson_stream_writer_add(writer_.get(), rojson_root(doc.get()), &problem)) {
            detail::raise<encode_error>(problem);
        }
    }

    void flush()
    {
        rojson_error problem{};
        if (!rojson_stream_writer_flush(writer_.get(), &problem)) {
            detail::raise<encode_error>(problem);
        }
    }

private:
    static bool send(void *context, const void *data, std::size_t size) noexcept
    {
        try {
            auto &out = *static_cast<std::ostream *>(context);
            out.write(static_cast<const char *>(data), static_cast<std::streamsize>(size));
            return out.good();
        } catch (...) {
            return false;
        }
    }

    detail::handle<rojson_stream_writer> writer_;
};

/**
 * Reads a sequence of records with one block in memory at a time.
 *
 * @code
 * rojson::stream_reader reader(file);
 * while (auto record = reader.next()) { ... }
 * @endcode
 */
class stream_reader {
public:
    /// The stream must outlive the reader. The limits are applied to each block.
    explicit stream_reader(std::istream &in, const decode_options &options = {})
        : source_(std::make_unique<source>(source{&in, 0})), max_bytes_(options.max_bytes)
    {
        const detail::c_options chosen(options);
        rojson_error problem{};
        reader_.reset(rojson_stream_reader_new(&stream_reader::receive, source_.get(), chosen.get(), &problem));
        if (reader_ == nullptr) {
            detail::raise<decode_error>(problem);
        }
    }

    /// The next record as T, or std::nullopt at the end. Throws decode_error.
    template <class T = value>
    std::optional<T> next()
    {
        rojson_error problem{};
        source_->received = 0;
        const rojson_value *record = rojson_stream_reader_next(reader_.get(), &problem);
        if (record == nullptr) {
            if (problem.status != ROJSON_OK) {
                detail::raise<decode_error>(problem);
            }
            return std::nullopt;
        }
        if (source_->received > 0) {
            converter_ = detail::converter(max_bytes_ == 0 ? rojson_default_max_bytes(source_->received) : max_bytes_);
        }
        return converter_.read(record).template get<T>();
    }

private:
    struct source {
        std::istream *in;
        std::size_t received;
    };

    static std::size_t receive(void *context, void *data, std::size_t size) noexcept
    {
        try {
            auto &from = *static_cast<source *>(context);
            from.in->read(static_cast<char *>(data), static_cast<std::streamsize>(size));
            const auto count = static_cast<std::size_t>(from.in->gcount());
            from.received += count;
            return from.in->bad() ? SIZE_MAX : count;
        } catch (...) {
            return SIZE_MAX;
        }
    }

    std::unique_ptr<source> source_;
    std::uint64_t max_bytes_;
    detail::converter converter_{0};
    detail::handle<rojson_stream_reader> reader_;
};

namespace detail {

template <class T>
void read_member(const value &from, std::string_view key, T &out)
{
    if constexpr (is_optional<T>::value) {
        const value *found = from.find(key);
        if (found == nullptr) {
            out.reset();
        } else {
            found->get_to(out);
        }
    } else {
        from.at(key).get_to(out);
    }
}

}

}

#define ROJSON_DETAIL_EXPAND(x) x
#define ROJSON_DETAIL_EACH_1(m, x) m(x)
#define ROJSON_DETAIL_EACH_2(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_1(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_3(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_2(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_4(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_3(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_5(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_4(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_6(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_5(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_7(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_6(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_8(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_7(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_9(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_8(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_10(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_9(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_11(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_10(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_12(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_11(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_13(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_12(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_14(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_13(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_15(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_14(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_16(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_15(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_17(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_16(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_18(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_17(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_19(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_18(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_20(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_19(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_21(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_20(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_22(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_21(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_23(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_22(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_24(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_23(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_25(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_24(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_26(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_25(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_27(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_26(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_28(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_27(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_29(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_28(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_30(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_29(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_31(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_30(m, __VA_ARGS__))
#define ROJSON_DETAIL_EACH_32(m, x, ...) m(x) ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_EACH_31(m, __VA_ARGS__))
#define ROJSON_DETAIL_PICK( \
    a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24, \
    a25, a26, a27, a28, a29, a30, a31, a32, name, ...) \
    name
#define ROJSON_DETAIL_EACH(m, ...) \
    ROJSON_DETAIL_EXPAND(ROJSON_DETAIL_PICK(__VA_ARGS__, ROJSON_DETAIL_EACH_32, ROJSON_DETAIL_EACH_31, \
    ROJSON_DETAIL_EACH_30, ROJSON_DETAIL_EACH_29, ROJSON_DETAIL_EACH_28, ROJSON_DETAIL_EACH_27, \
    ROJSON_DETAIL_EACH_26, ROJSON_DETAIL_EACH_25, ROJSON_DETAIL_EACH_24, ROJSON_DETAIL_EACH_23, \
    ROJSON_DETAIL_EACH_22, ROJSON_DETAIL_EACH_21, ROJSON_DETAIL_EACH_20, ROJSON_DETAIL_EACH_19, \
    ROJSON_DETAIL_EACH_18, ROJSON_DETAIL_EACH_17, ROJSON_DETAIL_EACH_16, ROJSON_DETAIL_EACH_15, \
    ROJSON_DETAIL_EACH_14, ROJSON_DETAIL_EACH_13, ROJSON_DETAIL_EACH_12, ROJSON_DETAIL_EACH_11, \
    ROJSON_DETAIL_EACH_10, ROJSON_DETAIL_EACH_9, ROJSON_DETAIL_EACH_8, ROJSON_DETAIL_EACH_7, ROJSON_DETAIL_EACH_6, \
    ROJSON_DETAIL_EACH_5, ROJSON_DETAIL_EACH_4, ROJSON_DETAIL_EACH_3, ROJSON_DETAIL_EACH_2, ROJSON_DETAIL_EACH_1, \
    0)(m, __VA_ARGS__))
#define ROJSON_DETAIL_WRITE(member) rojson_out_[#member] = rojson_in_.member;
#define ROJSON_DETAIL_READ(member) ::rojson::detail::read_member(rojson_in_, #member, rojson_out_.member);

/**
 * Defines to_value and from_value for a structure, with up to 32 public members of the same names as the keys.
 *
 * Use it in the namespace of the structure. A missing key throws out_of_range, except for std::optional members.
 *
 * @code
 * struct order { std::int64_t id; std::string customer; };
 * ROJSON_DEFINE_TYPE(order, id, customer)
 * @endcode
 */
#define ROJSON_DEFINE_TYPE(Type, ...) \
    inline void to_value(::rojson::value &rojson_out_, const Type &rojson_in_) \
    { \
        rojson_out_ = ::rojson::value::make_object(); \
        ROJSON_DETAIL_EACH(ROJSON_DETAIL_WRITE, __VA_ARGS__) \
    } \
    inline void from_value(const ::rojson::value &rojson_in_, Type &rojson_out_) \
    { \
        ROJSON_DETAIL_EACH(ROJSON_DETAIL_READ, __VA_ARGS__) \
    }

#endif
