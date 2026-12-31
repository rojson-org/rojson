FROM debian:trixie-slim AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates cmake g++ libcurl4-openssl-dev make pipx \
    && PIPX_BIN_DIR=/usr/local/bin pipx install conan==2.*
WORKDIR /app
COPY . .
RUN conan profile detect \
    && conan install . --output-folder=build --build=missing \
    && cmake -S . -B build -DCMAKE_TOOLCHAIN_FILE=conan_toolchain.cmake -DCMAKE_BUILD_TYPE=Release \
    && cmake --build build

FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends libcurl4t64 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/build/client /usr/local/bin/
USER nobody
CMD ["client"]
