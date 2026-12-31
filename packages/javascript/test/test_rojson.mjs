import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { deflateRawSync, inflateRawSync } from "node:zlib";
import ROJSON, { inflate, ROJSONError } from "../rojson.mjs";

const hex = (h) => Buffer.from(h, "hex");

function parseJson(text) {
  return JSON.parse(text, (_, v, { source } = {}) =>
    v?.$bytes !== undefined ? new Uint8Array(hex(v.$bytes)) : v?.$float !== undefined ? Number(v.$float.replace("inf", "Infinity"))
      : typeof v !== "number" || Number.isSafeInteger(v) || /[.eE]/.test(source) ? v : BigInt(source));
}

function formatJson(x) {
  if (typeof x === "bigint") return x.toString();
  if (typeof x === "number") {
    if (Object.is(x, -0)) return "-0.0";
    if (!Number.isFinite(x)) return `{"$float":"${String(x).replace("Infinity", "inf")}"}`;
    const s = String(x);
    return Math.abs(x) > Number.MAX_SAFE_INTEGER && /^-?\d+$/.test(s) ? `${s}.0` : s;
  }
  if (x instanceof Uint8Array) return `{"$bytes":"${Buffer.from(x).toString("hex")}"}`;
  if (Array.isArray(x)) return `[${x.map(formatJson).join(",")}]`;
  if (x === null || typeof x !== "object") return JSON.stringify(x);
  return `{${Object.keys(x).map((k) => `${JSON.stringify(k)}:${formatJson(x[k])}`).join(",")}}`;
}

async function testAll() {
  const cases = JSON.parse(readFileSync(new URL("../../../spec/conformance.json", import.meta.url), "utf8"));
  for (const { name, json, hex: bytes } of cases.valid) {
    const d = parseJson(json);
    assert.deepEqual(ROJSON.parse(hex(bytes)), d, name);
    for (const compress of [true, false]) {
      assert.deepEqual(ROJSON.parse(ROJSON.stringify(d, null, { compress })), d, name);
    }
  }
  for (const { name, hex: bytes } of cases.invalid) assert.throws(() => ROJSON.parse(hex(bytes)), ROJSONError, name);

  const large = Array.from({ length: 5000 }, (_, i) => ({ id: i, t: `text ${i % 9}`, v: i / 4 }));
  const b = ROJSON.stringify(large);
  assert.deepEqual(ROJSON.parse(b), large);
  assert.deepEqual(ROJSON.parse(await ROJSON.stringifyAsync(large)), large);
  assert.deepEqual(ROJSON.parse(b, null, { fields: ["v"] }), large.map(({ v }) => ({ v })));
  assert.throws(() => ROJSON.parse(b, null, { maxBytes: 100 }), ROJSONError);
  assert.throws(() => ROJSON.parse(b, null, { maxValues: 100 }), ROJSONError);
  const doubling = Array.from({ length: 30 }, (_, i) => ({ op: "copy", from: "", path: `/${i}` }));
  assert.throws(() => ROJSON.patch({}, doubling), RangeError);

  const dropKeyA = (k, v) => (k === "a" ? undefined : typeof v === "number" ? v + 1 : v);
  for (const x of [{ a: undefined, b: [undefined, 1], c: new Date(0), d: [, 2] }, new Number(3), [new String("x")],
    { a: 1, b: { a: 2, c: [3, { a: 4 }] } }, { toJSON: () => ({ a: 1 }) }]) {
    for (const replacer of [null, dropKeyA, ["b", "c"]]) {
      const expected = JSON.stringify(x, replacer);
      if (expected === undefined) continue;
      assert.deepEqual(ROJSON.parse(ROJSON.stringify(x, replacer)), JSON.parse(expected));
      assert.deepEqual(ROJSON.parse(ROJSON.stringify(x, replacer), dropKeyA), JSON.parse(expected, dropKeyA));
    }
  }
  const extras = { i: 2n ** 80n, b: Uint8Array.of(0, 255), n: NaN, f: -Infinity, z: -0, t: new Float32Array([1, 2.5]) };
  assert.deepEqual(ROJSON.parse(ROJSON.stringify(extras)), { ...extras, t: [1, 2.5] });
  const when = new Date("2026-12-30T11:59:00.123Z");
  assert.deepEqual(ROJSON.parse(ROJSON.stringify([when, when]), null, { typed: true }), [when, when]);

  for (const bad of ["\ud800", () => 1, Symbol("x"), { "\ud800": 1 }]) {
    assert.throws(() => ROJSON.stringify([{ a: bad }]), TypeError);
  }
  assert.throws(() => ROJSON.stringify(undefined), TypeError);
  const circular = {};
  circular.c = circular;
  assert.throws(() => ROJSON.stringify(circular), TypeError);
  const [p] = ROJSON.parse(ROJSON.stringify([JSON.parse('{"__proto__": {"admin": true}}')]));
  assert.equal(p.admin, undefined);
  assert.ok(Object.hasOwn(p, "__proto__"));

  testInflate();
  await testStreams();
  testDocumentTools();
  console.log(`OK: ${cases.valid.length} valid and ${cases.invalid.length} invalid cases`);
}

