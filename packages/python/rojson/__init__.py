"""Stores and transports data in .rojson files. Each field name is written once.

    import rojson
    data = rojson.dumps(obj)
    obj = rojson.loads(data)
    ids = rojson.loads(data, fields=["id"])   # opens only this field
    table = rojson.loads_columns(data)        # {field: [values]}
"""
from ._blobs import BlobDir, MissingBlobs, add_blobs, pack, pack_blobs, unpack
from ._image import image
from ._native import ROJSONDecodeError, __version__, _schema, dumps, loads, loads_columns
from ._patch import diff, merge_diff, merge_patch, patch, pointer
from ._stream import StreamReader, StreamWriter

__all__ = [
    "BlobDir", "MissingBlobs", "ROJSONDecodeError", "ROJSONDecoder", "ROJSONEncoder", "StreamReader", "StreamWriter", "__version__",
    "add_blobs", "diff", "dump", "dumps", "image", "load", "loads", "loads_columns", "merge_diff", "merge_patch", "pack",
    "pack_blobs", "patch", "pointer", "schema", "unpack",
]


def dump(obj, fp, **kwargs):
    """Writes obj to a file opened in binary mode. Takes the same options as dumps."""
    fp.write(dumps(obj, **kwargs))


def load(fp, **kwargs):
    """Reads from a file opened in binary mode. Takes the same options as loads."""
    return loads(fp.read(), **kwargs)


def schema(data):
    """Returns the JSON Schema (draft 2020-12) of the data in ROJSON bytes."""
    return {"$schema": "https://json-schema.org/draft/2020-12/schema", **_schema(data)}


class ROJSONEncoder:
    """Like json.JSONEncoder. Subclass it, override default, and call dumps(obj, cls=...)."""

    def __init__(self, *, default=None, **kwargs):
        if default is not None:
            self.default = default
        self._kwargs = kwargs

    def default(self, o):
        raise TypeError(f"unsupported type: {type(o).__name__}")

    def encode(self, o):
        return dumps(o, default=self.default, **self._kwargs)


class ROJSONDecoder:
    """Like json.JSONDecoder. It keeps options for loads. You can also subclass it and call loads(data, cls=...)."""

    def __init__(self, **kwargs):
        self._kwargs = kwargs

    def decode(self, data):
        return loads(data, **self._kwargs)
