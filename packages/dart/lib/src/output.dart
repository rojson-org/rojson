import 'dart:typed_data';

import 'exception.dart';
import 'format.dart';

final class Block {
  Block(this.tag, this.start, this.end,
      {required this.isLeaf, required this.inRecord});

  final int tag;
  final int start;
  final int end;
  final bool isLeaf;
  final bool inRecord;

  Block shifted(int by) =>
      Block(tag + by, start + by, end + by, isLeaf: isLeaf, inRecord: inRecord);
}

final class Output {
  Output([int capacity = 32]) : bytes = Uint8List(capacity);

  Uint8List bytes;
  int length = 0;
  bool hasZero = false;
  List<Block> blocks = const [];

  void reserve(int extra) {
    final needed = length + extra;
    if (needed > bytes.length) {
      final doubled = bytes.length * 2;
      bytes = Uint8List(needed > doubled ? needed : doubled)
        ..setRange(0, length, bytes);
    }
  }

  void byte(int x) {
    if (length == bytes.length) {
      reserve(1);
    }
    bytes[length++] = x;
  }

  void varint(int x) {
    reserve(10);
    if (isJavaScript) {
      while (x >= 128) {
        bytes[length++] = x & 127 | 128;
        x = x ~/ 128;
      }
    } else {
      while (x & ~127 != 0) {
        bytes[length++] = x & 127 | 128;
        x >>>= 7;
      }
    }
    bytes[length++] = x;
  }

  void bigVarint(BigInt x) {
    final low = BigInt.from(127);
    while (x > low) {
      byte((x & low).toInt() | 128);
      x >>= 7;
    }
    byte(x.toInt());
  }

  void zigzag(int x) {
    if (!isJavaScript) {
      varint(x << 1 ^ x >> 63);
    } else if (x.abs() < 0x10000000000000) {
      varint(x < 0 ? -2 * x - 1 : 2 * x);
    } else {
      bigZigzag(BigInt.from(x));
    }
  }

  void bigZigzag(BigInt x) =>
      bigVarint(x.isNegative ? (-x << 1) - BigInt.one : x << 1);

  void append(Output other) {
    if (other.blocks.isNotEmpty) {
      if (blocks.isEmpty) {
        blocks = [];
      }
      for (final block in other.blocks) {
        blocks.add(block.shifted(length));
      }
    }
    appendRange(other.bytes, 0, other.length);
  }

  void appendRange(Uint8List source, int start, int end) {
    final size = end - start;
    reserve(size);
    bytes.setRange(length, length + size, source, start);
    length += size;
  }

  void text(String s) {
    final n = s.length;
    reserve(3 * n);
    final b = bytes;
    var p = length;
    for (var i = 0; i < n; i++) {
      var c = s.codeUnitAt(i);
      if (c < 0x80) {
        b[p++] = c;
        if (c == 0) {
          hasZero = true;
        }
      } else if (c < 0x800) {
        b[p++] = 0xc0 | c >> 6;
        b[p++] = 0x80 | c & 0x3f;
      } else if (c & 0xf800 != 0xd800) {
        b[p++] = 0xe0 | c >> 12;
        b[p++] = 0x80 | c >> 6 & 0x3f;
        b[p++] = 0x80 | c & 0x3f;
      } else {
        final next = c < 0xdc00 && ++i < n ? s.codeUnitAt(i) : 0;
        if (next & 0xfc00 != 0xdc00) {
          throw const RojsonException('Text contains an unpaired surrogate');
        }
        c = 0x10000 + ((c & 0x3ff) << 10) + (next & 0x3ff);
        b[p++] = 0xf0 | c >> 18;
        b[p++] = 0x80 | c >> 12 & 0x3f;
        b[p++] = 0x80 | c >> 6 & 0x3f;
        b[p++] = 0x80 | c & 0x3f;
      }
    }
    length = p;
  }

  Uint8List view() => Uint8List.sublistView(bytes, 0, length);

  Uint8List take() => length == bytes.length ? bytes : bytes.sublist(0, length);
}

int varintSize(int x) {
  if (x < 0) {
    return 10;
  }
  var size = 1;
  for (; x >= 128; x = x ~/ 128) {
    size++;
  }
  return size;
}
