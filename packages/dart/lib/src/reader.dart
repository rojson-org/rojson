import 'dart:math';
import 'dart:typed_data';

import 'crc32.dart';
import 'dates.dart';
import 'exception.dart';
import 'format.dart';
import 'inflate.dart';
import 'integers.dart';
import 'names.dart';

const int _textual =
    1 << Tag.text | 1 << Tag.dictionary | 1 << Tag.date | 1 << Tag.uuid;
const int _scalar = 1 << Tag.integer |
    1 << Tag.float |
    1 << Tag.decimal |
    1 << Tag.text |
    1 << Tag.bigInteger |
    1 << Tag.date |
    1 << Tag.uuid |
    1 << Tag.bytes;
const int _dateFormats = 0xccef;
const int _largest = 0x7fffffef;
const int _mostValues = 50000000;
const int _wideInteger = 0x10000000000000;

const RojsonException _truncated = RojsonException('Truncated content');
const RojsonException _tooManyValues =
    RojsonException('Too many values: above the limit');
const RojsonException _outOfRange = RojsonException('Integer out of range');
const int _longName = 64;
const RojsonException _repeatedField = RojsonException('Repeated field');

const List<Object?> _skipped = [];

final class _Quota {
  _Quota(this.values, this.bytes);

  int values;
  int bytes;
  final NameTables tables = NameTables();
}

final class _Bits {
  _Bits(this._bytes, this._start);

  final Uint8List _bytes;
  final int _start;

  int operator [](int i) => _bytes[_start + (i >> 3)] >> (i & 7) & 1;

  int count(int n) {
    var total = 0;
    for (var i = 0; i < n; i++) {
      total += this[i];
    }
    return total;
  }
}

final class _FieldColumn {
  _FieldColumn(this.name, this.values, this.absent);

  final String name;
  final List<Object?> values;
  final _Bits? absent;
}

final class Reader {
  Reader._(this._bytes, this._position, this._end, this._quota,
      {bool isInflated = false, bool isSkipping = false})
      : _isInflated = isInflated,
        _isSkipping = isSkipping;

  Uint8List _bytes;
  int _position;
  int _end;
  final _Quota _quota;
  bool _isInflated;
  bool _isSkipping;

  static Object? document(Uint8List b,
      {Set<String>? fields, int? maxValues, int? maxBytes}) {
    final n = b.length;
    if (n < 3 || b[0] != magic[0] || b[1] != magic[1] || b[2] != magic[2]) {
      throw const RojsonException('Not ROJSON content');
    }
    if (n > 3 && b[3] == sequenceMark) {
      throw const RojsonException(
          'This content is a sequence: use RojsonSequenceDecoder');
    }
    if (n < 4 || b[3] & ~compressed != version) {
      throw const RojsonException('Unsupported version');
    }
    if (n < 9 ||
        crc32(b, n - 4) !=
            (b[n - 4] | b[n - 3] << 8 | b[n - 2] << 16 | b[n - 1] << 24)) {
      throw const RojsonException(
          'CRC mismatch: truncated or corrupted content');
    }
    final quota = _Quota(
      min(maxValues ?? min(_mostValues, 262144 + 8 * n), _largest),
      min(maxBytes ?? min(maxDocumentBytes, 16777216 + 64 * n), _largest),
    );
    final reader = Reader._(b, 4, n - 4, quota);
    if (b[3] & compressed != 0) {
      reader._inflate();
    }
    final value = reader._column(1, 0, fields, reader._byte())[0];
    reader._checkEnd();
    return value;
  }

  void _spend(int n) {
    if (n > _quota.values) {
      throw _tooManyValues;
    }
    _quota.values -= n;
  }

  void _spendName(String name, int uses) {
    if (name.length * 3 <= _longName) {
      return;
    }
    var size = 0;
    for (var i = 0; i < name.length; i++) {
      final unit = name.codeUnitAt(i);
      size += unit < 0x80
          ? 1
          : unit < 0x800 || unit & 0xf800 == 0xd800
              ? 2
              : 3;
    }
    if (size <= _longName) {
      return;
    }
    if (size * uses > _quota.bytes) {
      throw const RojsonException('Field names above the byte limit');
    }
    _quota.bytes -= size * uses;
  }

