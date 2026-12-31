# ROJSON for Rust

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Rust 1.82 or later. The crate has no `unsafe` code of its own.

```sh
cargo add rojson
```

```rust
use rojson::Value;

fn main() -> Result<(), rojson::Error> {
    let data = Value::List(vec![Value::Int(7), Value::Text("Zürich".into())]);
    let bytes = rojson::dumps(&data)?;
    assert_eq!(rojson::loads(&bytes)?, data);
    Ok(())
}
```

- `dumps` writes a `Value` and `loads` reads it back.
- `Builder` writes without creating a `Value` first.
- `Document` reads whole columns.
- `loads_with` takes `Options`: the fields to open and the limits for data from an unknown source.
- Errors: `rojson::Error`.

More examples: <https://rojson.org/languages#rust>.

Tests: `cargo test`, from this folder in the [repository](https://github.com/rojson-org/rojson).

## License

[MIT](LICENSE)
