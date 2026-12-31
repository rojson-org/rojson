import json
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import uuid
import zlib
from collections import OrderedDict
from datetime import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "spec"))
import rojson_ref  # noqa: E402
from generate_conformance import to_marked_json  # noqa: E402


def from_marked_json(text):
    def restore(d):
        if d.keys() == {"$bytes"}:
            return bytes.fromhex(d["$bytes"])
        return float(d["$float"]) if d.keys() == {"$float"} else d
    return json.loads(text, object_hook=restore)


def seal(b):
    return b + struct.pack("<I", zlib.crc32(b))


def identical(a, b):
    """Strict: tells 1, 1.0 and True apart, and 0.0 from -0.0."""
    if type(a) is not type(b):
        return False
    if type(a) is dict:
        return a.keys() == b.keys() and all(identical(a[k], b[k]) for k in a)
    if type(a) is list:
        return len(a) == len(b) and all(map(identical, a, b))
    return repr(a) == repr(b)


def same_value(a, b):
    """Across languages: 1 equals 1.0, but True does not equal 1."""
    if type(a) is dict and type(b) is dict:
        return a.keys() == b.keys() and all(same_value(a[k], b[k]) for k in a)
    if type(a) is list and type(b) is list:
        return len(a) == len(b) and all(map(same_value, a, b))
    return (type(a) is bool) == (type(b) is bool) and (a == b or a != a and b != b)


def random_date(r):
    s = f"{r.randint(1, 9999):04}-{r.randint(1, 12):02}-{r.randint(1, 28):02}"
    return s, f"{r.randint(0, 23):02}:{r.randint(0, 59):02}:{r.randint(0, 59):02}"


def random_value(r, kind, depth=0):
    if kind == 0:
        return None
    if kind == 1:
        return r.randint(-9, 9)
    if kind == 2:
        return r.getrandbits(r.randint(1, 70)) * r.choice((1, -1))
    if kind == 3:
        return r.random()
    if kind == 4:
        return round(r.uniform(-1e4, 1e4), r.randint(0, 7))
    if kind == 5:
        return "".join(r.choices("abßé🙂\"\\\n\0", k=r.randint(0, 6)))
    if kind == 6:
        return r.random() < .5
    if kind == 7:
        return random_date(r)[0]
    if kind == 8:
        return "T".join(random_date(r)) + "-03:00"
    if kind == 9:
        return " ".join(random_date(r)) + f".{r.randint(0, 999999):06}"
    if kind == 12:
        return str(uuid.UUID(int=r.getrandbits(128)))
    if kind == 13:
        return r.choice((1.25, 1e300, 123456.5))
    if kind == 14:
        return datetime(r.randint(1, 9999), 1, 1, 0, 0, 5, r.choice((0, 7))).isoformat()
    if kind == 15:
        return r.choice((r.randbytes(r.randint(0, 5)), float("nan"), float("-inf")))
    if depth > 2:
        return []
    if kind == 10:
        t = r.randrange(16)
        return [random_value(r, t, depth + 1) for _ in range(r.randint(0, 4))]
    if r.random() < .1:
        t = r.randrange(16)
        return {f"k{r.randrange(10**6)}": random_value(r, t, depth + 1) for _ in range(40)}
    return {k: random_value(r, r.randrange(16), depth + 1) for k in "xyz" if r.random() < .7}


def random_document(r):
    if r.random() < .1:
        return random_value(r, r.randrange(16))
    cols = [(f"c{i}", r.choices(range(16), k=r.choice((1, 1, 2))), r.choice((0, 0, .3)))
            for i in range(r.randint(1, 5))]
    return [{k: random_value(r, r.choice(t)) for k, t, absent in cols if r.random() >= absent}
            for _ in range(r.randint(1, 30))]


def tampered(r):
    b = bytearray(rojson_ref.dumps(random_document(r), compress=False)[:-4])
    for _ in range(r.randint(1, 2)):
        b[r.randrange(4, len(b))] = r.randrange(256)
    return seal(bytes(b))


