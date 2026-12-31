import 'dart:math';
import 'dart:typed_data';

import 'deflate_tables.dart';
import 'exception.dart';
import 'format.dart';

const RojsonException _invalid = RojsonException('Invalid compressed block');
const int _slack = 266;
const int _bufferedBits = isJavaScript ? 24 : 55;

final class _Huffman {
  _Huffman(Uint8List lengths, int start, int end, this.rootBits,
      {bool isLengthCode = false})
      : root = Uint16List(1 << rootBits),
        symbols = Uint16List(end - start) {
    for (var i = start; i < end; i++) {
      count[lengths[i]]++;
    }
    count[0] = 0;
    var longest = 0;
    var left = 1;
    final next = Uint16List(16);
    final offset = Uint16List(16);
    for (var bits = 1; bits <= 15; bits++) {
      left = 2 * left - count[bits];
      if (left < 0) {
        throw _invalid;
      }
      if (count[bits] != 0) {
        longest = bits;
      }
      next[bits] = (next[bits - 1] + count[bits - 1]) << 1;
      offset[bits] = offset[bits - 1] + count[bits - 1];
    }
    if (left > 0 && longest > 0 && (isLengthCode || longest > 1)) {
      throw _invalid;
    }
    for (var i = start; i < end; i++) {
      final bits = lengths[i];
      if (bits == 0) {
        continue;
      }
      symbols[offset[bits]++] = i - start;
      var code = next[bits]++;
      if (bits > rootBits) {
        continue;
      }
      var reversed = 0;
      for (var k = 0; k < bits; k++, code >>= 1) {
        reversed = reversed << 1 | code & 1;
      }
      for (; reversed < root.length; reversed += 1 << bits) {
        root[reversed] = (i - start) << 4 | bits;
      }
    }
  }

  final int rootBits;
  final Uint16List root;
  final Uint16List symbols;
  final Uint16List count = Uint16List(16);

  int slow(int bits) {
    var code = 0;
    var first = 0;
    var index = 0;
    for (var length = 1; length <= 15; length++, bits >>>= 1) {
      code |= bits & 1;
      final n = count[length];
      if (code - n < first) {
        return symbols[index + code - first] << 4 | length;
      }
      index += n;
      first = (first + n) << 1;
      code <<= 1;
    }
    throw _invalid;
  }
}

final _Huffman _fixedLiterals = _Huffman(
    Uint8List.fromList(List.generate(288, fixedLiteralLength)), 0, 288, 10);
final _Huffman _fixedDistances =
    _Huffman(Uint8List(32)..fillRange(0, 32, 5), 0, 32, 9);

Uint8List inflate(Uint8List input, int start, int end, int size) {
  final inflater = _Inflater(input, start, end, size);
  inflater.run();
  return inflater.output;
}

final class _Inflater {
  _Inflater(this.input, this.position, this.end, this.size)
      : output = Uint8List(min(size, 8 * (end - position)) + _slack),
        data = ByteData.sublistView(input);

  final Uint8List input;
  final ByteData data;
  final int end;
  final int size;
  int position;
  int buffer = 0;
  int available = 0;
  Uint8List output;
  int written = 0;

  void fill() {
    while (available <= _bufferedBits) {
      if (position < end) {
        buffer |= input[position] << available;
      }
      position++;
      available += 8;
    }
  }

  int take(int bits) {
    if (available < bits) {
      fill();
    }
    final x = buffer & ((1 << bits) - 1);
    buffer >>>= bits;
    available -= bits;
    return x;
  }

  void checkInput() {
    if (position - (available >> 3) > end) {
      throw _invalid;
    }
  }

  void grow(int needed) {
    if (needed > size) {
      throw _invalid;
    }
    final capacity = min(size, max(needed, 2 * output.length)) + _slack;
    if (capacity > output.length) {
      output = Uint8List(capacity)..setRange(0, written, output);
    }
  }

  void run() {
    var isLast = false;
    while (!isLast) {
      isLast = take(1) == 1;
      final mode = take(2);
      checkInput();
      switch (mode) {
        case 0:
          stored();
        case 1:
          block(_fixedLiterals, _fixedDistances);
        case 2:
          dynamicBlock();
        default:
          throw _invalid;
      }
      checkInput();
    }
    if (written != size || position - (available >> 3) != end) {
      throw _invalid;
    }
  }

  void stored() {
    position -= available >> 3;
    buffer = 0;
    available = 0;
    if (end - position < 4) {
      throw _invalid;
    }
    final n = input[position] | input[position + 1] << 8;
    final check = input[position + 2] | input[position + 3] << 8;
    position += 4;
    if (n ^ check != 0xffff || n > end - position) {
      throw _invalid;
    }
    if (written + n > output.length - _slack) {
      grow(written + n);
    }
    output.setRange(written, written + n, input, position);
    written += n;
    position += n;
  }