function testInflate() {
  let state = 7;
  const random = (n) => (state = (state * 48271) % 2147483647) % n;
  let accepted = 0, rejected = 0;
  for (let i = 0; i < 12000; i++) {
    const range = [2, 20, 256][i % 3], data = Uint8Array.from({ length: random(400) }, () => random(range));
    const z = new Uint8Array(deflateRawSync(data, { level: i % 10, strategy: i % 7 === 0 ? 4 : 0 }));
    if (i % 4) z[random(Math.min(z.length, 60))] ^= 1 << random(8);
    let reference = null;
    try {
      const { buffer, engine } = inflateRawSync(z, { info: true });
      if (engine.bytesWritten === z.length) reference = new Uint8Array(buffer);
    } catch {}
    const size = reference?.length ?? data.length;
    let actual = null;
    try {
      actual = inflate(z, size);
    } catch (e) {
      assert.ok(e instanceof ROJSONError, e);
    }
    assert.deepEqual(actual, reference, `inflate ${i}`);
    reference ? accepted++ : rejected++;
  }
  assert.ok(accepted > 3000 && rejected > 1000, `${accepted} ${rejected}`);
  const large = new TextEncoder().encode(Array.from({ length: 60000 }, () => random(1e6)).join(","));
  assert.ok(Buffer.from(large).equals(inflate(new Uint8Array(deflateRawSync(large)), large.length)));
}

async function testStreams() {
  const w = new ROJSON.StreamWriter(), records = Array.from({ length: 30 }, (_, i) => ({ i, t: `n${i}` }));
  const parts = [w.write(records.slice(0, 10)), w.write([]), w.write(records.slice(10, 20)),
    new ROJSON.StreamWriter({ append: true }).write(records.slice(20))];
  const whole = new Uint8Array(Buffer.concat(parts));
  const collect = async (source, options) => {
    const out = [];
    for await (const x of ROJSON.readStream(source, options)) out.push(x);
    return out;
  };
  assert.deepEqual(await collect(whole), records);
  assert.deepEqual(await collect(Array.from(whole, (x) => Uint8Array.of(x))), records);
  assert.deepEqual(await collect(new Blob([whole]).stream(), { fields: ["i"] }), records.map(({ i }) => ({ i })));
  await assert.rejects(collect(whole.subarray(0, -1)), ROJSONError);
  await assert.rejects(collect(whole, { maxBytes: 5 }), ROJSONError);
  assert.throws(() => ROJSON.parse(whole), /stream/);
}

function testDocumentTools() {
  const { pointer, patch, diff, mergePatch, mergeDiff, equals } = ROJSON;
  const d = { foo: ["bar", "baz"], "": 0, "a/b": 1, "c%d": 2, "m~n": 8 };
  for (const [k, v] of [["", d], ["/foo", d.foo], ["/foo/0", "bar"], ["/", 0], ["/a~1b", 1], ["/c%d", 2], ["/m~0n", 8]]) {
    assert.equal(pointer(d, k), v);
  }
  for (const bad of ["foo", "/foo/01", "/foo/-", "/foo/2", "/x", "/a~2", "/toString"]) assert.throws(() => pointer(d, bad));
  assert.equal(pointer(d, "/x/y", null), null);
  for (const [a, m, r] of [[{ a: "b" }, { a: "c" }, { a: "c" }], [{ a: "b" }, { a: null }, {}],
    [{ a: { b: "c" } }, { a: { b: "d", c: null } }, { a: { b: "d" } }], [{ a: "foo" }, null, null],
    [["a", "b"], ["c", "d"], ["c", "d"]], [{ e: null }, { a: 1 }, { e: null, a: 1 }], [[1, 2], { a: "b", c: null }, { a: "b" }],
    [{}, { a: { bb: { ccc: null } } }, { a: { bb: {} } }]]) {
    assert.deepEqual(mergePatch(a, m), r);
  }
  let state = 11;
  const random = (n) => (state = (state * 48271) % 2147483647) % n;
  const build = (p) => {
    const t = random(p > 3 ? 4 : 7);
    if (t < 4) return [random(5), `t${random(4)}`, random(2) === 1, random(9) / 4][t];
    if (t === 4) return Array.from({ length: random(5) }, () => build(p + 1));
    return Object.fromEntries(Array.from({ length: random(5) }, () => [["a", "b/c", "d~e", "", "0", "__proto__"][random(6)], build(p + 1)]));
  };
  for (let i = 0; i < 5000; i++) {
    const a = build(0), b = build(0), before = structuredClone(a);
    assert.ok(equals(patch(a, diff(a, b)), b), JSON.stringify([a, b]));
    assert.ok(equals(mergePatch(a, mergeDiff(a, b)), b), JSON.stringify([a, b]));
    assert.deepEqual(a, before);
  }
  const folder = process.env.JSON_PATCH_TESTS;
  if (folder) {
    let n = 0;
    for (const file of ["tests.json", "spec_tests.json"]) {
      for (const c of JSON.parse(readFileSync(`${folder}/${file}`, "utf8"))) {
        if (c.disabled || !c.patch) continue;
        n++;
        if (c.error) assert.throws(() => patch(c.doc, c.patch), undefined, c.error);
        else assert.ok(equals(patch(c.doc, c.patch), c.expected ?? c.doc), c.comment);
      }
    }
    console.log(`json-patch-tests: ${n} cases`);
  }
}

const mode = process.argv[2];
if (!mode) {
  await testAll();
} else {
  const out = [];
  for (const line of readFileSync(0, "utf8").split("\n")) {
    if (mode === "write") {
      out.push(Buffer.from(ROJSON.stringify(parseJson(line))).toString("hex"));
    } else {
      try {
        out.push(formatJson(ROJSON.parse(hex(line))));
      } catch (e) {
        if (!(e instanceof ROJSONError)) throw e;
        out.push("ERROR");
      }
    }
  }
  process.stdout.write(out.join("\n") + "\n");
}
