[English](../README.md) | [Português](README.pt.md) | [Español](README.es.md) | [Français](README.fr.md) | [简体中文](README.zh-CN.md) | **日本語** | [Deutsch](README.de.md) | [Русский](README.ru.md)

<a href="https://rojson.org/ja"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON は、JSON と同じデータを、列単位で構成したバイナリファイルとして保存し転送します。各フィールド名は一度だけ書き込まれ、必要なフィールドだけを開けます。**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[ウェブサイト](https://rojson.org/ja) | [クイックスタート](https://rojson.org/ja/quickstart) | [仕様](../spec/SPEC.md) | [サンプル](https://rojson.org/ja/examples) | [パフォーマンス](https://rojson.org/ja/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="同じ 5 件のレコードが、フィールド名を繰り返す JSON では 265 バイト、各名前を一度だけ書く ROJSON では 120 バイトになります" width="760">
</picture>

JSON のレコードの一覧では、すべてのレコードですべてのフィールド名が繰り返されます。ROJSON は名前を一度だけ書き、その後にそのフィールドの値をすべて並べます。ファイルは小さくなり、読み取り側は不要なフィールドを飛ばせます。

ファイルの拡張子は `.rojson` です。HTTP での型は `application/vnd.rojson` です。

**このページの内容:** [試してみる](#試してみる) | [サイズと時間](#サイズと時間) | [適した用途](#適した用途) | [ライブラリ](#ライブラリ) | [互換性](#互換性) | [貢献する](#貢献する) | [セキュリティ](#セキュリティ) | [バージョン](#バージョン)

## 試してみる

JavaScript ライブラリは依存関係のない 1 つのファイルなので、最も手軽に試せます。Node.js 22 以降が必要です。

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

次のコードを `example.mjs` として保存します。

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

`node example.mjs` を実行します。最初に注文全体が、次に指定したフィールドだけが表示されます。

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

ファイルは 56 バイトです。同じ注文は、空白なしの JSON では 83 バイトになります。次の図はファイル全体で、フィールド名をオレンジ色で示しています。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.ja.svg">
  <img src="../.github/images/file-light.ja.svg" alt="ファイルの 56 バイト: シグネチャとバージョン、3 フィールドのレコード 2 件、続いて id、customer、total の各名前とその値、最後に CRC-32" width="600">
</picture>

大きなファイルは通常、さらに圧縮されます。すべてのバイトの意味は[仕様](../spec/SPEC.md)で説明しています。

## サイズと時間

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/ja-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/ja-light.svg" alt="入れ子になった 30,000 件の注文: JSON 8.30 MB、MessagePack 6.55 MB、JSON + zlib 1.20 MB、Parquet + zstd 0.86 MB、ROJSON 0.49 MB" width="680">
</picture>

これは 30,000 件の注文を Python で書き込んだ結果です。各注文には顧客 1 人と最大 5 個の商品があります。同じ注文の読み取りにかかる時間は次のとおりです。

- **Python:** `json` で 133 ms、`orjson` で 81 ms、ROJSON で 33 ms。
- **Node.js:** `JSON.parse` で 71 ms、ROJSON で 57 ms。1 つのフィールドだけを開く場合は 5 ms。
- **拡張モジュールを使った PHP:** `json_decode` で 86 ms、ROJSON で 28 ms。1 つのフィールドだけを開く場合は 0.9 ms。

データは合成したもので、結果はデータの形によって変わります。[パフォーマンス](https://rojson.org/ja/performance)のページには、ほかの形式、言語、データセットの結果があります。[rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) のプログラムで測定を再現できます。

## 適した用途

ROJSON は次の用途に適しています。

- **レコードの一覧。** API の応答、エクスポート、ログ、時系列データなど。
- **大きなファイルから一部のフィールドだけを読む場合。** ほかのフィールドは飛ばされます。
- **データに含まれる画像などのファイル。** バイト列には専用の型があります。JSON では base64 のテキストになり、33% 大きくなります。
- **大きな整数。** 多くの JSON リーダーが丸めてしまう 2<sup>53</sup> を超えても、正確な値を保ちます。

次の場合は JSON のほうが適しています。

- **人がファイルを直接読んだり編集したりする場合。** ROJSON ファイルを読むにはツールが必要です。
- **個々の文書が小さい場合。** Python では、1,011 バイトの設定ファイルが 463 バイトになりますが、書き込みに 17 µs かかります。`orjson` では 0.9 µs です。
- **データの大半が長いテキストの場合。** ベンチマークのテキストのサンプルでは、ROJSON は圧縮していない JSON より 6% 小さいだけです。
- **JavaScript、または拡張モジュールなしの PHP で、読み取りより書き込みがはるかに多い場合。** Node.js では、30,000 件の注文の書き込みに 192 ms かかります。`JSON.stringify` では 48 ms です。

## ライブラリ

それぞれの名前から、その言語のガイドを開けます。

<a href="https://rojson.org/ja/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP と Laravel" height="30"></a>
<a href="https://rojson.org/ja/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/ja/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js と JavaScript" height="30"></a>
<a href="https://rojson.org/ja/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java と Kotlin" height="30"></a>
<a href="https://rojson.org/ja/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/ja/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/ja/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/ja/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart と Flutter" height="30"></a>
<a href="https://rojson.org/ja/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/ja/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C と C++" height="30"></a>
<a href="https://rojson.org/ja/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> Rust のパッケージは crates.io にあります。ほかのパッケージはまだ公開レジストリにありません。現時点では、このリポジトリから利用してください。

プロジェクトのフォルダーの隣にリポジトリをクローンし、以下のコマンドをプロジェクト内で実行します。

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 以降と `zlib` が必要です。コードは [packages/php](../packages/php) にあります。

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

任意で使える[ネイティブ拡張モジュール](../packages/php-ext)は、同じ関数を備え、より高速です。Docker でビルドしてテストを実行するには、このリポジトリのルートで次を実行します。

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 以降が必要です。インストール時にライブラリをコンパイルするため、Rust 1.82 以降も必要です。コードは [packages/python](../packages/python) にあります。

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

ファイルの中身を表示するコマンドもインストールされます。

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript と TypeScript</b></summary>
<br>

Node.js 22 以降と現行のブラウザーに対応しています。型定義も含まれています。コードは [packages/javascript](../packages/javascript) にあります。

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
<summary><b>Java と Kotlin</b></summary>
<br>

Java 17 以降が必要です。依存関係はありません。コードは [packages/java](../packages/java) にあります。

```sh
sh ../rojson/packages/java/build.sh
```

`packages/java/build` に `rojson-0.5.0.jar` が作成されます。これをプロジェクトのクラスパスに追加してください。

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 以降が必要です。依存関係はありません。コードは [packages/dotnet](../packages/dotnet) にあります。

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

Go 1.23 以降が必要です。標準ライブラリだけを使います。コードは [packages/go](../packages/go) にあります。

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

Ruby 3.2 以降が必要です。依存関係はありません。コードは [packages/ruby](../packages/ruby) にあります。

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
<summary><b>Dart と Flutter</b></summary>
<br>

Dart 3.3 以降が必要です。依存関係はありません。コードは [packages/dart](../packages/dart) にあります。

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

Swift 5.9 以降が必要です。Linux では `zlib1g-dev` パッケージも必要です。コードは [packages/swift](../packages/swift) にあります。

`Package.swift` では、1 行目をパッケージの依存関係に、2 行目をターゲットの依存関係に追加します。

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
<summary><b>C と C++</b></summary>
<br>

C11 または C++17 と `zlib` が必要です。コードは [packages/c](../packages/c) にあり、C の関数もそこで説明しています。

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

Rust 1.82 以降が必要です。コードは [packages/rust](../packages/rust) にあります。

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

[examples](../examples) フォルダーには、これらの言語の大半で書いた同じ注文 API があります。Swift と C++ はクライアントのみです。サンプルはレジストリからパッケージを取得するため、パッケージの公開後に動作するようになります。

## 互換性

あるライブラリが書いたファイルは、ほかのすべてのライブラリで開ける必要があります。これを 2 種類のテストで確認しています。

- **テストキット。** [spec/conformance.json](../spec/conformance.json) には、すべてのライブラリが読めなければならない有効なファイル 68 個と、拒否しなければならない無効なファイル 80 個があります。GitHub Actions が、`main` へのプッシュとプルリクエストのたびに、各ライブラリで実行します。
- **相互テスト。** [tests/test_rojson.py](../tests/test_rojson.py) は、読みやすさを重視した短い実装である [spec/rojson_ref.py](../spec/rojson_ref.py) と各ライブラリを比較します。各ライブラリは、ランダムな文書 2,000 個を双方向でやり取りします。その後、両者が改変されたファイル 10,000 個を受け取り、同じファイルを同じ値で受け入れることを確認します。

相互テストは、2 つを除くすべてのライブラリが対象です。Python ライブラリは Rust のコードを使い、PHP 拡張モジュールには PHP ライブラリとの専用の比較テストがあります。

既知の違いが 1 つあります。PHP のオブジェクトは、ゼロバイトで始まるフィールド名を持てません。そのため、配列を指定しない限り、`rojson_decode` はそのようなファイルを拒否します。

## 貢献する

質問、問題の報告、アイデアは [issues](https://github.com/rojson-org/rojson/issues) にお寄せください。

### 各フォルダーの内容

- [spec](../spec): 仕様、テストキット、リファレンス実装。
- [packages](../packages): ライブラリ。それぞれに 1 つのフォルダーがあります。
- [examples](../examples): ライブラリを使った注文 API。
- [tests](../tests): 相互テスト。
- [tools](../tools): ほかの作者のライセンス情報を更新するプログラム。
- [docs](../docs): このページのほかの言語版。

プロジェクトにはほかのリポジトリもあります。[rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) はサイズと時間の測定、[rojson-website](https://github.com/rojson-org/rojson-website) はウェブサイト、[rojson-brand](https://github.com/rojson-org/rojson-brand) はロゴです。

### テストの実行

次のコマンドはリポジトリのルートで実行します。変更したライブラリのコマンドだけで十分です。

<details>
<summary><b>各ライブラリのコマンド</b></summary>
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

C と C++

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

リファレンス実装を確認する場合、相互テストに必要なのは Python 3 だけです。

```sh
python tests/test_rojson.py
```

お使いのコンピューターで実行できる状態のライブラリも確認し、それ以外は飛ばします。JavaScript、PHP、Ruby は準備不要です。Java、.NET、C は、先に上のコマンドを実行してください。残りには小さなプログラムが必要です。

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Dart と Swift では、`packages/dart/tool/cross.dart` と、`packages/swift` の `cross` プロダクトをコンパイルし、それぞれのプログラムを各ライブラリのフォルダー内の `build/cross` に置きます。

### 言語を追加する

`spec/SPEC.md` を読み、ライブラリが `spec/conformance.json` のすべてのケースに合格するようにします。`spec/rojson_ref.py` は、読みやすさを重視した短い実装です。

ランダムなファイルと改変されたファイルでリファレンス実装と比較するには、1 行に 1 つのメッセージを読み取る小さなプログラムを書きます。

- `read`: 16 進数の ROJSON を受け取って JSON を出力します。ファイルを拒否する場合は `ERROR` を出力します。
- `write`: JSON を受け取って 16 進数の ROJSON を出力します。

それを `tests/test_rojson.py` の `HARNESSES` に追加し、`python tests/test_rojson.py` を実行します。

## セキュリティ

小さなファイルでも膨大な量のデータを宣言できるため、どのライブラリも開くデータの量を制限しています。出所が不明なデータには、独自の制限を設定できます。

各ファイルの CRC-32 は、偶発的な破損を検出します。改ざんは防げず、内容も暗号化されません。非公開のデータを送るには TLS を使ってください。ファイルの作成者を証明するには、デジタル署名を使ってください。

脆弱性を報告するには、[非公開フォーム](https://github.com/rojson-org/rojson/security/advisories/new)を使うか、security@rojson.org までご連絡ください。公開の issue は作成しないでください。報告に含める内容は [SECURITY.md](../SECURITY.md) に、詳細は[セキュリティのページ](https://rojson.org/ja/security)にあります。

## バージョン

現在のバージョンは 0.5.0 です。バージョン 1.0 までは、ファイルは書き込んだときと同じ 0.x 系でのみ開けます。0.5 のファイルは 0.5 系のどのバージョンでも開けますが、0.6 では開けません。長期間保存する必要がある場合は、元のデータも保管してください。

## ライセンス

仕様、ライブラリ、サンプルには [MIT ライセンス](../LICENSE)が適用されます。ROJSON の名前とロゴには[別の規則](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md)があります。

Python パッケージと PHP 拡張モジュールには、ほかの作者によるコンパイル済みの Rust ライブラリが含まれています。そのライセンスは、各パッケージの `THIRD-PARTY-LICENSES.txt` にあります。Rust の依存関係を変更したら、`python tools/third_party_licenses.py` を実行してください。

## ☕ コーヒーの補充にご協力を

ROJSON は無料ですが、開発にはたくさんのコーヒーが必要です。バイト数の節約に役立ったら、開発者のコーヒー補充を手伝ってください。

ROJSON のコインやトークンはありません。あるのはコーヒーだけです。

**Bitcoin**（Bitcoin ネットワーク）

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum**（Ethereum ネットワーク）と **BNB**（BNB Smart Chain）

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

送金は取り消せないため、送る前にネットワークをご確認ください。ありがとうございます！
