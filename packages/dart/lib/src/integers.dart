import 'dart:typed_data';

import 'format.dart';
import 'output.dart';

final BigInt int64Min = -(BigInt.one << 63);
final BigInt int64Max = (BigInt.one << 63) - BigInt.one;
final BigInt _mask32 = (BigInt.one << 32) - BigInt.one;

List<int> newIntegers(int n) =>
    isJavaScript ? List<int>.filled(n, 0) : Int64List(n);

const int _chunkDigits = isJavaScript ? 15 : 18;
final List<BigInt> _powers = [BigInt.from(10).pow(_chunkDigits)];

BigInt parseInteger(String s) {
  if (s.startsWith('-')) {
    return -_parseDigits(s, 1, s.length);
  }
  return _parseDigits(s, 0, s.length);
}

BigInt _parseDigits(String s, int start, int end) {
  final n = end - start;
  if (n <= _chunkDigits) {
    return BigInt.from(int.parse(s.substring(start, end)));
  }
  var level = 0;
  var low = _chunkDigits;
  while (2 * low < n) {
    low *= 2;
    level++;
  }
  while (_powers.length <= level) {
    _powers.add(_powers.last * _powers.last);
  }
  return _parseDigits(s, start, end - low) * _powers[level] +
      _parseDigits(s, end - low, end);
}

int _sizeWidth(Uint32List v) {
  var all = 0;
  for (var i = 0; i < v.length; i++) {
    all |= v[i];
  }
  return widthFor(all.bitLength);
}

int sizesLength(Uint32List v) {
  final n = v.length;
  if (n < 2) {
    return n == 0 ? 0 : varintSize(v[0]);
  }
  return 1 + packedSize(n, _sizeWidth(v));
}

void writeSizes(Uint32List v, Output out) {
  final n = v.length;
  if (n < 2) {
    if (n == 1) {
      out.varint(v[0]);
    }
    return;
  }
  final width = _sizeWidth(v);
  out.byte(width);
  if (width < 8) {
    _writeBits(v, width, out);
  } else {
    _writePlanes(v, width, out);
  }
}

void _writeBits(List<int> v, int width, Output out) {
  if (width == 0) {
    return;
  }
  final n = v.length;
  final size = packedSize(n, width);
  out.reserve(size);
  final b = out.bytes;
  var p = out.length;
  for (var i = 0; i < n; p++) {
    var x = 0;
    for (var shift = 0; shift < 8 && i < n; shift += width, i++) {
      x |= v[i] << shift;
    }
    b[p] = x;
  }
  out.length = p;
}

void _writePlanes(Uint32List v, int bits, Output out) {
  final n = v.length;
  out.reserve(n * (bits ~/ 8));
  final b = out.bytes;
  var p = out.length;
  for (var shift = 0; shift < bits; shift += 8) {
    for (var i = 0; i < n; i++) {
      b[p++] = v[i] >>> shift;
    }
  }
  out.length = p;
}

void writeFlags(Uint8List flags, Output out) => _writeBits(flags, 1, out);

void writeFloats(Float64List v, Output out) {
  final n = v.length;
  final data = ByteData(8 * n);
  for (var i = 0; i < n; i++) {
    data.setFloat64(8 * i, v[i], Endian.little);
  }
  final source = data.buffer.asUint8List();
  out.reserve(8 * n);
  final b = out.bytes;
  var p = out.length;
  for (var plane = 0; plane < 8; plane++) {
    for (var i = plane; i < source.length; i += 8) {
      b[p++] = source[i];
    }
  }
  out.length = p;
}

void writeIntegers(List<Object?> v, Output out) {
  if (isJavaScript) {
    _writeJavaScript(v, out);
  } else {
    _writeInt64(v as Int64List, out);
  }
}

int _unsignedBits(int x) => x < 0 ? 64 : x.bitLength;

int _zigzagSize(int x) => varintSize(x << 1 ^ x >> 63);

