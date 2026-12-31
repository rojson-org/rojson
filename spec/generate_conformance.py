"""Write conformance.json. Run it again only when the specification changes."""
import json
import os
import math
import struct
import zlib

import rojson_ref


def nested(n):
    x = 1
    for _ in range(n):
        x = [x]
    return x


VALID = {
    "RFC 8259: object": {"Image": {
        "Width": 800, "Height": 600, "Title": "View from 15th Floor",
        "Thumbnail": {"Url": "http://www.example.com/image/481989943", "Height": 125, "Width": 100},
        "Animated": False, "IDs": [116, 943, 234, 38793]}},
    "RFC 8259: list of objects": [
        {"precision": "zip", "Latitude": 37.7668, "Longitude": -122.3959, "Address": "",
         "City": "SAN FRANCISCO", "State": "CA", "Zip": "94107", "Country": "US"},
        {"precision": "zip", "Latitude": 37.371991, "Longitude": -122.026020, "Address": "",
         "City": "SUNNYVALE", "State": "CA", "Zip": "94085", "Country": "US"}],
    "RFC 8259: text": "Hello world!", "RFC 8259: number": 42, "RFC 8259: true": True,
    "null": None, "false": False, "empty list": [], "empty object": {}, "empty objects": [{}, {}],
    "empty lists": [[], [], [[]]], "constant int": [5, 5, 5],
    "int 1 bit": [0, 1, 1, 0, 1, 0, 0, 1, 1], "int 2 bits": [3, 0, 2, 1, 3],
    "int 4 bits": [15, 0, 7], "int 8 bits": [-100, 100], "int 16 bits": [0, 60000, 3],
    "int 32 bits": [0, 4_000_000_000, 3], "int 64 bits": [-(2**63), 2**63 - 1, 0],
    "int above 2^53": [2**53 + 1, 2**53 + 3], "int above 64 bits": [2**64, 1, 0, -(10**40)],
    "int sequence": list(range(1, 500)), "descending int sequence": [-i * 7 for i in range(50)],
    "decimal": [19.9, 5.25, -0.01], "float without fraction": [30.0, 1.0],
    "raw float": [1 / 3, 5e-324, 1.7976931348623157e308], "negative zero": [-0.0, 1.0],
    "huge float without fraction": [1.2345678901234567e19, "x"],
    "text": ["", "é", "日本", "🙂", "\ufeffbom", "\0\"\\\n"],
    "text with dictionary": ["IT", "IT", "Zürich", "IT"], "bool": [True, False, True],
    "date": ["2026-12-30", "0001-01-01", "9999-12-31"],
    "date and time": ["2026-12-30T11:59:00Z", "1969-12-31T23:59:59Z"],
    "date and time with ms and offset": ["2026-12-30T11:59:00.123-03:00", "2026-01-01T00:00:00.000-03:00"],
    "date and time with µs and space": ["2026-12-30 11:59:00.123456", "1960-01-01 00:00:00.000001"],
    "nonexistent date is plain text": ["2026-02-30", "2026-01-01"],
    "date and time with fraction sometimes omitted": ["2026-12-30T11:59:00", "2026-12-30T11:59:00.000001"],
    "date with zero fraction both written and omitted is plain text": ["2026-12-30T11:59:00", "2026-12-30T11:59:00.000"],
    "date with dictionary": ["2026-12-30T11:59:00Z", "1999-01-01T00:00:00Z", "2026-12-30T11:59:00Z"] * 20,
    "uuid": ["00000000-0000-0000-0000-000000000007", "f81d4fae-7dec-11d0-a765-00a0c91e6bf6"],
    "uppercase uuid is plain text": ["F81D4FAE-7DEC-11D0-A765-00A0C91E6BF6"],
    "number with dictionary": [1.5, 1234567.25, 99999.75, 1.5] * 25,
    "float with dictionary": [1 / 3, -0.0, 0.0] * 20, "decimal with 9 places": [0.123456789, 1.5],
    "map: keys are data": {f"u{i * 7919}": {"name": f"n{i}", "age": i} for i in range(40)},
    "map: sparse rows": [{f"c{i * 7 % 40}": i, f"c{i * 11 % 40}": None} for i in range(1, 60)] + [{}],
    "nulls": [None, 1, None], "only nulls": [None, None],
    "absent and null": [{"a": 1}, {"a": None}, {}, {"b": "x"}],
    "mixed types": [1, "a", True, [1, {"k": None}], 2.5, None, {}],
    "nested orders": [
        {"id": 1, "customer": {"name": "Kelly", "state": "CA"}, "items": [{"sku": "A", "qty": 2}]},
        {"id": 2, "customer": {"name": "Lucas"}, "items": []},
        {"id": 3, "customer": None, "items": [{"sku": "B", "qty": 1}, {"sku": "A", "qty": 9}]}],
    "special field names": [{"__proto__": 1, "": 2, "größe": 3, "toString": 4}, {"x": 1}],
    "128 levels": nested(128),
    "bytes": [b"", b"\0\xff", b"abc"], "single bytes": b"\x89PNG", "bytes with dictionary": [b"abcdefgh", b"12345678"] * 30,
    "NaN and infinities": [float("nan"), float("inf"), float("-inf"), 1.5],
    "record with NaN and bytes": {"a": float("nan"), "b": b"\0", "c": float("-inf")},
    "record": {"name": "Kelly", "": "empty", "zero": "a\0b", "n": None, "ok": True, "day": "2026-12-30",
                 "id": "f81d4fae-7dec-11d0-a765-00a0c91e6bf6", "g": 10**30, "f": 1.25, "l": [1, 2], "o": {"o": {}}},
    "record with control character in name": {"a\nb": 1, "c": 2}, "record with long text": {"t": "é" * 600, "o": {"x": "y" * 2000}},
    "records with nothing in common": [{"a": 1}, {"b": "x"}, {"c": {"d": None}}, {}],
    "long record": {f"field{i}": i if i % 2 else f"t{i}" for i in range(50)},
    "texts long enough to be zero-terminated": ["Zürich", "", "San Francisco", "日本🙂", "Salt Lake City"] * 2 + ["x" * 40],
    "texts containing zero cannot be zero-terminated": ["a\0b", "x" * 60, "y"],
    "long record, compressed without sizes": {"t": "é" * 600, "l": ["a" * 30, "b" * 30], "o": {"x": "y\0" * 700}},
    "compressed big int": [10**30, 10**31, 7],
    "compressed": [{"t": f"repeated line {i % 5} number {i}"} for i in range(100)],
}