  int _skip(int n) {
    if (n < 0 || n > _end - _position) {
      throw _truncated;
    }
    final start = _position;
    _position += n;
    return start;
  }

  int _byte() {
    if (_position >= _end) {
      throw _truncated;
    }
    return _bytes[_position++];
  }

  int _varint() {
    var x = _byte();
    if (x < 128) {
      return x;
    }
    var value = x & 127;
    var factor = 128;
    for (var i = 1; i < 10; i++, factor *= 128) {
      x = _byte();
      if (i == 9 && x > 1) {
        break;
      }
      value += (x & 127) * factor;
      if (x < 128) {
        return value;
      }
    }
    throw const RojsonException('Varint above 64 bits');
  }

  int _size() {
    final n = _varint();
    if (n < 0) {
      throw const RojsonException('Size above the limit');
    }
    return n;
  }

  int _zigzag() {
    final x = _varint();
    return x >>> 1 ^ -(x & 1);
  }

  BigInt _bigVarint() {
    var value = BigInt.zero;
    final start = _position;
    _varint();
    for (var p = _position - 1; p >= start; p--) {
      value = value << 7 | BigInt.from(_bytes[p] & 127);
    }
    return value;
  }

  BigInt _bigZigzag() {
    final x = _bigVarint();
    return x.isEven ? x >> 1 : -(x + BigInt.one >> 1);
  }

  static Object _narrow(BigInt x) {
    if (!isJavaScript) {
      return x.isValidInt ? x.toInt() : x;
    }
    return x.bitLength <= 53 && x.toInt().abs() <= maxSafeInteger
        ? x.toInt()
        : x;
  }

  void _inflate() {
    final size = _size();
    if (size > _quota.bytes) {
      throw const RojsonException('Inflated content above the byte limit');
    }
    _quota.bytes -= size;
    if (size > 1032 * (_end - _position)) {
      throw const RojsonException('Invalid compressed block');
    }
    _bytes = inflate(_bytes, _position, _end, size);
    _position = 0;
    _end = size;
    _isInflated = true;
  }

  void _checkEnd() {
    if (_position != _end) {
      throw const RojsonException('Unexpected bytes at the end');
    }
  }

  void _checkText(int start, int end) {
    final b = _bytes;
    for (var p = start; p < end; p++) {
      if (b[p] >= 0x80) {
        _wideText(start, p, end);
        return;
      }
    }
  }

  String _text(int start, int end) {
    final b = _bytes;
    var p = start;
    while (p < end && b[p] < 0x80) {
      p++;
    }
    return p == end
        ? String.fromCharCodes(b, start, end)
        : _wideText(start, p, end);
  }

  String _wideText(int start, int ascii, int end) {
    final b = _bytes;
    final units = Uint16List(end - start);
    var n = 0;
    for (var p = start; p < ascii; p++) {
      units[n++] = b[p];
    }
    for (var p = ascii; p < end;) {
      final c = b[p++];
      if (c < 0x80) {
        units[n++] = c;
        continue;
      }
      final extra = c < 0xc2
          ? 0
          : c < 0xe0
              ? 1
              : c < 0xf0
                  ? 2
                  : c < 0xf5
                      ? 3
                      : 0;
      if (extra == 0 || extra > end - p) {
        throw const RojsonException('Invalid UTF-8');
      }
      var x = c & (0x3f >> extra);
      for (final stop = p + extra; p < stop; p++) {
        final next = b[p];
        if (next & 0xc0 != 0x80) {
          throw const RojsonException('Invalid UTF-8');
        }
        x = x << 6 | next & 0x3f;
      }
      if (extra == 1) {
        units[n++] = x;
      } else if (extra == 2) {
        if (x < 0x800 || x & 0xf800 == 0xd800) {
          throw const RojsonException('Invalid UTF-8');
        }
        units[n++] = x;
      } else {
        if (x < 0x10000 || x > 0x10ffff) {
          throw const RojsonException('Invalid UTF-8');
        }
        units[n++] = 0xd7c0 + (x >> 10);
        units[n++] = 0xdc00 | x & 0x3ff;
      }
    }
    return String.fromCharCodes(units, 0, n);
  }

  int _width() {
    final width = _byte();
    if (width > 64 || width & (width - 1) != 0) {
      throw RojsonException('Invalid width: $width');
    }
    return width;
  }

