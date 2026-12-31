using System.Buffers.Binary;
using System.Globalization;
using System.Numerics;
using System.Text;
using static Rojson.WireFormat;

namespace Rojson;

internal sealed class Decoder
{
    private const int TextTypes = 1 << ColumnType.Text | 1 << ColumnType.Dictionary | 1 << ColumnType.Date | 1 << ColumnType.Uuid;
    private const int ScalarTypes = 1 << ColumnType.Int | 1 << ColumnType.Float | 1 << ColumnType.Decimal | 1 << ColumnType.Text | 1 << ColumnType.BigInt | 1 << ColumnType.Date | 1 << ColumnType.Uuid | 1 << ColumnType.Bytes;
    private const int DateLayouts = 0b1100_1100_1110_1111;
    private const int LongName = 64;
    private static readonly object Absent = new();

    private sealed class Budget
    {
        public long Values, Bytes;
    }

    private byte[] _data;
    private int _position, _end;
    private readonly Budget _budget;
    private bool _compressed;

    private Decoder(byte[] data, int position, int end, Budget budget, bool compressed) => (_data, _position, _end, _budget, _compressed) = (data, position, end, budget, compressed);

    public static object? Decode(byte[] data, HashSet<string>? fields, long? maxValues, long? maxBytes)
    {
        if (!data.AsSpan().StartsWith("ROJ"u8)) throw new RojsonException("not a ROJSON document");
        if (data.Length > 3 && data[3] == 'S') throw new RojsonException("this is a stream: use RojsonSerializer.ReadStream");
        if (data.Length < 4 || (data[3] & ~Compressed) != FormatVersion) throw new RojsonException("unsupported format version");
        if (data.Length < 9 || Crc32(data.AsSpan(0, data.Length - 4)) != BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(data.Length - 4)))
        {
            throw new RojsonException("checksum mismatch: truncated or corrupted data");
        }
        long values = maxValues ?? Math.Min(50_000_000, 262_144 + 8L * data.Length), bytes = maxBytes ?? Math.Min(1L << 30, (16L << 20) + 64L * data.Length);
        var budget = new Budget { Values = Math.Min(values, Array.MaxLength), Bytes = Math.Min(bytes, Array.MaxLength) };
        var decoder = new Decoder(data, 4, data.Length - 4, budget, false);
        if ((data[3] & Compressed) != 0) decoder.Decompress();
        object? root = decoder.ReadColumn(1, 0, fields)[0];
        decoder.ExpectEnd();
        return root;
    }

    private static RojsonException Truncated() => new("truncated data");

    private void SpendValues(long n)
    {
        if (n > _budget.Values) throw new RojsonException("too many values: above the limit");
        _budget.Values -= n;
    }

    private void SpendName(string name, long uses)
    {
        if (name.Length * 3L <= LongName) return;
        long length = Encoding.UTF8.GetByteCount(name);
        if (length <= LongName) return;
        if (length * uses > _budget.Bytes) throw new RojsonException("field names above the byte limit");
        _budget.Bytes -= length * uses;
    }

    private ReadOnlySpan<byte> Take(long n)
    {
        if (n < 0 || n > _end - _position) throw Truncated();
        _position += (int)n;
        return _data.AsSpan(_position - (int)n, (int)n);
    }

    private int NextByte() => _position < _end ? _data[_position++] : throw Truncated();

    private ulong ReadVarint()
    {
        ulong n = 0;
        for (int d = 0; d < 70; d += 7)
        {
            int x = NextByte();
            if (d == 63 && x > 1) break;
            n |= (ulong)(x & 127) << d;
            if (x < 128) return n;
        }
        throw new RojsonException("varint above 64 bits");
    }

    private long ReadLength() => ReadVarint() is var n && n <= long.MaxValue ? (long)n : throw new RojsonException("length above the limit");

    private long ReadZigzag()
    {
        ulong n = ReadVarint();
        return (long)(n >> 1) ^ -(long)(n & 1);
    }

    private static string DecodeUtf8(ReadOnlySpan<byte> bytes)
    {
        try
        {
            return Utf8.GetString(bytes);
        }
        catch (DecoderFallbackException e)
        {
            throw new RojsonException("invalid UTF-8", e);
        }
    }

    private ulong[] ReadUints(int n)
    {
        if (n < 2) return n == 0 ? [] : [ReadVarint()];
        int width = NextByte();
        if (width > 64 || (width & width - 1) != 0) throw new RojsonException($"invalid width: {width}");
        if (width == 0) return new ulong[n];
        var bytes = Take(((long)n * width + 7) / 8);
        var v = new ulong[n];
        if (width < 8)
        {
            int perByte = 8 / width, mask = (1 << width) - 1;
            for (int i = 0; i < n; i++) v[i] = (ulong)(bytes[i / perByte] >> i % perByte * width & mask);
            return v;
        }
        for (int j = 0; j < width; j += 8)
        {
            var plane = bytes.Slice(j / 8 * n, n);
            for (int i = 0; i < n; i++) v[i] |= (ulong)plane[i] << j;
        }
        return v;
    }

    private bool[] ReadBitmap(int n, out int setCount)
    {
        var bytes = Take((n + 7L) / 8);
        var v = new bool[n];
        setCount = 0;
        for (int i = 0; i < n; i++)
        {
            if (v[i] = (bytes[i / 8] >> i % 8 & 1) != 0) setCount++;
        }
        return v;
    }

    private long[] ReadInts(int n)
    {
        if (n < 2) return n == 0 ? [] : [ReadZigzag()];
        int mode = NextByte();
        if (mode > 1) throw new RojsonException($"invalid integer mode: {mode}");
        long v = mode == 1 ? ReadZigzag() : 0, min = ReadZigzag();
        ulong[] u = ReadUints(n - mode);
        var output = new long[n];
        if (mode == 1) output[0] = v;
        for (int i = 0; i < u.Length; i++)
        {
            long result = unchecked(v + min + (long)u[i]);
            double approximate = (double)v + min + u[i];
            if (Math.Abs(approximate - result) > 1L << 62) throw new RojsonException("integer out of range");
            output[i + mode] = result;
            if (mode == 1) v = result;
        }
        return output;
    }

    private string[] ReadTexts(int n)
    {
        var output = new string[n];
        if (n > 1 && _position < _end && _data[_position] == ZeroTerminated)
        {
            _position++;
            for (int i = 0; i < n; i++) output[i] = ReadZeroTerminated();
            return output;
        }
        int[] lengths = ReadLengths(n);
        for (int i = 0; i < n; i++) output[i] = DecodeUtf8(Take(lengths[i]));
        return output;
    }

    private string ReadZeroTerminated()
    {
        int n = _data.AsSpan(_position, _end - _position).IndexOf((byte)0);
        if (n < 0) throw Truncated();
        string s = DecodeUtf8(_data.AsSpan(_position, n));
        _position += n + 1;
        return s;
    }

    private int[] ReadLengths(int n) => ReadLimited(n, () => _end - _position, Truncated);

    private int[] ReadCounts(int n, out int total)
    {
        int[] lengths = ReadLimited(n, () => _budget.Values, () => new RojsonException("too many values: above the limit"));
        total = lengths.Sum();
        return lengths;
    }

    private int[] ReadLimited(int n, Func<long> limit, Func<RojsonException> error)
    {
        ulong[] u = ReadUints(n);
        ulong max = (ulong)limit(), total = 0;
        var lengths = new int[n];
        for (int i = 0; i < n; i++)
        {
            if (u[i] > max || (total += u[i]) > max) throw error();
            lengths[i] = (int)u[i];
        }
        return lengths;
    }

    private string[] ReadDates(int n)
    {
        int layout = NextByte();
        string offset = DecodeUtf8(Take(ReadLength()));
        if (layout > 15 || (DateLayouts >> layout & 1) == 0 || !OffsetPattern().IsMatch(offset)) throw new RojsonException("invalid date layout");
        if (layout == 0 && offset != "") throw new RojsonException("date without time cannot have an offset");
        int type = layout & 3, fractionDigits = Math.Max(0, 3 * (type - 1));
        long perDay = UnitsPerDay[type], perSecond = perDay / 86400, currentDay = long.MinValue;
        string date = "";
        long[] v = ReadInts(n);
        var output = new string[n];
        for (int i = 0; i < n; i++)
        {
            long rest = v[i] % perDay;
            if (rest < 0) rest += perDay;
            if (v[i] < -719162 * perDay || v[i] >= 2932897 * perDay) throw new RojsonException("date out of range");
            long day = (v[i] - rest) / perDay;
            if (day != currentDay)
            {
                currentDay = day;
                date = DateOnly.FromDayNumber((int)(day + 719162)).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            }
            if (type == 0)
            {
                output[i] = date;
                continue;
            }
            int second = (int)(rest / perSecond), fraction = (int)(rest % perSecond);
            bool hasFraction = type > 1 && (fraction != 0 || (layout & 8) == 0);
            output[i] = string.Create(19 + (hasFraction ? fractionDigits + 1 : 0) + offset.Length, (date, second, fraction, hasFraction ? fractionDigits : 0, layout, offset), static (text, state) =>
            {
                state.date.CopyTo(text);
                text[10] = (state.layout & 4) != 0 ? ' ' : 'T';
                text[13] = text[16] = ':';
                WriteNumber(text.Slice(11, 2), state.second / 3600);
                WriteNumber(text.Slice(14, 2), state.second / 60 % 60);
                WriteNumber(text.Slice(17, 2), state.second % 60);
                if (state.Item4 > 0)
                {
                    text[19] = '.';
                    WriteNumber(text.Slice(20, state.Item4), state.fraction);
                }
                state.offset.CopyTo(text[^state.offset.Length..]);
            });
        }
        return output;
    }

    private static void WriteNumber(Span<char> t, int x)
    {
        for (int i = t.Length - 1; i >= 0; i--, x /= 10) t[i] = (char)('0' + x % 10);
    }

    private void Decompress()
    {
        long length = ReadLength();
        if (length > _budget.Bytes) throw new RojsonException("opened data above the byte limit");
        _budget.Bytes -= length;
        _data = Inflater.Inflate(_data.AsSpan(_position, _end - _position), (int)length);
        _position = 0;
        _end = (int)length;
        _compressed = true;
    }

    private void ExpectEnd()
    {
        if (_position != _end) throw new RojsonException("trailing bytes");
    }

    private static object?[] Expand(bool[] marks, object?[] v, object? filler)
    {
        var output = new object?[marks.Length];
        for (int i = 0, k = 0; i < output.Length; i++) output[i] = marks[i] ? filler : v[k++];
        return output;
    }

    private object?[] ReadColumn(int n, int depth, HashSet<string>? fields = null, int? knownType = null)
    {
        if (depth > MaxDepth) throw new RojsonException($"more than {MaxDepth} levels");
        SpendValues(n);
        int type = knownType ?? NextByte();
        if ((type & HasNulls) == 0) return ReadValues(type, n, depth, fields);
        bool[] nulls = ReadBitmap(n, out int count);
        return Expand(nulls, ReadValues(type & ~HasNulls, n - count, depth, fields), null);
    }

    private object?[] ReadValues(int type, int n, int depth, HashSet<string>? fields)
    {
        switch (type)
        {
            case ColumnType.Null:
                return new object?[n];
            case ColumnType.Int:
                return Array.ConvertAll<long, object?>(ReadInts(n), x => x);
            case ColumnType.Float:
            {
                var bytes = Take(8L * n);
                var output = new object?[n];
                for (int i = 0; i < n; i++)
                {
                    long x = 0;
                    for (int j = 7; j >= 0; j--) x = x << 8 | bytes[j * n + i];
                    output[i] = BitConverter.Int64BitsToDouble(x);
                }
                return output;
            }
            case ColumnType.Decimal:
            {
                int scale = NextByte();
                if (scale > MaxScale) throw new RojsonException($"invalid scale: {scale}");
                double power = PowersOfTen[scale];
                return Array.ConvertAll<long, object?>(ReadInts(n), x => x is <= MaxSafeInteger and >= -MaxSafeInteger ? x / power : throw new RojsonException("integer out of range"));
            }
            case ColumnType.Text:
                return ReadTexts(n);
            case ColumnType.Dictionary:
            {
                long count = ReadLength();
                if (count > n) throw new RojsonException("dictionary larger than its column");
                SpendValues(count);
                int t = NextByte();
                if (t > 15 || (ScalarTypes >> t & 1) == 0) throw new RojsonException("dictionary of non-scalar values");
                object?[] distinct = ReadValues(t, (int)count, depth, null);
                return Array.ConvertAll(ReadUints(n), i => i < (ulong)count ? distinct[i] : throw new RojsonException("index outside the dictionary"));
            }
            case ColumnType.Bool:
                return Array.ConvertAll<bool, object?>(ReadBitmap(n, out _), x => x);
            case ColumnType.List:
            {
                int[] lengths = ReadCounts(n, out int total);
                object?[] v = ReadColumn(total, depth + 1, fields);
                var output = new object?[n];
                for (int i = 0, k = 0; i < n; k += lengths[i++]) output[i] = new List<object?>(new ArraySegment<object?>(v, k, lengths[i]));
                return output;
            }
            case ColumnType.Object:
                return ReadObjects(n, depth, fields);
            case ColumnType.Mixed:
                return ReadMixed(n, depth, fields);
            case ColumnType.BigInt:
                return Array.ConvertAll<string, object?>(ReadTexts(n), s =>
                {
                    if (s.Length > MaxDigits || !BigIntPattern().IsMatch(s)) throw new RojsonException("invalid big integer");
                    return TypeMapper.Simplify(BigInteger.Parse(s, CultureInfo.InvariantCulture), false);
                });
            case ColumnType.Date:
                return ReadDates(n);
            case ColumnType.Uuid:
            {
                var bytes = Take(16L * n);
                var output = new object?[n];
                for (int i = 0; i < n; i++) output[i] = new Guid(bytes.Slice(16 * i, 16), true).ToString("D");
                return output;
            }
            case ColumnType.Map:
                return ReadMaps(n, depth, fields);
            case ColumnType.Bytes:
                return Array.ConvertAll<int, object?>(ReadLengths(n), t => Take(t).ToArray());
            case ColumnType.Records when n > 1:
            {
                var output = new object?[n];
                for (int i = 0; i < n; i++) output[i] = ReadObjects(1, depth, fields)[0];
                return output;
            }
        }
        throw new RojsonException($"unknown type: {type}");
    }

    private object?[] ReadObjects(int n, int depth, HashSet<string>? fields)
    {
        var columns = new List<(string Name, object?[] Values)>();
        var seen = new HashSet<string>();
        long count = n == 1 ? -1 : ReadLength();
        SpendValues(Math.Max(count, 0));
        for (; count != 0; count--)
        {
            string name;
            int type;
            if (n == 1)
            {
                int start = _position;
                while (_position < _end && _data[_position] >= 0x20) _position++;
                name = DecodeUtf8(_data.AsSpan(start, _position - start));
                type = NextByte();
                if (type == RecordEnd)
                {
                    if (name != "") throw new RojsonException("field name without a value");
                    break;
                }
                if (type == RecordCompressed)
                {
                    type = NextByte();
                    if (type >= RecordCompressed) throw new RojsonException($"unknown type: {type}");
                    type |= HasLength | Compressed;
                }
                else if ((type & RecordHasLength) != 0)
                {
                    type = type & ~RecordHasLength | HasLength;
                }
            }
            else
            {
                name = DecodeUtf8(Take(ReadLength()));
                type = NextByte();
            }
            if (!seen.Add(name)) throw new RojsonException($"repeated field: {name}");
            if (n > 1) SpendName(name, n);
            bool wanted = fields is null || fields.Contains(name);
            object?[] v;
            if ((type & HasLength) != 0)
            {
                int length = Take(ReadLength()).Length;
                if (!wanted) continue;
                var nested = new Decoder(_data, _position - length, _position, _budget, _compressed);
                if ((type & Compressed) != 0)
                {
                    if (_compressed) throw new RojsonException("nested compressed block");
                    nested.Decompress();
                }
                v = nested.ReadField(type, n, depth);
                nested.ExpectEnd();
            }
            else if ((type & Compressed) != 0)
            {
                throw new RojsonException("compressed block without a size");
            }
            else if (n == 1 && type == ColumnType.Text)
            {
                SpendValues(1);
                v = [ReadZeroTerminated()];
            }
            else
            {
                v = ReadField(type, n, depth);
            }
            if (wanted) columns.Add((name, v));
        }
        var output = new object?[n];
        for (int i = 0; i < n; i++)
        {
            var d = new Dictionary<string, object?>(columns.Count);
            foreach (var (name, v) in columns)
            {
                if (v[i] != Absent) d.Add(name, v[i]);
            }
            output[i] = d;
        }
        return output;
    }

    private object?[] ReadField(int type, int n, int depth)
    {
        int plainType = type & ~(HasAbsent | HasLength | Compressed);
        if ((type & HasAbsent) == 0) return ReadColumn(n, depth + 1, null, plainType);
        SpendValues((n + 7L) / 8);
        bool[] absent = ReadBitmap(n, out int count);
        return Expand(absent, ReadColumn(n - count, depth + 1, null, plainType), Absent);
    }

    private object?[] ReadMaps(int n, int depth, HashSet<string>? fields)
    {
        int[] lengths = ReadCounts(n, out int total);
        SpendValues(total);
        int type = NextByte();
        if (type > 15 || (TextTypes >> type & 1) == 0) throw new RojsonException("field name must be text");
        string[] names = Array.ConvertAll(ReadValues(type, total, depth, null), x => x as string ?? throw new RojsonException("field name must be text"));
        foreach (string name in names) SpendName(name, 1);
        object?[] values = ReadColumn(total, depth + 1);
        var output = new object?[n];
        for (int i = 0, k = 0; i < n; i++)
        {
            var d = new Dictionary<string, object?>(lengths[i]);
            for (int end = k + lengths[i]; k < end; k++)
            {
                if (!d.TryAdd(names[k], values[k])) throw new RojsonException($"repeated field: {names[k]}");
            }
            output[i] = fields is null ? d : d.Where(x => fields.Contains(x.Key)).ToDictionary();
        }
        return output;
    }

    private object?[] ReadMixed(int n, int depth, HashSet<string>? fields)
    {
        long count = ReadLength();
        if (count > n) throw new RojsonException("too many types in a mixed column");
        ulong[] marks = ReadUints(n);
        var counts = new int[count];
        foreach (ulong mark in marks)
        {
            if (mark >= (ulong)count) throw new RojsonException("index outside the mixed column");
            counts[mark]++;
        }
        var parts = Array.ConvertAll(counts, c => ReadColumn(c, depth + 1, fields));
        var positions = new int[count];
        return Array.ConvertAll(marks, mark => parts[mark][positions[mark]++]);
    }
}