def to_marked_json(x):
    """Mark what JSON lacks: {"$bytes": hexadecimal} and {"$float": "NaN", "inf" or "-inf"}."""
    if isinstance(x, bytes):
        return {"$bytes": x.hex()}
    if isinstance(x, float) and not math.isfinite(x):
        return {"$float": "NaN" if x != x else repr(x)}
    if isinstance(x, list):
        return [to_marked_json(y) for y in x]
    if isinstance(x, dict):
        return {k: to_marked_json(y) for k, y in x.items()}
    return x


def seal(body, start=rojson_ref.MAGIC + b"\5"):
    b = start + body
    return b + struct.pack("<I", zlib.crc32(b))


def list_of(n, column):
    return seal(b"\7" + rojson_ref._varint(n) + column)


def two_objects(*fields):
    return list_of(2, b"\x08" + rojson_ref._varint(len(fields)) + b"".join(fields))


def deflate(b):
    return rojson_ref._deflate(b)


def block(b, size=None):
    return rojson_ref._varint(len(b) if size is None else size) + deflate(b)


def maps_of_nulls(n, sizes, names):
    return seal(block(b"\7" + varint(n) + b"\x0d" + sizes + names + b"\0"), Z)


def texts(v):
    return rojson_ref._texts([x.decode() for x in v])