  void _unpackBits(int width, List<int> out) {
    final n = out.length;
    final b = _bytes;
    var p = _skip(packedSize(n, width));
    final mask = (1 << width) - 1;
    for (var i = 0; i < n;) {
      var x = b[p++];
      for (var k = 0; k < 8 && i < n; k += width, x >>= width) {
        out[i++] = x & mask;
      }
    }
  }

  void _unpackPlanes(int bits, Uint32List out) {
    final n = out.length;
    final b = _bytes;
    var p = _skip(n * (bits ~/ 8));
    for (var shift = 0; shift < bits; shift += 8) {
      for (var i = 0; i < n; i++) {
        out[i] |= b[p++] << shift;
      }
    }
  }

  Uint32List _sizes(int n, int limit, RojsonException error) {
    final out = Uint32List(n);
    if (n < 2) {
      if (n == 1) {
        final x = _varint();
        if (x < 0 || x > limit) {
          throw error;
        }
        out[0] = x;
      }
      return out;
    }
    final width = _width();
    if (width == 0) {
      return out;
    }
    if (width < 8) {
      _unpackBits(width, out);
    } else if (width < 64) {
      _unpackPlanes(width, out);
    } else {
      _unpackPlanes(32, out);
      for (var p = _skip(4 * n), end = p + 4 * n; p < end; p++) {
        if (_bytes[p] != 0) {
          throw error;
        }
      }
    }
    return out;
  }

  Uint32List _summedSizes(int n, int limit, RojsonException error) {
    final out = _sizes(n, limit, error);
    var sum = 0;
    for (var i = 0; i < n; i++) {
      sum += out[i];
      if (sum > limit) {
        throw error;
      }
    }
    return out;
  }

  Uint32List _indexes(int n, int bound) {
    const error = RojsonException('Index out of range');
    final out = _sizes(n, bound - 1, error);
    for (var i = 0; i < n; i++) {
      if (out[i] >= bound) {
        throw error;
      }
    }
    return out;
  }

  int _mode() {
    final mode = _byte();
    if (mode > 1) {
      throw RojsonException('Invalid integer mode: $mode');
    }
    return mode;
  }

  Int64List _int64(int n) {
    final out = Int64List(n);
    if (n < 2) {
      if (n == 1) {
        out[0] = _zigzag();
      }
      return out;
    }
    final mode = _mode();
    var value = 0;
    if (mode == 1) {
      out[0] = value = _zigzag();
    }
    final low = _zigzag();
    final count = n - mode;
    var width = 0;
    if (count == 1) {
      out[mode] = _varint();
      width = 64;
    } else {
      width = _width();
      if (width > 0 && width < 8) {
        _unpackBits(width, mode == 0 ? out : Int64List.sublistView(out, 1));
      } else if (width > 0) {
        final b = _bytes;
        var p = _skip(count * (width ~/ 8));
        for (var shift = 0; shift < width; shift += 8) {
          for (var i = mode; i < n; i++) {
            out[i] |= b[p++] << shift;
          }
        }
      }
    }
    if (width < 64 && low < _wideInteger && low > -_wideInteger) {
      if (mode == 0) {
        for (var i = 0; i < n; i++) {
          out[i] += low;
        }
        return out;
      }
      var overflow = 0;
      for (var i = 1; i < n; i++) {
        final step = out[i] + low;
        final next = value + step;
        overflow |= (value ^ next) & (step ^ next);
        out[i] = value = next;
      }
      if (overflow < 0) {
        throw _outOfRange;
      }
      return out;
    }
    for (var i = mode; i < n; i++) {
      final x = out[i];
      final next = value + low + x;
      final near =
          value.toDouble() + low + (x < 0 ? x + 18446744073709551616.0 : x);
      if ((near - next).abs() > 4611686018427387904.0) {
        throw _outOfRange;
      }
      out[i] = next;
      if (mode == 1) {
        value = next;
      }
    }
    return out;
  }

