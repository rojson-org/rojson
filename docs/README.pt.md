[English](../README.md) | **Português** | [Español](README.es.md) | [Français](README.fr.md) | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | [Deutsch](README.de.md) | [Русский](README.ru.md)

<a href="https://rojson.org/pt"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/logo.svg" alt="ROJSON" width="420"></a>

**O ROJSON guarda e transporta os mesmos dados do JSON, em um arquivo binário organizado em colunas. Cada nome de campo é escrito uma vez, e você pode abrir só os campos de que precisa.**

[![Tests](https://github.com/rojson-org/rojson/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/rojson-org/rojson/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f79300)](../LICENSE)

[Site](https://rojson.org/pt) | [Primeiros passos](https://rojson.org/pt/quickstart) | [Especificação](../spec/SPEC.md) | [Exemplos](https://rojson.org/pt/examples) | [Desempenho](https://rojson.org/pt/performance)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/columns-light.svg" alt="Os mesmos cinco registros ocupam 265 bytes em JSON, que repete cada nome de campo, e 120 bytes em ROJSON, que escreve cada nome uma vez" width="760">
</picture>

Uma lista de registros em JSON repete todos os nomes de campo em todos os registros. O ROJSON escreve o nome uma vez e coloca depois dele todos os valores daquele campo. O arquivo fica menor, e quem lê pode pular os campos de que não precisa.

Os arquivos terminam em `.rojson`. Em HTTP, o tipo é `application/vnd.rojson`.

**Nesta página:** [Experimente](#experimente) | [Tamanho e tempo](#tamanho-e-tempo) | [Quando usar](#quando-usar) | [Bibliotecas](#bibliotecas) | [Compatibilidade](#compatibilidade) | [Como contribuir](#como-contribuir) | [Segurança](#segurança) | [Versões](#versões)

## Experimente

A biblioteca de JavaScript é um único arquivo sem dependências, por isso é a mais rápida de experimentar. Você precisa do Node.js 22 ou mais recente.

```sh
git clone https://github.com/rojson-org/rojson
mkdir shop
cd shop
npm init -y
npm install ../rojson/packages/javascript
```

Salve este código como `example.mjs`:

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

Execute `node example.mjs`. Ele mostra primeiro os pedidos completos e depois só os campos pedidos:

```js
[
  { id: 1, customer: 'Kelly', total: 59.9 },
  { id: 2, customer: 'Lucas', total: 12.5 }
]
[ { id: 1, total: 59.9 }, { id: 2, total: 12.5 } ]
```

O arquivo tem 56 bytes. Os mesmos pedidos em JSON, sem espaços, têm 83. Este é o arquivo inteiro, com os nomes de campo em laranja:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../.github/images/file-dark.pt.svg">
  <img src="../.github/images/file-light.pt.svg" alt="Os 56 bytes do arquivo: assinatura e versão, 2 registros com 3 campos, depois os nomes id, customer e total, cada um seguido de seus valores, e um CRC-32 no final" width="600">
</picture>

Arquivos maiores normalmente também são comprimidos. A [especificação](../spec/SPEC.md) explica cada byte.

## Tamanho e tempo

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/pt-dark.svg">
  <img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/sizes/pt-light.svg" alt="30 mil pedidos aninhados: JSON 8,30 MB, MessagePack 6,55 MB, JSON + zlib 1,20 MB, Parquet + zstd 0,86 MB, ROJSON 0,49 MB" width="680">
</picture>

São 30 mil pedidos, cada um com um cliente e até 5 itens, escritos em Python. Ler esses mesmos pedidos leva:

- **Python:** 133 ms com `json`, 81 ms com `orjson` e 33 ms com ROJSON.
- **Node.js:** 71 ms com `JSON.parse` e 57 ms com ROJSON. Para abrir um só campo, 5 ms.
- **PHP com a extensão:** 86 ms com `json_decode` e 28 ms com ROJSON. Para abrir um só campo, 0,9 ms.

Os dados são sintéticos, e o resultado depende do formato dos seus dados. A página [Desempenho](https://rojson.org/pt/performance) tem mais formatos, linguagens e conjuntos de dados. Os programas do [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) repetem as medições.

## Quando usar

O ROJSON funciona bem para:

- **Listas de registros**, como respostas de API, exportações, logs e séries temporais.
- **Ler poucos campos** de um arquivo grande. Os outros campos são pulados.
- **Imagens e outros arquivos dentro dos dados.** Bytes têm um tipo próprio. Em JSON eles viram texto base64, que é 33% maior.
- **Inteiros grandes.** Eles continuam exatos acima de 2<sup>53</sup>, onde muitos leitores de JSON arredondam.

O JSON é a melhor escolha quando:

- **Pessoas leem ou editam o arquivo à mão.** Um arquivo ROJSON precisa de uma ferramenta para ser lido.
- **Cada documento é pequeno.** Em Python, um arquivo de configuração de 1.011 bytes passa a ter 463 bytes, mas escrevê-lo leva 17 µs, contra 0,9 µs com `orjson`.
- **Os dados são quase todos textos longos.** Na amostra de texto das medições, o ROJSON é só 6% menor que o JSON sem compressão.
- **Você escreve muito mais do que lê, em JavaScript ou em PHP sem a extensão.** No Node.js, escrever os 30 mil pedidos leva 192 ms, contra 48 ms com `JSON.stringify`.

## Bibliotecas

Cada nome abre o guia da linguagem.

<a href="https://rojson.org/pt/php"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/php-laravel.svg" alt="PHP e Laravel" height="30"></a>
<a href="https://rojson.org/pt/python"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/python.svg" alt="Python" height="30"></a>
<a href="https://rojson.org/pt/javascript"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/nodejs.svg" alt="Node.js e JavaScript" height="30"></a>
<a href="https://rojson.org/pt/java"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/java.svg" alt="Java e Kotlin" height="30"></a>
<a href="https://rojson.org/pt/dotnet"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dotnet.svg" alt=".NET" height="30"></a>
<a href="https://rojson.org/pt/go"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/go.svg" alt="Go" height="30"></a>
<a href="https://rojson.org/pt/ruby"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/ruby.svg" alt="Ruby" height="30"></a>
<a href="https://rojson.org/pt/dart"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/dart.svg" alt="Dart e Flutter" height="30"></a>
<a href="https://rojson.org/pt/swift"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/swift.svg" alt="Swift" height="30"></a>
<a href="https://rojson.org/pt/cpp"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/cpp.svg" alt="C e C++" height="30"></a>
<a href="https://rojson.org/pt/languages"><img src="https://raw.githubusercontent.com/rojson-org/.github/main/profile/images/install/rust.svg" alt="Rust" height="30"></a>

> [!NOTE]
> O pacote Rust está no crates.io. Os outros ainda não estão nos distribuidores públicos. Por enquanto, use-os a partir deste repositório.

Clone o repositório ao lado da pasta do seu projeto e execute os comandos abaixo dentro do seu projeto:

```sh
git clone https://github.com/rojson-org/rojson
```

<details>
<summary><b>PHP</b></summary>
<br>

PHP 8.1 ou mais recente, com `zlib`. Código em [packages/php](../packages/php).

```sh
composer config repositories.rojson path ../rojson/packages/php
composer require rojson/rojson:@dev
```

```php
$bytes = rojson_encode($orders);

$orders = rojson_decode($bytes, true);
$ids = rojson_decode($bytes, true, fields: ['id']);
```

A [extensão nativa](../packages/php-ext), opcional, tem as mesmas funções e é mais rápida. Para compilar a extensão e executar os testes dela com Docker, a partir da raiz deste repositório:

```sh
cd packages/php-ext/docker
docker compose run --rm --build php tests
```

</details>

<details>
<summary><b>Python</b></summary>
<br>

Python 3.10 ou mais recente. A instalação compila a biblioteca, por isso precisa do Rust 1.82 ou mais recente. Código em [packages/python](../packages/python).

```sh
pip install ../rojson/packages/python
```

```python
import rojson

data = rojson.dumps(orders)

orders = rojson.loads(data)
ids = rojson.loads(data, fields=["id"])
```

Ela também instala um comando que mostra o que há dentro de um arquivo:

```sh
rojson inspect orders.rojson
```

</details>

<details>
<summary><b>JavaScript e TypeScript</b></summary>
<br>

Node.js 22 ou mais recente e navegadores atuais. Os tipos já vêm incluídos. Código em [packages/javascript](../packages/javascript).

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
<summary><b>Java e Kotlin</b></summary>
<br>

Java 17 ou mais recente, sem dependências. Código em [packages/java](../packages/java).

```sh
sh ../rojson/packages/java/build.sh
```

Isso cria o `rojson-0.5.0.jar` em `packages/java/build`. Adicione esse arquivo ao classpath do seu projeto.

```java
byte[] bytes = Rojson.encode(orders);

List<Order> restored = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

</details>

<details>
<summary><b>.NET</b></summary>
<br>

.NET 8 ou mais recente, sem dependências. Código em [packages/dotnet](../packages/dotnet).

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

Go 1.23 ou mais recente, só com a biblioteca padrão. Código em [packages/go](../packages/go).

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

Ruby 3.2 ou mais recente, sem dependências. Código em [packages/ruby](../packages/ruby).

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
<summary><b>Dart e Flutter</b></summary>
<br>

Dart 3.3 ou mais recente, sem dependências. Código em [packages/dart](../packages/dart).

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

Swift 5.9 ou mais recente. No Linux, precisa do pacote `zlib1g-dev`. Código em [packages/swift](../packages/swift).

No `Package.swift`, a primeira linha vai nas dependências do pacote, e a segunda, nas do alvo:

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
<summary><b>C e C++</b></summary>
<br>

C11 ou C++17, com `zlib`. Código em [packages/c](../packages/c), que também mostra as funções em C.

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

Rust 1.82 ou mais recente. Código em [packages/rust](../packages/rust).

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

A pasta [examples](../examples) tem a mesma API de pedidos na maioria dessas linguagens. Swift e C++ têm só o cliente. Os exemplos baixam os pacotes dos distribuidores, então só vão funcionar depois que os pacotes forem publicados.

## Compatibilidade

Um arquivo escrito por uma biblioteca deve abrir em todas as outras. Dois conjuntos de testes verificam isso:

- **O kit de testes.** O [spec/conformance.json](../spec/conformance.json) tem 68 arquivos válidos, que toda biblioteca deve ler, e 80 arquivos inválidos, que toda biblioteca deve recusar. O GitHub Actions executa o kit em cada biblioteca a cada envio para `main` e a cada pull request.
- **Os testes cruzados.** O [tests/test_rojson.py](../tests/test_rojson.py) compara as bibliotecas com o [spec/rojson_ref.py](../spec/rojson_ref.py), uma implementação curta, escrita para ser lida. Cada biblioteca troca com ela 2 mil documentos aleatórios nos dois sentidos. Depois, as duas recebem 10 mil arquivos adulterados e devem aceitar os mesmos, com os mesmos valores.

Os testes cruzados cobrem todas as bibliotecas, menos duas. A de Python usa o código em Rust, e a extensão PHP tem sua própria comparação com a biblioteca PHP.

Há uma diferença conhecida. Objetos PHP não podem ter um nome de campo que começa com um byte zero, então `rojson_decode` recusa um arquivo assim, a menos que você peça arrays.

## Como contribuir

Dúvidas, problemas e ideias vão para as [issues](https://github.com/rojson-org/rojson/issues).

### O que há em cada pasta

- [spec](../spec): a especificação, o kit de testes e a implementação de referência.
- [packages](../packages): as bibliotecas, uma pasta para cada.
- [examples](../examples): uma API de pedidos que usa as bibliotecas.
- [tests](../tests): os testes cruzados.
- [tools](../tools): o programa que atualiza as licenças de outros autores.
- [docs](../docs): esta página em outros idiomas.

O projeto tem outros repositórios: o [rojson-benchmarks](https://github.com/rojson-org/rojson-benchmarks) mede tamanho e tempo, o [rojson-website](https://github.com/rojson-org/rojson-website) tem o site, e o [rojson-brand](https://github.com/rojson-org/rojson-brand) tem o logotipo.

### Como executar os testes

Execute estes comandos a partir da raiz do repositório. Você só precisa dos comandos da biblioteca que alterou.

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

C e C++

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

Para verificar a referência, os testes cruzados só precisam do Python 3:

```sh
python tests/test_rojson.py
```

Eles também verificam cada biblioteca que estiver pronta para rodar no seu computador e pulam as outras. JavaScript, PHP e Ruby não precisam de preparação. Para Java, .NET e C, execute antes os comandos acima. As demais precisam de um pequeno programa:

```sh
cargo build --release --examples --manifest-path packages/rust/Cargo.toml
go -C packages/go build -o build/cross ./internal/cross
```

Para Dart e Swift, compile `packages/dart/tool/cross.dart` e o produto `cross` de `packages/swift`, e coloque cada programa em `build/cross`, dentro da pasta da biblioteca correspondente.

### Como adicionar uma linguagem

Leia `spec/SPEC.md` e depois faça sua biblioteca passar em todos os casos de `spec/conformance.json`. O `spec/rojson_ref.py` é uma implementação curta, escrita para ser lida.

Para comparar sua biblioteca com a referência em arquivos aleatórios e adulterados, escreva um pequeno programa que leia uma mensagem por linha:

- `read`: recebe ROJSON em hexadecimal e mostra JSON, ou `ERROR` se recusar o arquivo;
- `write`: recebe JSON e mostra ROJSON em hexadecimal.

Adicione o programa a `HARNESSES`, em `tests/test_rojson.py`, e execute `python tests/test_rojson.py`.

## Segurança

Um arquivo pequeno pode declarar uma quantidade enorme de dados, por isso toda biblioteca limita o que abre. Você pode definir seus próprios limites para dados de origem desconhecida.

O CRC-32 de cada arquivo encontra danos acidentais. Ele não protege contra adulteração, e o conteúdo não é criptografado. Para enviar dados privados, use TLS. Para provar quem escreveu um arquivo, use uma assinatura digital.

Para relatar uma vulnerabilidade, use o [formulário privado](https://github.com/rojson-org/rojson/security/advisories/new) ou escreva para security@rojson.org. Por favor, não abra uma issue pública. O [SECURITY.md](../SECURITY.md) diz o que incluir, e a [página de segurança](https://rojson.org/pt/security) tem mais detalhes.

## Versões

A versão atual é a 0.5.0. Até a versão 1.0, um arquivo só abre na mesma série 0.x que o escreveu: um arquivo da 0.5 abre em qualquer versão 0.5, mas não na 0.6. Guarde os dados originais se precisar mantê-los por muito tempo.

## Licença

A especificação, as bibliotecas e os exemplos usam a [licença MIT](../LICENSE). O nome e o logotipo ROJSON têm [regras próprias](https://github.com/rojson-org/rojson-brand/blob/main/LICENSE.md).

O pacote Python e a extensão PHP incluem bibliotecas Rust compiladas de outros autores. As licenças delas estão no `THIRD-PARTY-LICENSES.txt` de cada pacote. Depois de alterar uma dependência Rust, execute `python tools/third_party_licenses.py`.

## ☕ Ajude a repor o café

O ROJSON é gratuito, mas é escrito à base de muito café. Se ele economizou alguns bytes para você, ajude o desenvolvedor a manter o estoque.

Não existe moeda nem token do ROJSON. Só café.

**Bitcoin** (rede Bitcoin)

```
bc1qpnp7jysrfzt6j99fap3vrnxul5vxekpfem5622
```

**Ethereum** (rede Ethereum) e **BNB** (BNB Smart Chain)

```
0xe5BF3EA715c946530b01451fe2AbbeC5dFC5F0C4
```

Confira a rede antes de enviar, porque a transferência não pode ser desfeita. Obrigado!
