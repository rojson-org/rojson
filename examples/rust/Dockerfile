FROM rust:1-slim AS build
WORKDIR /app
COPY . .
RUN cargo build --release

FROM debian:trixie-slim
COPY --from=build /app/target/release/shop /usr/local/bin/
USER nobody
EXPOSE 8000
CMD ["shop"]
