import contextlib
import dataclasses
import decimal
import enum
import gc
import importlib.util
import io
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import uuid
import zlib
from collections import OrderedDict
from datetime import date, datetime, timedelta, timezone

import rojson
from rojson.__main__ import main

ROOT = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "spec"))
import rojson_ref as reference  # noqa: E402

_spec = importlib.util.spec_from_file_location("reference_tests", os.path.join(ROOT, "tests", "test_rojson.py"))
reference_tests = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(reference_tests)
from_marked_json, identical, same_value = reference_tests.from_marked_json, reference_tests.identical, reference_tests.same_value


class Color(enum.Enum):
    BLUE = "blue"


class ColorText(str, enum.Enum):
    BLUE = "blue"


class Level(enum.IntEnum):
    HIGH = 3


@dataclasses.dataclass
class Item:
    sku: str
    quantity: int


class RojsonTest(unittest.TestCase):
    def test_depth_limit(self):
        for leaf in (1, None, "x", 2.5, True, [1], {}):
            for wrap in (lambda d: {"a": d}, lambda d: [d]):
                d = leaf
                for n in range(1, 132):
                    d = wrap(d)
                    try:
                        b = rojson.dumps(d)
                    except ValueError:
                        self.assertGreater(n, 126)
                        break
                    self.assertEqual(rojson.loads(b), d)
                else:
                    self.fail("no depth limit")

    def test_few_records_with_text_are_as_small_as_zlib_json(self):
        books = [{"image": f"https://example.com/covers/97885752{i * 7919 % 90000 + 10000}.jpg", "title": title,
             "description": f"<p>{text}</p>", "authors": {f"author{j + 1}": a for j, a in enumerate(authors)}, "year": str(2017 + i % 2),
             "price": 52 + 17 * i, "stock": "Also available as an e-book", **({"page": f"books/{i}"} if i % 2 else {})}
            for i, (title, text, authors) in enumerate([
                ("First Steps in Programming", "A guide for people who have never written code, with solved exercises in every chapter.", ["Anna Shaw"]),
                ("Low-Level Programming", "Memory, registers and system calls, all the way from the assembler to the compiler.", ["Igor Lindström"]),
                ("Logic and Algorithms", "From linear search to graphs, always with examples that you can run in the browser.", ["Edna Reyes", "Anna Shaw"]),
                ("Networks in Practice", "How a packet crosses the network, and what you can do when it never arrives.", ["Björn Müller"])])]
        for data, margin in ((books, 0), ({"books": books}, 0), (books[0], 0), (books[:2], 0.02)):
            text = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode()
            b = rojson.dumps(data)
            self.assertEqual(rojson.loads(b), data)
            self.assertLessEqual(len(b), len(zlib.compress(text, 6)) * (1 + margin))

    def test_already_compressed_data_skips_deflate(self):
        noise = random.Random(1).randbytes(300_000)
        for data, limit in ((noise, 300_020), (noise[:20_000] * 15, 25_000), (noise + b"x" * 300_000, 302_000),
                            (b"x" * 300_000 + noise, 302_000), (bytes(range(256)) * 2000, 5_000)):
            b = rojson.dumps({"a": data})
            self.assertLess(len(b), limit)
            self.assertEqual(rojson.loads(b), {"a": data})

    def test_image(self):
        try:
            from PIL import Image
        except ImportError:
            self.skipTest("Pillow is not installed")

        def encode(im, format="PNG", **k):
            out = io.BytesIO()
            im.save(out, format, **k)
            return out.getvalue()

        def decode(b, mode):
            with Image.open(io.BytesIO(b)) as im:
                return im.format, im.convert(mode).tobytes()

        gray = Image.linear_gradient("L").resize((200, 160))
        color = Image.merge("RGB", (gray, gray.rotate(90), gray.rotate(180)))
        alpha = color.copy()
        alpha.putalpha(gray)
        for im in (gray, color, alpha, color.quantize(64), gray.convert("1"), gray.convert("LA")):
            b = encode(im)
            smaller = rojson.image(b)
            self.assertLess(len(smaller), len(b), im.mode)
            self.assertEqual(decode(smaller, "RGBA"), ("WEBP", decode(b, "RGBA")[1]), im.mode)
        b = encode(color.quantize(64), transparency=3)
        self.assertEqual(decode(rojson.image(b), "RGBA")[1], decode(b, "RGBA")[1])
        sixteen_bit = encode(Image.new("I;16", (64, 64), 1234))
        animated = encode(gray, "GIF", save_all=True, append_images=[gray.rotate(90)])
        jpeg = encode(color, "JPEG", quality=95)
        for b in (sixteen_bit, animated, jpeg):
            self.assertEqual(rojson.image(b), b)
        self.assertLess(len(rojson.image(jpeg, quality=60)), len(jpeg))
        exif = Image.Exif()
        exif[274] = 6
        with Image.open(io.BytesIO(rojson.image(encode(color, exif=exif, icc_profile=b"profile" * 30)))) as im:
            self.assertEqual((im.getexif()[274], im.info["icc_profile"]), (6, b"profile" * 30))
        for k in ({"quality": 0}, {"quality": 101}, {"format": "bmp"}):
            self.assertRaises(ValueError, rojson.image, jpeg, **k)

    def test_pack(self):
        photo, other = random.Random(2).randbytes(50_000), random.Random(3).randbytes(9_000)
        doc = {"products": [{"name": "a", "photo": photo}, {"name": "b", "photo": photo}, {"name": "c", "photo": other}],
               "short": b"\1" * 33, "empty": b"", "loose": [b"\0", None, 1.5, {"x": b"x" * 1024}]}
        server, client = {}, {}
        hashes_only = rojson.pack(doc, server)
        self.assertLess(len(hashes_only), 400)
        self.assertEqual(len(server), 3)
        with self.assertRaises(rojson.MissingBlobs) as e:
            rojson.unpack(hashes_only, client)
        self.assertEqual(sorted(e.exception.hashes), sorted(server))
        request = rojson.loads(rojson.dumps(e.exception.hashes))
        reply = rojson.pack_blobs([*request, request[0], "0" * 64, "../x", 5], server)
        self.assertLess(len(reply), 61_000)
        rojson.add_blobs(reply, client)
        self.assertEqual(rojson.unpack(hashes_only, client), doc)
        self.assertEqual(rojson.unpack(rojson.pack(doc, {}, known=()), {}), doc)
        self.assertLess(len(rojson.pack(doc, {}, known=server)), 400)
        partial = {k: v for k, v in server.items() if v == photo}
        m = rojson.pack(doc, {}, known=partial)
        self.assertTrue(9_000 < len(m) < 9_500)
        self.assertEqual(rojson.unpack(m, partial), doc)
        self.assertEqual(doc["products"][0]["photo"], photo)
        when = datetime(2026, 12, 30, tzinfo=timezone.utc)
        m = rojson.pack({"at": when, "f": (bytearray(photo),), "s": {1}}, client, default=list)
        self.assertEqual(rojson.unpack(m, client, typed=True), {"at": when, "f": [photo], "s": [1]})

    def test_unpack_rejects_invalid_messages(self):
        marker = "rojson-blobs"
        for m in ([], {}, {"doc": 1}, {marker: 2, "doc": 1}, {marker: 1}, {marker: 1, "doc": b""}, {marker: 1, "doc": b"\2x"},
                  {marker: 1, "doc": b"\1short"}, {marker: 1, "doc": 1, "blobs": 5}, {marker: 1, "doc": 1, "blobs": ["x"]}):
            with self.assertRaises(rojson.ROJSONDecodeError, msg=str(m)):
                rojson.unpack(rojson.dumps(m), {})

    def test_blob_dir(self):
        with tempfile.TemporaryDirectory() as root:
            folder = os.path.join(root, "images")
            store, photos = rojson.BlobDir(folder), [random.Random(i).randbytes(5_000) for i in range(6)]
            m = rojson.pack(photos, store)
            self.assertEqual(rojson.unpack(m, rojson.BlobDir(folder)), photos)
            self.assertEqual((len(store), len(set(store))), (6, 6))
            key = next(iter(store))
            with open(os.path.join(folder, key), "wb") as f:
                f.write(b"damaged")
            with self.assertRaises(rojson.MissingBlobs) as e:
                rojson.unpack(m, store)
            self.assertEqual(e.exception.hashes, [key])
            for bad in ("../outside", "a" * 63, "A" * 64, 5, ""):
                self.assertNotIn(bad, store)
                self.assertIsNone(store.get(bad))
                self.assertRaises(KeyError, store.__setitem__, bad, b"x")
            self.assertEqual(os.listdir(root), ["images"])
            folder = os.path.join(root, "limited")
            store = rojson.BlobDir(folder, max_bytes=16_000)
            with open(os.path.join(folder, "unrelated.txt"), "w") as f:
                f.write("x" * 50_000)
            keys = []
            for i, photo in enumerate(photos):
                rojson.pack(photo, store)
                keys.append(next(k for k in store if k not in keys))
                os.utime(os.path.join(folder, keys[-1]), (i, i))
            self.assertEqual(set(store), set(keys[-3:]))
            store[keys[3]]
            rojson.pack(photos[0], store)
            self.assertEqual(set(store), {keys[3], keys[5], keys[0]})
            self.assertTrue(os.path.exists(os.path.join(folder, "unrelated.txt")))

    @unittest.skipUnless(shutil.which("node"), "Node is not installed")
    def test_pack_with_javascript(self):
        photo = random.Random(4).randbytes(20_000)
        doc = {"photos": [photo, b"short", photo], "name": "é", "n": None}
        script = """
            const [, , module, folder] = process.argv, fs = await import("node:fs"), read = (n) => fs.readFileSync(folder + n);
            const R = await import(module), store = new Map();
            await R.addBlobs(read("/blobs"), store);
            const doc = await R.unpack(read("/doc"), store);
            fs.writeFileSync(folder + "/hashes", await R.pack(doc, new Map()));
            fs.writeFileSync(folder + "/complete", await R.pack(doc, new Map(), { known: [] }));
        """
        with tempfile.TemporaryDirectory() as folder:
            server = {}
            for name, b in (("doc", rojson.pack(doc, server)), ("blobs", rojson.pack_blobs(server, server)), ("t.mjs", script.encode())):
                with open(os.path.join(folder, name), "wb") as f:
                    f.write(b)
            module = "file://" + os.path.join(ROOT, "packages", "javascript", "rojson.mjs")
            subprocess.run(["node", os.path.join(folder, "t.mjs"), module, folder], check=True, timeout=30)
            for name, store in (("hashes", server), ("complete", {})):
                with open(os.path.join(folder, name), "rb") as f:
                    self.assertEqual(rojson.unpack(f.read(), store), doc)

    def test_zero_terminated_texts(self):
        for texts in (["", "é" * 30, "日本🙂", ""] * 5, ["a\0b", "x" * 60, "y"], ["\0"] * 60, [""] * 100, ["x" * 47, ""], ["x" * 46, ""]):
            for data in (texts, {"t": texts}, [{"t": x} for x in texts], dict.fromkeys(texts, 1)):
                for compress in (True, False):
                    self.assertEqual(rojson.loads(rojson.dumps(data, compress=compress)), data)

    def test_conformance_kit(self):
        with open(os.path.join(ROOT, "spec", "conformance.json"), encoding="utf-8") as f:
            kit = json.load(f)
        for c in kit["valid"]:
            with self.subTest(c["name"]):
                d = from_marked_json(c["json"])
                self.assertTrue(identical(rojson.loads(bytes.fromhex(c["hex"])), d))
                self.assertTrue(identical(rojson.loads(rojson.dumps(d)), d))
        for c in kit["invalid"]:
            with self.subTest(c["name"]), self.assertRaises(rojson.ROJSONDecodeError):
                rojson.loads(bytes.fromhex(c["hex"]))

    def test_same_bytes_as_reference(self):
        r = random.Random(1)
        for _ in range(5000):
            d = reference_tests.random_document(r)
            b = rojson.dumps(d, compress=False)
            decoded = rojson.loads(b)
            self.assertTrue(identical(decoded, d))
            if b != reference.dumps(d, compress=False):
                self.assertEqual(b, reference.dumps(decoded, compress=False))
            self.assertTrue(identical(rojson.loads(reference.dumps(d)), d))

    def test_same_verdict_as_reference(self):
        r = random.Random(int(os.environ.get("SEED", 2)))
        for _ in range(10000):
            b = reference_tests.tampered(r)
            try:
                d = reference.loads(b)
            except reference.ROJSONError:
                with self.assertRaises(rojson.ROJSONDecodeError, msg=b.hex()):
                    rojson.loads(b)
            else:
                self.assertTrue(identical(rojson.loads(b), d), b.hex())

    def test_standard_library_types(self):
        u = uuid.UUID(int=7)
        t = datetime(2026, 12, 30, 11, 59, tzinfo=timezone(timedelta(hours=-3)))
        cases = [
            (t, "2026-12-30T11:59:00-03:00"), (date(2026, 12, 30), "2026-12-30"), (u, str(u)),
            (Color.BLUE, "blue"), (ColorText.BLUE, "blue"), (Level.HIGH, 3), ((1, (2,)), [1, [2]]),
            (Item("A", 2), {"sku": "A", "quantity": 2}), (OrderedDict(a=1), {"a": 1}),
            ({ColorText.BLUE: 1}, {"blue": 1}),
        ]
        for x, expected in cases:
            with self.subTest(x):
                self.assertTrue(identical(rojson.loads(rojson.dumps([x, x])), [expected] * 2))

    def test_default(self):
        self.assertEqual(rojson.loads(rojson.dumps({"s": {3}}, default=list)), {"s": [3]})
        with self.assertRaises(TypeError):
            rojson.dumps({3})
        with self.assertRaises(ZeroDivisionError):
            rojson.dumps({3}, default=lambda x: 1 / 0)
        with self.assertRaises(ValueError):
            rojson.dumps({3}, default=lambda x: x)
        d = rojson.dumps([{i} for i in range(2000)], default=lambda s: {f"k{next(iter(s))}": 1})
        self.assertEqual(rojson.loads(d), [{f"k{i}": 1} for i in range(2000)])

    def test_default_that_changes_the_data(self):
        d = {"a": {1}, "b": 2}

        def clear(x):
            d.clear()
            return "x"
        self.assertEqual(rojson.loads(rojson.dumps(d, default=clear)), {"a": "x", "b": 2})

    def test_dumps_rejects_invalid_data(self):
        cycle = []
        cycle.append(cycle)
        cases = [({(1,): 2}, TypeError), ({b"x": 2}, TypeError), (object(), TypeError), (Item, TypeError), ("\ud800", ValueError),
                 (cycle, ValueError), (10**5000, ValueError), (-10**4299, ValueError)]
        for x, error in cases:
            for d in (x, [{"a": x}]):
                with self.subTest(type=type(x)), self.assertRaises(error):
                    rojson.dumps(d)

    def test_only_selected_fields(self):
        d = [{"a": i, "b": {"a": str(i)}} for i in range(50)]
        b = rojson.dumps(d)
        self.assertEqual(rojson.loads(b, fields=["b"]), [{"b": x["b"]} for x in d])
        self.assertEqual(rojson.loads(b, fields=iter(())), [{}] * 50)
        self.assertEqual(rojson.loads_columns(b, fields=["a"]), {"a": list(range(50))})
        for bad in ("b", [1], 5):
            with self.assertRaises(TypeError):
                rojson.loads(b, fields=bad)

    def test_columns(self):
        b = rojson.dumps([{"a": 1}, {"b": "x", "a": None}])
        self.assertEqual(rojson.loads_columns(b), {"a": [1, None], "b": [None, "x"]})
        self.assertEqual(rojson.loads_columns(rojson.dumps([])), {})
        for d in ({"a": 1}, [1], [{"a": 1}, None], None):
            with self.assertRaises(ValueError):
                rojson.loads_columns(rojson.dumps(d))

    def test_input_types_and_limits(self):
        b = rojson.dumps(["Zürich"] * 100)
        for x in (bytearray(b), memoryview(b), memoryview(b"-" + b)[1:]):
            self.assertEqual(rojson.loads(x), ["Zürich"] * 100)
        for bad in ("text", None, 5):
            with self.assertRaises(TypeError):
                rojson.loads(bad)
        with self.assertRaises(rojson.ROJSONDecodeError):
            rojson.loads(b, max_values=50)
        with self.assertRaises(rojson.ROJSONDecodeError):
            rojson.loads(rojson.dumps("a" * 1000), max_bytes=100)
        self.assertTrue(issubclass(rojson.ROJSONDecodeError, ValueError))

    def test_many_different_keys(self):
        d = [{f"k{i}": i} for i in range(20000)]
        b = rojson.dumps(d)
        self.assertLess(len(b), 100_000)
        self.assertEqual(rojson.loads(b), d)
        self.assertEqual(rojson.loads(b, fields=["k7"]), [{"k7": 7} if i == 7 else {} for i in range(20000)])
        with self.assertRaises(rojson.ROJSONDecodeError):
            rojson.loads_columns(b)
        sparse = [{f"c{i % 50}": i} for i in range(200)]
        self.assertEqual(rojson.loads_columns(rojson.dumps(sparse))["c3"],
                         [i if i % 50 == 3 else None for i in range(200)])
        self.assertEqual(rojson.loads(rojson.dumps({f"u{i}": {"a": i} for i in range(99)}), fields=["u5"]),
                         {"u5": {"a": 5}})

    def test_same_options_as_json(self):
        x = {"b": [1, 2.5, {"z": 1, "a": None}], "a": {1: "one", 2.5: 2, True: 3, None: 4}, "g": 10**20}
        for options in ({}, {"sort_keys": True}):
            a = x if not options else {"b": x["b"], "a": x["g"]}
            expected, actual = json.loads(json.dumps(a, **options)), rojson.loads(rojson.dumps(a, **options))
            self.assertTrue(identical(actual, expected))
            self.assertEqual(json.dumps(actual), json.dumps(expected))
        self.assertEqual(rojson.loads(rojson.dumps({(1,): 2, "a": 1}, skipkeys=True)), {"a": 1})
        for bad in (float("nan"), float("-inf"), {"a": float("nan")}):
            with self.assertRaises(ValueError):
                rojson.dumps(bad, allow_nan=False)
        t, b = json.dumps(x), rojson.dumps(x)
        for options in ({"object_hook": lambda d: sorted(d)}, {"object_pairs_hook": tuple}, {"object_pairs_hook": OrderedDict},
                        {"parse_float": lambda s: f"f{s}"}, {"parse_int": lambda s: f"i{s}"}, {"parse_float": decimal.Decimal}):
            self.assertEqual(rojson.loads(b, **options), json.loads(t, **options), options)
        n = [float("nan"), float("inf"), float("-inf"), 1.5]
        self.assertEqual(rojson.loads(rojson.dumps(n), parse_constant=str), ["NaN", "Infinity", "-Infinity", 1.5])

        class SetEncoder(rojson.ROJSONEncoder):
            def default(self, o):
                return sorted(o) if isinstance(o, set) else super().default(o)
        self.assertEqual(rojson.loads(rojson.dumps({"s": {3, 1}}, cls=SetEncoder)), {"s": [1, 3]})
        with self.assertRaises(TypeError):
            rojson.dumps(object(), cls=SetEncoder)

        class WrappingDecoder(rojson.ROJSONDecoder):
            def decode(self, data):
                return {"decoded": super().decode(data)}
        self.assertEqual(rojson.loads(b, cls=WrappingDecoder, fields=["g"]), {"decoded": {"g": 10**20}})
        self.assertEqual(rojson.ROJSONDecoder(typed=True).decode(rojson.ROJSONEncoder(sort_keys=True).encode([1])), [1])

    def test_bytes_and_typed(self):
        for x in (b"", b"\0\xff", b"a" * 5000, [b"x", None, "x"], {"a": b"\0"}):
            self.assertTrue(identical(rojson.loads(rojson.dumps(x)), x))
        self.assertEqual(rojson.loads(rojson.dumps([bytearray(b"a"), memoryview(b"abcd")[::2]])), [b"a", b"ac"])
        x = {"d": date(2026, 12, 30), "t": datetime(2026, 12, 30, 1, 2, 3, 4, timezone.utc), "u": uuid.UUID(int=7),
             "l": datetime(2026, 12, 30, 1, 2, 3), "s": "text"}
        for d in (x, [x] * 40, [{**x, "d": date(2026, 1, 1 + i % 28), "u": uuid.UUID(int=i)} for i in range(200)]):
            self.assertEqual(rojson.loads(rojson.dumps(d), typed=True), d)
        self.assertEqual(rojson.loads(rojson.dumps([datetime(2026, 1, 1, tzinfo=timezone.utc)] * 2 + ["2026-01-01T00:00:00Z"]))[2],
                         "2026-01-01T00:00:00Z")
        self.assertEqual(rojson.loads(rojson.dumps(["2026-01-01T00:00:00Z"]), typed=True), [datetime(2026, 1, 1, tzinfo=timezone.utc)])
        self.assertEqual(rojson.loads_columns(rojson.dumps([x, x]), typed=True)["d"], [x["d"]] * 2)

    def test_pointer_and_patches(self):
        p = rojson.pointer
        d = {"foo": ["bar", "baz"], "": 0, "a/b": 1, "m~n": 8}
        for k, v in (("", d), ("/foo/0", "bar"), ("/", 0), ("/a~1b", 1), ("/m~0n", 8)):
            self.assertEqual(p(d, k), v)
        for bad, error in (("foo", ValueError), ("/a~2", ValueError), ("/foo/01", LookupError), ("/foo/-", LookupError), ("/x", LookupError)):
            with self.assertRaises(error):
                p(d, bad)
        self.assertIsNone(p(d, "/x/y", None))
        r = random.Random(3)

        def random_json(depth=0):
            t = r.randrange(4 if depth > 3 else 7)
            if t < 4:
                return (r.randrange(4), f"t{r.randrange(4)}", r.random() < .5, r.randrange(9) / 4)[t]
            if t == 4:
                return [random_json(depth + 1) for _ in range(r.randrange(5))]
            return {r.choice(("a", "b/c", "d~e", "", "0")): random_json(depth + 1) for _ in range(r.randrange(5))}
        for _ in range(5000):
            a, b = random_json(), random_json()
            before = json.dumps(a)
            self.assertTrue(same_value(rojson.patch(a, rojson.diff(a, b)), b), (a, b))
            self.assertTrue(same_value(rojson.merge_patch(a, rojson.merge_diff(a, b)), b), (a, b))
            self.assertEqual(json.dumps(a), before)
        self.assertEqual(rojson.merge_patch({"a": 1, "b": {"c": 2}}, {"a": None, "b": {"d": None}}), {"b": {"c": 2}})
        with self.assertRaises(ValueError):
            rojson.merge_diff({}, {"a": None})
        with self.assertRaises(ValueError):
            rojson.patch({}, [{"op": "add", "path": "/a"}])

    @unittest.skipUnless(os.environ.get("JSON_PATCH_TESTS"), "JSON_PATCH_TESTS does not point to json-patch-tests")
    def test_official_json_patch_suite(self):
        for name in ("tests.json", "spec_tests.json"):
            with open(os.path.join(os.environ["JSON_PATCH_TESTS"], name), encoding="utf-8") as f:
                cases = json.load(f)
            for c in cases:
                if c.get("disabled") or "patch" not in c:
                    continue
                with self.subTest(c.get("comment")):
                    if "error" in c:
                        with self.assertRaises((ValueError, LookupError, TypeError)):
                            rojson.patch(c["doc"], c["patch"])
                    else:
                        self.assertTrue(same_value(rojson.patch(c["doc"], c["patch"]), c.get("expected", c["doc"])))

    def test_schema(self):
        s = rojson.schema(rojson.dumps([{"id": 1, "day": "2026-12-30", "n": None}, {"id": 2, "day": "2026-12-31", "n": "x", "f": 1.5}]))
        self.assertEqual(s, {
            "$schema": "https://json-schema.org/draft/2020-12/schema", "type": "array", "items": {
                "type": "object", "required": ["id", "day", "n"], "properties": {
                    "id": {"type": "integer"}, "day": {"type": "string", "format": "date"},
                    "n": {"anyOf": [{"type": "string"}, {"type": "null"}]}, "f": {"type": "number"}}}})

    def test_stream(self):
        records = [{"i": i, "t": f"n{i}"} for i in range(2500)]
        f = io.BytesIO()
        with rojson.StreamWriter(f) as w:
            w.writelines(records[:2100])
        with rojson.StreamWriter(f, batch=7) as w:
            for x in records[2100:]:
                w.write(x)
        b = f.getvalue()
        self.assertEqual(list(rojson.StreamReader(io.BytesIO(b))), records)
        self.assertEqual(list(rojson.StreamReader(io.BytesIO(b), fields=["i"]))[-1], {"i": 2499})
        self.assertEqual(len(next(rojson.StreamReader(io.BytesIO(b)).blocks())), 1000)

        class SlowReader(io.RawIOBase):
            def __init__(self):
                self.f = io.BytesIO(b)

            def read(self, n):
                return self.f.read(min(n, 3))
        self.assertEqual(list(rojson.StreamReader(SlowReader())), records)
        for bad in (b"", b[:3], b[:-1], b"ROJ\4" + b[4:], b[:4] + b"\xff" * 12, b[:4] + b"\xff\xff\xff\xff\xff\x7f"):
            with self.assertRaises(rojson.ROJSONDecodeError):
                list(rojson.StreamReader(io.BytesIO(bad)))
        with self.assertRaisesRegex(rojson.ROJSONDecodeError, "stream"):
            rojson.loads(b)

    def test_file(self):
        f = io.BytesIO()
        rojson.dump({"a": [1]}, f, compress=False)
        f.seek(0)
        self.assertEqual(rojson.load(f, fields=["a"]), {"a": [1]})

    def test_many_threads(self):
        d = [{"id": i, "t": f"text {i}"} for i in range(5000)]
        results = []

        def work():
            results.append(all(rojson.loads(rojson.dumps(d)) == d for _ in range(5)))
        threads = [threading.Thread(target=work) for _ in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(results, [True] * 8)

    def test_command_line(self):
        with tempfile.TemporaryDirectory() as t, contextlib.redirect_stdout(io.StringIO()) as out:
            a, b, c = (os.path.join(t, n) for n in ("a.json", "b.rojson", "c.json"))
            with open(a, "w", encoding="utf-8") as f:
                f.write('[{"id": 1, "items": [{"sku": "é"}]}, {"id": 2}]')
            main(["convert", a, b])
            main(["convert", b, c])
            main(["inspect", b])
            with open(a, encoding="utf-8") as x, open(c, encoding="utf-8") as y:
                self.assertEqual(json.load(x), json.load(y))
            self.assertIn("  items: list[dict] (optional)\n    sku: str\n", out.getvalue())
            with self.assertRaises(SystemExit):
                main(["convert", a, b])
            lines, stream, copy = (os.path.join(t, n) for n in ("lines.jsonl", "stream.rojson", "copy.jsonl"))
            main(["convert", b, lines])
            main(["convert", lines, stream])
            main(["convert", stream, copy])
            main(["inspect", stream])
            with open(lines, "rb") as x, open(copy, "rb") as y:
                self.assertEqual(x.read(), y.read())
            for args, expected in ((["get", stream, "/0/items/0/sku"], '"é"\n'), (["diff", b, stream], "[]\n"), (["schema", b], '"type": "array"')):
                out.truncate(0)
                main(args)
                self.assertIn(expected, out.getvalue())
            with self.assertRaises(SystemExit):
                main(["get", b, "/9"])
            with open(a, "w") as f:
                f.write('{"a": 1, "a": 2}')
            with self.assertRaises(SystemExit):
                main(["convert", a, os.path.join(t, "d.rojson")])

    def test_splitting_a_large_list_keeps_the_same_bytes(self):
        def row(i):
            d = {"a": i, "b": ["x", "Zürich", "日本", "𝔘"][i % 4] + str(i % 7), "c": {"d": i / 4, "e": [i, None]}}
            if i % 5 == 0:
                d["f"] = i % 3 == 0
            if i > 6000:
                d["g"] = [{"h": j, "i": "t"} for j in range(i % 3)]
            if i % 997 == 0:
                d["a"] = "another type"
            return d

        for n in (4095, 4096, 9001):
            data = [row(i) for i in range(n)] + [None, 7, "loose"]
            b = rojson.dumps(data, compress=False)
            self.assertEqual(rojson.loads(b), data)
            self.assertEqual(b, rojson.dumps(data, compress=False, sort_keys=True))
            self.assertEqual(b, rojson.dumps(data, compress=False, default=str))

    def test_uncommon_type_at_the_end_of_a_large_list(self):
        data = [{"id": i, "at": None} for i in range(9000)]
        data[-1]["at"] = date(2026, 1, 2)
        self.assertEqual(rojson.loads(rojson.dumps(data))[-1], {"id": 8999, "at": "2026-01-02"})
        data[-1]["at"] = object()
        with self.assertRaises(TypeError):
            rojson.dumps(data)
        data[-1]["at"] = "\ud800"
        with self.assertRaises(UnicodeEncodeError):
            rojson.dumps(data)
        data[-1]["at"] = 2**70
        self.assertEqual(rojson.loads(rojson.dumps(data))[-1]["at"], 2**70)

    def test_container_that_changes_while_being_written(self):
        class X:
            pass

        for change in (list.clear, lambda v: v.append(1), lambda v: v.pop()):
            items = [["a" * 50, X()], *(["b" * 50] for _ in range(300))]

            def default(_, change=change, items=items):
                change(items)
                gc.collect()
                return 1

            with self.assertRaises(RuntimeError):
                rojson.dumps(items, default=default)

    def test_small_object_has_the_same_bytes_as_the_general_path(self):
        cases = [
            {"a": 1, "b": "x", "c": 1.5, "d": None, "e": True, "f": {"g": {}}, "h": [{"i": 1}]},
            {"v": [{"a": 1}, {"b": 2}, {"c": [{"d": 1}, {"e": "é"}]}]},
            {f"c{i}": i if i % 2 else str(i) for i in range(60)},
            {f"c{i}": i for i in range(60)},
            {"long": "x" * 3000, "list": list(range(3000)), "obj": {"k": "y" * 2000}},
        ]
        for data in cases:
            b = rojson.dumps(data, compress=False)
            self.assertEqual(rojson.loads(b), data)
            self.assertEqual(rojson.loads(b, fields=list(data)), data)
            self.assertEqual(b, rojson.dumps(data, compress=False, default=str))

    def test_hostile_input(self):
        doubling = [{"op": "copy", "from": "", "path": f"/{i}"} for i in range(30)]
        with self.assertRaises(ValueError):
            rojson.patch({}, doubling)
        for bad in ([1], [None], [{"op": "move", "path": 1, "from": "/a"}], [{"op": ["x"], "path": ""}]):
            with self.assertRaises(ValueError):
                rojson.patch({"a": 1}, bad)
        blob = b"\0" + bytes(1 << 20)
        opened = rojson.unpack(rojson.dumps({"rojson-blobs": 1, "doc": [blob] * 200}), {})
        self.assertEqual(len({id(x) for x in opened}), 1)
        store = {}
        rojson.unpack(rojson.dumps({"rojson-blobs": 1, "doc": 1, "blobs": [b"x" * 2000]}), store)
        self.assertEqual(store, {})
        repetitive = [0] * 1_000_000
        b = rojson.dumps(repetitive)
        with self.assertRaises(rojson.ROJSONDecodeError):
            rojson.loads(b)
        self.assertEqual(rojson.loads(b, max_values=2_000_000), repetitive)


if __name__ == "__main__":
    unittest.main()
