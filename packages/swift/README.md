# ROJSON for Swift

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Swift 5.9 or newer and runs on iOS 15, macOS 12, tvOS 15, watchOS 8, visionOS 1 and Linux. The only dependency is the system zlib.

```swift
.package(url: "https://github.com/rojson-org/rojson-swift", from: "0.5.0")
```

```swift
import Rojson

struct Order: Codable {
    let id: Int
    let customer: String
}

let bytes = try RojsonEncoder().encode([Order(id: 1, customer: "Kelly"), Order(id: 2, customer: "Lucas")])
let orders = try RojsonDecoder().decode([Order].self, from: bytes)
let ids = try RojsonDecoder(fields: ["id"]).decode(RojsonValue.self, from: bytes)
```

- Data without a type of its own: `RojsonValue`. Integers beyond 64 bits: `RojsonBigInt`.
- `Data` travels as bytes. `Date` travels as ISO 8601 text, with microsecond precision.
- Streaming: `RojsonStreamWriter`, `RojsonStreamReader` and, with `URLSession.bytes`, `RojsonAsyncRecords`.
- Limits: `maxValues` and `maxBytes`. Without them, the limits depend on the size of the input.
- Errors: `RojsonError` for invalid data, `DecodingError` for data that does not match the requested type.

On Linux, building requires the `zlib1g-dev` package.

Tests, from the root of the repository: `swift test --package-path packages/swift`.

## License

[MIT](LICENSE)
