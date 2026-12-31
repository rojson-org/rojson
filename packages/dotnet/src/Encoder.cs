using System.Collections;
using System.Globalization;
using System.IO.Compression;
using System.Numerics;
using System.Text;
using static Rojson.WireFormat;

namespace Rojson;

internal sealed class Encoder(bool camelCase)
{
    private const int MinSizedField = 64, MinSizedRecordField = 1024;
    private const int MinZeroTerminatedTotal = 48, MinZeroTerminatedAverage = 6;
    private const int MaxSingleBlock = 65536, MinCompressible = 48;

    private bool _singleBlock;
    private long _sizeBudget;

    private readonly record struct EncodedColumn(int Type, ByteWriter Payload);

    private object? Simplify(object? x) => TypeMapper.Simplify(x, camelCase);

    public static byte[] Encode(object? value, bool compress, bool camelCase)
    {
        var encoder = new Encoder(camelCase);
        value = encoder.Simplify(value);
        if (compress)
        {
            encoder._sizeBudget = MaxSingleBlock;
            encoder.SpendSize(value, 0);
            encoder._singleBlock = encoder._sizeBudget >= 0;
        }
        EncodedColumn root = encoder.EncodeColumn(new[] { value }, 0);
        var body = new ByteWriter(root.Payload.Size + 1).PutByte(root.Type).Put(root.Payload);
        ByteWriter? output = null;
        if (compress && body.Size >= MinCompressible && !IsIncompressible(body))
        {
            var deflated = new ByteWriter(body.Size / 4 + 64).Put("ROJ"u8).PutByte(FormatVersion | Compressed).PutVarint(body.Size);
            Deflate(body.Buffer.AsSpan(0, body.Size), deflated);
            if (deflated.Size < body.Size + 4) output = deflated;
        }
        output ??= new ByteWriter(body.Size + 8).Put("ROJ"u8).PutByte(FormatVersion).Put(body);
        uint checksum = Crc32(output.Buffer.AsSpan(0, output.Size));
        for (int i = 0; i < 4; i++) output.PutByte((int)(checksum >> 8 * i));
        return output.Buffer.AsSpan(0, output.Size).ToArray();
    }

    private void SpendSize(object? x, int depth)
    {
        switch (x)
        {
            case string s:
                _sizeBudget -= s.Length;
                return;
            case byte[] b:
                _sizeBudget -= b.Length;
                return;
        }
        _sizeBudget--;
        if (depth > MaxDepth) return;
        foreach (object? y in x is IDictionary d ? d.Values : x is IList l ? l : Array.Empty<object>())
        {
            if (_sizeBudget < 0) return;
            SpendSize(Simplify(y), depth + 1);
        }
    }

    private static int Deflate(ReadOnlySpan<byte> bytes, ByteWriter output)
    {
        using var stream = new MemoryStream();
        using (var deflate = new DeflateStream(stream, CompressionLevel.Optimal, true)) deflate.Write(bytes);
        output.Put(stream.GetBuffer().AsSpan(0, (int)stream.Length));
        return (int)stream.Length;
    }

    private static bool IsIncompressible(ByteWriter body)
    {
        if (body.Size < 65536) return false;
        for (int i = 0; i < 5; i++)
        {
            if (Deflate(body.Buffer.AsSpan((body.Size - 8192) / 4 * i, 8192), new ByteWriter(9000)) < 0.99 * 8192) return false;
        }
        return Deflate(body.Buffer.AsSpan((body.Size - 32768) / 2, 32768), new ByteWriter(33000)) >= 0.99 * 32768;
    }

