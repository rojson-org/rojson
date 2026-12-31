# ROJSON for .NET

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires .NET 8 or newer, with no dependencies.

```sh
dotnet add package Rojson
```

```csharp
using Rojson;

byte[] bytes = RojsonSerializer.Serialize(new[] { new Order(1, "Kelly"), new Order(2, "Lucas") });
var orders = RojsonSerializer.Deserialize<List<Order>>(bytes);
var ids = RojsonSerializer.Deserialize(bytes, new() { Fields = ["Id"] });

record Order(long Id, string Customer);
```

Tests: `dotnet run --project tests -c Release`.

## License

[MIT](LICENSE)
