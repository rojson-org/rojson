#include <rojson.hpp>

int main()
{
    const rojson::value order = {{"id", 1}, {"tags", {"a", "b"}}};
    return rojson::decode(rojson::encode(order)) == order ? 0 : 1;
}
