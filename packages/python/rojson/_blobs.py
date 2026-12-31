import hashlib
import os
import re
import tempfile
from collections.abc import MutableMapping

from ._native import ROJSONDecodeError, dumps, loads

MARKER, VERSION = "rojson-blobs", 1
INLINE, HASHED = b"\0", b"\1"
HASH_RE = re.compile("[0-9a-f]{64}")


class MissingBlobs(LookupError):
    """Some blobs are needed to build the document. Ask the sender for the ones in hashes."""

    def __init__(self, hashes):
        super().__init__(f"{len(hashes)} blobs are missing")
        self.hashes = hashes


def _replace_bytes(x, f):
    if type(x) is bytes:
        return f(x)
    if type(x) is dict:
        for k, y in x.items():
            if type(y) in (bytes, dict, list):
                x[k] = _replace_bytes(y, f)
    elif type(x) is list:
        for i, y in enumerate(x):
            if type(y) in (bytes, dict, list):
                x[i] = _replace_bytes(y, f)
    return x


def _message(**parts):
    return dumps({MARKER: VERSION, **parts})


def _open(data, **kwargs):
    message = loads(data, **kwargs)
    if type(message) is not dict or message.get(MARKER) != VERSION:
        raise ROJSONDecodeError("not a packed message")
    return message


def _blobs(message):
    blobs = message.get("blobs", [])
    if type(blobs) is not list or not all(type(b) is bytes for b in blobs):
        raise ROJSONDecodeError("invalid blobs in the message")
    return blobs


def pack(obj, store, *, known=None, min_size=1024, **kwargs):
    """Like dumps, but sends a 32-byte hash in place of each bytes value of min_size bytes or more.

    store: a dict or BlobDir that keeps the blobs by hash, so that the receiver can ask for them.
    known: hashes that the receiver already has. The other blobs go in the message. With known=(),
    all of them do. Without known, only the hashes are sent.
    The other options are the same as in dumps.
    """
    if known is not None:
        known = frozenset(known)
    included = {}

    def encode(b):
        if len(b) < min_size:
            return INLINE + b
        h = hashlib.sha256(b)
        name = h.hexdigest()
        if name not in store:
            store[name] = b
        if known is not None and name not in known:
            included[name] = b
        return HASHED + h.digest()

    kwargs.pop("compress", None)
    doc = _replace_bytes(loads(dumps(obj, compress=False, **kwargs)), encode)
    return _message(doc=doc, **({"blobs": list(included.values())} if included else {}))


def unpack(data, store, *, typed=False, max_values=None, max_bytes=None):
    """Opens a message made by pack. Blobs in the message are added to store.

    Raises MissingBlobs if any blob is missing. Then ask the sender for the hashes in e.hashes, pass
    the reply to add_blobs, and call unpack again.
    """
    limits = {k: v for k, v in (("max_values", max_values), ("max_bytes", max_bytes)) if v is not None}
    message = _open(data, typed=typed, **limits)
    if "doc" not in message:
        raise ROJSONDecodeError("message without a document")
    included = {hashlib.sha256(b).hexdigest(): b for b in _blobs(message)}
    seen, missing, opened = {}, {}, {}

    def find(name):
        if name in included:
            store[name] = included[name]
            return included[name]
        return store.get(name)

    def decode(b):
        kind = b[:1]
        if kind == INLINE:
            if id(b) not in opened:
                opened[id(b)] = b, b[1:]
            return opened[id(b)][1]
        if kind != HASHED or len(b) != 33:
            raise ROJSONDecodeError("invalid blob hash")
        name = b[1:].hex()
        if name not in seen:
            seen[name] = find(name)
            if seen[name] is None:
                missing[name] = None
        return seen[name]

    doc = _replace_bytes(message["doc"], decode)
    if missing:
        raise MissingBlobs(list(missing))
    return doc


def pack_blobs(hashes, store):
    """Makes the reply to a request for blobs. Skips hashes that are not in store."""
    found = (store.get(h) for h in dict.fromkeys(hashes) if type(h) is str)
    return _message(blobs=[b for b in found if b is not None])


def add_blobs(data, store, *, max_values=None, max_bytes=None):
    """Adds to store the blobs from a message made by pack_blobs."""
    for b in _blobs(_open(data, max_values=max_values, max_bytes=max_bytes)):
        store[hashlib.sha256(b).hexdigest()] = b


class BlobDir(MutableMapping):
    """Keeps blobs in a folder, with one file per hash.

    max_bytes: maximum size of the folder. Above it, the blobs that were not used for the longest time
    are deleted. It must be large enough for your largest document.
    """

    def __init__(self, path, max_bytes=None):
        self._path, self._max_bytes = os.fspath(path), max_bytes
        os.makedirs(self._path, exist_ok=True)
        self._total = sum(size for _, size, _ in self._entries()) if max_bytes is not None else 0

    def _file(self, key):
        if type(key) is not str or not HASH_RE.fullmatch(key):
            raise KeyError(key)
        return os.path.join(self._path, key)

    def _entries(self):
        with os.scandir(self._path) as entries:
            for e in entries:
                if HASH_RE.fullmatch(e.name):
                    s = e.stat()
                    yield s.st_mtime_ns, s.st_size, e.name

    def __getitem__(self, key):
        file = self._file(key)
        try:
            with open(file, "rb") as f:
                value = f.read()
            if hashlib.sha256(value).hexdigest() != key:
                raise KeyError(key)
            if self._max_bytes is not None:
                os.utime(file)
        except OSError:
            raise KeyError(key) from None
        return value

    def __contains__(self, key):
        try:
            self[key]
        except KeyError:
            return False
        return True

    def __setitem__(self, key, value):
        file = self._file(key)
        old_size = os.path.getsize(file) if os.path.exists(file) else 0
        fd, temporary = tempfile.mkstemp(dir=self._path)
        try:
            with open(fd, "wb") as f:
                f.write(value)
            os.replace(temporary, file)
        except BaseException:
            os.unlink(temporary)
            raise
        self._total += len(value) - old_size
        if self._max_bytes is not None and self._total > self._max_bytes:
            self._evict(key)

    def _evict(self, keep):
        entries = sorted(self._entries())
        self._total = sum(size for _, size, _ in entries)
        for _, _, key in entries:
            if self._total <= self._max_bytes:
                break
            if key != keep:
                del self[key]

    def __delitem__(self, key):
        file = self._file(key)
        try:
            size = os.path.getsize(file)
            os.unlink(file)
        except OSError:
            raise KeyError(key) from None
        self._total -= size

    def __iter__(self):
        return (key for _, _, key in list(self._entries()))

    def __len__(self):
        return sum(1 for _ in self._entries())
