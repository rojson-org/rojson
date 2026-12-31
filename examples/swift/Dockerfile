FROM swift:6.4 AS build
WORKDIR /app
COPY . .
RUN swift build -c release --static-swift-stdlib && cp "$(swift build -c release --static-swift-stdlib --show-bin-path)/Client" /client

FROM swift:6.4-slim
COPY --from=build /client /usr/local/bin/client
RUN useradd --create-home app
USER app
CMD ["client"]