  List<Object?> _javaScriptIntegers(int n) {
    final out = List<Object?>.filled(n, null);
    if (n < 2) {
      if (n == 1) {
        out[0] = _narrow(_bigZigzag());
      }
      return out;
    }
    final mode = _mode();
    var bigValue = mode == 1 ? _bigZigzag() : BigInt.zero;
    final bigLow = _bigZigzag();
    final count = n - mode;
    final lower = Uint32List(count);
    final upper = Uint32List(count);
    if (count == 1) {
      final x = _bigVarint();
      lower[0] = x.toUnsigned(32).toInt();
      upper[0] = (x >> 32).toInt();
    } else {
      final width = _width();
      if (width > 0 && width < 8) {
        _unpackBits(width, lower);
      } else if (width > 0) {
        _unpackPlanes(width < 32 ? width : 32, lower);
        if (width == 64) {
          _unpackPlanes(32, upper);
        }
      }
    }
    if (mode == 1) {
      out[0] = _narrow(bigValue);
    }
    if (bigValue.bitLength < 53 &&
        bigLow.bitLength < 53 &&
        upper.every((x) => x < 0x100000)) {
      final low = bigLow.toInt();
      var value = bigValue.toInt();
      var i = 0;
      for (; i < count; i++) {
        final next =
            (mode == 1 ? value : 0) + (upper[i] * 0x100000000 + lower[i] + low);
        if (next.abs() > maxSafeInteger) {
          break;
        }
        out[i + mode] = value = next;
      }
      if (i == count) {
        return out;
      }
    }
    for (var i = 0; i < count; i++) {
      final next = bigValue +
          bigLow +
          (BigInt.from(upper[i]) << 32) +
          BigInt.from(lower[i]);
      if (next < int64Min || next > int64Max) {
        throw _outOfRange;
      }
      out[i + mode] = _narrow(next);
      if (mode == 1) {
        bigValue = next;
      }
    }
    return out;
  }

