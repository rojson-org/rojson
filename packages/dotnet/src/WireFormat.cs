using System.Buffers.Binary;
using System.Text;
using System.Text.RegularExpressions;

namespace Rojson;

internal static class ColumnType
{
    public const int Null = 0, Int = 1, Float = 2, Decimal = 3, Text = 4, Dictionary = 5, Bool = 6, List = 7, Object = 8,
        Mixed = 9, BigInt = 10, Date = 11, Uuid = 12, Map = 13, Bytes = 14, Records = 15;
}

internal static partial class WireFormat
{
    public const int FormatVersion = 5, Compressed = 0x80;
    public const int HasNulls = 0x10, HasAbsent = 0x20, HasLength = 0x40;
    public const int RecordCompressed = 0x0f, RecordHasLength = 0x10, RecordEnd = 0x1f;
    public const int ZeroTerminated = 3;
    public const int MaxDepth = 128, MaxDigits = 4300, MaxScale = 9;
    public const long MaxSafeInteger = (1L << 53) - 1;
    public static readonly double[] PowersOfTen = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9];
    public static readonly long[] UnitsPerDay = [1, 86400, 86400_000, 86400_000_000];
    public static readonly UTF8Encoding Utf8 = new(false, true);
    private static readonly uint[][] CrcTables = BuildCrcTables();

    [GeneratedRegex(@"^(?:0|-?[1-9][0-9]*)\z")]
    public static partial Regex BigIntPattern();

    [GeneratedRegex(@"^(?:Z|[+-][0-9]{2}:[0-9]{2})?\z")]
    public static partial Regex OffsetPattern();

    private static uint[][] BuildCrcTables()
    {
        var tables = new uint[8][];
        for (int k = 0; k < 8; k++)
        {
            tables[k] = new uint[256];
            for (uint i = 0; i < 256; i++)
            {
                uint c = k == 0 ? i : tables[k - 1][i];
                if (k == 0)
                {
                    for (int j = 0; j < 8; j++) c = (c & 1) != 0 ? c >> 1 ^ 0xedb88320 : c >> 1;
                }
                else
                {
                    c = tables[0][c & 255] ^ c >> 8;
                }
                tables[k][i] = c;
            }
        }
        return tables;
    }

    public static uint Crc32(ReadOnlySpan<byte> bytes)
    {
        uint c = uint.MaxValue;
        var t = CrcTables;
        for (; bytes.Length >= 8; bytes = bytes[8..])
        {
            uint x = BinaryPrimitives.ReadUInt32LittleEndian(bytes) ^ c;
            c = t[7][x & 255] ^ t[6][x >> 8 & 255] ^ t[5][x >> 16 & 255] ^ t[4][x >> 24]
                ^ t[3][bytes[4]] ^ t[2][bytes[5]] ^ t[1][bytes[6]] ^ t[0][bytes[7]];
        }
        foreach (byte x in bytes) c = t[0][(c ^ x) & 255] ^ c >> 8;
        return ~c;
    }
}
