import copy
import re

_MISSING = object()
_MAX_COPIED = 1_000_000
_INDEX_RE = re.compile(r"0|[1-9][0-9]*")


def _parse(path):
    if path == "":
        return []
    if not isinstance(path, str) or path[0] != "/" or re.search("~(?![01])", path):
        raise ValueError(f"invalid pointer: {path!r}")
    return [p.replace("~1", "/").replace("~0", "~") for p in path[1:].split("/")]


def _escape(k):
    return k.replace("~", "~0").replace("/", "~1")


def _index(k, length):
    if not _INDEX_RE.fullmatch(k) or int(k) >= length:
        raise LookupError(f"index not found: {k!r}")
    return int(k)


def _child(x, k):
    if isinstance(x, list):
        return x[_index(k, len(x))]
    if not isinstance(x, dict) or k not in x:
        raise LookupError(f"field not found: {k!r}")
    return x[k]


def _walk(x, parts):
    for k in parts:
        x = _child(x, k)
    return x


def pointer(doc, path, default=_MISSING):
    """Returns the value at a JSON Pointer (RFC 6901): pointer(doc, "/items/0/sku").

    If the path does not exist, returns default. Without default, raises LookupError.
    """
    parts = _parse(path)
    try:
        return _walk(doc, parts)
    except LookupError:
        if default is _MISSING:
            raise
        return default


def _equal(a, b):
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(_equal(a[k], b[k]) for k in a)
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(map(_equal, a, b))
    return isinstance(a, bool) == isinstance(b, bool) and (a == b or (a != a and b != b))


def diff(a, b):
    """Returns the JSON Patch (RFC 6902) that turns a into b: patch(a, diff(a, b)) == b."""
    out = []
    _diff(a, b, "", out)
    return out


def _diff(a, b, base, out):
    if _equal(a, b):
        return
    if isinstance(a, dict) and isinstance(b, dict):
        out += [{"op": "remove", "path": f"{base}/{_escape(k)}"} for k in a if k not in b]
        for k, x in b.items():
            if k in a:
                _diff(a[k], x, f"{base}/{_escape(k)}", out)
            else:
                out.append({"op": "add", "path": f"{base}/{_escape(k)}", "value": x})
        return
    if not (isinstance(a, list) and isinstance(b, list)):
        out.append({"op": "replace", "path": base, "value": b})
        return
    start, end_a, end_b = 0, len(a), len(b)
    while start < end_a and start < end_b and _equal(a[start], b[start]):
        start += 1
    while end_a > start and end_b > start and _equal(a[end_a - 1], b[end_b - 1]):
        end_a, end_b = end_a - 1, end_b - 1
    common = min(end_a, end_b)
    for i in range(start, common):
        _diff(a[i], b[i], f"{base}/{i}", out)
    out += [{"op": "remove", "path": f"{base}/{i}"} for i in range(end_a - 1, common - 1, -1)]
    out += [{"op": "add", "path": f"{base}/{i}", "value": b[i]} for i in range(common, end_b)]


def _count(x, limit):
    n, stack = 0, [x]
    while stack:
        y = stack.pop()
        n += 1
        if n > limit:
            raise ValueError(f"the operations copy more than {_MAX_COPIED} values")
        if isinstance(y, dict):
            stack.extend(y.values())
        elif isinstance(y, (list, tuple)):
            stack.extend(y)
    return n


def patch(doc, operations):
    """Applies a JSON Patch (RFC 6902) and returns a new document. Does not change doc.

    Raises ValueError for an invalid operation. Raises LookupError if a path does not exist or a test
    fails. All copy operations together can copy up to one million values.
    """
    root = {"": copy.deepcopy(doc)}

    def parent(path):
        parts = ["", *_parse(path)]
        return _walk(root, parts[:-1]), parts[-1]

    def add(path, x):
        d, k = parent(path)
        if isinstance(d, list):
            d.insert(len(d) if k == "-" else _index(k, len(d) + 1), x)
        elif isinstance(d, dict):
            d[k] = x
        else:
            raise LookupError(f"not an object or a list: {path!r}")

    def remove(path):
        if path == "":
            raise ValueError("the root cannot be removed")
        d, k = parent(path)
        x = _child(d, k)
        del d[int(k) if isinstance(d, list) else k]
        return x

    def get(path):
        return _walk(root[""], _parse(path))

    copied = 0
    for o in operations:
        if not isinstance(o, dict) or not all(isinstance(o.get(k, ""), str) for k in ("op", "path", "from")):
            raise ValueError(f"invalid operation: {o!r:.200}")
        try:
            op, path = o["op"], o["path"]
            if op in ("add", "replace", "test"):
                x = copy.deepcopy(o["value"])
            elif op in ("move", "copy"):
                source = o["from"]
        except KeyError as e:
            raise ValueError(f"operation without {e}: {o!r}") from None
        if op == "add":
            add(path, x)
        elif op == "remove":
            remove(path)
        elif op == "replace":
            get(path)
            d, k = parent(path)
            d[int(k) if isinstance(d, list) else k] = x
        elif op == "move":
            if path.startswith(source + "/"):
                raise ValueError("a value cannot be moved into itself")
            get(source)
            if path != source:
                add(path, remove(source))
        elif op == "copy":
            x = get(source)
            copied += _count(x, _MAX_COPIED - copied)
            add(path, copy.deepcopy(x))
        elif op == "test":
            if not _equal(get(path), x):
                raise LookupError(f"test failed at {path!r}")
        else:
            raise ValueError(f"unknown operation: {op!r}")
    return root[""]


def merge_patch(doc, changes):
    """Applies a JSON Merge Patch (RFC 7396). None deletes a field. Does not change doc."""
    if not isinstance(changes, dict):
        return copy.deepcopy(changes)
    out = dict(doc) if isinstance(doc, dict) else {}
    for k, x in changes.items():
        if x is None:
            out.pop(k, None)
        else:
            out[k] = merge_patch(out.get(k), x)
    return out


def merge_diff(a, b):
    """Returns the JSON Merge Patch that turns a into b.

    A merge patch cannot set a field to None. If b needs that, raises ValueError.
    """
    if not isinstance(b, dict):
        return b
    a = a if isinstance(a, dict) else {}
    out = {k: None for k in a if k not in b}
    for k, x in b.items():
        if x is None:
            if k in a and a[k] is None:
                continue
            raise ValueError(f"a merge patch cannot set {k!r} to None: use diff")
        if k not in a or not _equal(a[k], x):
            out[k] = merge_diff(a.get(k), x)
    return out
