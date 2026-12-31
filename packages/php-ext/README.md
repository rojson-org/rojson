# ROJSON extension for PHP

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires PHP 8.1 or later, with or without threads (ZTS).

The extension has the same functions as the [PHP library](https://github.com/rojson-org/rojson/tree/main/packages/php), but it does the work in native code.

## Try it with Docker

See [`docker/`](https://github.com/rojson-org/rojson/tree/main/packages/php-ext/docker). You only need Docker.

## Install

You need the PHP headers (`php-dev`), a C compiler and Rust 1.82 or later.

With [PIE](https://github.com/php/pie), the installer for PHP extensions:

```sh
pie install rojson/extension
```

From the source code, in the folder of the extension:

```sh
phpize
./configure
make
sudo make install
```

Then add `extension=rojson` to `php.ini` and restart PHP-FPM. To check, run `php -m | grep rojson`.

A static PHP, such as the one in Laravel Herd Lite, cannot load extensions. In that case, use the PHP library.

## What you get

- The functions `rojson_encode` and `rojson_decode`, with the same arguments as the library.
- The classes `Rojson\Bytes`, `Rojson\BigInt` and `Rojson\RojsonException`.
- The constants `ROJSON_VERSION` and `ROJSON_FORMAT`.

To write and read record by record (`Rojson\Rojson::writeStream` and `readStream`), install the library too. It uses the extension when both are present. Your code stays the same.

## Memory and threads

- For a large document, the extension uses up to 8 threads while the function runs.
- `memory_limit` covers the data that PHP receives. It does not cover the memory that the Rust code uses during the conversion.
- When you open data from an unknown source, `maxValues` and `maxBytes` set the limits. The defaults depend on the size of the input.

## Tests

The tests are in the main repository. Run them from the folder [packages/php-ext](https://github.com/rojson-org/rojson/tree/main/packages/php-ext):

```sh
php -d extension=./modules/rojson.so ../php/tests/run.php
php -d extension=./modules/rojson.so tests/hostile.php
php -d extension=./modules/rojson.so tests/compare.php
```

`hostile.php` tries to break the encoder with user code. `compare.php` checks that the extension and the library give the same result, with random and corrupted data.

## License

[MIT](LICENSE). The licenses of the Rust libraries inside the compiled extension are in [THIRD-PARTY-LICENSES.txt](THIRD-PARTY-LICENSES.txt).
