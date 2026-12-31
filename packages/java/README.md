# ROJSON for Java

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Java 17 or newer, with no dependencies.

```kotlin
implementation("org.rojson:rojson:0.5.0")
```

```xml
<dependency>
  <groupId>org.rojson</groupId>
  <artifactId>rojson</artifactId>
  <version>0.5.0</version>
</dependency>
```

```java
import org.rojson.Rojson;

record Order(long id, String customer) {}

byte[] bytes = Rojson.encode(List.of(new Order(1, "Kelly"), new Order(2, "Lucas")));
List<Order> orders = Rojson.decodeList(bytes, Order.class);
Object ids = Rojson.reader().fields("id").decode(bytes);
```

Build: `sh build.sh`. It needs only the JDK and creates `build/rojson-0.5.0.jar`.

Tests: `java -cp packages/java/build/test org.rojson.RojsonTest`, from the root of the repository.

## License

[MIT](LICENSE)
