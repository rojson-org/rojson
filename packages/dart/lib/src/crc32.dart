import 'dart:typed_data';

final Uint32List _tables = _buildTables();

Uint32List _buildTables() {
  final t = Uint32List(8 * 256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    t[i] = c;
  }
  for (var i = 256; i < t.length; i++) {
    final c = t[i - 256];
    t[i] = t[c & 0xff] ^ (c >>> 8);
  }
  return t;
}

int crc32(Uint8List b, int end) {
  final t = _tables;
  var c = 0xffffffff;
  var p = 0;
  final data = ByteData.sublistView(b);
  for (final limit = end - 8; p <= limit; p += 8) {
    c ^= data.getUint32(p, Endian.little);
    final d = data.getUint32(p + 4, Endian.little);
    c = t[0x700 + (c & 0xff)] ^
        t[0x600 + (c >>> 8 & 0xff)] ^
        t[0x500 + (c >>> 16 & 0xff)] ^
        t[0x400 + (c >>> 24)] ^
        t[0x300 + (d & 0xff)] ^
        t[0x200 + (d >>> 8 & 0xff)] ^
        t[0x100 + (d >>> 16 & 0xff)] ^
        t[d >>> 24];
  }
  for (; p < end; p++) {
    c = t[(c ^ b[p]) & 0xff] ^ (c >>> 8);
  }
  return c ^ 0xffffffff;
}
