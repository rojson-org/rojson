import argparse
import json
import re
import sys

from . import StreamReader, StreamWriter, __version__, diff, dumps, loads, pointer, schema
from ._native import _describe
from ._stream import MAGIC


def _unique_keys(pairs):
    d = dict(pairs)
    if len(d) != len(pairs):
        raise ValueError("the JSON has a repeated key in one object: data would be lost")
    return d


def _json(x, **kwargs):
    return json.dumps(x, ensure_ascii=False, allow_nan=False, **kwargs)


def _printable(s):
    return re.sub(r"[\x00-\x1f\x7f-\x9f]", lambda m: f"\\u{ord(m[0]):04x}", s)


def _is_stream(source):
    with open(source, "rb") as f:
        return f.read(4) == MAGIC


def _read(source):
    with open(source, "rb") as f:
        if not source.endswith(".rojson"):
            return json.loads(f.read(), object_pairs_hook=_unique_keys)
        return list(StreamReader(f)) if _is_stream(source) else loads(f.read())


def _convert(source, target):
    if source.endswith(".jsonl"):
        with open(source, "rb") as f, open(target, "xb") as g, StreamWriter(g) as w:
            w.writelines(json.loads(x, object_pairs_hook=_unique_keys) for x in f if x.strip())
    elif target.endswith(".jsonl"):
        data = _read(source)
        if not isinstance(data, list):
            raise ValueError("only a list can become JSON Lines")
        output = "".join(_json(x) + "\n" for x in data).encode()
        with open(target, "xb") as g:
            g.write(output)
    else:
        data = _read(source)
        output = _json(data, indent=2).encode() + b"\n" if source.endswith(".rojson") else dumps(data)
        with open(target, "xb") as g:
            g.write(output)
    with open(source, "rb") as f, open(target, "rb") as g:
        print(f"{source}: {f.seek(0, 2)} bytes; {target}: {g.seek(0, 2)} bytes")


def _print_json(x):
    print("\n".join(map(_printable, _json(x, indent=2).split("\n"))))


def _inspect(source):
    with open(source, "rb") as f:
        b = f.read()
    print(f"{source}: {len(b)} bytes\n")
    data = _read(source)
    if _is_stream(source):
        print(f"stream of {len(data)} records\n")
    else:
        print("\n".join(map(_printable, _describe(b))) + "\n")
    rows = data if type(data) is list else [data]
    for x in rows[:10]:
        print(_printable(json.dumps(x, ensure_ascii=False, default=lambda b: f"<{len(b)} bytes>")))
    if len(rows) > 10:
        print(f"... {len(rows) - 10} more")


def main(args=None):
    p = argparse.ArgumentParser(prog="rojson", description="Converts and inspects ROJSON files.")
    p.add_argument("--version", action="version", version=__version__)
    sub = p.add_subparsers(dest="command", required=True)
    c = sub.add_parser("convert", help="convert between .json, .jsonl and .rojson; a .jsonl file becomes a stream")
    c.add_argument("source")
    c.add_argument("target")
    sub.add_parser("inspect", help="show the structure and the first records").add_argument("source")
    c = sub.add_parser("get", help='show one value: rojson get data.rojson "/0/name"')
    c.add_argument("source")
    c.add_argument("pointer")
    sub.add_parser("schema", help="show the JSON Schema of the data").add_argument("source")
    c = sub.add_parser("diff", help="show the JSON Patch that turns the first file into the second")
    c.add_argument("before")
    c.add_argument("after")
    a = p.parse_args(args)
    try:
        if a.command == "convert":
            _convert(a.source, a.target)
        elif a.command == "inspect":
            _inspect(a.source)
        elif a.command == "get":
            _print_json(pointer(_read(a.source), a.pointer))
        elif a.command == "schema":
            _print_json(schema(dumps(_read(a.source))))
        else:
            _print_json(diff(_read(a.before), _read(a.after)))
    except (OSError, ValueError, TypeError, LookupError, RecursionError) as e:
        sys.exit(f"error: {_printable(str(e))}")


if __name__ == "__main__":
    main()
