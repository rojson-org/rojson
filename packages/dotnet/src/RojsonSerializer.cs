namespace Rojson;

/// <summary>Options for writing and reading.</summary>
public sealed record RojsonOptions
{
    /// <summary>Compresses the result when that makes it smaller.</summary>
    public bool Compress { get; init; } = true;

    /// <summary>
    /// Writes <c>CreatedAt</c> as <c>createdAt</c>. Reading always ignores case. If two fields differ only in case, the data is rejected.
    /// </summary>
    public bool CamelCase { get; init; }

    /// <summary>Opens only these fields. They belong to the outermost object, or to each object in the outermost list.</summary>
    public IEnumerable<string>? Fields { get; init; }

    /// <summary>The most values that a read may open. The default is 262,144 plus 8 per byte received, up to 50 million.</summary>
    public long? MaxValues { get; init; }

    /// <summary>The most bytes that decompression may produce. The default is 16 MiB plus 64 per byte received, up to 1 GiB.</summary>
    public long? MaxBytes { get; init; }
}

/// <summary>Writes and reads data in the ROJSON format.</summary>
/// <remarks>
/// Without a target type, data comes back as <c>Dictionary&lt;string, object?&gt;</c>, <c>List&lt;object?&gt;</c>,
/// string, long, BigInteger, double, bool, byte[] and null.
/// </remarks>
public static class RojsonSerializer
{
    private static readonly RojsonOptions DefaultOptions = new();

    /// <summary>The format version that this library writes and reads.</summary>
    public const string Format = "0.5";

    /// <summary>The content type for HTTP.</summary>
    public const string ContentType = "application/vnd.rojson";

    /// <summary>Converts a value to ROJSON bytes.</summary>
    /// <exception cref="RojsonException">A type is not supported, or a text has a lone surrogate.</exception>
    public static byte[] Serialize(object? value, RojsonOptions? options = null)
    {
        options ??= DefaultOptions;
        return Encoder.Encode(value, options.Compress, options.CamelCase);
    }

    /// <summary>Converts ROJSON bytes to dictionaries, lists and simple values.</summary>
    /// <exception cref="RojsonException">The data is invalid or above the limits.</exception>
    public static object? Deserialize(byte[] data, RojsonOptions? options = null)
    {
        ArgumentNullException.ThrowIfNull(data);
        options ??= DefaultOptions;
        return Decoder.Decode(data, options.Fields?.ToHashSet(), options.MaxValues, options.MaxBytes);
    }

    /// <summary>Converts ROJSON bytes to your own type. Fields without a matching property are ignored.</summary>
    /// <exception cref="RojsonException">The data is invalid, is above the limits or does not fit in the type.</exception>
    public static T? Deserialize<T>(byte[] data, RojsonOptions? options = null) => (T?)TypeMapper.ConvertTo(Deserialize(data, options), typeof(T));

    /// <summary>
    /// Writes records in blocks, a few at a time. To add records to an existing file, open it with
    /// <c>FileMode.Append</c> and set <paramref name="append"/> to true.
    /// </summary>
    public static void WriteStream<T>(Stream stream, IEnumerable<T> records, bool append = false, int batch = 1000, RojsonOptions? options = null)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(batch, 1);
        if (!append) stream.Write("ROJS"u8);
        foreach (T[] chunk in records.Chunk(batch))
        {
            byte[] bytes = Serialize(chunk.Cast<object?>().ToList(), options);
            var block = new ByteWriter(bytes.Length + 10).PutSized(bytes);
            stream.Write(block.Buffer, 0, block.Size);
        }
    }

    /// <summary>Reads the records that WriteStream wrote, one by one. Only one block stays in memory.</summary>
    public static IEnumerable<T?> ReadStream<T>(Stream stream, RojsonOptions? options = null)
    {
        options ??= DefaultOptions;
        var signature = new byte[4];
        if (stream.ReadAtLeast(signature, 4, false) < 4 || !signature.AsSpan().SequenceEqual("ROJS"u8)) throw new RojsonException("not a ROJSON stream");
        while (true)
        {
            long length = 0;
            for (int shift = 0; ; shift += 7)
            {
                int x = stream.ReadByte();
                if (x < 0 && shift == 0) yield break;
                if (x < 0 || shift > 49) throw new RojsonException("truncated or invalid stream");
                length |= (long)(x & 127) << shift;
                if (x < 128) break;
            }
            if (length > Math.Min(options.MaxBytes ?? 1L << 30, Array.MaxLength)) throw new RojsonException("stream block above the byte limit");
            byte[] bytes = ReadBlock(stream, (int)length);
            if (Deserialize(bytes, options) is not List<object?> records) throw new RojsonException("stream block is not a list");
            foreach (object? record in records) yield return (T?)TypeMapper.ConvertTo(record, typeof(T));
        }
    }

    private static byte[] ReadBlock(Stream stream, int length)
    {
        var bytes = new byte[Math.Min(length, 1 << 16)];
        for (int n = 0; ;)
        {
            n += stream.ReadAtLeast(bytes.AsSpan(n), bytes.Length - n, false);
            if (n < bytes.Length) throw new RojsonException("truncated stream");
            if (n == length) return bytes;
            Array.Resize(ref bytes, (int)Math.Min(length, 2L * n));
        }
    }
}
