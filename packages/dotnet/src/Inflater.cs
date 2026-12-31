using System.Buffers.Binary;

namespace Rojson;

internal static class Inflater
{
    private static readonly byte[] CodeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
    private static readonly byte[] LengthExtraBits = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
    private static readonly int[] LengthBase = Accumulate(LengthExtraBits, 3);
    private static readonly byte[] DistanceExtraBits = [.. Enumerable.Range(0, 30).Select(i => (byte)Math.Max(0, (i >> 1) - 1))];
    private static readonly int[] DistanceBase = Accumulate(DistanceExtraBits, 1);
    private static readonly ushort[] FixedLiterals = Huffman([.. Enumerable.Range(0, 288).Select(i => (byte)(i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8))], false);
    private static readonly ushort[] FixedDistances = Huffman([.. Enumerable.Repeat((byte)5, 32)], false);

    private static int[] Accumulate(byte[] extraBits, int start)
    {
        var bases = new int[extraBits.Length];
        for (int i = 0; i < bases.Length; i++)
        {
            bases[i] = start;
            start += 1 << extraBits[i];
        }
        if (bases.Length == 29) bases[28] = 258;
        return bases;
    }

    private static RojsonException Invalid() => new("invalid compressed block");

    private static ushort[] Huffman(ReadOnlySpan<byte> lengths, bool isCodeLengths)
    {
        Span<int> counts = stackalloc int[16], nextCodes = stackalloc int[16];
        counts.Clear();
        nextCodes.Clear();
        int max = 0, unused = 1, code = 0;
        foreach (byte length in lengths)
        {
            counts[length]++;
            max = Math.Max(max, length);
        }
        counts[0] = 0;
        for (int i = 1; i <= 15; i++)
        {
            nextCodes[i] = code = code + counts[i - 1] << 1;
            unused = 2 * unused - counts[i];
            if (unused < 0) throw Invalid();
        }
        if (unused > 0 && max > 0 && (isCodeLengths || max > 1)) throw Invalid();
        var output = new ushort[1 << max];
        for (int symbol = 0; symbol < lengths.Length; symbol++)
        {
            int length = lengths[symbol];
            if (length == 0) continue;
            int bits = nextCodes[length]++, reversed = 0;
            for (int i = 0; i < length; i++, bits >>= 1) reversed = reversed << 1 | bits & 1;
            for (; reversed < output.Length; reversed += 1 << length) output[reversed] = (ushort)(symbol << 4 | length);
        }
        return output;
    }

    private ref struct Bits(ReadOnlySpan<byte> b)
    {
        private readonly ReadOnlySpan<byte> _data = b;
        public int Position = 0, BitCount = 0;
        public ulong Accumulator = 0;

        public void Refill()
        {
            if (Position + 8 <= _data.Length)
            {
                Accumulator |= BinaryPrimitives.ReadUInt64LittleEndian(_data[Position..]) << BitCount;
                Position += 63 - BitCount >> 3;
                BitCount |= 56;
                return;
            }
            for (; BitCount <= 56; BitCount += 8, Position++)
            {
                if (Position < _data.Length) Accumulator |= (ulong)_data[Position] << BitCount;
            }
        }

        public int Take(int count)
        {
            if (BitCount < count) Refill();
            int x = (int)(Accumulator & (1UL << count) - 1);
            Accumulator >>= count;
            BitCount -= count;
            return x;
        }

        public readonly int Consumed => Position - (BitCount >> 3);
        public readonly bool Overrun => Consumed > _data.Length;

        public void Align()
        {
            Position = Consumed;
            Accumulator = 0;
            BitCount = 0;
        }
    }

