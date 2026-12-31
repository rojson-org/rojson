#include <curl/curl.h>
#include <rojson.hpp>

#include <cstdint>
#include <cstdlib>
#include <exception>
#include <iostream>
#include <memory>
#include <new>
#include <stdexcept>
#include <string>

namespace {

const std::string url = "http://localhost:8000/orders";
const std::string content_type = rojson::content_type;

struct cleanup {
    void operator()(CURL *session) const noexcept { curl_easy_cleanup(session); }
    void operator()(curl_slist *list) const noexcept { curl_slist_free_all(list); }
};

std::size_t store(char *data, std::size_t, std::size_t size, void *destination) noexcept
{
    try {
        auto &bytes = *static_cast<rojson::bytes *>(destination);
        bytes.insert(bytes.end(), data, data + size);
        return size;
    } catch (const std::exception &) {
        return 0;
    }
}

rojson::value request(CURL *session, const std::string &header, const rojson::bytes *body = nullptr)
{
    const std::unique_ptr<curl_slist, cleanup> headers(curl_slist_append(nullptr, header.c_str()));
    if (headers == nullptr) {
        throw std::bad_alloc();
    }
    rojson::bytes response;
    curl_easy_reset(session);
    curl_easy_setopt(session, CURLOPT_URL, url.c_str());
    curl_easy_setopt(session, CURLOPT_HTTPHEADER, headers.get());
    curl_easy_setopt(session, CURLOPT_FAILONERROR, 1L);
    curl_easy_setopt(session, CURLOPT_TIMEOUT, 30L);
    curl_easy_setopt(session, CURLOPT_WRITEFUNCTION, store);
    curl_easy_setopt(session, CURLOPT_WRITEDATA, &response);
    if (body != nullptr) {
        curl_easy_setopt(session, CURLOPT_POSTFIELDSIZE_LARGE, static_cast<curl_off_t>(body->size()));
        curl_easy_setopt(session, CURLOPT_POSTFIELDS, body->data());
    }
    const CURLcode result = curl_easy_perform(session);
    if (result != CURLE_OK) {
        throw std::runtime_error(curl_easy_strerror(result));
    }
    return rojson::decode(response);
}

}

int main()
{
    try {
        curl_global_init(CURL_GLOBAL_DEFAULT);
        const std::unique_ptr<CURL, cleanup> session(curl_easy_init());
        if (session == nullptr) {
            throw std::runtime_error("could not initialize libcurl");
        }

        const rojson::value orders = request(session.get(), "Accept: " + content_type);
        std::cout << orders[0]["customer"]["name"].get<std::string>() << '\n';

        const rojson::bytes body = rojson::encode(orders);
        const rojson::value response = request(session.get(), "Content-Type: " + content_type, &body);
        std::cout << response["received"].get<std::int64_t>() << '\n';
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