    private static ByteWriter WriteUints(ReadOnlySpan<ulong> v, ByteWriter output)
    {
        int n = v.Length;
        if (n < 2) return n == 0 ? output : output.PutVarint(v[0]);
        ulong combined = 0;
        foreach (ulong x in v) combined |= x;
        int bits = 64 - BitOperations.LeadingZeroCount(combined);
        int width = bits == 0 ? 0 : (int)BitOperations.RoundUpToPowerOf2((uint)bits);
        output.PutByte(width);
        if (width == 0) return output;
        int length = checked((int)(((long)n * width + 7) / 8));
        var b = output.Reserve(length);
        if (width < 8)
        {
            int perByte = 8 / width;
            b.Clear();
            for (int i = 0; i < n; i++) b[i / perByte] |= (byte)(v[i] << i % perByte * width);
        }
        else
        {
            for (int j = 0; j < width; j += 8)
            {
                var plane = b.Slice(j / 8 * n, n);
                for (int i = 0; i < n; i++) plane[i] = (byte)(v[i] >> j);
            }
        }
        output.Size += length;
        return output;
    }

    private static ByteWriter WriteBitmap(ReadOnlySpan<bool> v, ByteWriter output)
    {
        int length = (v.Length + 7) / 8;
        var b = output.Reserve(length);
        b.Clear();
        for (int i = 0; i < v.Length; i++)
        {
            if (v[i]) b[i / 8] |= (byte)(1 << i % 8);
        }
        output.Size += length;
        return output;
    }

    private static ByteWriter WriteInts(long[] v, ByteWriter output)
    {
        int n = v.Length;
        if (n < 2) return n == 0 ? output : output.PutZigzag(v[0]);
        long min = v[0], minDelta = long.MaxValue;
        bool deltasFit = true;
        for (int i = 1; i < n; i++)
        {
            min = Math.Min(min, v[i]);
            long d = unchecked(v[i] - v[i - 1]);
            deltasFit &= ((v[i] ^ v[i - 1]) & (v[i] ^ d)) >= 0;
            minDelta = Math.Min(minDelta, d);
        }
        var u = new ulong[n];
        for (int i = 0; i < n; i++) u[i] = unchecked((ulong)(v[i] - min));
        var best = WriteUints(u, new ByteWriter().PutByte(0).PutZigzag(min));
        if (deltasFit)
        {
            for (int i = 1; i < n; i++) u[i - 1] = unchecked((ulong)(v[i] - v[i - 1] - minDelta));
            var delta = WriteUints(u.AsSpan(0, n - 1), new ByteWriter().PutByte(1).PutZigzag(v[0]).PutZigzag(minDelta));
            if (delta.Size < best.Size) best = delta;
        }
        return output.Put(best);
    }

    private static byte[] EncodeUtf8(string s)
    {
        try
        {
            return Utf8.GetBytes(s);
        }
        catch (EncoderFallbackException e)
        {
            throw new RojsonException("text with a lone surrogate", e);
        }
    }

    private ByteWriter WriteTexts(IReadOnlyList<string> v, ByteWriter output)
    {
        var lengths = new ulong[v.Count];
        var blob = new ByteWriter();
        try
        {
            for (int i = 0; i < lengths.Length; i++)
            {
                int n = Utf8.GetBytes(v[i], blob.Reserve(Utf8.GetMaxByteCount(v[i].Length)));
                blob.Size += n;
                lengths[i] = (ulong)n;
            }
        }
        catch (EncoderFallbackException e)
        {
            throw new RojsonException("text with a lone surrogate", e);
        }
        var bytes = blob.Buffer.AsSpan(0, blob.Size);
        if (_singleBlock && lengths.Length > 1 && blob.Size + lengths.Length >= MinZeroTerminatedTotal && blob.Size >= (long)MinZeroTerminatedAverage * lengths.Length
            && bytes.IndexOf((byte)0) < 0)
        {
            output.PutByte(ZeroTerminated);
            int position = 0;
            foreach (ulong length in lengths)
            {
                output.Put(bytes.Slice(position, (int)length)).PutByte(0);
                position += (int)length;
            }
            return output;
        }
        return WriteUints(lengths, output).Put(bytes);
    }

