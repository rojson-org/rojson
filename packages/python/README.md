# ROJSON for Python

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Python 3.10 or newer.

```sh
pip install pyrojson
```

The package is called `pyrojson` on PyPI. In your code, import `rojson`.

## Usage

```python
import rojson

orders = [
    {"id": 1, "customer": {"name": "Kelly"}, "total": 59.9},
    {"id": 2, "customer": {"name": "Lucas"}, "total": 12.5},
]

data = rojson.dumps(orders)
assert rojson.loads(data) == orders

rojson.loads(data, fields=["id"])    # [{"id": 1}, {"id": 2}]
rojson.loads_columns(data)           # {"id": [1, 2], "customer": [...], "total": [59.9, 12.5]}

with open("orders.rojson", "wb") as f:
    rojson.dump(orders, f)
```

`loads_columns` is the fastest way to load data for analysis: `pandas.DataFrame(rojson.loads_columns(data))`.

## Types

| Python | Comes back as |
|---|---|
| `None`, `bool`, `int` (up to 4300 digits), `float`, `str`, `bytes`, `list`, `dict` | the same type |
| `tuple` | `list` |
| `datetime`, `date`, `UUID` | `str` |
| `Enum` | the value of the member |
| dataclass | `dict` |

- To get dates and UUIDs back as objects, use `loads(data, typed=True)`.
- For other types, pass `default=` or `cls=`, as in `json.dumps`.
- `NaN` and infinity are kept. To reject them, use `allow_nan=False`.

## Images

```python
rojson.image(png)                             # same pixels, as lossless WebP
rojson.image(photo, quality=85)               # loses some detail; format="avif" is often even smaller
rojson.dumps({"name": "photo", "image": rojson.image(png)})
```

This function requires Pillow (`pip install pillow`). The result is never larger: if the image cannot be made smaller, you get the same bytes. Without `quality`, only PNG, BMP and still GIF images change.

### Send each file only once

`pack` replaces each `bytes` value of 1024 bytes or more with a 32-byte hash. The receiver asks only for the files it does not have:

```python
data = rojson.pack(obj, store)                # sender: store is a dict or a BlobDir
try:
    obj = rojson.unpack(data, cache)          # receiver
except rojson.MissingBlobs as e:
    ...                                       # send e.hashes; the sender replies with pack_blobs(hashes, store)
    rojson.add_blobs(reply, cache)
    obj = rojson.unpack(data, cache)
```

If the sender knows what the receiver has, `pack(obj, store, known=hashes)` includes only the missing files. Before you reply to a request, check that the client may access those files.

## Beyond the `json` module

These options work as in `json.dumps` and `json.loads`: `skipkeys`, `sort_keys`, `object_hook`, `object_pairs_hook`, `parse_float`, `parse_int` and `parse_constant`. There is more:

```python
rojson.pointer(doc, "/items/0/sku")         # JSON Pointer, RFC 6901
rojson.patch(a, rojson.diff(a, b)) == b     # JSON Patch, RFC 6902
rojson.merge_patch(doc, {"country": "CH"})  # JSON Merge Patch, RFC 7396
rojson.schema(data)                         # JSON Schema of the data

with open("events.rojson", "ab") as f, rojson.StreamWriter(f) as w:
    w.write({"id": 1, "type": "login"})     # one record at a time, like JSON Lines

with open("events.rojson", "rb") as f:
    for event in rojson.StreamReader(f):
        print(event)
```

## Errors and limits

`loads` raises `ROJSONDecodeError`, a subclass of `ValueError`, if the data is invalid or corrupted.

A small file can open to a huge amount of data. `max_values` and `max_bytes` limit that. By default, they depend on the size of the input. Very repetitive data, such as a million zeros, needs a higher limit.

## Threads

`dumps` uses up to 8 threads for lists with thousands of items. It holds the GIL while it reads your objects.

## Command line

```bash
rojson convert data.json data.rojson
rojson convert data.rojson data.json
rojson convert events.jsonl events.rojson
rojson inspect data.rojson
rojson get data.rojson "/0/customer/name"
rojson schema data.rojson
rojson diff before.rojson after.rojson
```

## Development

```bash
pip install maturin
maturin develop --release
python -m unittest discover tests
```

## License

[MIT](LICENSE). The licenses of the libraries inside the compiled module are in `THIRD-PARTY-LICENSES.txt`.
