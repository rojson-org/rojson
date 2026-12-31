cmake_minimum_required(VERSION 3.16)
project(rojson VERSION 0.5.0 LANGUAGES C)

string(COMPARE EQUAL "${CMAKE_SOURCE_DIR}" "${PROJECT_SOURCE_DIR}" ROJSON_IS_MAIN)
option(BUILD_SHARED_LIBS "Build a shared library" OFF)
option(ROJSON_BUILD_TESTS "Build the tests" ${ROJSON_IS_MAIN})
option(ROJSON_BUILD_FUZZERS "Build the libFuzzer targets, which need Clang" OFF)
option(ROJSON_INSTALL "Generate the install target" ${ROJSON_IS_MAIN})
set(ROJSON_SANITIZE "" CACHE STRING "Value for -fsanitize, such as address,undefined")
set(ROJSON_CONFORMANCE "${PROJECT_SOURCE_DIR}/../../spec/conformance.json" CACHE FILEPATH "Conformance cases")

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

include(GNUInstallDirs)
find_package(ZLIB REQUIRED)

if(CMAKE_C_COMPILER_ID MATCHES "GNU|Clang")
  set(ROJSON_WARNINGS -Wall -Wextra -Wpedantic -Wconversion -Wshadow)
endif()
if(ROJSON_SANITIZE)
  add_compile_options(-fsanitize=${ROJSON_SANITIZE} -fno-sanitize-recover=all -fno-omit-frame-pointer -g)
  add_link_options(-fsanitize=${ROJSON_SANITIZE})
endif()

add_library(rojson
  src/builder.c
  src/dates.c
  src/deflate.c
  src/identity.c
  src/memory.c
  src/numbers.c
  src/output.c
  src/reader.c
  src/scalars.c
  src/stream.c
  src/text.c
  src/value.c
  src/writer.c)
add_library(rojson::rojson ALIAS rojson)
target_compile_features(rojson PUBLIC c_std_11)
target_compile_options(rojson PRIVATE ${ROJSON_WARNINGS})
target_include_directories(rojson PUBLIC
  $<BUILD_INTERFACE:${PROJECT_SOURCE_DIR}/include>
  $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>)
target_link_libraries(rojson PRIVATE ZLIB::ZLIB)
if(UNIX)
  target_link_libraries(rojson PRIVATE m)
endif()
set_target_properties(rojson PROPERTIES
  C_EXTENSIONS OFF
  C_VISIBILITY_PRESET hidden
  VERSION ${PROJECT_VERSION}
  SOVERSION ${PROJECT_VERSION_MAJOR}.${PROJECT_VERSION_MINOR})
if(BUILD_SHARED_LIBS)
  target_compile_definitions(rojson PUBLIC ROJSON_SHARED PRIVATE ROJSON_BUILD)
endif()

if(ROJSON_INSTALL)
  include(CMakePackageConfigHelpers)
  set(ROJSON_CMAKE_DIR ${CMAKE_INSTALL_LIBDIR}/cmake/rojson)
  install(FILES LICENSE DESTINATION ${CMAKE_INSTALL_DOCDIR})
  install(TARGETS rojson EXPORT rojsonTargets
    ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
    LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
  install(FILES include/rojson.h include/rojson.hpp DESTINATION ${CMAKE_INSTALL_INCLUDEDIR})
  install(EXPORT rojsonTargets NAMESPACE rojson:: DESTINATION ${ROJSON_CMAKE_DIR})
  configure_package_config_file(cmake/rojsonConfig.cmake.in rojsonConfig.cmake
    INSTALL_DESTINATION ${ROJSON_CMAKE_DIR})
  write_basic_package_version_file(rojsonConfigVersion.cmake COMPATIBILITY SameMinorVersion)
  install(FILES
    ${CMAKE_CURRENT_BINARY_DIR}/rojsonConfig.cmake
    ${CMAKE_CURRENT_BINARY_DIR}/rojsonConfigVersion.cmake
    DESTINATION ${ROJSON_CMAKE_DIR})
  configure_file(cmake/rojson.pc.in rojson.pc @ONLY)
  install(FILES ${CMAKE_CURRENT_BINARY_DIR}/rojson.pc DESTINATION ${CMAKE_INSTALL_LIBDIR}/pkgconfig)
endif()

if(ROJSON_BUILD_TESTS)
  enable_testing()
  add_subdirectory(tests)
endif()
