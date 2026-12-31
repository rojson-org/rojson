import os

from conan import ConanFile
from conan.tools.cmake import CMake, CMakeDeps, CMakeToolchain, cmake_layout
from conan.tools.files import copy, rmdir

required_conan_version = ">=2.0"


class RojsonConan(ConanFile):
    name = "rojson"
    version = "0.5.0"
    description = "Reads and writes ROJSON documents, for C11 and C++17"
    license = "MIT"
    author = "Renato Oliva"
    homepage = "https://rojson.org"
    url = "https://github.com/rojson-org/rojson"
    topics = ("serialization", "json", "columnar")
    package_type = "library"
    settings = "os", "arch", "compiler", "build_type"
    options = {"shared": [True, False], "fPIC": [True, False]}
    default_options = {"shared": False, "fPIC": True}
    implements = ["auto_shared_fpic"]

    def export_sources(self):
        source = os.path.join(self.recipe_folder, "..", "..")
        for pattern in ("LICENSE", "CMakeLists.txt", "cmake/*", "include/*", "src/*"):
            copy(self, pattern, src=source, dst=self.export_sources_folder)

    def configure(self):
        self.settings.rm_safe("compiler.cppstd")
        self.settings.rm_safe("compiler.libcxx")

    def layout(self):
        cmake_layout(self)

    def requirements(self):
        self.requires("zlib/[>=1.2.11 <2]")

    def generate(self):
        CMakeDeps(self).generate()
        toolchain = CMakeToolchain(self)
        toolchain.cache_variables["ROJSON_BUILD_TESTS"] = False
        toolchain.generate()

    def build(self):
        cmake = CMake(self)
        cmake.configure()
        cmake.build()

    def package(self):
        copy(self, "LICENSE", src=self.source_folder, dst=os.path.join(self.package_folder, "licenses"))
        CMake(self).install()
        rmdir(self, os.path.join(self.package_folder, "lib", "cmake"))
        rmdir(self, os.path.join(self.package_folder, "lib", "pkgconfig"))
        rmdir(self, os.path.join(self.package_folder, "share"))

    def package_info(self):
        self.cpp_info.set_property("cmake_file_name", "rojson")
        self.cpp_info.set_property("cmake_target_name", "rojson::rojson")
        self.cpp_info.set_property("pkg_config_name", "rojson")
        self.cpp_info.libs = ["rojson"]
        if self.options.shared:
            self.cpp_info.defines = ["ROJSON_SHARED"]
        elif self.settings.os in ("Linux", "FreeBSD"):
            self.cpp_info.system_libs = ["m"]
