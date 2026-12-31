[English](../README.md) | [Português](README.pt.md) | [Español](README.es.md) | [Français](README.fr.md) | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | [Deutsch](README.de.md) | **Русский**

<a href="https://rojson.org/ru"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON хранит и передаёт те же данные, что и JSON, но в двоичном файле, организованном по столбцам. Каждое имя поля записывается один раз, и можно открыть только нужные поля.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[Сайт](https://rojson.org/ru) | [Быстрый старт](https://rojson.org/ru/quickstart) | [Спецификация](../spec/SPEC.md) | [Примеры](https://rojson.org/ru/examples) | [Производительность](https://rojson.org/ru/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="Одни и те же пять записей занимают 265 байт в JSON, где каждое имя поля повторяется, и 120 байт в ROJSON, где каждое имя записано один раз" width="760">
</picture>

Список записей в JSON повторяет все имена полей в каждой записи. ROJSON записывает имя один раз, а за ним помещает все значения этого поля. Файл становится меньше, а при чтении можно пропустить ненужные поля.

Файлы имеют расширение `.rojson`. В HTTP используется тип `application/vnd.rojson`.

**На этой странице:** [Попробовать](#попробовать) | [Размер и время](#размер-и-время) | [Когда использовать](#когда-использовать) | [Библиотеки](#библиотеки) | [Совместимость](#совместимость) | [Участие в проекте](#участие-в-проекте) | [Безопасность](#безопасность) | [Версии](#версии)

## Попробовать

Библиотека для JavaScript состоит из одного файла без зависимостей, поэтому её проще всего попробовать. Нужен Node.js 22 или новее.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Сохраните этот код как `example.mjs`:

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

Запустите `node example.mjs`. Сначала программа выведет заказы целиком, а затем только запрошенные поля:

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

Размер файла: 56 байт. Те же заказы в JSON без пробелов занимают 83 байта. Вот весь файл, имена полей выделены оранжевым:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.ru.svg">
  <img src="../.github/images/file-light.ru.svg" alt="56 байт файла: сигнатура и версия, 2 записи по 3 поля, затем имена id, customer и total, за каждым из которых следуют его значения, и CRC-32 в конце" width="600">
</picture>

Файлы большего размера обычно ещё и сжимаются. В [спецификации](../spec/SPEC.md) описан каждый байт.

## Размер и время

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/ru-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/ru-light.svg" alt="30 000 вложенных заказов: JSON 8,30 МБ, MessagePack 6,55 МБ, JSON + zlib 1,20 МБ, Parquet + zstd 0,86 МБ, ROJSON 0,49 МБ" width="680">
</picture>

Это 30 000 заказов, в каждом клиент и до 5 товаров; файлы записаны на Python. Чтение тех же заказов занимает:

- **Python:** 133 мс с `json`, 81 мс с `orjson` и 33 мс с ROJSON.
- **Node.js:** 71 мс с `JSON.parse` и 57 мс с ROJSON. Открыть одно поле: 5 мс.
- **PHP с расширением:** 86 мс с `json_decode` и 28 мс с ROJSON. Открыть одно поле: 0,9 мс.

Данные синтетические, и результат зависит от структуры ваших данных. На странице [Производительность](https://rojson.org/ru/performance) есть другие форматы, языки и наборы данных. Программы из [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) позволяют повторить измерения.

## Когда использовать

ROJSON хорошо подходит для:

- **Списков записей**: ответов API, выгрузок, журналов и временных рядов.
- **Чтения нескольких полей** из большого файла. Остальные поля пропускаются.
- **Изображений и других файлов внутри данных.** Для байтов есть отдельный тип. В JSON они превращаются в текст base64, который на 33 % больше.
- **Больших целых чисел.** Они остаются точными и после 2<sup>53</sup>, где многие программы чтения JSON их округляют.

JSON подойдёт лучше, если:

- **Файл читают или правят вручную.** Чтобы прочитать файл ROJSON, нужен инструмент.
- **Каждый документ небольшой.** На Python файл настроек в 1011 байт уменьшается до 463 байт, но его запись занимает 17 мкс против 0,9 мкс с `orjson`.
- **Данные состоят в основном из длинных текстов.** На текстовом образце из измерений ROJSON всего на 6 % меньше JSON без сжатия.
- **Вы пишете гораздо больше, чем читаете, на JavaScript или на PHP без расширения.** В Node.js запись 30 000 заказов занимает 192 мс против 48 мс с `JSON.stringify`.

## Библиотеки

Каждое название открывает руководство для этого языка.

<a href="https://rojson.org/ru/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP и Laravel" height="30"></a>
<a href="https://rojson.org/ru/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/ru/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js и JavaScript" height="30"></a>
<a href="https://rojson.org/ru/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java и Kotlin" height="30"></a>
<a href="https://rojson.org/ru/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/ru/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/ru/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/ru/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart и Flutter" height="30"></a>
<a href="https://rojson.org/ru/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/ru/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C и C++" height="30"></a>
<a href="https://rojson.org/ru/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> Пакет для Rust опубликован на crates.io. Остальных пока нет в публичных реестрах. Сейчас их можно использовать из этого репозитория.

Клонируйте репозиторий рядом с папкой вашего проекта и выполняйте команды ниже внутри проекта:

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 или новее, с `zlib`. Код в [packages/php](../packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

Необязательное [нативное расширение](../packages/php-ext) содержит те же функции и работает быстрее. Чтобы собрать его и запустить тесты в Docker, выполните в корне этого репозитория:

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 или новее. При установке библиотека компилируется, поэтому нужен Rust 1.82 или новее. Код в [packages/python](../packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

Вместе с ней устанавливается команда, которая показывает содержимое файла:

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript и TypeScript</b></summary>
<br>

Node.js 22 или новее и современные браузеры. Типы включены. Код в [packages/javascript](../packages/javascript).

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
<summary><b>Java и Kotlin</b></summary>
<br>

Java 17 или новее, без зависимостей. Код в [packages/java](../packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

Команда создаёт `rojson-0.5.0.jar` в `packages/java/build`. Добавьте этот файл в classpath вашего проекта.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 или новее, без зависимостей. Код в [packages/dotnet](../packages/dotnet).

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

Go 1.23 или новее, только стандартная библиотека. Код в [packages/go](../packages/go).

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

Ruby 3.2 или новее, без зависимостей. Код в [packages/ruby](../packages/ruby).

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
<summary><b>Dart и Flutter</b></summary>
<br>

Dart 3.3 или новее, без зависимостей. Код в [packages/dart](../packages/dart).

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

Swift 5.9 или новее. В Linux нужен пакет `zlib1g-dev`. Код в [packages/swift](../packages/swift).

В `Package.swift` первая строка добавляется в зависимости пакета, а вторая в зависимости цели:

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
<summary><b>C и C++</b></summary>
<br>

C11 или C++17, с `zlib`. Код в [packages/c](../packages/c), там же описаны функции для C.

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

Rust 1.82 или новее. Код в [packages/rust](../packages/rust).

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

В папке [examples](../examples) есть один и тот же API заказов на большинстве этих языков. Для Swift и C++ есть только клиент. Примеры берут пакеты из реестров, поэтому заработают только после публикации пакетов.

## Совместимость

Файл, записанный одной библиотекой, должен открываться во всех остальных. Это проверяют два набора тестов:

- **Тестовый набор.** В [spec/conformance.json](../spec/conformance.json) 68 правильных файлов, которые каждая библиотека должна прочитать, и 80 неправильных, которые каждая библиотека должна отклонить. GitHub Actions запускает его для каждой библиотеки при каждом push в `main` и для каждого pull request.
- **Перекрёстные тесты.** [tests/test_rojson.py](../tests/test_rojson.py) сравнивает библиотеки с [spec/rojson_ref.py](../spec/rojson_ref.py), короткой реализацией, написанной для чтения. Каждая библиотека обменивается с ней 2000 случайных документов в обе стороны. Затем обе получают 10 000 изменённых файлов и должны принять одни и те же файлы с одинаковыми значениями.

Перекрёстные тесты охватывают все библиотеки, кроме двух. Библиотека для Python использует код на Rust, а расширение PHP отдельно сравнивается с библиотекой PHP.

Есть одно известное отличие. У объектов PHP не может быть имени поля, которое начинается с нулевого байта, поэтому `rojson_decode` отклоняет такой файл, если не запросить массивы.

## Участие в проекте

Вопросы, проблемы и идеи оставляйте в [issues](https://github.com/rojson-org/rojson/issues).

### Что находится в папках

- [spec](../spec): спецификация, тестовый набор и эталонная реализация.
- [packages](../packages): библиотеки, по одной папке на каждую.
- [examples](../examples): API заказов, использующий библиотеки.
- [tests](../tests): перекрёстные тесты.
- [tools](../tools): программа, которая обновляет лицензии других авторов.
- [docs](../docs): эта страница на других языках.

У проекта есть и другие репозитории: [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) измеряет размер и время, в [rojson-website](https://github.com/rojson-org/rojson-website) находится сайт, а в [rojson-brand](https://github.com/rojson-org/rojson-brand) логотип.

### Запуск тестов

Выполняйте эти команды в корне репозитория. Нужны только команды для библиотеки, которую вы изменили.

<details>
<summary><b>Команды для каждой библиотеки</b></summary>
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

C и C++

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

Чтобы проверить эталонную реализацию, перекрёстным тестам нужен только Python 3:

```sh
python tests/test_rojson.py
```

Они также проверяют каждую библиотеку, готовую к запуску на вашем компьютере, и пропускают остальные. JavaScript, PHP и Ruby не требуют подготовки. Для Java, .NET и C сначала выполните команды выше. Для остальных нужна небольшая программа:

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Для Dart и Swift скомпилируйте `packages/dart/tool/cross.dart` и продукт `cross` из `packages/swift` и поместите каждую программу в `build/cross` внутри папки её библиотеки.

### Как добавить язык

Прочитайте `spec/SPEC.md`, а затем добейтесь, чтобы ваша библиотека прошла все случаи из `spec/conformance.json`. `spec/rojson_ref.py` содержит короткую реализацию, написанную для чтения.

Чтобы сравнить вашу библиотеку с эталоном на случайных и изменённых файлах, напишите небольшую программу, которая читает по одному сообщению в строке:

- `read`: получает ROJSON в шестнадцатеричном виде и выводит JSON или `ERROR`, если отклоняет файл;
- `write`: получает JSON и выводит ROJSON в шестнадцатеричном виде.

Добавьте её в `HARNESSES` в файле `tests/test_rojson.py` и запустите `python tests/test_rojson.py`.

## Безопасность

Небольшой файл может заявить огромный объём данных, поэтому каждая библиотека ограничивает то, что открывает. Для данных из неизвестного источника можно задать собственные ограничения.

CRC-32 в каждом файле обнаруживает случайные повреждения. Он не защищает от подделки, а содержимое не шифруется. Для передачи закрытых данных используйте TLS. Чтобы подтвердить, кто создал файл, используйте цифровую подпись.

Чтобы сообщить об уязвимости, используйте [закрытую форму](https://github.com/rojson-org/rojson/security/advisories/new) или напишите на security@rojson.org. Пожалуйста, не создавайте публичный issue. В [SECURITY.md](../SECURITY.md) сказано, что указать, а на [странице о безопасности](https://rojson.org/ru/security) есть подробности.

## Версии

Текущая версия: 0.5.0. До версии 1.0 файл открывается только в той серии 0.x, в которой он записан: файл из 0.5 откроется в любой версии 0.5, но не в 0.6. Если данные нужно хранить долго, сохраните оригинал.

## Лицензия

Спецификация, библиотеки и примеры распространяются по [лицензии MIT](../LICENSE). Для названия и логотипа ROJSON действуют [отдельные правила](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

Пакет для Python и расширение PHP содержат скомпилированные библиотеки Rust других авторов. Их лицензии находятся в файле `THIRD-PARTY-LICENSES.txt` каждого пакета. После изменения зависимости Rust запустите `python tools/third_party_licenses.py`.

## ☕ Помогите пополнить запас кофе

ROJSON бесплатный, но на его разработку уходит много кофе. Если он сэкономил вам немного байтов, угостите разработчика кофе.

У ROJSON нет ни монеты, ни токена. Только кофе.

**Bitcoin** (сеть Bitcoin)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (сеть Ethereum) и **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Проверьте сеть перед отправкой: перевод нельзя отменить. Спасибо!
