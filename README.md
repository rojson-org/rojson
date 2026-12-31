# ROJSON

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. It holds everything JSON holds, plus bytes.

Site: [rojson.org](https://rojson.org). Format: [SPEC.md](spec/SPEC.md). Security: [SECURITY.md](SECURITY.md).

## Libraries

| Language | Folder |
|---|---|
| PHP | [packages/php](packages/php), and the optional native extension in [packages/php-ext](packages/php-ext) |
| Python | [packages/python](packages/python) |
| JavaScript and TypeScript | [packages/javascript](packages/javascript) |
| Java and Kotlin | [packages/java](packages/java) |
| .NET | [packages/dotnet](packages/dotnet) |
| Go | [packages/go](packages/go) |
| Ruby | [packages/ruby](packages/ruby) |
| Dart and Flutter | [packages/dart](packages/dart) |
| Swift | [packages/swift](packages/swift) |
| C and C++ | [packages/c](packages/c) |
| Rust | [packages/rust](packages/rust) |

[examples](examples) has the same API in each language. [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) has the programs that measure size and time. [packages/php-ext/docker](packages/php-ext/docker) runs ROJSON in the PHP version you choose. The site is in [rojson-website](https://github.com/rojson-org/rojson-website) and the logo files are in [rojson-brand](https://github.com/rojson-org/rojson-brand).

## Adding a language

Read `spec/SPEC.md`, then make your library pass every case in `spec/conformance.json`. `spec/rojson_ref.py` is a short implementation written to be read.

To compare your library with the reference on random and tampered files, write a small program that reads one message per line:

- `read`: receives hexadecimal ROJSON and prints JSON, or `ERROR` if it rejects the file;
- `write`: receives JSON and prints hexadecimal ROJSON.

Add it to `HARNESSES` in `tests/test_rojson.py` and run `python tests/test_rojson.py`.

## License

The specification, the libraries and the examples use the [MIT license](LICENSE). The ROJSON name and logo have [their own rules](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

The Python package and the PHP extension include compiled Rust libraries by other authors. Their licenses are in the `THIRD-PARTY-LICENSES.txt` of each package. After you change a Rust dependency, run `python tools/third_party_licenses.py`.
