**English** | [Português](docs/README.pt.md) | [Español](docs/README.es.md) | [Français](docs/README.fr.md) | [简体中文](docs/README.zh-CN.md) | [日本語](docs/README.ja.md) | [Deutsch](docs/README.de.md) | [Русский](docs/README.ru.md)

<a href="https://rojson.org"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON stores and transports the same data as JSON, in a binary file organized in columns. Each field name is written once, and you can open only the fields you need.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](LICENSE)

[Website](https://rojson.org) | [Quickstart](https://rojson.org/quickstart) | [Specification](spec/SPEC.md) | [Examples](https://rojson.org/examples) | [Performance](https://rojson.org/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="The same five records take 265 bytes in JSON, which repeats each field name, and 120 bytes in ROJSON, which writes each name once" width="760">
</picture>

A list of records in JSON repeats every field name in every record. ROJSON writes the name once and puts all the values of that field after it. The file gets smaller, and a reader can jump over the fields it does not need.

Files end in `.rojson`. Over HTTP, the type is `application/vnd.rojson`.

**On this page:** [Try it](#try-it) | [Size and time](#size-and-time) | [When to use it](#when-to-use-it) | [Libraries](#libraries) | [Compatibility](#compatibility) | [Contributing](#contributing) | [Security](#security) | [Versions](#versions)

## Try it

The JavaScript library is one file with no dependencies, so it is the quickest one to try. You need Node.js 22 or later.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Save this as `example.mjs`:

```js
import { readFileSync, writeFileSync } from "node:fs";
import ROJSON from "rojson";

const orders = [
  { id: 1, customer: "Kelly", total: 59.9 },
  { id: 2, customer: "Lucas", total: 12.5 },
];

writeFileSync("orders.rojson", ROJSON.stringify(orders));

const bytes = readFileSync("orders.rojson");
console.log(ROJSON.parse(bytes));
console.log(ROJSON.parse(bytes, null, { fields: ["id", "total"] }));
```

Run `node example.mjs`. It prints the whole orders first, and then only the fields you asked for:

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

The file has 56 bytes. The same orders in JSON, without spaces, have 83. This is the whole file, with the field names in orange:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/images/file-dark.svg">
  <img src=".github/images/file-light.svg" alt="The 56 bytes of the file: signature and version, 2 records with 3 fields, then the names id, customer and total, each one followed by its values, and a CRC-32 at the end" width="600">
</picture>

Larger files are usually compressed too. The [specification](spec/SPEC.md) explains every byte.

## Size and time

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/en-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/en-light.svg" alt="30,000 nested orders: JSON 8.30 MB, MessagePack 6.55 MB, JSON + zlib 1.20 MB, Parquet + zstd 0.86 MB, ROJSON 0.49 MB" width="680">
</picture>

These are 30,000 orders, each with a customer and up to 5 items, written in Python. Reading the same orders takes:

- **Python:** 133 ms with `json`, 81 ms with `orjson` and 33 ms with ROJSON.
- **Node.js:** 71 ms with `JSON.parse` and 57 ms with ROJSON. To open one field, 5 ms.
- **PHP with the extension:** 86 ms with `json_decode` and 28 ms with ROJSON. To open one field, 0.9 ms.

The data is synthetic, and the result depends on the shape of your data. [Performance](https://rojson.org/performance) has more formats, languages and data sets. The programs in [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) repeat the measurements.

## When to use it

ROJSON works well for:

- **Lists of records**, such as API responses, exports, logs and time series.
- **Reading a few fields** of a large file. The other fields are skipped.
- **Images and other files inside the data.** Bytes have their own type. In JSON they become base64 text, which is 33% larger.
- **Large integers.** They stay exact beyond 2<sup>53</sup>, where many JSON readers round them.

JSON is the better choice when:

- **People read or edit the file by hand.** A ROJSON file needs a tool to be read.
- **Each document is small.** In Python, a settings file of 1,011 bytes becomes 463 bytes, but writing it takes 17 µs, against 0.9 µs with `orjson`.
- **The data is mostly long text.** In the text sample of the benchmarks, ROJSON is only 6% smaller than plain JSON.
- **You write much more than you read, in JavaScript or in PHP without the extension.** In Node.js, writing the 30,000 orders takes 192 ms, against 48 ms with `JSON.stringify`.

## Libraries

Each name opens the guide for that language.

<a href="https://rojson.org/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP and Laravel" height="30"></a>
<a href="https://rojson.org/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js and JavaScript" height="30"></a>
<a href="https://rojson.org/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java and Kotlin" height="30"></a>
<a href="https://rojson.org/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart and Flutter" height="30"></a>
<a href="https://rojson.org/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C and C++" height="30"></a>
<a href="https://rojson.org/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> The Rust package is on crates.io. The others are not in the public registries yet. For now, use them from this repository.

Clone the repository next to the folder of your project, and run the commands below inside your project:

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 or later, with `zlib`. Code in [packages/php](packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

The optional [native extension](packages/php-ext) has the same functions and is faster. To build it and run its tests with Docker, from the root of this repository:

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 or later. The installation compiles the library, so it needs Rust 1.82 or later. Code in [packages/python](packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

It also installs a command that shows what a file has inside:

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript and TypeScript</b></summary>
<br>

Node.js 22 or later, and current browsers. The types are included. Code in [packages/javascript](packages/javascript).

```sh
npm install ../rojson/packages/javascript
```

```js
import ROJSON from "rojson";

const bytes = ROJSON.stringify(orders);

const restored = ROJSON.parse(bytes);
const ids = ROJSON.parse(bytes, null, { fields: ["id"] });
```

</details>

<details>
<summary><b>Java and Kotlin</b></summary>
<br>

Java 17 or later, with no dependencies. Code in [packages/java](packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

This creates `rojson-0.5.0.jar` in `packages/java/build`. Add it to the classpath of your project.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 or later, with no dependencies. Code in [packages/dotnet](packages/dotnet).

```sh
dotnet add reference ../rojson/packages/dotnet/src
```

```csharp
using Rojson;

byte[] bytes = RojsonSerializer.Serialize(orders);

var restored = RojsonSerializer.Deserialize<List<Order>>(bytes);
var ids = RojsonSerializer.Deserialize(bytes, new() { Fields = ["Id"] });
```

</details>

<details>
<summary><b>Go</b></summary>
<br>

Go 1.23 or later, using only the standard library. Code in [packages/go](packages/go).

```sh
go mod edit -replace=github.com/rojson-org/rojson-go=../rojson/packages/go
go get github.com/rojson-org/rojson-go
```

```go
data, err := rojson.Marshal(orders)

var restored []Order
err = rojson.Unmarshal(data, &restored)

var ids []struct{ ID int64 `json:"id"` }
err = rojson.Unmarshal(data, &ids, rojson.Fields("id"))
```

</details>

<details>
<summary><b>Ruby</b></summary>
<br>

Ruby 3.2 or later, with no dependencies. Code in [packages/ruby](packages/ruby).

```sh
bundle add rojson --path ../rojson/packages/ruby
```

```ruby
require "rojson"

bytes = ROJSON.generate(orders)

orders = ROJSON.parse(bytes)
ids = ROJSON.parse(bytes, fields: ["id"])
```

</details>

<details>
<summary><b>Dart and Flutter</b></summary>
<br>

Dart 3.3 or later, with no dependencies. Code in [packages/dart](packages/dart).

```sh
dart pub add rojson --path ../rojson/packages/dart
```

```dart
import 'package:rojson/rojson.dart';

final bytes = rojson.encode(orders);

final restored = rojson.decode(bytes);
final ids = rojson.decode(bytes, fields: ['id']);
```

</details>

<details>
<summary><b>Swift</b></summary>
<br>

Swift 5.9 or later. On Linux, it needs the `zlib1g-dev` package. Code in [packages/swift](packages/swift).

In `Package.swift`, the first line goes in the dependencies of the package, and the second in those of the target:

```swift
.package(path: "../rojson/packages/swift")
```

```swift
.product(name: "Rojson", package: "swift")
```

```swift
import Rojson

let bytes = try RojsonEncoder().encode(orders)

let restored = try RojsonDecoder().decode([Order].self, from: bytes)
let ids = try RojsonDecoder(fields: ["id"]).decode(RojsonValue.self, from: bytes)
```

</details>

<details>
<summary><b>C and C++</b></summary>
<br>

C11 or C++17, with `zlib`. Code in [packages/c](packages/c), which also shows the C functions.

```cmake
project(shop LANGUAGES C CXX)

add_subdirectory(../rojson/packages/c rojson)
add_executable(shop main.cpp)
target_link_libraries(shop PRIVATE rojson::rojson)
```

```cpp
#include <rojson.hpp>

struct order {
    std::int64_t id;
    std::string customer;
};
ROJSON_DEFINE_TYPE(order, id, customer)

rojson::bytes data = rojson::encode(orders);
auto restored = rojson::decode<std::vector<order>>(data);

rojson::decode_options options;
options.fields = {"id"};
rojson::value ids = rojson::decode(data, options);
```

</details>

<details>
<summary><b>Rust</b></summary>
<br>

Rust 1.82 or later. Code in [packages/rust](packages/rust).

```sh
cargo add rojson
```

```rust
use rojson::{Options, Value};

let order = |id, customer: &str| {
    Value::Object(vec![
        ("id".into(), Value::Int(id)),
        ("customer".into(), Value::Text(customer.into())),
    ])
};
let bytes = rojson::dumps(&Value::List(vec![order(1, "Kelly"), order(2, "Lucas")]))?;

let orders = rojson::loads(&bytes)?;
let options = Options { fields: Some(["id".to_string()].into()), ..Options::default() };
let ids = rojson::loads_with(&bytes, &options)?;
```

</details>

The folder [examples](examples) has the same orders API in most of these languages. Swift and C++ have only the client. The examples get the packages from the registries, so they will work only after the packages are published.

## Compatibility

A file written by one library must open in all the others. Two sets of tests check this:

- **The test kit.** [spec/conformance.json](spec/conformance.json) has 68 valid files, which every library must read, and 80 invalid files, which every library must reject. GitHub Actions runs it for each library on every push to `main` and on every pull request.
- **The cross tests.** [tests/test_rojson.py](tests/test_rojson.py) compares the libraries with [spec/rojson_ref.py](spec/rojson_ref.py), a short implementation written to be read. Each library exchanges 2,000 random documents with it in both directions. Then both receive 10,000 tampered files and must accept the same ones, with the same values.

The cross tests cover every library except two. The Python library uses the Rust code, and the PHP extension has its own comparison with the PHP library.

There is one known difference. PHP objects cannot have a field name that starts with a zero byte, so `rojson_decode` rejects such a file unless you ask for arrays.

## Contributing

Questions, problems and ideas go in the [issues](https://github.com/rojson-org/rojson/issues).

### What is in each folder

- [spec](spec): the specification, the test kit and the reference implementation.
- [packages](packages): the libraries, one folder for each.
- [examples](examples): an orders API that uses the libraries.
- [tests](tests): the cross tests.
- [tools](tools): the script that updates the licenses of other authors.
- [docs](docs): this page in other languages.

The project has other repositories: [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) measures size and time, [rojson-website](https://github.com/rojson-org/rojson-website) has the site, and [rojson-brand](https://github.com/rojson-org/rojson-brand) has the logo.

### Running the tests

Run these commands from the root of the repository. You only need the ones for the library you changed.

<details>
<summary><b>Commands for each library</b></summary>
<br>

PHP

```sh
php packages/php/tests/run.php
```

Python

```sh
pip install ./packages/python pillow
python -m unittest discover packages/python/tests
```

JavaScript

```sh
npm test --prefix packages/javascript
```

Java

```sh
sh packages/java/build.sh
java -cp packages/java/build/test org.rojson.RojsonTest
```

.NET

```sh
dotnet run -c Release --project packages/dotnet/tests
```

Go

```sh
go -C packages/go test ./...
```

Ruby

```sh
rake -C packages/ruby test
```

Dart

```sh
cd packages/dart
dart pub get
dart test
```

Swift

```sh
swift test --package-path packages/swift
```

C and C++

```sh
cmake -S packages/c -B packages/c/build
cmake --build packages/c/build
ctest --test-dir packages/c/build
```

Rust

```sh
cargo test --release --manifest-path packages/rust/Cargo.toml
```

</details>

The cross tests need Python 3 and nothing else to check the reference:

```sh
python tests/test_rojson.py
```

They also check each library that is ready to run on your computer, and skip the others. JavaScript, PHP and Ruby need no preparation. For Java, .NET and C, run the commands above first. The rest need a small program:

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

For Dart and Swift, compile `packages/dart/tool/cross.dart` and the `cross` product of `packages/swift`, and put each program in `build/cross` inside the folder of its library.

### Adding a language

Read `spec/SPEC.md`, then make your library pass every case in `spec/conformance.json`. `spec/rojson_ref.py` is a short implementation written to be read.

To compare your library with the reference on random and tampered files, write a small program that reads one message per line:

- `read`: receives hexadecimal ROJSON and prints JSON, or `ERROR` if it rejects the file;
- `write`: receives JSON and prints hexadecimal ROJSON.

Add it to `HARNESSES` in `tests/test_rojson.py` and run `python tests/test_rojson.py`.

## Security

A small file can declare a huge amount of data, so every library limits what it opens. You can set your own limits for data from an unknown source.

The CRC-32 in each file finds accidental damage. It does not protect against tampering, and the content is not encrypted. To send private data, use TLS. To prove who wrote a file, use a digital signature.

To report a vulnerability, use the [private form](https://github.com/rojson-org/rojson/security/advisories/new) or write to security@rojson.org. Please do not open a public issue. [SECURITY.md](SECURITY.md) says what to include, and the [security page](https://rojson.org/security) has more details.

## Versions

The current version is 0.5.0. Until version 1.0, a file opens only in the same 0.x series that wrote it: a file from 0.5 opens in any 0.5 version, but not in 0.6. Keep the original data if you need to store it for a long time.

## License

The specification, the libraries and the examples use the [MIT license](LICENSE). The ROJSON name and logo have [their own rules](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

The Python package and the PHP extension include compiled Rust libraries by other authors. Their licenses are in the `THIRD-PARTY-LICENSES.txt` of each package. After you change a Rust dependency, run `python tools/third_party_licenses.py`.

## ☕ Help restock the coffee

ROJSON is free, but it is written on a lot of coffee. If it saved you some bytes, you can help the developer keep the supply going.

There is no ROJSON coin or token. Just coffee.

**Bitcoin** (Bitcoin network)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (Ethereum network) and **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Please check the network before sending, because transfers cannot be reversed. Thank you!
