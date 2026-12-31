# ROJSON for Go

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Go 1.23 or newer, using only the standard library.

```sh
go get github.com/rojson-org/rojson-go
```

```go
type Order struct {
	ID       int64  `rojson:"id"`
	Customer string `rojson:"customer"`
}

data, err := rojson.Marshal([]Order{{1, "Kelly"}, {2, "Lucas"}})

var orders []Order
err = rojson.Unmarshal(data, &orders)

var ids []struct{ ID int64 `rojson:"id"` }
err = rojson.Unmarshal(data, &ids, rojson.Fields("id"))
```

- Without a `rojson` tag, the `json` tag applies. Field names must match exactly, including case.
- `[]byte` travels as bytes; `time.Time`, as ISO 8601 text; integers beyond 64 bits, in `*big.Int`.
- In `any`, an integer comes back as `int64`, not as `float64`.
- `NewEncoder` and `NewDecoder` write and read a document in an `io.Writer` and an `io.Reader`.
- Streaming: `NewStreamWriter`, `NewStreamAppender` and `ReadStream`. Call `Flush` after the last record.
- Limits: `MaxValues` and `MaxBytes`. Without them, the limits depend on the size of the input.
- Errors: `ErrInvalid` for invalid data and `ErrLimit` for data above the limits, with `errors.Is`.

Tests: `go test ./...`. Fuzzing: `go test -fuzz FuzzUnmarshal`. Benchmarks: `go test -run xxx -bench .`.

## License

[MIT](LICENSE)