  List<Object?> _integers(int n) {
    if (isJavaScript) {
      return _javaScriptIntegers(n);
    }
    final v = _int64(n);
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = v[i];
    }
    return out;
  }

  List<Object?> _floats(int n) {
    final b = _bytes;
    var p = _skip(8 * n);
    if (_isSkipping) {
      return _skipped;
    }
    final data = Uint8List(8 * n);
    for (var plane = 0; plane < 8; plane++) {
      for (var i = plane; i < data.length; i += 8) {
        data[i] = b[p++];
      }
    }
    final view = ByteData.sublistView(data);
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = view.getFloat64(8 * i, Endian.little);
    }
    return out;
  }

  List<Object?> _decimals(int n) {
    final scale = _byte();
    if (scale > maxScale) {
      throw RojsonException('Invalid scale: $scale');
    }
    final power = powersOfTen[scale];
    if (isJavaScript) {
      final v = _javaScriptIntegers(n);
      for (var i = 0; i < n; i++) {
        final x = v[i];
        if (x is! int) {
          throw _outOfRange;
        }
        v[i] = x / power;
      }
      return v;
    }
    final v = _int64(n);
    for (var i = 0; i < n; i++) {
      if (v[i] > maxSafeInteger || v[i] < -maxSafeInteger) {
        throw _outOfRange;
      }
    }
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = v[i] / power;
    }
    return out;
  }

  Uint32List _spans(int n) {
    final out = Uint32List(2 * n);
    if (n > 1 && _position < _end && _bytes[_position] == zeroTerminated) {
      _position++;
      for (var i = 0; i < n; i++) {
        out[2 * i] = _position;
        out[2 * i + 1] = _untilZero();
      }
      return out;
    }
    final sizes = _summedSizes(n, _end - _position, _truncated);
    for (var i = 0; i < n; i++) {
      out[2 * i] = _skip(sizes[i]);
      out[2 * i + 1] = _position;
    }
    return out;
  }

  int _untilZero() {
    var p = _position;
    while (p < _end && _bytes[p] != 0) {
      p++;
    }
    if (p == _end) {
      throw _truncated;
    }
    _position = p + 1;
    return p;
  }

  List<Object?> _texts(int n) {
    final spans = _spans(n);
    if (_isSkipping) {
      for (var i = 0; i < n; i++) {
        _checkText(spans[2 * i], spans[2 * i + 1]);
      }
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = _text(spans[2 * i], spans[2 * i + 1]);
    }
    return out;
  }

  List<Object?> _byteValues(int n) {
    final sizes = _summedSizes(n, _end - _position, _truncated);
    final out = _isSkipping ? _skipped : List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final start = _skip(sizes[i]);
      if (!_isSkipping) {
        out[i] = _bytes.sublist(start, _position);
      }
    }
    return out;
  }

  List<Object?> _bigIntegers(int n) {
    final spans = _spans(n);
    for (var i = 0; i < n; i++) {
      if (!_isInteger(spans[2 * i], spans[2 * i + 1])) {
        throw const RojsonException('Invalid integer');
      }
    }
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = _narrow(parseInteger(_text(spans[2 * i], spans[2 * i + 1])));
    }
    return out;
  }

  bool _isInteger(int start, int end) {
    final b = _bytes;
    if (end - start == 1 && b[start] == 0x30) {
      return true;
    }
    if (end - start > maxDigits) {
      return false;
    }
    final first = start < end && b[start] == 0x2d ? start + 1 : start;
    if (first == end || b[first] == 0x30) {
      return false;
    }
    for (var p = first; p < end; p++) {
      if (b[p] ^ 0x30 > 9) {
        return false;
      }
    }
    return true;
  }

  List<Object?> _dates(int n) {
    final format = _byte();
    final start = _skip(_size());
    final offset = _text(start, _position);
    if (format > 15 || _dateFormats >> format & 1 == 0 || !isOffset(offset)) {
      throw const RojsonException('Invalid date format');
    }
    if (format == 0 && offset.isNotEmpty) {
      throw const RojsonException('Date without time has an offset');
    }
    final perDay = unitsPerDay[format & 3];
    final formatter = DateFormatter(format, offset);
    final out = _isSkipping ? _skipped : List<Object?>.filled(n, null);
    if (isJavaScript) {
      final v = _javaScriptIntegers(n);
      final bigPerDay = BigInt.from(perDay);
      for (var i = 0; i < n; i++) {
        final x = v[i];
        final int day;
        final int rest;
        if (x is BigInt) {
          final bigRest = x % bigPerDay;
          rest = bigRest.toInt();
          day = ((x - bigRest) ~/ bigPerDay).toInt();
        } else {
          rest = (x! as int) % perDay;
          day = ((x as int) - rest) ~/ perDay;
        }
        _checkDay(day);
        if (!_isSkipping) {
          out[i] = formatter.text(day, rest);
        }
      }
      return out;
    }
    final v = _int64(n);
    for (var i = 0; i < n; i++) {
      final x = v[i];
      final rest = x % perDay;
      final day = x < 0 && rest != 0 ? x ~/ perDay - 1 : x ~/ perDay;
      _checkDay(day);
      if (!_isSkipping) {
        out[i] = formatter.text(day, rest);
      }
    }
    return out;
  }

  static void _checkDay(int day) {
    if (day < firstDay || day > lastDay) {
      throw const RojsonException('Date out of range');
    }
  }

  static const String _hex = '0123456789abcdef';

  List<Object?> _uuids(int n) {
    var p = _skip(16 * n);
    if (_isSkipping) {
      return _skipped;
    }
    final b = _bytes;
    final digits = Uint8List(36);
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      for (var k = 0; k < 36;) {
        if (k == 8 || k == 13 || k == 18 || k == 23) {
          digits[k++] = 0x2d;
        }
        final x = b[p++];
        digits[k++] = _hex.codeUnitAt(x >> 4);
        digits[k++] = _hex.codeUnitAt(x & 15);
      }
      out[i] = String.fromCharCodes(digits);
    }
    return out;
  }

  List<Object?> _column(int n, int depth, Set<String>? fields, int tag) {
    if (depth > maxDepth) {
      throw const RojsonException(
          'Content nested more than $maxDepth levels deep');
    }
    _spend(n);
    if (tag & Tag.hasNulls == 0) {
      return _payload(tag, n, depth, fields);
    }
    final nulls = _Bits(_bytes, _skip(packedSize(n, 1)));
    final values =
        _payload(tag & ~Tag.hasNulls, n - nulls.count(n), depth, fields);
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0, k = 0; i < n; i++) {
      if (nulls[i] == 0) {
        out[i] = values[k++];
      }
    }
    return out;
  }

  List<Object?> _payload(int tag, int n, int depth, Set<String>? fields) {
    switch (tag) {
      case Tag.nothing:
        return _isSkipping ? _skipped : List<Object?>.filled(n, null);
      case Tag.integer:
        return _integers(n);
      case Tag.float:
        return _floats(n);
      case Tag.decimal:
        return _decimals(n);
      case Tag.text:
        return _texts(n);
      case Tag.dictionary:
        return _dictionary(n, depth);
      case Tag.boolean:
        final flags = _Bits(_bytes, _skip(packedSize(n, 1)));
        if (_isSkipping) {
          return _skipped;
        }
        final out = List<Object?>.filled(n, null);
        for (var i = 0; i < n; i++) {
          out[i] = flags[i] != 0;
        }
        return out;
      case Tag.list:
        return _lists(n, depth, fields);
      case Tag.object:
        return _objects(n, depth, fields);
      case Tag.mixed:
        return _mixed(n, depth, fields);
      case Tag.bigInteger:
        return _bigIntegers(n);
      case Tag.date:
        return _dates(n);
      case Tag.uuid:
        return _uuids(n);
      case Tag.map:
        return _maps(n, depth, fields);
      case Tag.bytes:
        return _byteValues(n);
      case Tag.records when n > 1:
        final out = _isSkipping ? _skipped : List<Object?>.filled(n, null);
        for (var i = 0; i < n; i++) {
          final record = _objects(1, depth, fields);
          if (!_isSkipping) {
            out[i] = record[0];
          }
        }
        return out;
      default:
        throw RojsonException('Unknown type: $tag');
    }
  }

  List<Object?> _dictionary(int n, int depth) {
    final count = _size();
    if (count > n) {
      throw const RojsonException('Dictionary larger than its column');
    }
    _spend(count);
    final tag = _byte();
    if (tag > 15 || _scalar >> tag & 1 == 0) {
      throw const RojsonException('Dictionaries hold only simple values');
    }
    final values = _payload(tag, count, depth, null);
    final indexes = _indexes(n, count);
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      out[i] = values[indexes[i]];
    }
    return out;
  }

  List<Object?> _lists(int n, int depth, Set<String>? fields) {
    final sizes = _summedSizes(n, _quota.values, _tooManyValues);
    var total = 0;
    for (var i = 0; i < n; i++) {
      total += sizes[i];
    }
    final items = _column(total, depth + 1, fields, _byte());
    if (_isSkipping) {
      return _skipped;
    }
    final out = List<Object?>.filled(n, null);
    var start = 0;
    for (var i = 0; i < n; i++) {
      out[i] = items.sublist(start, start += sizes[i]);
    }
    return out;
  }

  List<Object?> _mixed(int n, int depth, Set<String>? fields) {
    final count = _size();
    if (count > n) {
      throw const RojsonException('Too many types in a mixed column');
    }
    final indexes = _indexes(n, count);
    final sizes = Uint32List(count);
    for (var i = 0; i < n; i++) {
      sizes[indexes[i]]++;
    }
    final parts = <List<Object?>>[];
    for (var i = 0; i < count; i++) {
      parts.add(_column(sizes[i], depth + 1, fields, _byte()));
    }
    if (_isSkipping) {
      return _skipped;
    }
    final next = Uint32List(count);
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final k = indexes[i];
      out[i] = parts[k][next[k]++];
    }
    return out;
  }

  List<Object?> _maps(int n, int depth, Set<String>? fields) {
    final sizes = _summedSizes(n, _quota.values, _tooManyValues);
    var total = 0;
    for (var i = 0; i < n; i++) {
      total += sizes[i];
    }
    _spend(total);
    final tag = _byte();
    if (tag > 15 || _textual >> tag & 1 == 0) {
      throw const RojsonException('Field names must be text');
    }
    final wasSkipping = _isSkipping;
    _isSkipping = false;
    final names = _payload(tag, total, depth, null);
    _isSkipping = wasSkipping;
    final values = _column(total, depth + 1, null, _byte());
    final out = List<Object?>.filled(n, null);
    var k = 0;
    for (var i = 0; i < n; i++) {
      final size = sizes[i];
      final map = _quota.tables.map<dynamic>(size);
      for (final end = k + size; k < end; k++) {
        final name = names[k];
        if (name is! String) {
          throw const RojsonException('Field names must be text');
        }
        _spendName(name, 1);
        map[name] = _isSkipping ? null : values[k];
      }
      if (map.length != size) {
        throw _repeatedField;
      }
      if (fields != null) {
        map.removeWhere((name, _) => !fields.contains(name));
      }
      out[i] = map;
    }
    return out;
  }

  List<Object?> _objects(int n, int depth, Set<String>? fields) {
    final columns = <_FieldColumn>[];
    if (n == 1) {
      _recordFields(columns, depth, fields);
    } else {
      _columnFields(columns, n, depth, fields);
    }
    return _isSkipping ? _skipped : _assemble(columns, n);
  }

  void _columnFields(
      List<_FieldColumn> columns, int n, int depth, Set<String>? fields) {
    var seen = <String, bool>{};
    final count = _size();
    _spend(count);
    for (var left = count; left > 0; left--) {
      final start = _skip(_size());
      final name = _text(start, _position);
      seen = _checkName(seen, name);
      _field(columns, name, _byte(), n, depth, fields);
    }
  }

  void _recordFields(
      List<_FieldColumn> columns, int depth, Set<String>? fields) {
    var seen = <String, bool>{};
    while (true) {
      final start = _position;
      while (_position < _end && _bytes[_position] >= 0x20) {
        _position++;
      }
      final name = _text(start, _position);
      var tag = _byte();
      if (tag == Tag.recordEnd) {
        if (name.isNotEmpty) {
          throw const RojsonException('Field name without a value');
        }
        return;
      }
      if (tag == Tag.recordBlock) {
        tag = _byte();
        if (tag >= Tag.recordBlock) {
          throw RojsonException('Unknown type: $tag');
        }
        tag |= Tag.hasSize | compressed;
      } else if (tag & Tag.recordSize != 0) {
        tag = tag & ~Tag.recordSize | Tag.hasSize;
      }
      seen = _checkName(seen, name);
      _field(columns, name, tag, 1, depth, fields);
    }
  }

  Map<String, bool> _checkName(Map<String, bool> seen, String name) {
    if (seen.containsKey(name)) {
      throw _repeatedField;
    }
    return _quota.tables.grown(seen)..[name] = true;
  }

  void _field(List<_FieldColumn> columns, String name, int tag, int n,
      int depth, Set<String>? fields) {
    if (n > 1) {
      _spendName(name, n);
    }
    final isWanted = fields == null || fields.contains(name);
    final _FieldColumn column;
    if (tag & Tag.hasSize != 0) {
      final start = _skip(_size());
      if (!isWanted) {
        return;
      }
      final reader = Reader._(_bytes, start, _position, _quota,
          isInflated: _isInflated, isSkipping: _isSkipping);
      if (tag & compressed != 0) {
        if (_isInflated) {
          throw const RojsonException('Compressed block inside another');
        }
        reader._inflate();
      }
      column = reader._fieldColumn(name, tag, n, depth);
      reader._checkEnd();
    } else if (tag & compressed != 0) {
      throw const RojsonException('Compressed block without a size');
    } else if (n == 1 && tag == Tag.text) {
      _spend(1);
      final start = _position;
      final end = _untilZero();
      if (_isSkipping || !isWanted) {
        _checkText(start, end);
        return;
      }
      column = _FieldColumn(name, [_text(start, end)], null);
    } else {
      final wasSkipping = _isSkipping;
      _isSkipping = wasSkipping || !isWanted;
      column = _fieldColumn(name, tag, n, depth);
      _isSkipping = wasSkipping;
    }
    if (isWanted && !_isSkipping) {
      columns.add(column);
    }
  }

  _FieldColumn _fieldColumn(String name, int tag, int n, int depth) {
    final plain = tag & ~(Tag.hasAbsent | Tag.hasSize | compressed);
    if (tag & Tag.hasAbsent == 0) {
      return _FieldColumn(name, _column(n, depth + 1, null, plain), null);
    }
    final size = packedSize(n, 1);
    _spend(size);
    final absent = _Bits(_bytes, _skip(size));
    final values = _column(n - absent.count(n), depth + 1, null, plain);
    return _FieldColumn(name, values, absent);
  }

  List<Object?> _assemble(List<_FieldColumn> columns, int n) {
    final width = columns.length;
    final next = Uint32List(width);
    final out = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final map = _quota.tables.map<dynamic>(width);
      for (var c = 0; c < width; c++) {
        final column = columns[c];
        final absent = column.absent;
        if (absent == null) {
          map[column.name] = column.values[i];
        } else if (absent[i] == 0) {
          map[column.name] = column.values[next[c]++];
        }
      }
      out[i] = map;
    }
    return out;
  }
}
