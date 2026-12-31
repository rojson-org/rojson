# ROJSON with Docker

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Docker with Compose.

This demo runs the PHP extension on the PHP version that you choose. Run it from this folder:

```sh
docker compose run --rm --build php
```

The default is PHP 8.4. To use another version, from 8.1 on:

```sh
PHP_VERSION=8.3 docker compose run --rm --build php
```

The first run is slow, because Docker downloads the images and compiles the extension. The Rust code is compiled only once, for all PHP versions.

## Use your own data

Put a `.json` file in this folder and pass its name:

```sh
docker compose run --rm php data.json
```

The demo shows the size and the time for JSON and for ROJSON. It also checks that the data comes back the same. It only reads your file, and the file never leaves your computer.

## Other commands

```sh
docker compose run --rm php tests    # tests of the library and the extension
docker compose run --rm php php -a   # PHP with the extension loaded
```

If you set `PHP_VERSION`, set it in every command.

## Base image

You can build an official PHP image with the extension and use it as the base of your own image. Set `PHP_VARIANT` to `cli`, `fpm` or `apache`. Run this from the root of the repository:

```bash
docker build -f packages/php-ext/docker/Dockerfile --target base --build-arg PHP_VARIANT=fpm -t rojson/php:8.4-fpm .
```