RUST = os.environ.get("ROJSON_RUST", "packages/rust/target/release/examples/cross")
JAVA = os.environ.get("ROJSON_JAVA", "packages/java/build/test")
PHP = os.environ.get("ROJSON_PHP", "php").split()
DOTNET = os.environ.get("ROJSON_DOTNET", "packages/dotnet/tests/bin/Release/net8.0/Rojson.Tests")
HARNESSES = {
    "javascript": ["node", "packages/javascript/test/test_rojson.mjs"],
    "rust": [RUST],
    "php": [*PHP, "packages/php/tests/run.php"],
    "java": ["java", "-cp", JAVA, "org.rojson.RojsonTest"],
    "dotnet": [DOTNET],
    "go": [os.environ.get("ROJSON_GO", "packages/go/build/cross")],
    "ruby": ["ruby", "packages/ruby/test/cross.rb"],
    "dart": [os.environ.get("ROJSON_DART", "packages/dart/build/cross")],
    "swift": [os.environ.get("ROJSON_SWIFT", "packages/swift/build/cross")],
    "c": [os.environ.get("ROJSON_C", "packages/c/build/cross")],
}


def run_harness(language, mode, lines):
    p = subprocess.run([*HARNESSES[language], mode], input="\n".join(lines), text=True,
                       encoding="utf-8", capture_output=True, timeout=60, cwd=ROOT)
    if p.returncode:
        raise AssertionError(p.stderr)
    replies = p.stdout.splitlines()
    if len(replies) != len(lines):
        raise AssertionError(f"{len(lines)} messages, {len(replies)} replies")
    return replies


def requires(language):
    command = HARNESSES[language]
    available = shutil.which(os.path.join(ROOT, command[0]) if "/" in command[0] else command[0]) and (language != "java" or os.path.isdir(os.path.join(ROOT, JAVA)))
    return unittest.skipUnless(available, f"{language} is not available")