    private static ByteWriter? EncodeDecimals(double[] v)
    {
        var output = new long[v.Length];
        int i = 0;
        for (int scale = 0; scale <= MaxScale; scale++, i = 0)
        {
            double power = PowersOfTen[scale];
            for (; i < v.Length; i++)
            {
                double scaled = Math.Round(v[i] * power);
                if (!(Math.Abs(scaled) <= MaxSafeInteger) || (v[i] == 0 && double.IsNegative(v[i]))) return null;
                if (scaled / power != v[i]) break;
                output[i] = (long)scaled;
            }
            if (i == v.Length) return WriteInts(output, new ByteWriter().PutByte(scale));
        }
        return null;
    }

    private static int Digits(string s, int p, int n)
    {
        int x = 0;
        for (int end = p + n; p < end; p++)
        {
            int c = s[p] - '0';
            if (c is < 0 or > 9) return -1;
            x = 10 * x + c;
        }
        return x;
    }

    private static long? EpochDay(string s)
    {
        int year = Digits(s, 0, 4), month = Digits(s, 5, 2), day = Digits(s, 8, 2);
        if (year < 1 || month is < 1 or > 12 || day < 1 || s[4] != '-' || s[7] != '-' || day > DateTime.DaysInMonth(year, month)) return null;
        return new DateOnly(year, month, day).DayNumber - 719162;
    }

    private static ByteWriter? EncodeDates(IReadOnlyList<string> v)
    {
        string first = v[0];
        int n = v.Count;
        if (first.Length < 10 || EpochDay(first) is null) return null;
        var output = new long[n];
        if (first.Length == 10)
        {
            for (int i = 0; i < n; i++)
            {
                if (v[i].Length != 10 || EpochDay(v[i]) is not long d) return null;
                output[i] = d;
            }
            return WriteInts(output, new ByteWriter().PutByte(0).PutByte(0));
        }
        char separator = first[10];
        if (first.Length < 19 || (separator != 'T' && separator != ' ')) return null;
        int p = 19;
        if (p < first.Length && first[p] == '.')
        {
            for (p++; p < first.Length && char.IsAsciiDigit(first[p]);) p++;
        }
        string offset = first[p..];
        if (!OffsetPattern().IsMatch(offset)) return null;
        int wholeLength = 19 + offset.Length, fractionDigits = 0;
        bool omitsZeroFraction = false;
        foreach (string s in v)
        {
            int extra = s.Length - wholeLength - 1;
            if (extra == -1) omitsZeroFraction = true;
            else if ((extra != 3 && extra != 6) || (fractionDigits != 0 && extra != fractionDigits) || s[19] != '.') return null;
            else fractionDigits = extra;
        }
        omitsZeroFraction = omitsZeroFraction && fractionDigits != 0;
        long unitsPerSecond = (long)PowersOfTen[fractionDigits];
        for (int i = 0; i < n; i++)
        {
            string s = v[i];
            bool hasFraction = s.Length != wholeLength;
            int hour = Digits(s, 11, 2), minute = Digits(s, 14, 2), second = Digits(s, 17, 2), fraction = hasFraction ? Digits(s, 20, fractionDigits) : 0;
            if (EpochDay(s) is not long day || hour is < 0 or > 23 || minute is < 0 or > 59 || second is < 0 or > 59 || fraction < 0
                || s[10] != separator || s[13] != ':' || s[16] != ':' || !s.EndsWith(offset, StringComparison.Ordinal)
                || (omitsZeroFraction && hasFraction && fraction == 0))
            {
                return null;
            }
            output[i] = (86400 * day + 3600 * hour + 60 * minute + second) * unitsPerSecond + fraction;
        }
        int layout = 1 + fractionDigits / 3 + (separator == ' ' ? 4 : 0) + (omitsZeroFraction ? 8 : 0);
        return WriteInts(output, new ByteWriter().PutByte(layout).PutSized(Encoding.ASCII.GetBytes(offset)));
    }

    private static ByteWriter? EncodeUuids(IReadOnlyList<string> v)
    {
        foreach (string s in v)
        {
            if (s.Length != 36) return null;
            for (int i = 0; i < 36; i++)
            {
                if (i is 8 or 13 or 18 or 23 ? s[i] != '-' : !char.IsAsciiHexDigitLower(s[i])) return null;
            }
        }
        var output = new ByteWriter(16 * v.Count);
        foreach (string s in v) output.Put(Convert.FromHexString(s.Replace("-", "")));
        return output;
    }

