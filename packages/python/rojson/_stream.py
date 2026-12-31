from ._native import ROJSONDecodeError, dumps, loads

MAGIC = b"ROJS"


def _varint(n):
    out = bytearray()
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)
    return bytes(out)


class StreamWriter:
    """Writes records to a stream, in blocks. A with statement calls close() for you.

    fp: file opened in "wb" mode. Use "ab" to continue an existing stream.
    batch: records per block. Larger blocks compress better. Smaller blocks reach the reader sooner.
    The other options are the same as in dumps.
    """

    def __init__(self, fp, batch=1000, **kwargs):
        if batch < 1:
            raise ValueError("batch must be 1 or more")
        self._fp, self._batch, self._kwargs, self._pending = fp, batch, kwargs, []
        try:
            is_new = fp.tell() == 0
        except (AttributeError, OSError):
            is_new = True
        if is_new:
            fp.write(MAGIC)

    def write(self, record):
        self._pending.append(record)
        if len(self._pending) >= self._batch:
            self.flush()

    def writelines(self, records):
        for x in records:
            self.write(x)

    def flush(self):
        """Writes the pending records now, even if the block is not full."""
        if self._pending:
            b = dumps(self._pending, **self._kwargs)
            self._fp.write(_varint(len(b)) + b)
            self._pending = []

    def close(self):
        """Writes the pending records. Does not close fp."""
        self.flush()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


class StreamReader:
    """Reads the records of a stream. Only one block is in memory at a time.

    The options are the same as in loads. max_bytes applies to each block, before and after it is opened.
    """

    def __init__(self, fp, **kwargs):
        self._fp, self._kwargs = fp, kwargs
        limit = kwargs.get("max_bytes")
        self._max_bytes = 1 << 30 if limit is None else limit
        if self._read(4) != MAGIC:
            raise ROJSONDecodeError("not a ROJSON stream")

    def _read(self, n):
        parts = []
        while n:
            b = self._fp.read(n)
            if not b:
                break
            parts.append(b)
            n -= len(b)
        return b"".join(parts)

    def blocks(self):
        """Yields each block as a list of records."""
        while b := self._read(1):
            size = shift = 0
            while True:
                if not b or shift > 63:
                    raise ROJSONDecodeError("truncated or corrupted stream")
                size |= (b[0] & 127) << shift
                if b[0] < 128:
                    break
                shift += 7
                b = self._read(1)
            if size > self._max_bytes:
                raise ROJSONDecodeError("stream block above the byte limit")
            b = self._read(size)
            if len(b) != size:
                raise ROJSONDecodeError("truncated stream")
            records = loads(b, **self._kwargs)
            if not isinstance(records, list):
                raise ROJSONDecodeError("a stream block must be a list")
            yield records

    def __iter__(self):
        for records in self.blocks():
            yield from records
