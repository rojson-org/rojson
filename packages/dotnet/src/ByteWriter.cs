namespace Rojson;

internal sealed class ByteWriter(int capacity = 64)
{
    public byte[] Buffer = new byte[Math.Max(capacity, 16)];
    public int Size;

    public Span<byte> Reserve(int extra)
    {
        if (Buffer.Length - Size < extra)
        {
            if ((long)Size + extra > Array.MaxLength) throw new RojsonException("document larger than 2 GB");
            Array.Resize(ref Buffer, (int)Math.Min(Math.Max((long)Size + extra, 2L * Buffer.Length), Array.MaxLength));
        }
        return Buffer.AsSpan(Size, extra);
    }

    public ByteWriter PutByte(int x)
    {
        Reserve(1)[0] = (byte)x;
        Size++;
        return this;
    }

    public ByteWriter Put(ReadOnlySpan<byte> bytes)
    {
        bytes.CopyTo(Reserve(bytes.Length));
        Size += bytes.Length;
        return this;
    }

    public ByteWriter Put(ByteWriter other) => Put(other.Buffer.AsSpan(0, other.Size));

    public ByteWriter PutVarint(ulong x)
    {
        Reserve(10);
        for (; x > 127; x >>= 7) Buffer[Size++] = (byte)(x & 127 | 128);
        Buffer[Size++] = (byte)x;
        return this;
    }

    public ByteWriter PutVarint(int x) => PutVarint((ulong)x);

    public ByteWriter PutZigzag(long x) => PutVarint((ulong)(x << 1 ^ x >> 63));

    public ByteWriter PutSized(ReadOnlySpan<byte> bytes) => PutVarint(bytes.Length).Put(bytes);
}