varint = rojson_ref._varint
sized = rojson_ref._bytes
A = b"a" * 2**20
Z = rojson_ref.MAGIC + b"\x85"
OK = rojson_ref.dumps([7, 8])
INVALID = {
    "empty": b"", "signature": b"XRF" + OK[3:], "version 4": seal(OK[4:-4], b"ROJ\4"),
    "stream instead of a document": seal(OK[4:-4], b"ROJS"),
    "crc": OK[:-1] + bytes([OK[-1] ^ 1]), "truncated": OK[:-5], "no body": seal(b""),
    "truncated with valid crc": seal(OK[4:-5]), "trailing bytes": seal(OK[4:-4] + b"\0"),
    "absent outside an object": seal(b"\x21\0\0"), "size outside an object": seal(b"\x41\1\0"),
    "records with a single one": seal(b"\x0f\x1f"), "width": list_of(2, b"\1\0\0\3\0"), "mode": list_of(2, b"\1\2\0\0"),
    "scale": seal(b"\3\x0a\0"), "dictionary index": list_of(2, b"\5\1\1\0\1\2"),
    "dictionary larger than its column": seal(b"\5\2\1\0\0\0\0"),
    "dictionary of lists": seal(b"\5\1\7\0\0\0"), "dictionary of dictionary": seal(b"\5\1\5\1\1\0\0\0"),
    "truncated null bitmap": list_of(9, b"\x10\0"), "truncated uuid": seal(b"\x0c" + b"x" * 15),
    "map with repeated field": seal(b"\x0d\2\4" + rojson_ref._texts(["a", "a"]) + b"\0"),
    "map with numeric name": seal(b"\x0d\1\1\0\0"), "map with null name": seal(b"\x0d\1\0\0"),
    "map with bytes name": seal(b"\x0d\1\x0e\1a\0"),
    "repeated field": two_objects(sized(b"c") + b"\0", sized(b"c") + b"\0"),
    "field shorter than its size": two_objects(sized(b"c") + b"\x40\1\0"),
    "field longer than its size": two_objects(sized(b"c") + b"\x46\0", sized(b"d") + b"\0"),
    "field size past the end": two_objects(sized(b"c") + b"\x40\x09"),
    "block without a size": two_objects(sized(b"c") + b"\x86" + block(b"\1")),
    "block inside compressed body": seal(block(b"\7\2\x08\1\1c\xc6" + sized(block(b"\1"))), Z),
    "block with trailing bytes": two_objects(sized(b"c") + b"\xc6" + sized(block(b"\1\1"))),
    "block with wrong size": two_objects(sized(b"c") + b"\xc6" + sized(block(b"\1", 2))),
    "record without end": seal(b"\x08a\0"), "record with a name without value": seal(b"\x08a\x1f"),
    "record with repeated field": seal(b"\x08a\0a\0\x1f"), "record with unterminated text": seal(b"\x08a\4bc"),
    "record with invalid UTF-8": seal(b"\x08a\4\xff\0\x1f"), "record with invalid name": seal(b"\x08\xff\0\x1f"),
    "record with block of invalid type": seal(b"\x08a\x0f\x0f" + sized(block(b"\0")) + b"\x1f"),
    "mixed index": list_of(2, b"\x09\1\1\2\0"), "mixed with too many types": seal(b"\x09\2\0\0\0"),
    "int over 64 bits": list_of(2, b"\1\0" + rojson_ref._zigzag(2**63 - 1) + b"\1\2"),
    "decimal over 2^53": seal(b"\3\0" + rojson_ref._zigzag(2**53)),
    "varint over 64 bits": seal(b"\1" + b"\xff" * 9 + b"\x7f"),
    "big int with a letter": seal(b"\x0a" + rojson_ref._texts(["12x"])),
    "big int with leading zero": seal(b"\x0a" + rojson_ref._texts(["012"])),
    "invalid UTF-8": seal(b"\4\1\xff"), "UTF-8 split between texts": list_of(2, b"\4\1\3\xc3\xa9"),
    "zero-terminated texts: one missing": list_of(3, b"\4\3a\0b\0"), "zero-terminated texts: last zero missing": list_of(2, b"\4\3a\0b"),
    "zero-terminated texts: invalid UTF-8": list_of(2, b"\4\3\xc3\0\xa9\0"), "zero-terminated texts: trailing": list_of(2, b"\4\3a\0b\0c\0"),
    "zero-terminated bytes": list_of(2, b"\x0e\3a\0b\0"), "zero-terminated big int with a letter": list_of(2, b"\x0a\3" + b"1" * 20 + b"\0x\0"),
    "text sizes": seal(b"\4\3ab"), "bytes sizes": seal(b"\x0e\3ab"),
    "date layout": seal(b"\x0b\4\0\0"), "omitted fraction without fraction": seal(b"\x0b\x09\0\0"),
    "date offset": seal(b"\x0b\1\1x\0"), "date without time with offset": seal(b"\x0b\0\1Z\0"),
    "date after 9999": seal(b"\x0b\0\0" + rojson_ref._zigzag(2932897)),
    "huge list": list_of(2**60, b"\0"), "129 levels": seal(b"\7\1" * 129 + b"\0"),
    "invalid deflate": seal(b"\x05abcde", Z), "deflate shorter than declared": seal(block(b"\0", 2), Z),
    "deflate longer than declared": seal(block(b"\0\0", 1), Z), "deflate with trailing bytes": seal(block(b"\0") + b"x", Z),
    "huge opened size": seal(block(b"\0", 2**40), Z),
    "one million nulls": list_of(10**6, b"\0"), "one million equal integers": list_of(10**6, b"\1\0\2\0"),
    "one million empty lists": list_of(10**6, b"\7\0\0"), "one million empty objects": list_of(10**6, b"\x08\0"),
    "one million empty bytes": list_of(10**6, b"\x0e\0"),
    "one million equal dates": list_of(10**6, b"\x0b\7\6+03:00\1\0\2\0"),
    "one million objects with one field": list_of(10**6, b"\x08\1\1a\0"),
    "huge name in many objects": seal(block(b"\7" + varint(100_000) + b"\x08\1" + sized(A) + b"\0"), Z),
    "huge name in many maps": maps_of_nulls(64_000, b"\1" + b"\xff" * 8000, b"\5\1\4" + texts([A]) + b"\0"),
    "huge, nearly equal names in many maps":
        maps_of_nulls(32_000, b"\2" + b"\xaa" * 8000, b"\5\2\4" + texts([A + b"a", A + b"b"]) + b"\1" + b"\xaa" * 8000),
    "too many fields in zero objects": list_of(0, b"\x08" + rojson_ref._varint(10**6) + b"\1a\0" * 9),
}

if __name__ == "__main__":
    kit = {
        "version": "0.5",
        "valid": [{"name": k, "json": json.dumps(to_marked_json(d), ensure_ascii=False), "hex": rojson_ref.dumps(d).hex()}
                    for k, d in VALID.items()],
        "invalid": [{"name": k, "hex": b.hex()} for k, b in INVALID.items()],
    }
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "conformance.json"), "w", encoding="utf-8") as f:
        json.dump(kit, f, ensure_ascii=False, indent=1)
        f.write("\n")
