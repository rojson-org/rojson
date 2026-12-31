[English](../README.md) | [Português](README.pt.md) | [Español](README.es.md) | [Français](README.fr.md) | **简体中文** | [日本語](README.ja.md) | [Deutsch](README.de.md) | [Русский](README.ru.md)

<a href="https://rojson.org/zh"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON 存储和传输的数据与 JSON 相同，但采用按列组织的二进制文件。每个字段名只写一次，而且可以只打开需要的字段。**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[网站](https://rojson.org/zh) | [快速入门](https://rojson.org/zh/quickstart) | [规范](../spec/SPEC.md) | [示例](https://rojson.org/zh/examples) | [性能](https://rojson.org/zh/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="同样的五条记录，JSON 重复每个字段名，占 265 字节；ROJSON 每个名称只写一次，占 120 字节" width="760">
</picture>

用 JSON 表示记录列表时，每条记录都会重复所有字段名。ROJSON 只写一次名称，然后把该字段的所有值放在后面。文件更小，读取时还可以跳过不需要的字段。

文件扩展名为 `.rojson`。在 HTTP 中，类型为 `application/vnd.rojson`。

**本页内容：** [试一试](#试一试) | [体积与时间](#体积与时间) | [适用场景](#适用场景) | [库](#库) | [兼容性](#兼容性) | [参与贡献](#参与贡献) | [安全](#安全) | [版本](#版本)

## 试一试

JavaScript 库只有一个文件，没有依赖，所以试用起来最快。需要 Node.js 22 或更高版本。

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

将以下代码保存为 `example.mjs`：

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

运行 `node example.mjs`。它先输出完整的订单，然后只输出你指定的字段：

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

文件大小为 56 字节。同样的订单用不带空格的 JSON 表示需要 83 字节。下面是整个文件，字段名以橙色显示：

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.zh-CN.svg">
  <img src="../.github/images/file-light.zh-CN.svg" alt="文件的 56 个字节：签名和版本，2 条记录、3 个字段，然后是名称 id、customer 和 total，每个名称后面是它的值，最后是 CRC-32" width="600">
</picture>

较大的文件通常还会被压缩。[规范](../spec/SPEC.md)解释了每一个字节。

## 体积与时间

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/zh-CN-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/zh-CN-light.svg" alt="30,000 个嵌套订单：JSON 8.30 MB，MessagePack 6.55 MB，JSON + zlib 1.20 MB，Parquet + zstd 0.86 MB，ROJSON 0.49 MB" width="680">
</picture>

这是用 Python 写入的 30,000 个订单，每个订单有一位客户和最多 5 件商品。读取同样的订单所需时间为：

- **Python：** `json` 133 ms，`orjson` 81 ms，ROJSON 33 ms。
- **Node.js：** `JSON.parse` 71 ms，ROJSON 57 ms。只打开一个字段需要 5 ms。
- **使用扩展的 PHP：** `json_decode` 86 ms，ROJSON 28 ms。只打开一个字段需要 0.9 ms。

数据是合成的，结果取决于数据的结构。[性能](https://rojson.org/zh/performance)页面有更多格式、语言和数据集。可以用 [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) 中的程序重复这些测量。

## 适用场景

ROJSON 适合：

- **记录列表**，例如 API 响应、导出数据、日志和时间序列。
- **从大文件中读取少量字段。** 其他字段会被跳过。
- **数据中包含的图片和其他文件。** 字节有专门的类型。在 JSON 中，它们会变成 base64 文本，体积增加 33%。
- **大整数。** 超过 2<sup>53</sup> 后仍保持精确，而许多 JSON 读取程序会对其舍入。

以下情况更适合用 JSON：

- **需要人工阅读或编辑文件。** ROJSON 文件需要借助工具才能读取。
- **每个文档都很小。** 在 Python 中，一个 1,011 字节的配置文件会变成 463 字节，但写入需要 17 µs，而 `orjson` 只需 0.9 µs。
- **数据以长文本为主。** 在基准测试的文本样本中，ROJSON 只比未压缩的 JSON 小 6%。
- **在 JavaScript 中，或在没有扩展的 PHP 中，写入远多于读取。** 在 Node.js 中，写入 30,000 个订单需要 192 ms，而 `JSON.stringify` 需要 48 ms。

## 库

点击名称可打开相应语言的指南。

<a href="https://rojson.org/zh/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP 与 Laravel" height="30"></a>
<a href="https://rojson.org/zh/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/zh/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js 与 JavaScript" height="30"></a>
<a href="https://rojson.org/zh/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java 与 Kotlin" height="30"></a>
<a href="https://rojson.org/zh/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/zh/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/zh/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/zh/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart 与 Flutter" height="30"></a>
<a href="https://rojson.org/zh/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/zh/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C 与 C++" height="30"></a>
<a href="https://rojson.org/zh/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> 这些包尚未发布到公共仓库。目前请直接从本代码仓库使用。

将本仓库克隆到你的项目文件夹旁边，然后在项目中运行以下命令：

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 或更高版本，需要 `zlib`。代码位于 [packages/php](../packages/php)。

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

可选的[原生扩展](../packages/php-ext)提供相同的函数，速度更快。要用 Docker 构建扩展并运行测试，请在本仓库的根目录执行：

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 或更高版本。安装时会编译库，因此需要 Rust 1.82 或更高版本。代码位于 [packages/python](../packages/python)。

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

它还会安装一个命令，用于显示文件的内容：

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript 与 TypeScript</b></summary>
<br>

Node.js 22 或更高版本，以及当前的浏览器。已包含类型定义。代码位于 [packages/javascript](../packages/javascript)。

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
<summary><b>Java 与 Kotlin</b></summary>
<br>

Java 17 或更高版本，没有依赖。代码位于 [packages/java](../packages/java)。

```sh
sh ../rojson/packages/java/build.sh
```

该命令会在 `packages/java/build` 中生成 `rojson-0.5.0.jar`。请将它添加到项目的 classpath。

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 或更高版本，没有依赖。代码位于 [packages/dotnet](../packages/dotnet)。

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

Go 1.23 或更高版本，只使用标准库。代码位于 [packages/go](../packages/go)。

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

Ruby 3.2 或更高版本，没有依赖。代码位于 [packages/ruby](../packages/ruby)。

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
<summary><b>Dart 与 Flutter</b></summary>
<br>

Dart 3.3 或更高版本，没有依赖。代码位于 [packages/dart](../packages/dart)。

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

Swift 5.9 或更高版本。在 Linux 上需要 `zlib1g-dev` 包。代码位于 [packages/swift](../packages/swift)。

在 `Package.swift` 中，第一行放在包的依赖中，第二行放在目标的依赖中：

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
<summary><b>C 与 C++</b></summary>
<br>

C11 或 C++17，需要 `zlib`。代码位于 [packages/c](../packages/c)，其中也介绍了 C 函数。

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

Rust 1.82 或更高版本。代码位于 [packages/rust](../packages/rust)。

```sh
cargo add --path ../rojson/packages/rust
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

[examples](../examples) 文件夹中有用上述大多数语言编写的同一个订单 API。Swift 和 C++ 只有客户端。这些示例从公共仓库获取包，因此要等包发布后才能运行。

## 兼容性

一个库写入的文件必须能在其他所有库中打开。有两组测试对此进行检查：

- **测试套件。** [spec/conformance.json](../spec/conformance.json) 包含 68 个有效文件（每个库都必须能读取）和 80 个无效文件（每个库都必须拒绝）。每次推送到 `main` 以及每个拉取请求，GitHub Actions 都会对每个库运行该套件。
- **交叉测试。** [tests/test_rojson.py](../tests/test_rojson.py) 将各个库与 [spec/rojson_ref.py](../spec/rojson_ref.py) 进行比较，后者是一个便于阅读的简短实现。每个库与它双向交换 2,000 个随机文档。然后双方接收 10,000 个被篡改的文件，必须接受相同的文件，并得到相同的值。

除两个库外，交叉测试覆盖了所有库。Python 库使用 Rust 代码，PHP 扩展则有单独的测试，与 PHP 库进行比较。

有一个已知差异。PHP 对象的字段名不能以零字节开头，因此除非你要求返回数组，否则 `rojson_decode` 会拒绝这样的文件。

## 参与贡献

问题、故障和想法请提交到 [issues](https://github.com/rojson-org/rojson/issues)。

### 各文件夹的内容

- [spec](../spec)：规范、测试套件和参考实现。
- [packages](../packages)：各个库，每个库一个文件夹。
- [examples](../examples)：使用这些库的订单 API。
- [tests](../tests)：交叉测试。
- [tools](../tools)：更新其他作者许可证信息的程序。
- [docs](../docs)：本页的其他语言版本。

项目还有其他仓库：[rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) 测量体积和时间，[rojson-website](https://github.com/rojson-org/rojson-website) 是网站，[rojson-brand](https://github.com/rojson-org/rojson-brand) 是标志。

### 运行测试

请在仓库的根目录运行这些命令。只需运行你修改过的库的命令。

<details>
<summary><b>各个库的命令</b></summary>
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

C 与 C++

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

检查参考实现时，交叉测试只需要 Python 3：

```sh
python tests/test_rojson.py
```

它们还会检查你电脑上已准备好运行的每个库，并跳过其他库。JavaScript、PHP 和 Ruby 无需准备。对于 Java、.NET 和 C，请先运行上面的命令。其余的库需要一个小程序：

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

对于 Dart 和 Swift，请编译 `packages/dart/tool/cross.dart` 以及 `packages/swift` 的 `cross` 产品，并将每个程序放到相应库文件夹内的 `build/cross`。

### 添加一种语言

阅读 `spec/SPEC.md`，然后让你的库通过 `spec/conformance.json` 中的所有用例。`spec/rojson_ref.py` 是一个便于阅读的简短实现。

要用随机文件和被篡改的文件将你的库与参考实现进行比较，请编写一个每行读取一条消息的小程序：

- `read`：接收十六进制的 ROJSON 并输出 JSON；如果拒绝该文件，则输出 `ERROR`；
- `write`：接收 JSON 并输出十六进制的 ROJSON。

将它添加到 `tests/test_rojson.py` 的 `HARNESSES` 中，然后运行 `python tests/test_rojson.py`。

## 安全

很小的文件也可以声明极大的数据量，因此每个库都会限制可打开的内容。对于来源不明的数据，你可以设置自己的限制。

每个文件中的 CRC-32 可以发现意外损坏。它不能防止篡改，内容也没有加密。发送私密数据时，请使用 TLS。要证明文件由谁写入，请使用数字签名。

要报告漏洞，请使用[私密表单](https://github.com/rojson-org/rojson/security/advisories/new)或发送邮件至 security@rojson.org。请不要创建公开的 issue。[SECURITY.md](../SECURITY.md) 说明了需要提供哪些信息，[安全页面](https://rojson.org/zh/security)有更多详情。

## 版本

当前版本为 0.5.0。在 1.0 版本之前，文件只能在写入它的同一 0.x 系列中打开：0.5 的文件可以在任何 0.5 版本中打开，但不能在 0.6 中打开。如果需要长期保存，请保留原始数据。

## 许可证

规范、库和示例采用 [MIT 许可证](../LICENSE)。ROJSON 的名称和标志有[单独的规定](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md)。

Python 包和 PHP 扩展包含其他作者的已编译 Rust 库。它们的许可证位于每个包的 `THIRD-PARTY-LICENSES.txt` 中。更改 Rust 依赖后，请运行 `python tools/third_party_licenses.py`。

## ☕ 帮忙补充咖啡库存

ROJSON 是免费的，但开发它要喝很多咖啡。如果它帮你省下了一些字节，欢迎请开发者喝杯咖啡。

ROJSON 没有发行任何代币，只有咖啡。

**Bitcoin**（Bitcoin 网络）

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum**（Ethereum 网络）和 **BNB**（BNB Smart Chain）

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

转账无法撤销，发送前请确认网络。谢谢！
