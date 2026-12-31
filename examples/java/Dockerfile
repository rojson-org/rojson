FROM maven:3-eclipse-temurin-25 AS build
WORKDIR /app
COPY . .
RUN mvn -q package

FROM eclipse-temurin:25-jre
COPY --from=build /app/target/shop.jar /app/shop.jar
USER nobody
EXPOSE 8000
CMD ["java", "-jar", "/app/shop.jar"]
