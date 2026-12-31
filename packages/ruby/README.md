# ROJSON for Ruby

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Ruby 3.2 or newer and has no dependencies.

```sh
bundle add rojson
```

```ruby
require "rojson"

bytes = ROJSON.generate([{ id: 1, name: "Kelly" }, { id: 2, name: "Lucas" }])

ROJSON.parse(bytes)
ROJSON.parse(bytes, symbolize_names: true)
ROJSON.parse(bytes, fields: ["id"])
```

- Bytes, such as images: strings in `Encoding::BINARY`, like the ones `File.binread` returns. Other strings become UTF-8.
- `Time` and `Date` become ISO 8601 text, with up to microseconds. `BigDecimal` becomes text. Other objects go through `as_json` or `to_h`.
- Decoded strings are frozen. To change one of them, use `dup`.
- Limits: `max_values` and `max_bytes`. The default depends on the size of the input.
- Streaming: `ROJSON::StreamWriter` and `ROJSON::StreamReader`.
- Errors: `ROJSON::ParserError` and `ROJSON::GeneratorError`, both `ROJSON::Error`.

Tests: `rake test`.

## License

[MIT](LICENSE)
