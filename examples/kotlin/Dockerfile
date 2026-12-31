FROM gradle:9-jdk25 AS build
WORKDIR /app
COPY . .
RUN gradle --no-daemon installDist

FROM eclipse-temurin:25-jre
COPY --from=build /app/build/install/shop /app
USER nobody
EXPOSE 8000
CMD ["/app/bin/shop"]
