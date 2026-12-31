[English](../README.md) | [Português](README.pt.md) | **Español** | [Français](README.fr.md) | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | [Deutsch](README.de.md) | [Русский](README.ru.md)

<a href="https://rojson.org/es"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON guarda y transporta los mismos datos que JSON, en un archivo binario organizado en columnas. Cada nombre de campo se escribe una vez, y puedes abrir solo los campos que necesitas.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[Sitio web](https://rojson.org/es) | [Primeros pasos](https://rojson.org/es/quickstart) | [Especificación](../spec/SPEC.md) | [Ejemplos](https://rojson.org/es/examples) | [Rendimiento](https://rojson.org/es/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="Los mismos cinco registros ocupan 265 bytes en JSON, que repite cada nombre de campo, y 120 bytes en ROJSON, que escribe cada nombre una vez" width="760">
</picture>

Una lista de registros en JSON repite todos los nombres de campo en cada registro. ROJSON escribe el nombre una vez y pone a continuación todos los valores de ese campo. El archivo ocupa menos, y el lector puede saltarse los campos que no necesita.

Los archivos terminan en `.rojson`. En HTTP, el tipo es `application/vnd.rojson`.

**En esta página:** [Pruébalo](#pruébalo) | [Tamaño y tiempo](#tamaño-y-tiempo) | [Cuándo usarlo](#cuándo-usarlo) | [Bibliotecas](#bibliotecas) | [Compatibilidad](#compatibilidad) | [Cómo contribuir](#cómo-contribuir) | [Seguridad](#seguridad) | [Versiones](#versiones)

## Pruébalo

La biblioteca de JavaScript es un solo archivo sin dependencias, así que es la más rápida de probar. Necesitas Node.js 22 o posterior.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Guarda esto como `example.mjs`:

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

Ejecuta `node example.mjs`. Primero muestra los pedidos completos y después solo los campos solicitados:

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

El archivo tiene 56 bytes. Los mismos pedidos en JSON, sin espacios, tienen 83. Este es el archivo completo, con los nombres de campo en naranja:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.es.svg">
  <img src="../.github/images/file-light.es.svg" alt="Los 56 bytes del archivo: firma y versión, 2 registros con 3 campos, después los nombres id, customer y total, cada uno seguido de sus valores, y un CRC-32 al final" width="600">
</picture>

Los archivos más grandes normalmente también se comprimen. La [especificación](../spec/SPEC.md) explica cada byte.

## Tamaño y tiempo

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/es-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/es-light.svg" alt="30 000 pedidos anidados: JSON 8,30 MB, MessagePack 6,55 MB, JSON + zlib 1,20 MB, Parquet + zstd 0,86 MB, ROJSON 0,49 MB" width="680">
</picture>

Son 30 000 pedidos, cada uno con un cliente y hasta 5 artículos, escritos en Python. Leer esos mismos pedidos tarda:

- **Python:** 133 ms con `json`, 81 ms con `orjson` y 33 ms con ROJSON.
- **Node.js:** 71 ms con `JSON.parse` y 57 ms con ROJSON. Abrir un solo campo, 5 ms.
- **PHP con la extensión:** 86 ms con `json_decode` y 28 ms con ROJSON. Abrir un solo campo, 0,9 ms.

Los datos son sintéticos, y el resultado depende de la forma de tus datos. La página [Rendimiento](https://rojson.org/es/performance) tiene más formatos, lenguajes y conjuntos de datos. Los programas de [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) repiten las mediciones.

## Cuándo usarlo

ROJSON funciona bien para:

- **Listas de registros**, como respuestas de API, exportaciones, registros de eventos y series temporales.
- **Leer pocos campos** de un archivo grande. Los demás campos se saltan.
- **Imágenes y otros archivos dentro de los datos.** Los bytes tienen su propio tipo. En JSON se convierten en texto base64, que ocupa un 33 % más.
- **Enteros grandes.** Se mantienen exactos más allá de 2<sup>53</sup>, donde muchos lectores de JSON redondean.

JSON es la mejor opción cuando:

- **Alguien lee o edita el archivo a mano.** Un archivo ROJSON necesita una herramienta para leerse.
- **Cada documento es pequeño.** En Python, un archivo de configuración de 1011 bytes pasa a 463 bytes, pero escribirlo tarda 17 µs, frente a 0,9 µs con `orjson`.
- **Los datos son sobre todo textos largos.** En la muestra de texto de las mediciones, ROJSON ocupa solo un 6 % menos que JSON sin comprimir.
- **Escribes mucho más de lo que lees, en JavaScript o en PHP sin la extensión.** En Node.js, escribir los 30 000 pedidos tarda 192 ms, frente a 48 ms con `JSON.stringify`.

## Bibliotecas

Cada nombre abre la guía de ese lenguaje.

<a href="https://rojson.org/es/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP y Laravel" height="30"></a>
<a href="https://rojson.org/es/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/es/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js y JavaScript" height="30"></a>
<a href="https://rojson.org/es/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java y Kotlin" height="30"></a>
<a href="https://rojson.org/es/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/es/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/es/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/es/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart y Flutter" height="30"></a>
<a href="https://rojson.org/es/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/es/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C y C++" height="30"></a>
<a href="https://rojson.org/es/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> El paquete de Rust está en crates.io. Los demás todavía no están en los registros públicos. Por ahora, úsalos desde este repositorio.

Clona el repositorio junto a la carpeta de tu proyecto y ejecuta los comandos siguientes dentro de tu proyecto:

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 o posterior, con `zlib`. Código en [packages/php](../packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

La [extensión nativa](../packages/php-ext), opcional, tiene las mismas funciones y es más rápida. Para compilarla y ejecutar sus pruebas con Docker, desde la raíz de este repositorio:

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 o posterior. La instalación compila la biblioteca, por lo que necesita Rust 1.82 o posterior. Código en [packages/python](../packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

También instala un comando que muestra lo que contiene un archivo:

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript y TypeScript</b></summary>
<br>

Node.js 22 o posterior y navegadores actuales. Los tipos están incluidos. Código en [packages/javascript](../packages/javascript).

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
<summary><b>Java y Kotlin</b></summary>
<br>

Java 17 o posterior, sin dependencias. Código en [packages/java](../packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

Esto crea `rojson-0.5.0.jar` en `packages/java/build`. Añádelo al classpath de tu proyecto.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 o posterior, sin dependencias. Código en [packages/dotnet](../packages/dotnet).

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

Go 1.23 o posterior, solo con la biblioteca estándar. Código en [packages/go](../packages/go).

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

Ruby 3.2 o posterior, sin dependencias. Código en [packages/ruby](../packages/ruby).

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
<summary><b>Dart y Flutter</b></summary>
<br>

Dart 3.3 o posterior, sin dependencias. Código en [packages/dart](../packages/dart).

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

Swift 5.9 o posterior. En Linux necesita el paquete `zlib1g-dev`. Código en [packages/swift](../packages/swift).

En `Package.swift`, la primera línea va en las dependencias del paquete, y la segunda, en las del target:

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
<summary><b>C y C++</b></summary>
<br>

C11 o C++17, con `zlib`. Código en [packages/c](../packages/c), que también muestra las funciones de C.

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

Rust 1.82 o posterior. Código en [packages/rust](../packages/rust).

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

La carpeta [examples](../examples) tiene la misma API de pedidos en la mayoría de estos lenguajes. Swift y C++ solo tienen el cliente. Los ejemplos obtienen los paquetes de los registros, así que solo funcionarán cuando los paquetes estén publicados.

## Compatibilidad

Un archivo escrito por una biblioteca debe abrirse en todas las demás. Dos conjuntos de pruebas lo comprueban:

- **El kit de pruebas.** [spec/conformance.json](../spec/conformance.json) tiene 68 archivos válidos, que toda biblioteca debe leer, y 80 archivos no válidos, que toda biblioteca debe rechazar. GitHub Actions lo ejecuta en cada biblioteca con cada push a `main` y con cada pull request.
- **Las pruebas cruzadas.** [tests/test_rojson.py](../tests/test_rojson.py) compara las bibliotecas con [spec/rojson_ref.py](../spec/rojson_ref.py), una implementación corta escrita para leerse. Cada biblioteca intercambia con ella 2000 documentos aleatorios en ambos sentidos. Después, las dos reciben 10 000 archivos alterados y deben aceptar los mismos, con los mismos valores.

Las pruebas cruzadas cubren todas las bibliotecas menos dos. La de Python usa el código de Rust, y la extensión de PHP tiene su propia comparación con la biblioteca de PHP.

Hay una diferencia conocida. Los objetos de PHP no pueden tener un nombre de campo que empiece con un byte cero, así que `rojson_decode` rechaza ese tipo de archivo, salvo que pidas arrays.

## Cómo contribuir

Las preguntas, los problemas y las ideas van en las [issues](https://github.com/rojson-org/rojson/issues).

### Qué hay en cada carpeta

- [spec](../spec): la especificación, el kit de pruebas y la implementación de referencia.
- [packages](../packages): las bibliotecas, una carpeta para cada una.
- [examples](../examples): una API de pedidos que usa las bibliotecas.
- [tests](../tests): las pruebas cruzadas.
- [tools](../tools): el programa que actualiza las licencias de otros autores.
- [docs](../docs): esta página en otros idiomas.

El proyecto tiene otros repositorios: [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) mide el tamaño y el tiempo, [rojson-website](https://github.com/rojson-org/rojson-website) contiene el sitio web y [rojson-brand](https://github.com/rojson-org/rojson-brand) contiene el logotipo.

### Cómo ejecutar las pruebas

Ejecuta estos comandos desde la raíz del repositorio. Solo necesitas los de la biblioteca que cambiaste.

<details>
<summary><b>Comandos de cada biblioteca</b></summary>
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

C y C++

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

Para comprobar la referencia, las pruebas cruzadas solo necesitan Python 3:

```sh
python tests/test_rojson.py
```

También comprueban cada biblioteca que esté lista para ejecutarse en tu equipo y omiten las demás. JavaScript, PHP y Ruby no necesitan preparación. Para Java, .NET y C, ejecuta antes los comandos de arriba. Las demás necesitan un pequeño programa:

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Para Dart y Swift, compila `packages/dart/tool/cross.dart` y el producto `cross` de `packages/swift`, y pon cada programa en `build/cross` dentro de la carpeta de su biblioteca.

### Cómo añadir un lenguaje

Lee `spec/SPEC.md` y después haz que tu biblioteca supere todos los casos de `spec/conformance.json`. `spec/rojson_ref.py` es una implementación corta escrita para leerse.

Para comparar tu biblioteca con la referencia en archivos aleatorios y alterados, escribe un pequeño programa que lea un mensaje por línea:

- `read`: recibe ROJSON en hexadecimal y muestra JSON, o `ERROR` si rechaza el archivo;
- `write`: recibe JSON y muestra ROJSON en hexadecimal.

Añádelo a `HARNESSES` en `tests/test_rojson.py` y ejecuta `python tests/test_rojson.py`.

## Seguridad

Un archivo pequeño puede declarar una cantidad enorme de datos, por eso cada biblioteca limita lo que abre. Puedes definir tus propios límites para datos de origen desconocido.

El CRC-32 de cada archivo detecta daños accidentales. No protege contra la manipulación, y el contenido no está cifrado. Para enviar datos privados, usa TLS. Para demostrar quién escribió un archivo, usa una firma digital.

Para informar de una vulnerabilidad, usa el [formulario privado](https://github.com/rojson-org/rojson/security/advisories/new) o escribe a security@rojson.org. No abras una issue pública, por favor. [SECURITY.md](../SECURITY.md) dice qué incluir, y la [página de seguridad](https://rojson.org/es/security) tiene más detalles.

## Versiones

La versión actual es la 0.5.0. Hasta la versión 1.0, un archivo solo se abre en la misma serie 0.x que lo escribió: un archivo de la 0.5 se abre en cualquier versión 0.5, pero no en la 0.6. Conserva los datos originales si necesitas guardarlos durante mucho tiempo.

## Licencia

La especificación, las bibliotecas y los ejemplos usan la [licencia MIT](../LICENSE). El nombre y el logotipo de ROJSON tienen [sus propias reglas](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

El paquete de Python y la extensión de PHP incluyen bibliotecas de Rust compiladas de otros autores. Sus licencias están en el `THIRD-PARTY-LICENSES.txt` de cada paquete. Después de cambiar una dependencia de Rust, ejecuta `python tools/third_party_licenses.py`.

## ☕ Ayuda a reponer el café

ROJSON es gratuito, pero se escribe con mucho café. Si te ahorró algunos bytes, puedes ayudar a que al desarrollador no se le acabe.

ROJSON no tiene moneda ni token. Solo café.

**Bitcoin** (red Bitcoin)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (red Ethereum) y **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Comprueba la red antes de enviar, porque las transferencias no se pueden deshacer. ¡Gracias!
