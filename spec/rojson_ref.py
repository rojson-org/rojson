"""Reference implementation of ROJSON 0.5: readable, dependency-free and slow.

The library for real use is in packages/python/ (import rojson). The format is described in SPEC.md.

Usage:
    python rojson_ref.py convert data.json data.rojson
    python rojson_ref.py convert data.rojson data.json
    python rojson_ref.py inspect data.rojson
"""
import json
import math
import re
import struct
import sys
import zlib
from array import array
from datetime import date, datetime, timedelta
from itertools import accumulate

MAGIC = b"ROJ"
VERSION, COMPRESSED = 5, 0x80
(NULL, INT, FLOAT, DECIMAL, TEXT, DICTIONARY, BOOL, LIST, OBJECT, MIXED, BIG_INT, DATE,
 UUID, MAP, BYTES, RECORDS) = range(16)
TYPE_NAMES = ["null", "int", "float", "decimal", "text", "text (dictionary)", "bool", "list",
              "object", "mixed", "big int", "text (date)", "text (UUID)", "map", "bytes", "records"]
TEXT_TYPES = (TEXT, DICTIONARY, DATE, UUID)
SCALAR_TYPES = (INT, FLOAT, DECIMAL, TEXT, BIG_INT, DATE, UUID, BYTES)
HAS_NULL, HAS_ABSENT, HAS_SIZE = 0x10, 0x20, 0x40
RECORD_BLOCK, RECORD_SIZED, RECORD_END = 0x0f, 0x10, 0x1f
MIN_SIZED, MIN_SIZED_RECORD = 64, 1024
ZERO_TERMINATED, MIN_ZERO_TERMINATED, MEAN_ZERO_TERMINATED = 3, 48, 6
DEFLATE_LEVEL = 6
MAX_DEPTH = 128
MAX_DIGITS = 4300
MAX_SCALE = 9
I64_MIN, I64_MAX = -(1 << 63), (1 << 63) - 1
WIDTHS = (0, 1, 2, 4, 8, 16, 32, 64)
ARRAY_CODES = {8: "B", 16: "H", 32: "I", 64: "Q"}
UNPACK = {
    w: [tuple(b >> i & (1 << w) - 1 for i in range(0, 8, w)) for b in range(256)]
    for w in (1, 2, 4)
}
BASIC_TYPES = {type(None), bool, int, float, str, bytes, list, dict}

DATE_RE = re.compile(r"\d{4}-\d\d-\d\d(?:([T ])\d\d:\d\d:\d\d(\.\d{3}|\.\d{6})?(Z|[+-]\d\d:\d\d)?)?",
                     re.ASCII)
OFFSET_RE = re.compile(r"(?:Z|[+-]\d\d:\d\d)?", re.ASCII)
UUID_RE = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.ASCII)
CONTROL_RE = re.compile(rb"[\0-\x1f]")
BIG_INT_RE = re.compile(r"0|-?[1-9][0-9]*", re.ASCII)
EPOCH = datetime(1970, 1, 1)
EPOCH_DAY = EPOCH.toordinal()
UNITS_PER_DAY = (1, 86400, 86400 * 10**3, 86400 * 10**6)
STEPS = (None, timedelta(seconds=1), timedelta(milliseconds=1), timedelta(microseconds=1))
TIMESPECS = (None, "seconds", "milliseconds", "microseconds")


class ROJSONError(ValueError):
    """Invalid or corrupted ROJSON data, or data above the limits."""


def _varint(n):
    out = bytearray()
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)
    return bytes(out)


def _zigzag(n):
    return _varint(n * 2 if n >= 0 else -n * 2 - 1)


def _bytes(b):
    return _varint(len(b)) + b


def _little_endian(a):
    if sys.byteorder == "big":
        a.byteswap()
    return a


def _pack_bits(v, w):
    p = 8 // w
    v = v + [0] * (-len(v) % p)
    acc = v[::p]
    for i in range(1, p):
        acc = [a | b << i * w for a, b in zip(acc, v[i::p])]
    return bytes(acc)


def _bitmap(v):
    return _pack_bits(list(map(int, v)), 1)


def _byte_planes(b, k):
    return b"".join(b[i::k] for i in range(k))


