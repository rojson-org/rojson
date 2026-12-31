ARG PHP_VERSION=8.4
ARG PHP_VARIANT=cli

FROM rust:1-slim AS core
WORKDIR /source
COPY .cargo .cargo
COPY packages/rust packages/rust
COPY packages/php-ext/core packages/php-ext/core
RUN cargo build --release --locked --manifest-path packages/php-ext/core/Cargo.toml --target-dir /target

FROM php:${PHP_VERSION}-cli AS extension
COPY --from=core /target/release/librojson_php.a /core/
COPY packages/php-ext /source
WORKDIR /source
RUN phpize \
    && ./configure ROJSON_CORE=/core/librojson_php.a \
    && make \
    && make install INSTALL_ROOT=/install

FROM php:${PHP_VERSION}-${PHP_VARIANT} AS base
COPY --from=extension /install /
COPY packages/php-ext/LICENSE packages/php-ext/THIRD-PARTY-LICENSES.txt /usr/local/share/doc/rojson/
RUN docker-php-ext-enable rojson

FROM base
COPY packages/php /rojson/packages/php
COPY packages/php-ext/tests /rojson/packages/php-ext/tests
COPY spec/conformance.json /rojson/spec/
COPY packages/php-ext/docker/entrypoint.sh packages/php-ext/docker/demo.php /rojson/docker/
WORKDIR /data
ENTRYPOINT ["sh", "/rojson/docker/entrypoint.sh"]
