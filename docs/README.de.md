[English](../README.md) | [Português](README.pt.md) | [Español](README.es.md) | [Français](README.fr.md) | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | **Deutsch** | [Русский](README.ru.md)

<a href="https://rojson.org/de"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON speichert und überträgt dieselben Daten wie JSON, in einer Binärdatei, die in Spalten aufgebaut ist. Jeder Feldname steht nur einmal darin, und du kannst nur die Felder öffnen, die du brauchst.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[Website](https://rojson.org/de) | [Schnellstart](https://rojson.org/de/quickstart) | [Spezifikation](../spec/SPEC.md) | [Beispiele](https://rojson.org/de/examples) | [Leistung](https://rojson.org/de/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="Dieselben fünf Datensätze belegen 265 Bytes in JSON, das jeden Feldnamen wiederholt, und 120 Bytes in ROJSON, das jeden Namen einmal schreibt" width="760">
</picture>

Eine Liste von Datensätzen in JSON wiederholt jeden Feldnamen in jedem Datensatz. ROJSON schreibt den Namen einmal und dahinter alle Werte dieses Feldes. Die Datei wird kleiner, und beim Lesen lassen sich die Felder überspringen, die nicht gebraucht werden.

Die Dateien enden auf `.rojson`. Über HTTP ist der Typ `application/vnd.rojson`.

**Auf dieser Seite:** [Ausprobieren](#ausprobieren) | [Größe und Zeit](#größe-und-zeit) | [Wann es passt](#wann-es-passt) | [Bibliotheken](#bibliotheken) | [Kompatibilität](#kompatibilität) | [Mitwirken](#mitwirken) | [Sicherheit](#sicherheit) | [Versionen](#versionen)

## Ausprobieren

Die JavaScript-Bibliothek ist eine einzige Datei ohne Abhängigkeiten und deshalb am schnellsten ausprobiert. Du brauchst Node.js 22 oder neuer.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Speichere das als `example.mjs`:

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

Führe `node example.mjs` aus. Zuerst erscheinen die vollständigen Bestellungen, danach nur die angeforderten Felder:

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

Die Datei hat 56 Bytes. Dieselben Bestellungen haben in JSON ohne Leerzeichen 83. Das ist die ganze Datei, mit den Feldnamen in Orange:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.de.svg">
  <img src="../.github/images/file-light.de.svg" alt="Die 56 Bytes der Datei: Signatur und Version, 2 Datensätze mit 3 Feldern, dann die Namen id, customer und total, jeweils gefolgt von ihren Werten, und am Ende ein CRC-32" width="600">
</picture>

Größere Dateien werden normalerweise zusätzlich komprimiert. Die [Spezifikation](../spec/SPEC.md) erklärt jedes Byte.

## Größe und Zeit

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/de-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/de-light.svg" alt="30.000 verschachtelte Bestellungen: JSON 8,30 MB, MessagePack 6,55 MB, JSON + zlib 1,20 MB, Parquet + zstd 0,86 MB, ROJSON 0,49 MB" width="680">
</picture>

Das sind 30.000 Bestellungen, jede mit einem Kunden und bis zu 5 Artikeln, geschrieben in Python. Dieselben Bestellungen zu lesen dauert:

- **Python:** 133 ms mit `json`, 81 ms mit `orjson` und 33 ms mit ROJSON.
- **Node.js:** 71 ms mit `JSON.parse` und 57 ms mit ROJSON. Ein einzelnes Feld zu öffnen dauert 5 ms.
- **PHP mit der Erweiterung:** 86 ms mit `json_decode` und 28 ms mit ROJSON. Ein einzelnes Feld zu öffnen dauert 0,9 ms.

Die Daten sind synthetisch, und das Ergebnis hängt von der Form deiner Daten ab. Die Seite [Leistung](https://rojson.org/de/performance) zeigt weitere Formate, Sprachen und Datensammlungen. Mit den Programmen in [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) lassen sich die Messungen wiederholen.

## Wann es passt

ROJSON eignet sich gut für:

- **Listen von Datensätzen**, zum Beispiel API-Antworten, Exporte, Logs und Zeitreihen.
- **Das Lesen weniger Felder** aus einer großen Datei. Die übrigen Felder werden übersprungen.
- **Bilder und andere Dateien in den Daten.** Bytes haben einen eigenen Typ. In JSON werden sie zu Base64-Text, der 33 % größer ist.
- **Große Ganzzahlen.** Sie bleiben über 2<sup>53</sup> hinaus exakt, wo viele JSON-Leser runden.

JSON ist die bessere Wahl, wenn:

- **Menschen die Datei von Hand lesen oder bearbeiten.** Eine ROJSON-Datei lässt sich nur mit einem Werkzeug lesen.
- **Jedes Dokument klein ist.** In Python wird aus einer Konfigurationsdatei mit 1.011 Bytes eine mit 463 Bytes, aber das Schreiben dauert 17 µs, gegenüber 0,9 µs mit `orjson`.
- **Die Daten vor allem aus langen Texten bestehen.** Bei der Textprobe der Messungen ist ROJSON nur 6 % kleiner als unkomprimiertes JSON.
- **Du viel mehr schreibst als liest, in JavaScript oder in PHP ohne die Erweiterung.** In Node.js dauert das Schreiben der 30.000 Bestellungen 192 ms, gegenüber 48 ms mit `JSON.stringify`.

## Bibliotheken

Jeder Name öffnet die Anleitung für die jeweilige Sprache.

<a href="https://rojson.org/de/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP und Laravel" height="30"></a>
<a href="https://rojson.org/de/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/de/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js und JavaScript" height="30"></a>
<a href="https://rojson.org/de/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java und Kotlin" height="30"></a>
<a href="https://rojson.org/de/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/de/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/de/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/de/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart und Flutter" height="30"></a>
<a href="https://rojson.org/de/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/de/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C und C++" height="30"></a>
<a href="https://rojson.org/de/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> Das Rust-Paket ist auf crates.io. Die anderen sind noch nicht in den öffentlichen Paketverzeichnissen. Verwende sie vorerst aus diesem Repository.

Klone das Repository neben den Ordner deines Projekts und führe die folgenden Befehle in deinem Projekt aus:

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 oder neuer, mit `zlib`. Code in [packages/php](../packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

Die optionale [native Erweiterung](../packages/php-ext) hat dieselben Funktionen und ist schneller. So baust du sie und führst ihre Tests mit Docker aus, vom Stammverzeichnis dieses Repositorys:

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 oder neuer. Die Installation kompiliert die Bibliothek und braucht deshalb Rust 1.82 oder neuer. Code in [packages/python](../packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

Sie installiert auch einen Befehl, der zeigt, was in einer Datei steckt:

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript und TypeScript</b></summary>
<br>

Node.js 22 oder neuer und aktuelle Browser. Die Typen sind enthalten. Code in [packages/javascript](../packages/javascript).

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
<summary><b>Java und Kotlin</b></summary>
<br>

Java 17 oder neuer, ohne Abhängigkeiten. Code in [packages/java](../packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

Das erzeugt `rojson-0.5.0.jar` in `packages/java/build`. Nimm die Datei in den Classpath deines Projekts auf.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 oder neuer, ohne Abhängigkeiten. Code in [packages/dotnet](../packages/dotnet).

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

Go 1.23 oder neuer, nur mit der Standardbibliothek. Code in [packages/go](../packages/go).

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

Ruby 3.2 oder neuer, ohne Abhängigkeiten. Code in [packages/ruby](../packages/ruby).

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
<summary><b>Dart und Flutter</b></summary>
<br>

Dart 3.3 oder neuer, ohne Abhängigkeiten. Code in [packages/dart](../packages/dart).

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

Swift 5.9 oder neuer. Unter Linux wird das Paket `zlib1g-dev` gebraucht. Code in [packages/swift](../packages/swift).

In `Package.swift` gehört die erste Zeile zu den Abhängigkeiten des Pakets und die zweite zu denen des Targets:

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
<summary><b>C und C++</b></summary>
<br>

C11 oder C++17, mit `zlib`. Code in [packages/c](../packages/c), dort stehen auch die C-Funktionen.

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

Rust 1.82 oder neuer. Code in [packages/rust](../packages/rust).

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

Der Ordner [examples](../examples) enthält dieselbe Bestell-API in den meisten dieser Sprachen. Für Swift und C++ gibt es nur den Client. Die Beispiele holen die Pakete aus den Paketverzeichnissen und funktionieren deshalb erst, wenn die Pakete veröffentlicht sind.

## Kompatibilität

Eine Datei, die eine Bibliothek geschrieben hat, muss sich in allen anderen öffnen lassen. Zwei Testreihen prüfen das:

- **Das Testkit.** [spec/conformance.json](../spec/conformance.json) enthält 68 gültige Dateien, die jede Bibliothek lesen muss, und 80 ungültige Dateien, die jede Bibliothek ablehnen muss. GitHub Actions führt es für jede Bibliothek bei jedem Push auf `main` und bei jedem Pull Request aus.
- **Die Kreuztests.** [tests/test_rojson.py](../tests/test_rojson.py) vergleicht die Bibliotheken mit [spec/rojson_ref.py](../spec/rojson_ref.py), einer kurzen Implementierung, die zum Lesen gedacht ist. Jede Bibliothek tauscht mit ihr 2.000 zufällige Dokumente in beide Richtungen aus. Danach erhalten beide 10.000 veränderte Dateien und müssen dieselben annehmen, mit denselben Werten.

Die Kreuztests decken alle Bibliotheken bis auf zwei ab. Die Python-Bibliothek nutzt den Rust-Code, und die PHP-Erweiterung hat einen eigenen Vergleich mit der PHP-Bibliothek.

Es gibt einen bekannten Unterschied. PHP-Objekte können keinen Feldnamen haben, der mit einem Nullbyte beginnt. Deshalb lehnt `rojson_decode` eine solche Datei ab, außer du forderst Arrays an.

## Mitwirken

Fragen, Probleme und Ideen gehören in die [Issues](https://github.com/rojson-org/rojson/issues).

### Was in den Ordnern liegt

- [spec](../spec): die Spezifikation, das Testkit und die Referenzimplementierung.
- [packages](../packages): die Bibliotheken, je ein Ordner.
- [examples](../examples): eine Bestell-API, die die Bibliotheken nutzt.
- [tests](../tests): die Kreuztests.
- [tools](../tools): das Programm, das die Lizenzen anderer Autoren aktualisiert.
- [docs](../docs): diese Seite in anderen Sprachen.

Das Projekt hat weitere Repositorys: [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) misst Größe und Zeit, [rojson-website](https://github.com/rojson-org/rojson-website) enthält die Website und [rojson-brand](https://github.com/rojson-org/rojson-brand) das Logo.

### Tests ausführen

Führe diese Befehle im Stammverzeichnis des Repositorys aus. Du brauchst nur die für die Bibliothek, die du geändert hast.

<details>
<summary><b>Befehle für jede Bibliothek</b></summary>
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

C und C++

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

Um die Referenz zu prüfen, brauchen die Kreuztests nur Python 3:

```sh
python tests/test_rojson.py
```

Sie prüfen auch jede Bibliothek, die auf deinem Rechner startbereit ist, und überspringen die anderen. JavaScript, PHP und Ruby brauchen keine Vorbereitung. Für Java, .NET und C führst du zuerst die Befehle oben aus. Die übrigen brauchen ein kleines Programm:

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Für Dart und Swift kompilierst du `packages/dart/tool/cross.dart` und das Produkt `cross` aus `packages/swift` und legst jedes Programm unter `build/cross` im Ordner seiner Bibliothek ab.

### Eine Sprache hinzufügen

Lies `spec/SPEC.md` und sorge dann dafür, dass deine Bibliothek jeden Fall in `spec/conformance.json` besteht. `spec/rojson_ref.py` ist eine kurze Implementierung, die zum Lesen gedacht ist.

Um deine Bibliothek mit zufälligen und veränderten Dateien gegen die Referenz zu prüfen, schreibst du ein kleines Programm, das eine Nachricht pro Zeile liest:

- `read`: erhält hexadezimales ROJSON und gibt JSON aus, oder `ERROR`, wenn es die Datei ablehnt;
- `write`: erhält JSON und gibt hexadezimales ROJSON aus.

Trage es in `tests/test_rojson.py` unter `HARNESSES` ein und führe `python tests/test_rojson.py` aus.

## Sicherheit

Eine kleine Datei kann eine riesige Datenmenge ankündigen. Deshalb begrenzt jede Bibliothek, was sie öffnet. Für Daten aus unbekannter Quelle kannst du eigene Grenzen setzen.

Der CRC-32 in jeder Datei erkennt versehentliche Schäden. Er schützt nicht vor Manipulation, und der Inhalt ist nicht verschlüsselt. Für private Daten verwendest du TLS. Um zu belegen, wer eine Datei geschrieben hat, verwendest du eine digitale Signatur.

Eine Sicherheitslücke meldest du über das [private Formular](https://github.com/rojson-org/rojson/security/advisories/new) oder an security@rojson.org. Bitte öffne kein öffentliches Issue. [SECURITY.md](../SECURITY.md) beschreibt, was in die Meldung gehört, und die [Sicherheitsseite](https://rojson.org/de/security) enthält weitere Details.

## Versionen

Die aktuelle Version ist 0.5.0. Bis zur Version 1.0 lässt sich eine Datei nur in der 0.x-Reihe öffnen, die sie geschrieben hat: Eine Datei aus 0.5 öffnet sich in jeder Version 0.5, aber nicht in 0.6. Behalte die Originaldaten, wenn du sie lange aufbewahren musst.

## Lizenz

Die Spezifikation, die Bibliotheken und die Beispiele stehen unter der [MIT-Lizenz](../LICENSE). Für Name und Logo von ROJSON gelten [eigene Regeln](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

Das Python-Paket und die PHP-Erweiterung enthalten kompilierte Rust-Bibliotheken anderer Autoren. Deren Lizenzen stehen in der `THIRD-PARTY-LICENSES.txt` des jeweiligen Pakets. Nach der Änderung einer Rust-Abhängigkeit führst du `python tools/third_party_licenses.py` aus.

## ☕ Hilf, den Kaffeevorrat aufzufüllen

ROJSON ist kostenlos, entsteht aber mit viel Kaffee. Wenn es dir ein paar Bytes gespart hat, kannst du dem Entwickler Nachschub spendieren.

Es gibt weder einen ROJSON-Coin noch einen Token. Nur Kaffee.

**Bitcoin** (Bitcoin-Netzwerk)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (Ethereum-Netzwerk) und **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Bitte prüfe vor dem Senden das Netzwerk, denn Transaktionen lassen sich nicht rückgängig machen. Danke!