void _writeInt64(Int64List v, Output out) {
  final n = v.length;
  if (n < 2) {
    if (n == 1) {
      out.zigzag(v[0]);
    }
    return;
  }
  var previous = v[0];
  var low = previous;
  var high = previous;
  var stepLow = v[1] - previous;
  var stepHigh = stepLow;
  var overflow = 0;
  for (var i = 1; i < n; i++) {
    final x = v[i];
    if (x < low) {
      low = x;
    } else if (x > high) {
      high = x;
    }
    final step = x - previous;
    overflow |= (x ^ previous) & (x ^ step);
    if (step < stepLow) {
      stepLow = step;
    } else if (step > stepHigh) {
      stepHigh = step;
    }
    previous = x;
  }
  final width = widthFor(_unsignedBits(high - low));
  final stepWidth = widthFor(_unsignedBits(stepHigh - stepLow));
  final direct = _zigzagSize(low) + 1 + packedSize(n, width);
  final delta = _zigzagSize(v[0]) +
      _zigzagSize(stepLow) +
      (n == 2 ? 1 : 1 + packedSize(n - 1, stepWidth));
  if (overflow < 0 || delta >= direct) {
    out.byte(0);
    out.zigzag(low);
    out.byte(width);
    final u = Int64List(n);
    for (var i = 0; i < n; i++) {
      u[i] = v[i] - low;
    }
    _writeOffsets(u, width, out);
    return;
  }
  out.byte(1);
  out.zigzag(v[0]);
  out.zigzag(stepLow);
  if (n == 2) {
    out.varint(0);
    return;
  }
  out.byte(stepWidth);
  final u = Int64List(n - 1);
  for (var i = 1; i < n; i++) {
    u[i - 1] = v[i] - v[i - 1] - stepLow;
  }
  _writeOffsets(u, stepWidth, out);
}

void _writeOffsets(Int64List u, int width, Output out) {
  if (width < 8) {
    _writeBits(u, width, out);
    return;
  }
  final n = u.length;
  out.reserve(n * (width ~/ 8));
  final b = out.bytes;
  var p = out.length;
  for (var shift = 0; shift < width; shift += 8) {
    for (var i = 0; i < n; i++) {
      b[p++] = u[i] >>> shift;
    }
  }
  out.length = p;
}

BigInt _big(Object? x) => x is BigInt ? x : BigInt.from(x! as int);

bool _isNarrow(Object? x) => x is int && x.abs() < 0x4000000000000;

void _writeJavaScript(List<Object?> v, Output out) {
  final n = v.length;
  if (n < 2) {
    if (n == 1) {
      out.bigZigzag(_big(v[0]));
    }
    return;
  }
  final Output direct;
  final Output? delta;
  if (v.every(_isNarrow)) {
    final x = List<int>.generate(n, (i) => v[i]! as int);
    final steps = List<int>.generate(n - 1, (i) => x[i + 1] - x[i]);
    direct = _narrowOffsets(x, Output()..byte(0));
    delta = _narrowOffsets(
        steps,
        Output()
          ..byte(1)
          ..zigzag(x[0]));
  } else {
    final x = List<BigInt>.generate(n, (i) => _big(v[i]));
    final steps = List<BigInt>.generate(n - 1, (i) => x[i + 1] - x[i]);
    direct = _wideOffsets(x, Output()..byte(0));
    delta = steps.every((s) => s >= int64Min && s <= int64Max)
        ? _wideOffsets(
            steps,
            Output()
              ..byte(1)
              ..bigZigzag(x[0]))
        : null;
  }
  out.append(delta != null && delta.length < direct.length ? delta : direct);
}

Output _narrowOffsets(List<int> v, Output out) {
  final low = v.reduce((a, b) => a < b ? a : b);
  final lower = Uint32List(v.length);
  final upper = Uint32List(v.length);
  for (var i = 0; i < v.length; i++) {
    final x = v[i] - low;
    lower[i] = x % 0x100000000;
    upper[i] = x ~/ 0x100000000;
  }
  out.zigzag(low);
  return _writePairs(lower, upper, out);
}

Output _wideOffsets(List<BigInt> v, Output out) {
  final low = v.reduce((a, b) => a < b ? a : b);
  final lower = Uint32List(v.length);
  final upper = Uint32List(v.length);
  for (var i = 0; i < v.length; i++) {
    final x = v[i] - low;
    lower[i] = (x & _mask32).toInt();
    upper[i] = (x >> 32).toInt();
  }
  out.bigZigzag(low);
  return _writePairs(lower, upper, out);
}

Output _writePairs(Uint32List lower, Uint32List upper, Output out) {
  if (upper.every((x) => x == 0)) {
    writeSizes(lower, out);
  } else if (lower.length == 1) {
    out.bigVarint((BigInt.from(upper[0]) << 32) + BigInt.from(lower[0]));
  } else {
    out.byte(64);
    _writePlanes(lower, 32, out);
    _writePlanes(upper, 32, out);
  }
  return out;
}