    private EncodedColumn EncodePlain(List<object> v, int kind)
    {
        int n = v.Count;
        switch (kind)
        {
            case ColumnType.Int:
                var x = new long[n];
                for (int i = 0; i < n; i++)
                {
                    if (v[i] is long k)
                    {
                        x[i] = k;
                        continue;
                    }
                    var s = v.ConvertAll(y => ((IFormattable)y).ToString(null, CultureInfo.InvariantCulture));
                    if (s.Any(y => y.Length > MaxDigits)) throw new RojsonException("integer too large");
                    return new EncodedColumn(ColumnType.BigInt, WriteTexts(s, new ByteWriter()));
                }
                return new EncodedColumn(ColumnType.Int, WriteInts(x, new ByteWriter()));
            case ColumnType.Float:
                var f = v.ConvertAll(y => (double)y).ToArray();
                if (EncodeDecimals(f) is ByteWriter decimals) return new EncodedColumn(ColumnType.Decimal, decimals);
                var planes = new ByteWriter(8 * n);
                for (int j = 0; j < 64; j += 8)
                {
                    foreach (double y in f) planes.Buffer[planes.Size++] = (byte)(BitConverter.DoubleToInt64Bits(y) >> j);
                }
                return new EncodedColumn(ColumnType.Float, planes);
            case ColumnType.Bytes:
                var blobs = WriteUints(v.ConvertAll(y => (ulong)((byte[])y).Length).ToArray(), new ByteWriter());
                foreach (object y in v) blobs.Put((byte[])y);
                return new EncodedColumn(ColumnType.Bytes, blobs);
        }
        var t = v.ConvertAll(y => (string)y);
        if (EncodeUuids(t) is ByteWriter u) return new EncodedColumn(ColumnType.Uuid, u);
        return EncodeDates(t) is ByteWriter d ? new EncodedColumn(ColumnType.Date, d) : new EncodedColumn(ColumnType.Text, WriteTexts(t, new ByteWriter()));
    }

    private EncodedColumn EncodeScalars(List<object> v, int kind)
    {
        EncodedColumn plain = EncodePlain(v, kind);
        int n = v.Count;
        if (n < 2 || plain.Payload.Size <= n || kind == ColumnType.Bytes) return plain;
        Func<object, object> keyOf = kind == ColumnType.Float ? static y => BitConverter.DoubleToInt64Bits((double)y) : static y => y;
        if (n > 1024 && v.Take(1024).Select(keyOf).ToHashSet().Count == 1024) return plain;
        var positions = new Dictionary<object, int>();
        var distinct = new List<object>();
        var indices = new ulong[n];
        for (int i = 0; i < n; i++)
        {
            object c = keyOf(v[i]);
            if (!positions.TryGetValue(c, out int k))
            {
                k = distinct.Count;
                if (2 * (k + 1) > n) return plain;
                distinct.Add(v[i]);
                positions.Add(c, k);
            }
            indices[i] = (ulong)k;
        }
        EncodedColumn u = EncodePlain(distinct, kind);
        var dictionary = WriteUints(indices, new ByteWriter(u.Payload.Size + n + 16).PutVarint(distinct.Count).PutByte(u.Type).Put(u.Payload));
        return dictionary.Size < plain.Payload.Size ? new EncodedColumn(ColumnType.Dictionary, dictionary) : plain;
    }

    private static int KindOf(object x) => x switch
    {
        string => ColumnType.Text,
        long or BigInteger => ColumnType.Int,
        double => ColumnType.Float,
        bool => ColumnType.Bool,
        byte[] => ColumnType.Bytes,
        IDictionary => ColumnType.Object,
        _ => ColumnType.List,
    };

