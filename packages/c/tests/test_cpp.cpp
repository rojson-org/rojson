#include "rojson.hpp"

#include <array>
#include <cmath>
#include <iostream>
#include <list>
#include <set>
#include <sstream>
#include <thread>
#include <unordered_map>

namespace shop {

struct customer {
    std::string name;
    std::optional<std::string> city;
};

struct order {
    std::int64_t id = 0;
    customer buyer;
    std::vector<double> prices;
    std::optional<std::string> note;
    std::uint8_t priority = 0;
};

ROJSON_DEFINE_TYPE(customer, name, city)
ROJSON_DEFINE_TYPE(order, id, buyer, prices, note, priority)

enum class status { open, closed };

void to_value(rojson::value &out, const status &in)
{
    out = in == status::open ? "open" : "closed";
}

void from_value(const rojson::value &in, status &out)
{
    out = in.as_string() == "open" ? status::open : status::closed;
}

}

namespace {

int failures = 0;

void check(bool passed, const char *expression, int line)
{
    if (!passed) {
        std::cerr << "test_cpp.cpp:" << line << ": " << expression << '\n';
        failures++;
    }
}

template <class Error, class Function>
void check_throws(Function function, int line)
{
    try {
        function();
    } catch (const Error &) {
        return;
    } catch (const std::exception &unexpected) {
        std::cerr << "unexpected exception: " << unexpected.what() << '\n';
    }
    check(false, "expected an exception", line);
}

#define CHECK(...) check(static_cast<bool>(__VA_ARGS__), #__VA_ARGS__, __LINE__)
#define CHECK_THROWS(error, ...) check_throws<error>([&] { static_cast<void>(__VA_ARGS__); }, __LINE__)

void test_literals()
{
    const rojson::value v = {{"id", 1},
                             {"customer", {{"name", "Kelly"}, {"vip", true}}},
                             {"tags", {"a", "b", "c"}},
                             {"total", 59.9},
                             {"none", nullptr}};
    CHECK(v.is_object() && v.size() == 5);
    CHECK(v["customer"]["name"].get<std::string>() == "Kelly");
    CHECK(v["tags"].is_array() && v["tags"][1].as_string() == "b");
    CHECK(v["none"].is_null() && v["total"].is_real() && v["id"].is_integer());
    CHECK(rojson::decode(rojson::encode(v)) == v);
    CHECK(rojson::value({1, 2, 3}).size() == 3);
    CHECK(rojson::value::make_array({{"a", 1}}).is_array());
    CHECK(v.value_or("missing", 7) == 7 && v.value_or("id", 7) == 1);
    CHECK(v.contains("id") && !v.contains("x") && !rojson::value(1).contains("x"));
    CHECK_THROWS(rojson::out_of_range, v["missing"]);
    CHECK_THROWS(rojson::out_of_range, v["tags"].at(3));
    CHECK_THROWS(rojson::type_error, v["id"].get<std::string>());
    CHECK_THROWS(rojson::type_error, v["total"].get<int>());
    CHECK_THROWS(rojson::encode_error, rojson::value({{"a", 1}, {"a", 2}}));
}

void test_changes()
{
    rojson::value v;
    v["list"].push_back(1);
    v["list"].push_back("two");
    v["object"]["x"] = 2.5;
    rojson::value copy = v;
    copy["object"]["x"] = 3;
    CHECK(v["object"]["x"] == 2.5 && copy["object"]["x"] == 3);
    rojson::value moved = std::move(copy);
    CHECK(moved["list"].size() == 2);
    moved = moved["object"];
    CHECK(moved.size() == 1);
    moved = std::move(moved["x"]);
    CHECK(moved == 3);
    std::size_t count = 0;
    for (const auto &[key, item] : v.items()) {
        count += key.size() + item.size();
    }
    CHECK(count == 13);
    for (rojson::value &item : v["list"]) {
        item = nullptr;
    }
    CHECK(v["list"][0].is_null());
    CHECK(rojson::value(1) != rojson::value(1.0));
}

void test_numbers()
{
    const std::uint64_t large = std::numeric_limits<std::uint64_t>::max();
    const std::int64_t smallest = std::numeric_limits<std::int64_t>::min();
    const char *digits = "123456789012345678901234567890";
    const rojson::value v = {large, smallest, 300, -1, std::int64_t{9007199254740993}, rojson::bigint(digits)};
    const rojson::value back = rojson::decode(rojson::encode(v));
    CHECK(back == v);
    CHECK(back[0].get<std::uint64_t>() == large);
    CHECK(back[1].get<std::int64_t>() == smallest);
    CHECK(back[5].as_bigint().digits() == digits);
    CHECK_THROWS(rojson::out_of_range, back[0].get<std::int64_t>());
    CHECK_THROWS(rojson::out_of_range, back[2].get<std::uint8_t>());
    CHECK_THROWS(rojson::out_of_range, back[3].get<unsigned>());
    CHECK_THROWS(rojson::out_of_range, back[4].get<double>());
    CHECK_THROWS(rojson::out_of_range, back[5].get<std::uint64_t>());
    CHECK_THROWS(rojson::out_of_range, rojson::bigint("012"));
    CHECK_THROWS(rojson::out_of_range, rojson::bigint(std::string(4301, '9')));
    CHECK(back[2].get<double>() == 300.0 && back[2].get<float>() == 300.0f);
    const double infinity = std::numeric_limits<double>::infinity();
    const rojson::value odd = rojson::decode(rojson::encode({std::nan(""), infinity, -0.0}));
    CHECK(std::isnan(odd[0].get<double>()) && odd[1] == infinity && std::signbit(odd[2].get<double>()));
}

void test_types()
{
    const std::vector<shop::order> orders = {{1, {"Kelly", "Zürich"}, {59.9, 1.5}, "fast", 3},
                                             {2, {"Lucas", std::nullopt}, {}, std::nullopt, 0}};
    const rojson::bytes data = rojson::encode(orders);
    const auto back = rojson::decode<std::vector<shop::order>>(data);
    CHECK(back.size() == 2 && back[0].buyer.city == "Zürich" && !back[1].buyer.city.has_value());
    CHECK(back[0].prices == orders[0].prices && back[0].note == "fast" && back[0].priority == 3);
    rojson::value v = rojson::decode(data);
    v[0].as_object().erase("note");
    CHECK(!v[0].get<shop::order>().note.has_value());
    v[0].as_object().erase("id");
    v[0]["ID"] = 1;
    CHECK_THROWS(rojson::out_of_range, v[0].get<shop::order>());
    v[1]["priority"] = 256;
    CHECK_THROWS(rojson::out_of_range, v[1].get<shop::order>());

    const std::map<std::string, std::list<int>> lists = {{"a", {1, 2}}, {"b", {}}};
    CHECK(rojson::decode<std::map<std::string, std::list<int>>>(rojson::encode(lists)) == lists);
    const std::unordered_map<std::string, bool> flags = {{"x", true}};
    CHECK(rojson::decode<std::unordered_map<std::string, bool>>(rojson::encode(flags)) == flags);
    CHECK(rojson::value(std::vector<bool>{true, false}).get<std::vector<bool>>() == std::vector<bool>{true, false});
    CHECK(rojson::value(std::set<std::string>{"b", "a"}).get<std::set<std::string>>().size() == 2);
    CHECK(rojson::value({1, 2, 3}).get<std::array<int, 3>>()[2] == 3);
    CHECK_THROWS(rojson::out_of_range, rojson::value({1, 2}).get<std::array<int, 3>>());
    CHECK(rojson::value(shop::status::closed).get<shop::status>() == shop::status::closed);
    CHECK(rojson::value(std::optional<int>()).is_null() && rojson::value(std::optional<int>(4)) == 4);
    const rojson::bytes raw = {0, 255, 7};
    CHECK(rojson::value(raw).is_bytes() && rojson::decode(rojson::encode(raw)).as_bytes() == raw);
    CHECK(!std::is_constructible_v<rojson::value, std::ostream &>);
}

void test_options()
{
    rojson::value rows;
    for (int i = 0; i < 5000; i++) {
        rows.push_back({{"id", i}, {"text", "row " + std::to_string(i % 9)}, {"v", i / 4.0}});
    }
    const rojson::bytes data = rojson::encode(rows);
    const rojson::bytes open = rojson::encode(rows, {false, 0});
    CHECK(data.size() < open.size() && rojson::decode(open) == rows);
    rojson::decode_options options;
    options.fields = {"id"};
    const rojson::value ids = rojson::decode(data, options);
    CHECK(ids.size() == 5000 && ids[7].size() == 1 && ids[7]["id"] == 7);
    options.fields = std::vector<std::string>();
    CHECK(rojson::decode(data, options)[0].empty());
    rojson::decode_options tight;
    tight.max_values = 100;
    CHECK_THROWS(rojson::decode_error, rojson::decode(data, tight));
    CHECK(rojson::decode(std::string(data.begin(), data.end())) == rows);
    CHECK_THROWS(rojson::decode_error, rojson::decode(std::string("{}")));
    CHECK_THROWS(rojson::decode_error, rojson::decode(rojson::bytes()));
    CHECK_THROWS(rojson::encode_error, rojson::encode("\xff"));
    CHECK_THROWS(rojson::encode_error, rojson::encode({{"\xff", 1}}));
    CHECK_THROWS(std::runtime_error, rojson::decode(nullptr, 0));
    rojson::value deep;
    for (int i = 0; i < 200; i++) {
        rojson::value outer = rojson::value::make_array();
        outer.push_back(std::move(deep));
        deep = std::move(outer);
    }
    CHECK_THROWS(rojson::encode_error, rojson::encode(deep));
}

void test_repeated_text()
{
    const std::string large(100000, 'x');
    rojson::value rows;
    for (int i = 0; i < 2000; i++) {
        rows.push_back(i % 2 == 0 ? large : large + "y");
    }
    const rojson::bytes data = rojson::encode(rows);
    CHECK(data.size() < 1000);
    CHECK_THROWS(rojson::decode_error, rojson::decode(data));
    rojson::decode_options trusted;
    trusted.max_bytes = 1 << 30;
    CHECK(rojson::decode(data, trusted) == rows);
}

void test_streams()
{
    std::stringstream file;
    {
        rojson::stream_writer writer(file);
        for (int i = 0; i < 2500; i++) {
            writer.write({{"id", i}, {"text", "row"}});
        }
    }
    {
        rojson::stream_writer writer(file, true);
        writer.write({{"id", 2500}});
        writer.flush();
    }
    const std::string content = file.str();
    rojson::stream_reader reader(file);
    int count = 0;
    while (auto record = reader.next()) {
        CHECK((*record)["id"] == count);
        count++;
    }
    CHECK(count == 2501);
    std::istringstream cut(content.substr(0, content.size() - 1));
    rojson::stream_reader truncated(cut);
    CHECK_THROWS(rojson::decode_error, [&] {
        while (truncated.next()) {
        }
    }());
    std::istringstream other("ROJ");
    CHECK_THROWS(rojson::decode_error, rojson::stream_reader(other));
}

void test_threads()
{
    const rojson::value rows = {{{"id", 1}, {"text", "a"}}, {{"id", 2}, {"text", "b"}}};
    const rojson::bytes data = rojson::encode(rows);
    std::vector<std::thread> threads;
    std::array<bool, 8> results{};
    for (bool &result : results) {
        threads.emplace_back([&] {
            result = true;
            for (int i = 0; i < 500; i++) {
                result = result && rojson::decode(data) == rows && rojson::encode(rows) == data;
            }
        });
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    for (const bool result : results) {
        CHECK(result);
    }
}

}

int main()
{
    test_literals();
    test_changes();
    test_numbers();
    test_types();
    test_options();
    test_repeated_text();
    test_streams();
    test_threads();
    if (failures > 0) {
        return 1;
    }
    std::cout << "OK: C++ API\n";
    return 0;
}