def _uints(v):
    if len(v) < 2:
        return b"".join(map(_varint, v))
    bits = max(v, default=0).bit_length()
    w = next(x for x in WIDTHS if x >= bits)
    if w == 0:
        return b"\0"
    if w < 8:
        return bytes([w]) + _pack_bits(v, w)
    return bytes([w]) + _byte_planes(_little_endian(array(ARRAY_CODES[w], v)).tobytes(), w // 8)


def _ints(v):
    if len(v) == 1:
        return _zigzag(v[0])
    lo = min(v)
    best = b"\0" + _zigzag(lo) + _uints([x - lo for x in v])
    d = [b - a for a, b in zip(v, v[1:])]
    lo = min(d)
    if lo >= I64_MIN and max(d) <= I64_MAX:
        delta = b"\1" + _zigzag(v[0]) + _zigzag(lo) + _uints([x - lo for x in d])
        best = min(best, delta, key=len)
    return best


def _texts(v, whole=False):
    v = [s.encode() for s in v]
    total = sum(map(len, v))
    if (whole and len(v) > 1 and total + len(v) >= MIN_ZERO_TERMINATED and total >= MEAN_ZERO_TERMINATED * len(v)
            and not any(0 in b for b in v)):
        return bytes([ZERO_TERMINATED]) + b"".join(b + b"\0" for b in v)
    return _chunks(v)


def _chunks(v):
    return _uints(list(map(len, v))) + b"".join(v)


def _decimal(v):
    if not all(map(math.isfinite, v)) or max(v) >= 1 << 53 or min(v) <= -(1 << 53):
        return None
    sample = v[:32]
    for e in range(MAX_SCALE + 1):
        m = 10 ** e
        if [round(x * m) / m for x in sample] != sample:
            continue
        ints = [round(x * m) for x in v]
        if max(ints) >= 1 << 53 or min(ints) <= -(1 << 53):
            return None
        if [i / m for i in ints] == v:
            if 0 in ints and any(x == 0 and math.copysign(1, x) < 0 for x in v):
                return None
            return e, ints
    return None


def _encode_dates(v):
    m = DATE_RE.fullmatch(v[0])
    if not m:
        return None
    sep, offset = m[1], m[3] or ""
    try:
        if sep is None:
            ints = [date.fromisoformat(s).toordinal() - EPOCH_DAY for s in v]
            layout = 0
        else:
            with_fraction = [s for s in v if s[19:20] == "."]
            m = DATE_RE.fullmatch(with_fraction[0]) if with_fraction else m
            if not m:
                return None
            layout = 1 if m[2] is None else 2 if len(m[2]) == 4 else 3
            step = STEPS[layout]
            ints = [(datetime.fromisoformat(s[:len(s) - len(offset)]) - EPOCH) // step for s in v]
            layout |= 4 if sep == " " else 0
            layout |= 8 if 0 < len(with_fraction) < len(v) else 0
        if _format_dates(ints, layout, offset) != v:
            return None
    except (ValueError, TypeError):
        return None
    return bytes([layout]) + _bytes(offset.encode()) + _ints(ints)


def _format_dates(ints, layout, offset):
    kind = layout & 3
    if kind == 0:
        return [date.fromordinal(x + EPOCH_DAY).isoformat() for x in ints]
    sep, step, timespec = " " if layout & 4 else "T", STEPS[kind], TIMESPECS[kind]
    units_per_second = UNITS_PER_DAY[kind] // 86400
    return [(EPOCH + x * step).isoformat(
        sep, "seconds" if layout & 8 and x % units_per_second == 0 else timespec) + offset
        for x in ints]


def _encode_plain(v, kind, whole=False):
    if kind is int:
        if min(v) >= I64_MIN and max(v) <= I64_MAX:
            return INT, _ints(v), v
        digits = list(map(str, v))
        if max(map(len, digits)) > MAX_DIGITS:
            raise ValueError("integer too large")
        return BIG_INT, _texts(digits, whole), v
    if kind is float:
        if d := _decimal(v):
            return DECIMAL, bytes([d[0]]) + _ints(d[1]), v
        b = _little_endian(array("d", v)).tobytes()
        return FLOAT, _byte_planes(b, 8), [b[i:i + 8] for i in range(0, len(b), 8)]
    if kind is bytes:
        return BYTES, _chunks(v), v
    if all(map(UUID_RE.fullmatch, v)):
        return UUID, bytes.fromhex("".join(v).replace("-", "")), v
    if (c := _encode_dates(v)) is not None:
        return DATE, c, v
    return TEXT, _texts(v, whole), v


def _encode_scalars(v, kind, whole=False):
    code, payload, keys = _encode_plain(v, kind, whole)
    if len(payload) <= len(v) or (len(v) > 1024 and len(set(keys[:1024])) == 1024):
        return code, payload
    positions = {}
    for k in keys:
        positions.setdefault(k, len(positions))
    if len(positions) * 2 > len(v):
        return code, payload
    first_values = dict(zip(reversed(keys), reversed(v)))
    unique_code, unique_payload, _ = _encode_plain([first_values[k] for k in positions], kind, whole)
    dictionary = (_varint(len(positions)) + bytes([unique_code]) + unique_payload + _uints([positions[k] for k in keys]))
    return (DICTIONARY, dictionary) if len(dictionary) < len(payload) else (code, payload)


def _prefers_map(v, k, total):
    if k <= 32:
        return False
    mixed = len({t for d in v for t in map(type, map(_to_basic, d.values()))} - {type(None)}) > 1
    return k * len(v) > 8 * total or (total < 4 * k and (k > 1024 or not mixed))


def _encode_record(d, depth, whole):
    out = []
    for name, x in d.items():
        column = _encode_column([x], depth + 1, whole)
        if column[0] == TEXT:
            b = _to_basic(x).encode()
            if (whole or len(b) < MIN_SIZED_RECORD) and 0 not in b:
                out += [name.encode(), bytes([TEXT]), b, b"\0"]
                continue
        if column[0] == TEXT or (len(column) > MIN_SIZED_RECORD and not whole):
            column = bytes([column[0] | RECORD_SIZED]) + _bytes(column[1:])
        out += [name.encode(), column]
    return b"".join(out) + bytes([RECORD_END])


def _encode_objects(v, depth, whole):
    keys = v[0].keys()
    if all(d.keys() == keys for d in v):
        names = list(keys)
    else:
        names = list(dict.fromkeys(k for d in v for k in d))
    for name in names:
        if not isinstance(name, str):
            raise TypeError(f"keys must be text: {name!r}")
    total = sum(map(len, v))
    has_control = any(CONTROL_RE.search(k.encode()) for k in names)
    if _prefers_map(v, len(names), total) or (len(v) == 1 and has_control):
        kind, payload = _encode_scalars([_to_basic(k) for d in v for k in d], str, whole)
        return MAP, b"".join([_uints(list(map(len, v))), bytes([kind]), payload,
                               _encode_column([x for d in v for x in d.values()], depth + 1, whole)])
    if len(v) == 1:
        return OBJECT, _encode_record(v[0], depth, whole)
    if len(v) <= 16 and total and len(names) * len(v) >= 2 * total and not has_control:
        return RECORDS, b"".join(_encode_record({k: d[k] for k in names if k in d}, depth, whole) for d in v)
    out = [_varint(len(names))]
    for name in names:
        values = [d[name] for d in v if name in d]
        column = _encode_column(values, depth + 1, whole)
        if len(values) < len(v):
            column = bytes([column[0] | HAS_ABSENT]) + _bitmap(name not in d for d in v) + column[1:]
        if len(column) > MIN_SIZED and not whole:
            column = bytes([column[0] | HAS_SIZE]) + _bytes(column[1:])
        out += [_bytes(name.encode()), column]
    return OBJECT, b"".join(out)


def _encode_payload(v, kinds, depth, whole):
    if len(kinds) > 1:
        order = {t: i for i, t in enumerate(dict.fromkeys(map(type, v)))}
        return MIXED, b"".join([
            _varint(len(order)), _uints([order[type(x)] for x in v]),
            *(_encode_column([x for x in v if type(x) is t], depth + 1, whole) for t in order)])
    kind, = kinds
    if kind in (int, float, str, bytes):
        return _encode_scalars(v, kind, whole)
    if kind is bool:
        return BOOL, _bitmap(v)
    if kind is list:
        return LIST, _uints(list(map(len, v))) + _encode_column([x for y in v for x in y], depth + 1, whole)
    return _encode_objects(v, depth, whole)


def _to_basic(x):
    if x is None or type(x) in BASIC_TYPES:
        return x
    if isinstance(x, str):
        return str.__str__(x)
    if isinstance(x, (bytearray, memoryview)):
        return bytes(x)
    for t in (int, float, bytes, dict):
        if isinstance(x, t):
            return t(x)
    if isinstance(x, (list, tuple)):
        return list(x)
    raise TypeError(f"unsupported type: {type(x).__name__}")


def _encode_column(v, depth, whole=False):
    if depth > MAX_DEPTH:
        raise ValueError(f"more than {MAX_DEPTH} levels")
    kinds = set(map(type, v))
    if not kinds <= BASIC_TYPES:
        v = [_to_basic(x) for x in v]
        kinds = set(map(type, v))
    if kinds <= {type(None)}:
        return bytes([NULL])
    if type(None) in kinds:
        kinds.discard(type(None))
        kind, payload = _encode_payload([x for x in v if x is not None], kinds, depth, whole)
        return bytes([kind | HAS_NULL]) + _bitmap(x is None for x in v) + payload
    kind, payload = _encode_payload(v, kinds, depth, whole)
    return bytes([kind]) + payload


def _deflate(b):
    c = zlib.compressobj(DEFLATE_LEVEL, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


def dumps(data, compress=True):
    """Encode JSON-model data as ROJSON bytes.

    With compress=True the body is deflated whenever that makes it smaller. The library also
    compresses field by field; this implementation only compresses the whole body.
    """
    b = MAGIC + bytes([VERSION]) + _encode_column([data], 0)
    if compress:
        body = _encode_column([data], 0, whole=True)
        z = MAGIC + bytes([VERSION | COMPRESSED]) + _varint(len(body)) + _deflate(body)
        b = min(b, z, key=len)
    return b + struct.pack("<I", zlib.crc32(b))


_ABSENT = object()


def _spread(bitmap, values, filler):
    it = iter(values)
    return [filler if m else next(it) for m in bitmap]


class _Reader:
    def __init__(self, b, max_values, max_bytes, compressed, structure=None):
        self.b, self.p, self.values_left, self.structure = b, 0, max_values, structure
        self.max_bytes, self.compressed = max_bytes, compressed

    def spend(self, n):
        self.values_left -= n
        if self.values_left < 0:
            raise ROJSONError("too many values: above the limit")

    def spend_name(self, name, uses):
        size = len(name.encode())
        if size > 64:
            self.max_bytes -= size * uses
            if self.max_bytes < 0:
                raise ROJSONError("field names above the byte limit")

    def take(self, n):
        end = self.p + n
        if end > len(self.b):
            raise ROJSONError("truncated data")
        r = self.b[self.p:end]
        self.p = end
        return r

    def byte(self):
        return self.take(1)[0]

    def varint(self):
        n = 0
        for shift in range(0, 70, 7):
            b = self.byte()
            n |= (b & 127) << shift
            if b < 128:
                if n >> 64:
                    break
                return n
        raise ROJSONError("varint above 64 bits")

    def zigzag(self):
        n = self.varint()
        return -(n + 1 >> 1) if n & 1 else n >> 1

    def bytes(self):
        return self.take(self.varint())

    def uints(self, n):
        if n < 2:
            return [self.varint() for _ in range(n)]
        w = self.byte()
        if w not in WIDTHS:
            raise ROJSONError(f"invalid width: {w}")
        if w == 0:
            return [0] * n
        packed = self.take((n * w + 7) // 8)
        if w < 8:
            t = UNPACK[w]
            return [x for b in packed for x in t[b]][:n]
        return self.from_planes(ARRAY_CODES[w], packed, n).tolist()

    @staticmethod
    def from_planes(code, packed, n):
        a = array(code)
        k = a.itemsize
        b = bytearray(len(packed))
        for i in range(k):
            b[i::k] = packed[i * n:(i + 1) * n]
        a.frombytes(b)
        return _little_endian(a)

    def bitmap(self, n):
        t = UNPACK[1]
        return [x for b in self.take((n + 7) // 8) for x in t[b]][:n]

    def ints(self, n, minimum=I64_MIN, maximum=I64_MAX):
        mode = self.byte() if n > 1 else None
        if n < 2:
            v = [self.zigzag() for _ in range(n)]
        elif mode == 0:
            lo = self.zigzag()
            v = [x + lo for x in self.uints(n)]
        elif mode == 1:
            v0, lo = self.zigzag(), self.zigzag()
            v = list(accumulate((x + lo for x in self.uints(n - 1)), initial=v0))
        else:
            raise ROJSONError(f"invalid integer mode: {mode}")
        if v and (min(v) < minimum or max(v) > maximum):
            raise ROJSONError("integer out of range")
        return v

    def texts(self, n):
        if n > 1 and self.b[self.p:self.p + 1] == bytes([ZERO_TERMINATED]):
            self.p += 1
            *v, _ = self.b[self.p:].split(b"\0", n)
            if len(v) != n:
                raise ROJSONError("truncated data")
            self.take(sum(map(len, v)) + n)
            return [bytes(b).decode() for b in v]
        return [b.decode() for b in self.chunks(n)]

    def chunks(self, n):
        ends = list(accumulate(self.uints(n), initial=0))
        blob = self.take(ends[-1])
        return [blob[a:b] for a, b in zip(ends, ends[1:])]

    def dates(self, n):
        layout, offset = self.byte(), self.bytes().decode()
        if layout not in (0, 1, 2, 3, 5, 6, 7, 10, 11, 14, 15) or not OFFSET_RE.fullmatch(offset):
            raise ROJSONError("invalid date layout")
        if layout == 0 and offset:
            raise ROJSONError("date without time cannot have an offset")
        u = UNITS_PER_DAY[layout & 3]
        return _format_dates(self.ints(n, -719162 * u, 2932897 * u - 1), layout, offset)

    def objects(self, n, depth, fields):
        names, columns, seen, has_absent = [], [], set(), False
        for name, kind in self.names(n):
            if name in seen:
                raise ROJSONError(f"repeated field: {name!r}")
            seen.add(name)
            if n > 1:
                self.spend_name(name, n)
            wanted = fields is None or name in fields
            if self.structure is not None:
                self.structure.append((depth, name, kind))
            if kind & HAS_SIZE:
                block = self.bytes()
                if not wanted:
                    continue
                v = self.sized_field(block, kind, n, depth)
            elif kind & COMPRESSED:
                raise ROJSONError("compressed block without a size")
            elif n == 1 and kind == TEXT:
                self.spend(1)
                end = self.b.index(b"\0", self.p)
                v = [self.take(end - self.p).decode()]
                self.p += 1
            else:
                v = self.field_values(kind, n, depth)
            if not wanted:
                continue
            has_absent = has_absent or bool(kind & HAS_ABSENT)
            names.append(name)
            columns.append(v)
        if not names:
            return [{} for _ in range(n)]
        rows = [dict(zip(names, x)) for x in zip(*columns)]
        if has_absent:
            rows = [{k: x for k, x in d.items() if x is not _ABSENT} for d in rows]
        return rows

    def names(self, n):
        if n != 1:
            k = self.varint()
            self.spend(k)
            for _ in range(k):
                name = self.bytes().decode()
                yield name, self.byte()
            return
        while True:
            m = CONTROL_RE.search(self.b, self.p)
            if not m:
                raise ROJSONError("truncated data")
            name, kind = self.take(m.start() - self.p).decode(), self.byte()
            if kind == RECORD_END:
                if name:
                    raise ROJSONError("field name without a value")
                return
            if kind == RECORD_BLOCK:
                kind = self.byte()
                if kind >= RECORD_BLOCK:
                    raise ROJSONError(f"unknown type: {kind}")
                kind |= HAS_SIZE | COMPRESSED
            elif kind & RECORD_SIZED:
                kind = kind & ~RECORD_SIZED | HAS_SIZE
            yield name, kind

    def sized_field(self, block, kind, n, depth):
        r = _Reader(block, self.values_left, self.max_bytes, self.compressed, self.structure)
        if kind & COMPRESSED:
            if self.compressed:
                raise ROJSONError("nested compressed block")
            r.decompress()
        v = r.field_values(kind, n, depth)
        r.expect_end()
        self.values_left, self.max_bytes = r.values_left, r.max_bytes
        return v

    def field_values(self, kind, n, depth):
        absent = None
        m = n
        if kind & HAS_ABSENT:
            self.spend((n + 7) // 8)
            absent = self.bitmap(n)
            m -= sum(absent)
        v = self.column(m, depth + 1, None, kind & ~(HAS_ABSENT | HAS_SIZE | COMPRESSED))
        return _spread(absent, v, _ABSENT) if absent else v

    def decompress(self):
        size = self.varint()
        self.max_bytes -= size
        if self.max_bytes < 0:
            raise ROJSONError("opened data above the byte limit")
        d = zlib.decompressobj(-15)
        body = d.decompress(self.b[self.p:], size + 1)
        if not d.eof or d.unused_data or len(body) != size:
            raise ROJSONError("invalid compressed block")
        self.b, self.p, self.compressed = body, 0, True

    def expect_end(self):
        if self.p != len(self.b):
            raise ROJSONError("trailing bytes")

    def maps(self, n, depth, fields):
        ends = list(accumulate(self.uints(n), initial=0))
        self.spend(ends[-1])
        kind = self.byte()
        names = self.payload(kind, ends[-1], depth, None) if kind in TEXT_TYPES else [None]
        if not all(type(k) is str for k in names):
            raise ROJSONError("field name must be text")
        for k in names:
            self.spend_name(k, 1)
        values = self.column(ends[-1], depth + 1)
        out = []
        for a, b in zip(ends, ends[1:]):
            d = dict(zip(names[a:b], values[a:b]))
            if len(d) != b - a:
                raise ROJSONError("repeated field")
            out.append(d)
        if fields is not None:
            out = [{k: x for k, x in d.items() if k in fields} for d in out]
        return out

    def mixed(self, n, depth, fields):
        q = self.varint()
        if q > n:
            raise ROJSONError("too many types in a mixed column")
        tags = self.uints(n)
        counts = [0] * q
        for t in tags:
            counts[t] += 1
        parts = [iter(self.column(c, depth + 1, fields)) for c in counts]
        return [next(parts[t]) for t in tags]

    def column(self, n, depth, fields=None, kind=None):
        if depth > MAX_DEPTH:
            raise ROJSONError(f"more than {MAX_DEPTH} levels")
        self.spend(n)
        if kind is None:
            kind = self.byte()
        if kind & HAS_NULL:
            nulls = self.bitmap(n)
            return _spread(nulls, self.payload(kind & ~HAS_NULL, n - sum(nulls), depth, fields), None)
        return self.payload(kind, n, depth, fields)

    def payload(self, kind, n, depth, fields):
        if kind == NULL:
            return [None] * n
        if kind == INT:
            return self.ints(n)
        if kind == FLOAT:
            return self.from_planes("d", self.take(8 * n), n).tolist()
        if kind == DECIMAL:
            e = self.byte()
            if e > MAX_SCALE:
                raise ROJSONError(f"invalid scale: {e}")
            m = 10 ** e
            return [x / m for x in self.ints(n, 1 - (1 << 53), (1 << 53) - 1)]
        if kind == TEXT:
            return self.texts(n)
        if kind == DICTIONARY:
            q = self.varint()
            if q > n:
                raise ROJSONError("dictionary larger than its column")
            self.spend(q)
            kind = self.byte()
            if kind not in SCALAR_TYPES:
                raise ROJSONError("dictionary of non-scalar values")
            unique = self.payload(kind, q, depth, None)
            return [unique[i] for i in self.uints(n)]
        if kind == BOOL:
            return list(map(bool, self.bitmap(n)))
        if kind == LIST:
            ends = list(accumulate(self.uints(n), initial=0))
            v = self.column(ends[-1], depth + 1, fields)
            return [v[a:b] for a, b in zip(ends, ends[1:])]
        if kind == OBJECT:
            return self.objects(n, depth, fields)
        if kind == MIXED:
            return self.mixed(n, depth, fields)
        if kind == BIG_INT:
            v = self.texts(n)
            if any(len(s) > MAX_DIGITS or not BIG_INT_RE.fullmatch(s) for s in v):
                raise ROJSONError("invalid big integer")
            return list(map(int, v))
        if kind == DATE:
            return self.dates(n)
        if kind == UUID:
            h = self.take(16 * n).hex()
            return [f"{h[i:i + 8]}-{h[i + 8:i + 12]}-{h[i + 12:i + 16]}-{h[i + 16:i + 20]}-"
                    f"{h[i + 20:i + 32]}" for i in range(0, 32 * n, 32)]
        if kind == MAP:
            return self.maps(n, depth, fields)
        if kind == BYTES:
            return self.chunks(n)
        if kind == RECORDS and n > 1:
            return [self.objects(1, depth, fields)[0] for _ in range(n)]
        raise ROJSONError(f"unknown type: {kind}")


def _open(b, max_values, max_bytes, structure):
    if b[:3] != MAGIC:
        raise ROJSONError("not a ROJSON document")
    if len(b) < 4 or b[3] & ~COMPRESSED != VERSION:
        raise ROJSONError("unsupported format version")
    if len(b) < 9 or zlib.crc32(b[:-4]) != struct.unpack("<I", b[-4:])[0]:
        raise ROJSONError("checksum mismatch: truncated or corrupted data")
    r = _Reader(b[4:-4], max_values, max_bytes, False, structure)
    if b[3] & COMPRESSED:
        r.decompress()
    return r


def loads(b, fields=None, max_values=None, max_bytes=None, _structure=None):
    """Decode ROJSON bytes.

    fields: names to open in the outermost object or list of objects; the others are skipped.
    max_values, max_bytes: by default they depend on the size of the input.
    """
    if isinstance(fields, str):
        raise TypeError("fields must be a list of names, not text")
    if type(b) is not bytes:
        b = memoryview(b).tobytes()
    if max_values is None:
        max_values = min(50_000_000, 262_144 + 8 * len(b))
    if max_bytes is None:
        max_bytes = min(1 << 30, (16 << 20) + 64 * len(b))
    try:
        r = _open(b, max_values, max_bytes, _structure)
        value, = r.column(1, 0, None if fields is None else frozenset(fields))
        r.expect_end()
        return value
    except ROJSONError:
        raise
    except (ValueError, IndexError, OverflowError, zlib.error) as e:
        raise ROJSONError(f"invalid data: {e}") from e


def _reject_repeated_keys(pairs):
    d = dict(pairs)
    if len(d) != len(pairs):
        raise ValueError("JSON object with a repeated key: converting would lose data")
    return d


def _inspect(b):
    structure = []
    data = loads(b, _structure=structure)
    print(f"ROJSON 0.5, {len(b)} bytes" + ", compressed" * bool(b[3] & COMPRESSED))
    for depth, name, kind in structure:
        notes = ", nullable" * bool(kind & HAS_NULL) + ", optional" * bool(kind & HAS_ABSENT)
        print(f"{'  ' * depth}{name}: {TYPE_NAMES[kind & 15]}{notes}")
    rows = data if type(data) is list else [data]
    print(f"\n{len(rows)} record(s)")
    for x in rows[:10]:
        print("  " + json.dumps(x, ensure_ascii=False))
    if len(rows) > 10:
        print(f"  ... {len(rows) - 10} more")


def main(args):
    if len(args) == 2 and args[0] == "inspect":
        with open(args[1], "rb") as f:
            _inspect(f.read())
    elif len(args) == 3 and args[0] == "convert":
        with open(args[1], "rb") as f:
            b = f.read()
        if args[1].endswith(".rojson"):
            output = json.dumps(loads(b), ensure_ascii=False, indent=2).encode() + b"\n"
        else:
            output = dumps(json.loads(b, object_pairs_hook=_reject_repeated_keys))
        with open(args[2], "xb") as f:
            f.write(output)
        print(f"{args[1]}: {len(b)} bytes; {args[2]}: {len(output)} bytes")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, TypeError, RecursionError) as e:
        sys.exit(f"error: {e}")