    private EncodedColumn EncodeColumn(IList raw, int depth)
    {
        if (depth > MaxDepth) throw new RojsonException($"more than {MaxDepth} levels");
        int n = raw.Count, i = 0;
        var v = new List<object>(n);
        var nulls = new bool[n];
        foreach (object? item in raw)
        {
            if (Simplify(item) is object x) v.Add(x);
            else nulls[i] = true;
            i++;
        }
        if (v.Count == 0) return new EncodedColumn(ColumnType.Null, new ByteWriter());
        EncodedColumn c = EncodeValues(v, depth);
        return v.Count == n ? c : new EncodedColumn(c.Type | HasNulls, WriteBitmap(nulls, new ByteWriter(c.Payload.Size + n / 8 + 1)).Put(c.Payload));
    }

    private EncodedColumn EncodeValues(List<object> v, int depth)
    {
        int n = v.Count, firstKind = KindOf(v[0]);
        if (v.Exists(x => KindOf(x) != firstKind))
        {
            var partOfKind = new Dictionary<int, int>();
            var parts = new List<List<object>>();
            var indices = new ulong[n];
            for (int i = 0; i < n; i++)
            {
                int c = KindOf(v[i]);
                if (!partOfKind.TryGetValue(c, out int k))
                {
                    partOfKind[c] = k = parts.Count;
                    parts.Add([]);
                }
                parts[k].Add(v[i]);
                indices[i] = (ulong)k;
            }
            var output = WriteUints(indices, new ByteWriter().PutVarint(parts.Count));
            foreach (var p in parts)
            {
                EncodedColumn c = EncodeColumn(p, depth + 1);
                output.PutByte(c.Type).Put(c.Payload);
            }
            return new EncodedColumn(ColumnType.Mixed, output);
        }
        switch (firstKind)
        {
            case ColumnType.Bool:
                return new EncodedColumn(ColumnType.Bool, WriteBitmap(v.ConvertAll(x => (bool)x).ToArray(), new ByteWriter()));
            case ColumnType.List:
                var lengths = new ulong[n];
                var items = new List<object?>();
                for (int i = 0; i < n; i++)
                {
                    int before = items.Count;
                    foreach (object? y in (IList)v[i]) items.Add(y);
                    lengths[i] = (ulong)(items.Count - before);
                }
                EncodedColumn column = EncodeColumn(items, depth + 1);
                return new EncodedColumn(ColumnType.List, WriteUints(lengths, new ByteWriter(column.Payload.Size + 16)).PutByte(column.Type).Put(column.Payload));
            case ColumnType.Object:
                return EncodeObjects(v, depth);
            default:
                return EncodeScalars(v, firstKind);
        }
    }

    private sealed class Field(string name, int n)
    {
        public readonly string Name = name;
        public readonly List<object?> Values = new(n);
        private readonly List<int> _rows = [];
        private int _denseRows = -1, _lastRow = -1;

        public void Add(int row, object? value)
        {
            if (_lastRow == row) throw new RojsonException($"different keys with the same text: {Name}");
            _lastRow = row;
            if (_denseRows < 0 && Values.Count != row) _denseRows = Values.Count;
            if (_denseRows >= 0) _rows.Add(row);
            Values.Add(value);
        }

        public bool[] Absent(int n)
        {
            var output = new bool[n];
            output.AsSpan(_denseRows < 0 ? Values.Count : _denseRows).Fill(true);
            foreach (int i in _rows) output[i] = false;
            return output;
        }
    }

    private static string FieldName(object k) => k switch
    {
        string s => s,
        Enum or Guid or char or bool => k.ToString()!,
        IFormattable f and (long or int or short or byte or ulong or uint or ushort or sbyte) => f.ToString(null, CultureInfo.InvariantCulture),
        _ => throw new RojsonException($"field name must be text: {k.GetType()}"),
    };