  void dynamicBlock() {
    final literals = take(5) + 257;
    final distances = take(5) + 1;
    final codes = take(4) + 4;
    if (literals > 286 || distances > 30) {
      throw _invalid;
    }
    final codeLengths = Uint8List(19);
    for (var i = 0; i < codes; i++) {
      codeLengths[codeLengthOrder[i]] = take(3);
    }
    checkInput();
    final table = _Huffman(codeLengths, 0, 19, 7, isLengthCode: true);
    final total = literals + distances;
    final lengths = Uint8List(total);
    for (var i = 0; i < total;) {
      if (available < 16) {
        fill();
      }
      final entry = table.root[buffer & 127];
      if (entry == 0) {
        throw _invalid;
      }
      take(entry & 15);
      final symbol = entry >> 4;
      if (symbol < 16) {
        lengths[i++] = symbol;
        continue;
      }
      if (symbol == 16 && i == 0) {
        throw _invalid;
      }
      final value = symbol == 16 ? lengths[i - 1] : 0;
      final repeat = switch (symbol) {
        16 => 3 + take(2),
        17 => 3 + take(3),
        _ => 11 + take(7),
      };
      if (i + repeat > total) {
        throw _invalid;
      }
      lengths.fillRange(i, i += repeat, value);
    }
    checkInput();
    if (lengths[256] == 0) {
      throw _invalid;
    }
    block(_Huffman(lengths, 0, literals, 10),
        _Huffman(lengths, literals, total, 9));
  }

  void block(_Huffman literals, _Huffman distances) {
    final input = this.input;
    final data = this.data;
    final end = this.end;
    final fastEnd = end - 8;
    final literalRoot = literals.root;
    final distanceRoot = distances.root;
    final lengthBases = lengthBase;
    final lengthExtras = lengthExtra;
    final distanceBases = distanceBase;
    final distanceExtras = distanceExtra;
    var out = output;
    var limit = out.length - _slack;
    var p = position;
    var bits = buffer;
    var n = available;
    var q = written;
    while (true) {
      if (n < 48) {
        if (!isJavaScript && p <= fastEnd) {
          bits |= data.getUint64(p, Endian.little) << n;
          p += (63 - n) >> 3;
          n |= 56;
        } else if (n <= _bufferedBits) {
          do {
            if (p < end) {
              bits |= input[p] << n;
            } else if (p - (n >> 3) > end) {
              throw _invalid;
            }
            p++;
            n += 8;
          } while (n <= _bufferedBits);
        }
      }
      var entry = literalRoot[bits & 1023];
      if (entry == 0) {
        entry = literals.slow(bits);
      }
      bits >>>= entry & 15;
      n -= entry & 15;
      var symbol = entry >> 4;
      if (symbol < 256) {
        if (q >= limit) {
          written = q;
          grow(q + 1);
          out = output;
          limit = out.length - _slack;
        }
        out[q++] = symbol;
        continue;
      }
      if (symbol == 256) {
        break;
      }
      symbol -= 257;
      if (symbol > 28) {
        throw _invalid;
      }
      var extra = lengthExtras[symbol];
      final length = lengthBases[symbol] + (bits & ((1 << extra) - 1));
      bits >>>= extra;
      n -= extra;
      if (isJavaScript) {
        for (; n <= _bufferedBits; p++, n += 8) {
          if (p < end) {
            bits |= input[p] << n;
          }
        }
      }
      entry = distanceRoot[bits & 511];
      if (entry == 0) {
        entry = distances.slow(bits);
      }
      bits >>>= entry & 15;
      n -= entry & 15;
      symbol = entry >> 4;
      if (symbol > 29) {
        throw _invalid;
      }
      extra = distanceExtras[symbol];
      if (isJavaScript) {
        for (; n <= _bufferedBits; p++, n += 8) {
          if (p < end) {
            bits |= input[p] << n;
          }
        }
      }
      final distance = distanceBases[symbol] + (bits & ((1 << extra) - 1));
      bits >>>= extra;
      n -= extra;
      final stop = q + length;
      if (distance > q) {
        throw _invalid;
      }
      if (stop > limit) {
        written = q;
        grow(stop);
        out = output;
        limit = out.length - _slack;
      }
      if (distance >= length && length > 32) {
        out.setRange(q, stop, out, q - distance);
        q = stop;
      } else {
        for (var from = q - distance; q < stop;) {
          out[q++] = out[from++];
        }
      }
    }
    position = p;
    buffer = bits;
    available = n;
    written = q;
  }
}