class ReferenceTest(unittest.TestCase):
    def round_trip(self, d):
        for compress in (True, False):
            self.assertTrue(identical(rojson_ref.loads(rojson_ref.dumps(d, compress)), d), repr(d)[:200])

    def test_examples(self):
        for name in ("people.json", "people_columns.json"):
            with open(os.path.join("examples/data", name), encoding="utf-8") as f:
                self.round_trip(json.load(f))

    def test_conformance(self):
        with open(os.path.join(ROOT, "spec", "conformance.json"), encoding="utf-8") as f:
            kit = json.load(f)
        for c in kit["valid"]:
            with self.subTest(c["name"]):
                d = from_marked_json(c["json"])
                self.assertTrue(identical(rojson_ref.loads(bytes.fromhex(c["hex"])), d))
                self.round_trip(d)
        for c in kit["invalid"]:
            with self.subTest(c["name"]), self.assertRaises(rojson_ref.ROJSONError):
                rojson_ref.loads(bytes.fromhex(c["hex"]))

    def test_random_documents(self):
        r = random.Random(1)
        for _ in range(3000):
            self.round_trip(random_document(r))

    def test_dates_and_near_dates(self):
        for v in (["2026-02-30"], ["2026-13-01"], ["0000-01-01"], ["2026-01-01T24:00:00"],
                  ["2026-01-01T23:59:60Z"], ["2026-01-01", "2026-01-01T00:00:00"],
                  ["2026-01-01T00:00:00Z", "2026-01-01T00:00:00+00:00"], ["２０２６-01-01"],
                  ["2026-01-01\n"], ["0001-01-01", "9999-12-31"], ["1969-12-31T23:59:59.999999Z"],
                  ["2026-01-01T00:00:00.1234Z"], ["2026-01-01T00:00:00.001", "x"]):
            self.round_trip(v)

    def test_only_requested_fields(self):
        d = [{"a": i, "b": {"a": str(i)}, "c": [i]} for i in range(50)]
        b = rojson_ref.dumps(d)
        self.assertEqual(rojson_ref.loads(b, fields=["b"]), [{"b": x["b"]} for x in d])
        self.assertEqual(rojson_ref.loads(b, fields=["zzz"]), [{}] * 50)

    def test_subclasses_and_tuples(self):
        self.assertEqual(rojson_ref.loads(rojson_ref.dumps(OrderedDict(a=(1, 2)))), {"a": [1, 2]})

    def test_unsupported_data(self):
        nested = []
        for _ in range(200):
            nested = [nested]
        for x in ({1: 2}, {1}, "\ud800", nested, 10**5000, -10**4299):
            for d in (x, [{"a": x}]):
                with self.assertRaises((ValueError, TypeError)):
                    rojson_ref.dumps(d)

    def test_corrupted(self):
        b = rojson_ref.dumps([{"name": "Zürich", "n": i, "f": i / 7, "g": None if i % 3 else "x"}
                       for i in range(20)])
        for i in range(len(b)):
            with self.assertRaises(rojson_ref.ROJSONError):
                rojson_ref.loads(b[:i])
            with self.assertRaises(rojson_ref.ROJSONError):
                rojson_ref.loads(b[:i] + bytes([b[i] ^ 0x55]) + b[i + 1:])

    def test_tampered_compressed(self):
        rows = [{"t": f"text {i % 7} repeated {i}"} for i in range(500)]
        b = rojson_ref.dumps(rows)
        self.assertEqual(b[3], 0x85)
        with self.assertRaises(rojson_ref.ROJSONError):
            rojson_ref.loads(b, max_bytes=100)
        r = random.Random(3)
        for _ in range(3000):
            c = bytearray(b[:-4])
            c[r.randrange(4, len(c))] = r.randrange(256)
            try:
                rojson_ref.loads(seal(bytes(c)), max_values=10_000, max_bytes=100_000)
            except rojson_ref.ROJSONError:
                pass

    def test_sequences_take_a_few_bytes(self):
        ids = [{"id": i} for i in range(1000, 101000)]
        self.assertLess(len(rojson_ref.dumps(ids, compress=False)), 40)
        days = [f"2026-01-{d:02}" for d in range(1, 32)]
        self.assertLess(len(rojson_ref.dumps(days, compress=False)), 25)

    def test_json_with_repeated_key(self):
        with tempfile.TemporaryDirectory() as t:
            source = os.path.join(t, "a.json")
            with open(source, "w") as f:
                f.write('{"a": 1, "a": 2}')
            with self.assertRaises(ValueError):
                rojson_ref.main(["convert", source, os.path.join(t, "a.rojson")])

    def exchange(self, language):
        r = random.Random(4)
        documents = [random_document(r) for _ in range(2000)]
        written = run_harness(language, "write", [json.dumps(to_marked_json(d)) for d in documents])
        read = run_harness(language, "read", [rojson_ref.dumps(d).hex() for d in documents])
        for d, h, j in zip(documents, written, read):
            self.assertTrue(same_value(rojson_ref.loads(bytes.fromhex(h)), d), d)
            self.assertTrue(same_value(from_marked_json(j), d), d)

    def same_verdict(self, language):
        r = random.Random(int(os.environ.get("SEED", 5)))
        kit = [tampered(r) for _ in range(10000)]
        accepted = 0
        for b, j in zip(kit, run_harness(language, "read", [b.hex() for b in kit])):
            try:
                d = rojson_ref.loads(b)
            except rojson_ref.ROJSONError:
                self.assertEqual(j, "ERROR", b.hex())
            else:
                accepted += 1
                if language == "php" and has_nul_name(d):
                    self.assertEqual(j, "ERROR", b.hex())
                    continue
                self.assertNotEqual(j, "ERROR", b.hex())
                self.assertTrue(same_value(from_marked_json(j), d), b.hex())
        self.assertTrue(500 < accepted < 9500, accepted)

    @requires("rust")
    def test_same_bytes_as_rust(self):
        r = random.Random(6)
        documents = [random_document(r) for _ in range(5000)]
        for d, h in zip(documents, run_harness("rust", "write-plain", [json.dumps(to_marked_json(d)) for d in documents])):
            b = bytes.fromhex(h)
            if b != rojson_ref.dumps(d, compress=False):
                decoded = rojson_ref.loads(b)
                self.assertTrue(identical(decoded, d), d)
                self.assertEqual(b, rojson_ref.dumps(decoded, compress=False), d)


def has_nul_name(x):
    if isinstance(x, dict):
        return any(k.startswith("\0") or has_nul_name(y) for k, y in x.items())
    return isinstance(x, list) and any(map(has_nul_name, x))


def _add_cross_tests():
    for language in HARNESSES:
        setattr(ReferenceTest, f"test_exchange_with_{language}", requires(language)(lambda self, language=language: self.exchange(language)))
        setattr(ReferenceTest, f"test_same_verdict_as_{language}", requires(language)(lambda self, language=language: self.same_verdict(language)))


_add_cross_tests()

if __name__ == "__main__":
    sys.exit(unittest.main())
