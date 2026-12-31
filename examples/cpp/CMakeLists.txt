cmake_minimum_required(VERSION 3.16)
project(shop LANGUAGES CXX)

find_package(CURL REQUIRED)
find_package(rojson 0.5 REQUIRED)

add_executable(client client.cpp)
target_compile_features(client PRIVATE cxx_std_17)
target_link_libraries(client PRIVATE CURL::libcurl rojson::rojson)
