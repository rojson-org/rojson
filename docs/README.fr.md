[English](../README.md) | [Português](README.pt.md) | [Español](README.es.md) | **Français** | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | [Deutsch](README.de.md) | [Русский](README.ru.md)

<a href="https://rojson.org/fr"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**ROJSON stocke et transporte les mêmes données que JSON, dans un fichier binaire organisé en colonnes. Chaque nom de champ est écrit une seule fois, et vous pouvez ouvrir uniquement les champs dont vous avez besoin.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[Site web](https://rojson.org/fr) | [Démarrage rapide](https://rojson.org/fr/quickstart) | [Spécification](../spec/SPEC.md) | [Exemples](https://rojson.org/fr/examples) | [Performances](https://rojson.org/fr/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="Les mêmes cinq enregistrements occupent 265 octets en JSON, qui répète chaque nom de champ, et 120 octets en ROJSON, qui écrit chaque nom une seule fois" width="760">
</picture>

En JSON, une liste d'enregistrements répète tous les noms de champs dans chaque enregistrement. ROJSON écrit le nom une fois, puis place à la suite toutes les valeurs de ce champ. Le fichier est plus petit, et un lecteur peut sauter les champs dont il n'a pas besoin.

Les fichiers se terminent par `.rojson`. En HTTP, le type est `application/vnd.rojson`.

**Sur cette page :** [Essayer](#essayer) | [Taille et temps](#taille-et-temps) | [Quand l'utiliser](#quand-lutiliser) | [Bibliothèques](#bibliothèques) | [Compatibilité](#compatibilité) | [Contribuer](#contribuer) | [Sécurité](#sécurité) | [Versions](#versions)

## Essayer

La bibliothèque JavaScript tient dans un seul fichier, sans dépendances : c'est la plus rapide à essayer. Il vous faut Node.js 22 ou une version ultérieure.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Enregistrez ce code sous le nom `example.mjs` :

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

Lancez `node example.mjs`. Le programme affiche d'abord les commandes complètes, puis seulement les champs demandés :

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

Le fichier fait 56 octets. Les mêmes commandes en JSON, sans espaces, en font 83. Voici le fichier entier, avec les noms de champs en orange :

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.fr.svg">
  <img src="../.github/images/file-light.fr.svg" alt="Les 56 octets du fichier : signature et version, 2 enregistrements de 3 champs, puis les noms id, customer et total, chacun suivi de ses valeurs, et un CRC-32 à la fin" width="600">
</picture>

Les fichiers plus gros sont en général aussi compressés. La [spécification](../spec/SPEC.md) explique chaque octet.

## Taille et temps

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/fr-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/fr-light.svg" alt="30 000 commandes imbriquées : JSON 8,30 Mo, MessagePack 6,55 Mo, JSON + zlib 1,20 Mo, Parquet + zstd 0,86 Mo, ROJSON 0,49 Mo" width="680">
</picture>

Il s'agit de 30 000 commandes, chacune avec un client et jusqu'à 5 articles, écrites en Python. Lire ces mêmes commandes prend :

- **Python :** 133 ms avec `json`, 81 ms avec `orjson` et 33 ms avec ROJSON.
- **Node.js :** 71 ms avec `JSON.parse` et 57 ms avec ROJSON. Pour ouvrir un seul champ, 5 ms.
- **PHP avec l'extension :** 86 ms avec `json_decode` et 28 ms avec ROJSON. Pour ouvrir un seul champ, 0,9 ms.

Les données sont synthétiques, et le résultat dépend de la forme de vos données. La page [Performances](https://rojson.org/fr/performance) présente d'autres formats, langages et jeux de données. Les programmes de [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) permettent de refaire les mesures.

## Quand l'utiliser

ROJSON convient bien pour :

- **Les listes d'enregistrements**, comme les réponses d'API, les exports, les journaux et les séries temporelles.
- **La lecture de quelques champs** d'un gros fichier. Les autres champs sont sautés.
- **Les images et autres fichiers dans les données.** Les octets ont leur propre type. En JSON, ils deviennent du texte base64, 33 % plus gros.
- **Les grands entiers.** Ils restent exacts au-delà de 2<sup>53</sup>, là où de nombreux lecteurs JSON les arrondissent.

JSON est le meilleur choix quand :

- **Des personnes lisent ou modifient le fichier à la main.** Un fichier ROJSON ne se lit qu'avec un outil.
- **Chaque document est petit.** En Python, un fichier de configuration de 1 011 octets passe à 463 octets, mais l'écrire prend 17 µs, contre 0,9 µs avec `orjson`.
- **Les données sont surtout de longs textes.** Dans l'échantillon de texte des mesures, ROJSON n'est que 6 % plus petit que JSON non compressé.
- **Vous écrivez beaucoup plus que vous ne lisez, en JavaScript ou en PHP sans l'extension.** Dans Node.js, écrire les 30 000 commandes prend 192 ms, contre 48 ms avec `JSON.stringify`.

## Bibliothèques

Chaque nom ouvre le guide du langage.

<a href="https://rojson.org/fr/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP et Laravel" height="30"></a>
<a href="https://rojson.org/fr/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/fr/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js et JavaScript" height="30"></a>
<a href="https://rojson.org/fr/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java et Kotlin" height="30"></a>
<a href="https://rojson.org/fr/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/fr/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/fr/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/fr/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart et Flutter" height="30"></a>
<a href="https://rojson.org/fr/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/fr/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C et C++" height="30"></a>
<a href="https://rojson.org/fr/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> Le paquet Rust est sur crates.io. Les autres ne sont pas encore dans les registres publics. Pour l'instant, utilisez-les depuis ce dépôt.

Clonez le dépôt à côté du dossier de votre projet, puis lancez les commandes ci-dessous dans votre projet :

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 ou version ultérieure, avec `zlib`. Code dans [packages/php](../packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

L'[extension native](../packages/php-ext), facultative, a les mêmes fonctions et est plus rapide. Pour la compiler et lancer ses tests avec Docker, depuis la racine de ce dépôt :

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 ou version ultérieure. L'installation compile la bibliothèque et demande donc Rust 1.82 ou une version ultérieure. Code dans [packages/python](../packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

Elle installe aussi une commande qui montre ce que contient un fichier :

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript et TypeScript</b></summary>
<br>

Node.js 22 ou version ultérieure, et navigateurs actuels. Les types sont inclus. Code dans [packages/javascript](../packages/javascript).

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
<summary><b>Java et Kotlin</b></summary>
<br>

Java 17 ou version ultérieure, sans dépendances. Code dans [packages/java](../packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

Cette commande crée `rojson-0.5.0.jar` dans `packages/java/build`. Ajoutez ce fichier au classpath de votre projet.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 ou version ultérieure, sans dépendances. Code dans [packages/dotnet](../packages/dotnet).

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

Go 1.23 ou version ultérieure, avec la seule bibliothèque standard. Code dans [packages/go](../packages/go).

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

Ruby 3.2 ou version ultérieure, sans dépendances. Code dans [packages/ruby](../packages/ruby).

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
<summary><b>Dart et Flutter</b></summary>
<br>

Dart 3.3 ou version ultérieure, sans dépendances. Code dans [packages/dart](../packages/dart).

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

Swift 5.9 ou version ultérieure. Sous Linux, le paquet `zlib1g-dev` est nécessaire. Code dans [packages/swift](../packages/swift).

Dans `Package.swift`, la première ligne va dans les dépendances du paquet, et la seconde dans celles de la cible :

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
<summary><b>C et C++</b></summary>
<br>

C11 ou C++17, avec `zlib`. Code dans [packages/c](../packages/c), qui montre aussi les fonctions C.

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

Rust 1.82 ou version ultérieure. Code dans [packages/rust](../packages/rust).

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

Le dossier [examples](../examples) contient la même API de commandes dans la plupart de ces langages. Swift et C++ n'ont que le client. Les exemples prennent les paquets dans les registres : ils ne fonctionneront donc qu'après la publication des paquets.

## Compatibilité

Un fichier écrit par une bibliothèque doit s'ouvrir dans toutes les autres. Deux séries de tests le vérifient :

- **Le kit de tests.** [spec/conformance.json](../spec/conformance.json) contient 68 fichiers valides, que chaque bibliothèque doit lire, et 80 fichiers non valides, que chaque bibliothèque doit refuser. GitHub Actions le lance pour chaque bibliothèque à chaque push sur `main` et à chaque pull request.
- **Les tests croisés.** [tests/test_rojson.py](../tests/test_rojson.py) compare les bibliothèques avec [spec/rojson_ref.py](../spec/rojson_ref.py), une implémentation courte écrite pour être lue. Chaque bibliothèque échange avec elle 2 000 documents aléatoires dans les deux sens. Ensuite, les deux reçoivent 10 000 fichiers altérés et doivent accepter les mêmes, avec les mêmes valeurs.

Les tests croisés couvrent toutes les bibliothèques sauf deux. Celle de Python utilise le code Rust, et l'extension PHP a sa propre comparaison avec la bibliothèque PHP.

Il existe une différence connue. Un objet PHP ne peut pas avoir un nom de champ qui commence par un octet nul : `rojson_decode` refuse donc un tel fichier, sauf si vous demandez des tableaux.

## Contribuer

Les questions, les problèmes et les idées vont dans les [issues](https://github.com/rojson-org/rojson/issues).

### Contenu de chaque dossier

- [spec](../spec) : la spécification, le kit de tests et l'implémentation de référence.
- [packages](../packages) : les bibliothèques, un dossier pour chacune.
- [examples](../examples) : une API de commandes qui utilise les bibliothèques.
- [tests](../tests) : les tests croisés.
- [tools](../tools) : le programme qui met à jour les licences des autres auteurs.
- [docs](../docs) : cette page dans d'autres langues.

Le projet a d'autres dépôts : [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) mesure la taille et le temps, [rojson-website](https://github.com/rojson-org/rojson-website) contient le site et [rojson-brand](https://github.com/rojson-org/rojson-brand) contient le logo.

### Lancer les tests

Lancez ces commandes depuis la racine du dépôt. Seules celles de la bibliothèque que vous avez modifiée sont nécessaires.

<details>
<summary><b>Commandes de chaque bibliothèque</b></summary>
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

C et C++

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

Pour vérifier la référence, les tests croisés n'ont besoin que de Python 3 :

```sh
python tests/test_rojson.py
```

Ils vérifient aussi chaque bibliothèque prête à fonctionner sur votre ordinateur et ignorent les autres. JavaScript, PHP et Ruby ne demandent aucune préparation. Pour Java, .NET et C, lancez d'abord les commandes ci-dessus. Les autres ont besoin d'un petit programme :

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Pour Dart et Swift, compilez `packages/dart/tool/cross.dart` et le produit `cross` de `packages/swift`, puis placez chaque programme dans `build/cross`, dans le dossier de sa bibliothèque.

### Ajouter un langage

Lisez `spec/SPEC.md`, puis faites passer à votre bibliothèque tous les cas de `spec/conformance.json`. `spec/rojson_ref.py` est une implémentation courte écrite pour être lue.

Pour comparer votre bibliothèque avec la référence sur des fichiers aléatoires et altérés, écrivez un petit programme qui lit un message par ligne :

- `read` : reçoit du ROJSON en hexadécimal et affiche du JSON, ou `ERROR` s'il refuse le fichier ;
- `write` : reçoit du JSON et affiche du ROJSON en hexadécimal.

Ajoutez-le à `HARNESSES` dans `tests/test_rojson.py` et lancez `python tests/test_rojson.py`.

## Sécurité

Un petit fichier peut annoncer une énorme quantité de données : chaque bibliothèque limite donc ce qu'elle ouvre. Vous pouvez fixer vos propres limites pour les données de source inconnue.

Le CRC-32 de chaque fichier détecte les dommages accidentels. Il ne protège pas contre la falsification, et le contenu n'est pas chiffré. Pour envoyer des données privées, utilisez TLS. Pour prouver qui a écrit un fichier, utilisez une signature numérique.

Pour signaler une vulnérabilité, utilisez le [formulaire privé](https://github.com/rojson-org/rojson/security/advisories/new) ou écrivez à security@rojson.org. Merci de ne pas ouvrir d'issue publique. [SECURITY.md](../SECURITY.md) indique ce qu'il faut inclure, et la [page de sécurité](https://rojson.org/fr/security) donne plus de détails.

## Versions

La version actuelle est la 0.5.0. Jusqu'à la version 1.0, un fichier ne s'ouvre que dans la série 0.x qui l'a écrit : un fichier de la 0.5 s'ouvre dans toute version 0.5, mais pas dans la 0.6. Gardez les données d'origine si vous devez les conserver longtemps.

## Licence

La spécification, les bibliothèques et les exemples sont sous [licence MIT](../LICENSE). Le nom et le logo ROJSON ont [leurs propres règles](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

Le paquet Python et l'extension PHP incluent des bibliothèques Rust compilées d'autres auteurs. Leurs licences se trouvent dans le fichier `THIRD-PARTY-LICENSES.txt` de chaque paquet. Après avoir modifié une dépendance Rust, lancez `python tools/third_party_licenses.py`.

## ☕ Aidez à refaire le stock de café

ROJSON est gratuit, mais son développement carbure au café. S'il vous a fait gagner quelques octets, vous pouvez aider le développeur à ne pas en manquer.

ROJSON n'a ni monnaie ni jeton. Juste du café.

**Bitcoin** (réseau Bitcoin)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (réseau Ethereum) et **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Vérifiez le réseau avant l'envoi, car un transfert ne peut pas être annulé. Merci !