    public static byte[] Inflate(ReadOnlySpan<byte> data, int size)
    {
        if (size > 1032L * data.Length) throw Invalid();
        var output = new byte[size];
        var bits = new Bits(data);
        int written = 0;
        Span<byte> codeLengths = stackalloc byte[19], lengthBuffer = stackalloc byte[320];
        for (bool last = false; !last;)
        {
            last = bits.Take(1) == 1;
            int mode = bits.Take(2);
            if (bits.Overrun || mode == 3) throw Invalid();
            if (mode == 0)
            {
                bits.Align();
                if (bits.Position + 4 > data.Length) throw Invalid();
                int length = data[bits.Position] | data[bits.Position + 1] << 8, complement = data[bits.Position + 2] | data[bits.Position + 3] << 8;
                bits.Position += 4;
                if (bits.Position + length > data.Length || length != (~complement & 0xffff) || written + length > size) throw Invalid();
                data.Slice(bits.Position, length).CopyTo(output.AsSpan(written));
                bits.Position += length;
                written += length;
                continue;
            }
            ushort[] literals = FixedLiterals, distances = FixedDistances;
            if (mode == 2)
            {
                int literalCount = bits.Take(5) + 257, distanceCount = bits.Take(5) + 1, codeLengthCount = bits.Take(4) + 4;
                if (literalCount > 286 || distanceCount > 30) throw Invalid();
                codeLengths.Clear();
                for (int i = 0; i < codeLengthCount; i++) codeLengths[CodeLengthOrder[i]] = (byte)bits.Take(3);
                ushort[] codes = Huffman(codeLengths, true);
                var lengths = lengthBuffer[..(literalCount + distanceCount)];
                lengths.Clear();
                for (int i = 0; i < lengths.Length;)
                {
                    bits.Refill();
                    int entry = codes[(int)bits.Accumulator & codes.Length - 1];
                    if (entry == 0) throw Invalid();
                    bits.Take(entry & 15);
                    int symbol = entry >> 4;
                    if (symbol < 16)
                    {
                        lengths[i++] = (byte)symbol;
                        continue;
                    }
                    if (symbol == 16 && i == 0) throw Invalid();
                    byte value = symbol == 16 ? lengths[i - 1] : (byte)0;
                    int repeat = symbol == 16 ? 3 + bits.Take(2) : symbol == 17 ? 3 + bits.Take(3) : 11 + bits.Take(7);
                    if (i + repeat > lengths.Length) throw Invalid();
                    lengths.Slice(i, repeat).Fill(value);
                    i += repeat;
                }
                if (lengths[256] == 0) throw Invalid();
                literals = Huffman(lengths[..literalCount], false);
                distances = Huffman(lengths[literalCount..], false);
            }
            int literalMask = literals.Length - 1, distanceMask = distances.Length - 1;
            while (true)
            {
                if (bits.BitCount < 48) bits.Refill();
                int entry = literals[(int)bits.Accumulator & literalMask];
                if (entry == 0) throw Invalid();
                bits.Accumulator >>= entry & 15;
                bits.BitCount -= entry & 15;
                int symbol = entry >> 4;
                if (symbol < 256)
                {
                    if (written == size) throw Invalid();
                    output[written++] = (byte)symbol;
                    continue;
                }
                if (symbol == 256) break;
                symbol -= 257;
                if (symbol > 28) throw Invalid();
                int length = LengthBase[symbol] + bits.Take(LengthExtraBits[symbol]);
                entry = distances[(int)bits.Accumulator & distanceMask];
                symbol = entry >> 4;
                if (entry == 0 || symbol > 29) throw Invalid();
                bits.Accumulator >>= entry & 15;
                bits.BitCount -= entry & 15;
                int distance = DistanceBase[symbol] + bits.Take(DistanceExtraBits[symbol]);
                if (distance > written || written + length > size) throw Invalid();
                if (distance >= length) output.AsSpan(written - distance, length).CopyTo(output.AsSpan(written));
                else for (int i = written; i < written + length; i++) output[i] = output[i - distance];
                written += length;
            }
            if (bits.Overrun) throw Invalid();
        }
        if (written != size || bits.Consumed != data.Length) throw Invalid();
        return output;
    }
}