    private EncodedColumn EncodeObjects(List<object> v, int depth)
    {
        int n = v.Count;
        var fields = new List<Field>();
        var fieldPositions = new Dictionary<string, int>();
        long total = 0;
        bool hasControl = false;
        for (int i = 0; i < n; i++)
        {
            int j = 0;
            foreach (DictionaryEntry e in (IDictionary)v[i])
            {
                string name = FieldName(e.Key);
                if (j >= fields.Count || fields[j].Name != name)
                {
                    if (!fieldPositions.TryGetValue(name, out j))
                    {
                        fieldPositions[name] = j = fields.Count;
                        fields.Add(new Field(name, i == 0 && fields.Count < 256 ? n : 4));
                        hasControl |= name.Any(c => c < ' ');
                    }
                }
                fields[j++].Add(i, e.Value);
                total++;
            }
        }
        if (PrefersMap(fields, n, total) || (n == 1 && hasControl))
        {
            var names = new List<object>();
            var values = new List<object?>();
            var lengths = new ulong[n];
            for (int i = 0; i < n; i++)
            {
                foreach (DictionaryEntry e in (IDictionary)v[i])
                {
                    names.Add(FieldName(e.Key));
                    values.Add(e.Value);
                    lengths[i]++;
                }
            }
            EncodedColumn k = EncodeScalars(names, ColumnType.Text), c = EncodeColumn(values, depth + 1);
            return new EncodedColumn(ColumnType.Map, WriteUints(lengths, new ByteWriter(k.Payload.Size + c.Payload.Size + 16)).PutByte(k.Type).Put(k.Payload).PutByte(c.Type).Put(c.Payload));
        }
        var output = new ByteWriter();
        if (n == 1)
        {
            foreach (Field c in fields) WriteRecordField(c.Name, c.Values[0], depth, output);
            return new EncodedColumn(ColumnType.Object, output.PutByte(RecordEnd));
        }
        if (n <= 16 && total > 0 && (long)fields.Count * n >= 2 * total && !hasControl)
        {
            foreach (object o in v)
            {
                foreach (DictionaryEntry e in (IDictionary)o) WriteRecordField(FieldName(e.Key), e.Value, depth, output);
                output.PutByte(RecordEnd);
            }
            return new EncodedColumn(ColumnType.Records, output);
        }
        output.PutVarint(fields.Count);
        foreach (Field field in fields)
        {
            var (type, payload) = EncodeColumn(field.Values, depth + 1);
            if (field.Values.Count < n)
            {
                type |= HasAbsent;
                payload = WriteBitmap(field.Absent(n), new ByteWriter(payload.Size + n / 8 + 1)).Put(payload);
            }
            output.PutSized(EncodeUtf8(field.Name));
            if (!_singleBlock && payload.Size >= MinSizedField) output.PutByte(type | HasLength).PutVarint(payload.Size).Put(payload);
            else output.PutByte(type).Put(payload);
        }
        return new EncodedColumn(ColumnType.Object, output);
    }

    private bool PrefersMap(List<Field> fields, int n, long total)
    {
        long k = fields.Count;
        if (k <= 32) return false;
        if (k * n > 8 * total) return true;
        if (total >= 4 * k) return false;
        return k > 1024 || fields.SelectMany(c => c.Values).Select(Simplify).OfType<object>().Select(KindOf).Distinct().Take(2).Count() < 2;
    }

    private void WriteRecordField(string name, object? x, int depth, ByteWriter output)
    {
        output.Put(EncodeUtf8(name));
        x = Simplify(x);
        EncodedColumn c = EncodeColumn(new[] { x }, depth + 1);
        if (c.Type == ColumnType.Text)
        {
            byte[] b = EncodeUtf8((string)x!);
            if ((_singleBlock || b.Length < MinSizedRecordField) && Array.IndexOf(b, (byte)0) < 0)
            {
                output.PutByte(ColumnType.Text).Put(b).PutByte(0);
                return;
            }
        }
        if (c.Type == ColumnType.Text || (!_singleBlock && c.Payload.Size >= MinSizedRecordField)) output.PutByte(c.Type | RecordHasLength).PutVarint(c.Payload.Size).Put(c.Payload);
        else output.PutByte(c.Type).Put(c.Payload);
    }
}
