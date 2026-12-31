import 'dart:typed_data';

import 'crc32.dart';
import 'dates.dart';
import 'deflate_dart.dart' if (dart.library.io) 'deflate_io.dart';
import 'dictionary.dart';
import 'exception.dart';
import 'format.dart';
import 'integers.dart';
import 'names.dart';
import 'output.dart';

const int _minSized = 64;
const int _minSizedRecord = 1024;
const int _minZeroTerminated = 48;
const int _averageZeroTerminated = 6;
const int _maxTogether = 65536;
const int _minCompressed = 48;
const int _minBlock = 4096;
const int _averageBlock = 32768;
const int _checkDepthAfter = 1 << 22;

abstract final class _Kind {
  static const int nothing = 0;
  static const int integer = 1;
  static const int float = 2;
  static const int text = 3;
  static const int boolean = 4;
  static const int list = 5;
  static const int object = 6;
  static const int bytes = 7;
  static const int date = 8;
  static const int other = 9;
}

int _kindOf(Object? x) {
  if (x is String) {
    return _Kind.text;
  }
  if (x is num) {
    if (isJavaScript) {
      return x.abs() <= maxSafeInteger &&
              x % 1 == 0 &&
              !(x == 0 && x.isNegative)
          ? _Kind.integer
          : _Kind.float;
    }
    return x is int ? _Kind.integer : _Kind.float;
  }
  if (x == null) {
    return _Kind.nothing;
  }
  if (x is bool) {
    return _Kind.boolean;
  }
  if (x is Map) {
    return _Kind.object;
  }
  if (x is List) {
    return x is Uint8List ? _Kind.bytes : _Kind.list;
  }
  if (x is BigInt) {
    return _Kind.integer;
  }
  return x is DateTime ? _Kind.date : _Kind.other;
}

final class _Column {
  _Column(this.tag, this.rest);

  final int tag;
  final Output rest;
}

final class _Field {
  _Field(this.name, int capacity) : _values = List.filled(capacity, null);

  final String name;
  List<Object?> _values;
  List<int>? _rows;
  int count = 0;
  int lastRow = -1;

  List<Object?> get values {
    if (count < _values.length) {
      _values = List.filled(count, null)..setRange(0, count, _values);
    }
    return _values;
  }

  void add(int row, Object? value) {
    final known = _rows;
    if (known != null) {
      known.add(row);
    } else if (count != row) {
      _rows = [for (var i = 0; i < count; i++) i, row];
    }
    if (count == _values.length) {
      _values = List.filled(2 * count, null)..setRange(0, count, _values);
    }
    _values[count++] = value;
    lastRow = row;
  }

  Uint8List absent(int n) {
    final out = Uint8List(n);
    final known = _rows;
    if (known == null) {
      out.fillRange(count, n, 1);
      return out;
    }
    out.fillRange(0, n, 1);
    for (final row in known) {
      out[row] = 0;
    }
    return out;
  }
}

final class _Gatherer {
  _Gatherer(NameTables tables) : _tables = tables;

  final NameTables _tables;
  final List<_Field> fields = [];
  Map<String, int> _index = {};
  int row = 0;
  int total = 0;
  int _rowCount = 0;
  int _next = 0;
  bool hasControl = false;

  void gather(List<Object?> objects) {
    _rowCount = objects.length;
    final add = _add;
    for (row = 0; row < objects.length; row++) {
      _next = 0;
      (objects[row]! as Map<Object?, Object?>).forEach(add);
    }
  }

  void _add(Object? key, Object? value) {
    final name = _nameOf(key);
    total++;
    if (_next < fields.length) {
      final field = fields[_next];
      if (identical(field.name, name) || field.name == name) {
        _next++;
        _put(field, value);
        return;
      }
    }
    final known = _index[name];
    if (known != null) {
      _next = known + 1;
      _put(fields[known], value);
      return;
    }
    _index = _tables.grown(_index);
    _index[name] = fields.length;
    final field = _Field(name, row == 0 && fields.length < 256 ? _rowCount : 4);
    fields.add(field);
    _next = fields.length;
    hasControl = hasControl || _hasControl(name);
    field.add(row, value);
  }

  void _put(_Field field, Object? value) {
    if (field.lastRow == row) {
      throw RojsonException('Repeated field: ${field.name}');
    }
    field.add(row, value);
  }

  static bool _hasControl(String name) {
    for (var i = 0; i < name.length; i++) {
      if (name.codeUnitAt(i) < 0x20) {
        return true;
      }
    }
    return false;
  }
}

String _nameOf(Object? key) => key is String
    ? key
    : throw RojsonException('Object keys must be text, not ${key.runtimeType}');

final class Writer {
  Writer._(this._root, this._toEncodable);

  final Object? Function(dynamic)? _toEncodable;
  final NameTables _tables = NameTables();
  final Object? _root;
  bool _together = false;
  bool _isDepthChecked = false;
  int _values = 0;
  int _budget = _maxTogether;

  static Uint8List document(Object? value,
      {required bool compress, Object? Function(dynamic)? toEncodable}) {
    final writer = Writer._(value, toEncodable);
    if (compress) {
      writer._spend(value, 0);
      writer._together = writer._budget >= 0;
    }
    final column = writer._column([value], 0);
    final body = Output(column.rest.length + 1)
      ..byte(column.tag)
      ..append(column.rest);
    final out =
        compress && body.length >= _minCompressed ? _compress(body) : null;
    final result = out ?? _header(version, body.length + 8)
      ..appendRange(body.bytes, 0, out == null ? body.length : 0);
    final crc = crc32(result.bytes, result.length);
    for (var shift = 0; shift < 32; shift += 8) {
      result.byte(crc >>> shift & 0xff);
    }
    return result.take();
  }

  static Output _header(int version, int capacity) => Output(capacity)
    ..byte(magic[0])
    ..byte(magic[1])
    ..byte(magic[2])
    ..byte(version);

  static Output? _compress(Output body) {
    final blocks = body.blocks;
    final leaves = [
      for (final block in blocks)
        if (block.isLeaf) block,
    ];
    var total = 0;
    for (final leaf in leaves) {
      total += leaf.end - leaf.start;
    }
    if (body.length >= _maxTogether &&
        leaves.length > 1 &&
        total >= body.length ~/ 8 * 7 &&
        total >= leaves.length * _averageBlock) {
      blocks.sort((a, b) => a.tag - b.tag);
      final out = _header(version, body.length ~/ 3 + 64);
      _Rebuilder(body.bytes, blocks).copy(0, body.length, out);
      return out;
    }
    if (_isDense(body.bytes, 0, body.length)) {
      return null;
    }
    final out = _header(version | compressed, body.length ~/ 3 + 64)
      ..varint(body.length);
    deflate(body.bytes, 0, body.length, 6, out);
    return out.length < body.length + 4 ? out : null;
  }

  static bool _isDense(Uint8List b, int start, int end) {
    final size = end - start;
    if (size < 65536) {
      return false;
    }
    bool resists(int from, int length) {
      final out = Output(length + 64);
      deflate(b, from, from + length, 6, out);
      return out.length >= 0.99 * length;
    }

    for (var i = 0; i < 5; i++) {
      if (!resists(start + (size - 8192) ~/ 4 * i, 8192)) {
        return false;
      }
    }
    return resists(start + (size - 32768) ~/ 2, 32768);
  }

  Object? _simplify(Object? x) {
    if (_kindOf(x) != _Kind.other) {
      return x;
    }
    final convert = _toEncodable;
    final Object? out;
    try {
      out = convert != null ? convert(x) : (x as dynamic).toJson();
    } on RojsonException {
      rethrow;
    } catch (error, stack) {
      Error.throwWithStackTrace(
          RojsonException(
              'Cannot encode an object of type ${x.runtimeType}: $error'),
          stack);
    }
    if (_kindOf(out) == _Kind.other) {
      throw RojsonException(
          'Cannot encode an object of type ${out.runtimeType}');
    }
    return out;
  }

  static Never _tooDeep() => throw const RojsonException(
      'Data nested more than $maxDepth levels deep');

  void _spend(Object? raw, int depth) {
    final x = _simplify(raw);
    if (x is String) {
      _budget -= x.length;
      return;
    }
    if (x is Uint8List) {
      _budget -= x.length;
      return;
    }
    _budget--;
    if (x is! Map && x is! List) {
      return;
    }
    if (depth >= maxDepth) {
      _tooDeep();
    }
    for (final y in x is Map ? x.values : x as List) {
      if (_budget < 0) {
        return;
      }
      _spend(y, depth + 1);
    }
  }

  void _checkDepth(Object? raw, int depth) {
    final x = _simplify(raw);
    if (x is Uint8List || (x is! Map && x is! List)) {
      return;
    }
    if (depth >= maxDepth) {
      _tooDeep();
    }
    for (final y in x is Map ? x.values : x as List) {
      _checkDepth(y, depth + 1);
    }
  }

  _Column _column(List<Object?> raw, int depth) {
    if (depth > maxDepth) {
      _tooDeep();
    }
    final n = raw.length;
    _values += n;
    if (_values > _checkDepthAfter && !_isDepthChecked) {
      _isDepthChecked = true;
      _checkDepth(_root, 0);
    }
    var values = raw;
    final kinds = Uint8List(n);
    var mask = 0;
    for (var i = 0; i < n; i++) {
      var kind = _kindOf(raw[i]);
      if (kind == _Kind.other) {
        final x = _simplify(raw[i]);
        if (identical(values, raw)) {
          values = [...raw];
        }
        values[i] = x;
        kind = _kindOf(x);
      }
      kinds[i] = kind;
      mask |= 1 << kind;
    }
    if (mask & 1 << _Kind.date != 0) {
      values = _formatDates(values, kinds);
      mask = mask & ~(1 << _Kind.date) | 1 << _Kind.text;
    }
    const numbers = 1 << _Kind.integer | 1 << _Kind.float;
    if (isJavaScript &&
        mask & numbers == numbers &&
        !values.any((x) => x is BigInt)) {
      for (var i = 0; i < n; i++) {
        if (kinds[i] == _Kind.integer) {
          kinds[i] = _Kind.float;
        }
      }
      mask &= ~(1 << _Kind.integer);
    }
    if (mask & ~1 == 0) {
      return _Column(Tag.nothing, Output(0));
    }
    if (mask & 1 == 0) {
      return _payload(values, kinds, mask, depth);
    }
    final nulls = Uint8List(n);
    var count = 0;
    for (var i = 0; i < n; i++) {
      if (kinds[i] == _Kind.nothing) {
        nulls[i] = 1;
      } else {
        count++;
      }
    }
    final present = List<Object?>.filled(count, null);
    final presentKinds = Uint8List(count);
    for (var i = 0, k = 0; i < n; i++) {
      if (nulls[i] == 0) {
        presentKinds[k] = kinds[i];
        present[k++] = values[i];
      }
    }
    final column = _payload(present, presentKinds, mask & ~1, depth);
    final rest = Output(column.rest.length + n ~/ 8 + 1);
    writeFlags(nulls, rest);
    return _Column(column.tag | Tag.hasNulls, rest..append(column.rest));
  }

  static List<Object?> _formatDates(List<Object?> raw, Uint8List kinds) {
    final values = [...raw];
    var hasMicroseconds = false;
    for (var i = 0; i < values.length; i++) {
      if (kinds[i] == _Kind.date) {
        hasMicroseconds =
            hasMicroseconds || (values[i]! as DateTime).microsecond != 0;
      }
    }
    for (var i = 0; i < values.length; i++) {
      if (kinds[i] == _Kind.date) {
        final date = values[i]! as DateTime;
        final text = date.toIso8601String();
        final end = text.length - (date.isUtc ? 1 : 0);
        values[i] = hasMicroseconds && date.microsecond == 0
            ? '${text.substring(0, end)}000${text.substring(end)}'
            : text;
        kinds[i] = _Kind.text;
      }
    }
    return values;
  }

  _Column _payload(List<Object?> v, Uint8List kinds, int mask, int depth) {
    if (mask & (mask - 1) != 0) {
      return _mixed(v, kinds, depth);
    }
    switch (kinds[0]) {
      case _Kind.integer:
        return _integers(v);
      case _Kind.float:
        return _floats(v);
      case _Kind.text:
        return _texts(v);
      case _Kind.boolean:
        final n = v.length;
        final flags = Uint8List(n);
        for (var i = 0; i < n; i++) {
          flags[i] = v[i]! as bool ? 1 : 0;
        }
        final out = Output(n ~/ 8 + 1);
        writeFlags(flags, out);
        return _Column(Tag.boolean, out);
      case _Kind.bytes:
        return _bytes(v);
      case _Kind.list:
        return _lists(v, depth);
      default:
        return _objects(v, depth);
    }
  }

  _Column _mixed(List<Object?> v, Uint8List kinds, int depth) {
    final order = List<int>.filled(16, -1);
    final parts = <List<Object?>>[];
    final indexes = Uint32List(v.length);
    for (var i = 0; i < v.length; i++) {
      final kind = kinds[i];
      if (order[kind] < 0) {
        order[kind] = parts.length;
        parts.add([]);
      }
      indexes[i] = order[kind];
      parts[order[kind]].add(v[i]);
    }
    final out = Output()..varint(parts.length);
    writeSizes(indexes, out);
    for (final part in parts) {
      final column = _column(part, depth + 1);
      out
        ..byte(column.tag)
        ..append(column.rest);
    }
    return _Column(Tag.mixed, out);
  }

  _Column _smaller(
      _Column plain, Dictionary? dictionary, _Column Function() unique) {
    if (dictionary == null) {
      return plain;
    }
    final distinct = unique();
    final out = Output(distinct.rest.length + 16)
      ..varint(dictionary.rows.length)
      ..byte(distinct.tag)
      ..append(distinct.rest);
    if (out.length + sizesLength(dictionary.indexes) >= plain.rest.length) {
      return plain;
    }
    writeSizes(dictionary.indexes, out);
    return _Column(Tag.dictionary, out);
  }

  _Column _integers(List<Object?> v) {
    final n = v.length;
    if (v.any((x) => x is BigInt)) {
      return _bigIntegers(v);
    }
    final List<int> x;
    if (isJavaScript) {
      x = List<int>.generate(n, (i) => v[i]! as int);
    } else {
      final native = Int64List(n);
      for (var i = 0; i < n; i++) {
        native[i] = v[i]! as int;
      }
      x = native;
    }
    _Column encode(List<int> x) {
      final out = Output();
      writeIntegers(x, out);
      return _Column(Tag.integer, out);
    }

    final plain = encode(x);
    if (plain.rest.length <= n) {
      return plain;
    }
    final dictionary = Dictionary.ofIntegers(x);
    return _smaller(
        plain, dictionary, () => encode(dictionary!.pickIntegers(x)));
  }

  _Column _bigIntegers(List<Object?> v) {
    final n = v.length;
    final fits = v.every(
        (x) => x is int || x is BigInt && x >= int64Min && x <= int64Max);
    if (fits && !isJavaScript) {
      return _integers([for (final x in v) x is BigInt ? x.toInt() : x]);
    }
    if (fits) {
      final out = Output();
      writeIntegers(v, out);
      return _Column(Tag.integer, out);
    }
    final texts = List<Object?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final x = v[i];
      if (x is BigInt && x.bitLength > 4 * maxDigits) {
        throw const RojsonException('Integer with more than $maxDigits digits');
      }
      final digits = x.toString();
      if (digits.length > maxDigits) {
        throw const RojsonException('Integer with more than $maxDigits digits');
      }
      texts[i] = digits;
    }
    return _plainTexts(texts, Dictionary.ofTexts(texts), Tag.bigInteger);
  }

  _Column _floats(List<Object?> v) {
    final n = v.length;
    final x = Float64List(n);
    for (var i = 0; i < n; i++) {
      x[i] = (v[i]! as num).toDouble();
    }
    final plain = _encodeFloats(x);
    if (plain.rest.length <= n) {
      return plain;
    }
    final dictionary = Dictionary.ofFloats(x);
    return _smaller(
        plain, dictionary, () => _encodeFloats(dictionary!.pickFloats(x)));
  }

  static _Column _encodeFloats(Float64List v) {
    final decimal = _decimal(v);
    if (decimal != null) {
      return _Column(Tag.decimal, decimal);
    }
    final out = Output(8 * v.length);
    writeFloats(v, out);
    return _Column(Tag.float, out);
  }

  static Output? _decimal(Float64List v) {
    final n = v.length;
    final scaled = newIntegers(n);
    for (var scale = 0; scale <= maxScale; scale++) {
      final power = powersOfTen[scale];
      var i = 0;
      for (; i < n; i++) {
        final x = v[i];
        final y = x * power;
        final size = y.abs();
        if (!(size <= maxSafeInteger) || (x == 0 && x.isNegative)) {
          return null;
        }
        final rounded = size < 0x10000000000000
            ? (y < 0 ? y - 0.5 : y + 0.5).toInt()
            : y.toInt();
        if (rounded / power != x) {
          break;
        }
        scaled[i] = rounded;
      }
      if (i == n) {
        final out = Output()..byte(scale);
        writeIntegers(scaled, out);
        return out;
      }
    }
    return null;
  }

  _Column _bytes(List<Object?> v) {
    final plain = _encodeBytes(v);
    if (plain.rest.length <= v.length) {
      return plain;
    }
    final dictionary = Dictionary.ofBytes(v);
    return _smaller(plain, dictionary, () => _encodeBytes(dictionary!.pick(v)));
  }

  static _Column _encodeBytes(List<Object?> v) {
    final sizes = Uint32List(v.length);
    var total = 0;
    for (var i = 0; i < v.length; i++) {
      final size = (v[i]! as Uint8List).length;
      if (size > 0x7fffffff) {
        throw const RojsonException('Bytes value too long');
      }
      sizes[i] = size;
      total += size;
    }
    final out = Output(total + 16);
    writeSizes(sizes, out);
    for (final x in v) {
      final b = x! as Uint8List;
      out.appendRange(b, 0, b.length);
    }
    return _Column(Tag.bytes, out);
  }

  _Column _texts(List<Object?> v) {
    final dictionary = Dictionary.ofTexts(v);
    final unique = dictionary == null ? v : dictionary.pick(v);
    final uuids = _uuids(unique);
    if (uuids != null) {
      if (dictionary == null) {
        return _Column(Tag.uuid, uuids);
      }
      return _smaller(_Column(Tag.uuid, _uuids(v)!), dictionary,
          () => _Column(Tag.uuid, uuids));
    }
    final dates = parseDates(unique);
    if (dates == null) {
      return _plainTexts(v, dictionary, Tag.text);
    }
    _Column encode(List<int> values) {
      final out = Output()
        ..byte(dates.format)
        ..varint(dates.offset.length)
        ..text(dates.offset);
      writeIntegers(values, out);
      return _Column(Tag.date, out);
    }

    if (dictionary == null) {
      return encode(dates.values);
    }
    final all = newIntegers(v.length);
    final indexes = dictionary.indexes;
    for (var i = 0; i < all.length; i++) {
      all[i] = dates.values[indexes[i]];
    }
    return _smaller(encode(all), dictionary, () => encode(dates.values));
  }

  static Output? _uuids(List<Object?> v) {
    if ((v[0]! as String).length != 36) {
      return null;
    }
    final out = Output(16 * v.length);
    final b = out.bytes;
    var p = 0;
    for (final x in v) {
      final s = x! as String;
      if (s.length != 36) {
        return null;
      }
      for (var i = 0; i < 36;) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
          if (s.codeUnitAt(i++) != 0x2d) {
            return null;
          }
        }
        final high = _hexDigit(s.codeUnitAt(i++));
        final low = _hexDigit(s.codeUnitAt(i++));
        if (high < 0 || low < 0) {
          return null;
        }
        b[p++] = high << 4 | low;
      }
    }
    return out..length = p;
  }

  static int _hexDigit(int c) => c >= 0x30 && c <= 0x39
      ? c - 0x30
      : c >= 0x61 && c <= 0x66
          ? c - 0x57
          : -1;

  _Column _plainTexts(List<Object?> v, Dictionary? dictionary, int tag) {
    final unique = dictionary == null ? v : dictionary.pick(v);
    final count = unique.length;
    final content = Output(8 * count);
    final sizes = Uint32List(count);
    for (var i = 0; i < count; i++) {
      final start = content.length;
      content.text(unique[i]! as String);
      sizes[i] = content.length - start;
    }
    final plain = _joinTexts(content, sizes);
    if (dictionary == null) {
      return _Column(tag, plain);
    }
    final n = v.length;
    final indexes = dictionary.indexes;
    final allSizes = Uint32List(n);
    var total = 0;
    for (var i = 0; i < n; i++) {
      total += allSizes[i] = sizes[indexes[i]];
    }
    final direct = _isZeroTerminated(content, n, total)
        ? 1 + total + n
        : sizesLength(allSizes) + total;
    final inDictionary =
        varintSize(count) + 1 + plain.length + sizesLength(indexes);
    if (inDictionary < direct) {
      final out = Output(inDictionary)
        ..varint(count)
        ..byte(tag)
        ..append(plain);
      writeSizes(indexes, out);
      return _Column(Tag.dictionary, out);
    }
    final starts = Uint32List(count + 1);
    for (var i = 0; i < count; i++) {
      starts[i + 1] = starts[i] + sizes[i];
    }
    final all = Output(total)..hasZero = content.hasZero;
    for (final k in indexes) {
      all.appendRange(content.bytes, starts[k], starts[k + 1]);
    }
    return _Column(tag, _joinTexts(all, allSizes));
  }

  bool _isZeroTerminated(Output content, int n, int total) =>
      _together &&
      n > 1 &&
      !content.hasZero &&
      total + n >= _minZeroTerminated &&
      total >= _averageZeroTerminated * n;

  Output _joinTexts(Output content, Uint32List sizes) {
    final n = sizes.length;
    if (!_isZeroTerminated(content, n, content.length)) {
      final out = Output(content.length + n + 16);
      writeSizes(sizes, out);
      return out..append(content);
    }
    final out = Output(content.length + n + 1)..byte(zeroTerminated);
    var start = 0;
    for (final size in sizes) {
      out
        ..appendRange(content.bytes, start, start += size)
        ..byte(0);
    }
    return out;
  }

  _Column _lists(List<Object?> v, int depth) {
    final n = v.length;
    final sizes = Uint32List(n);
    var total = 0;
    for (var i = 0; i < n; i++) {
      total += sizes[i] = (v[i]! as List<Object?>).length;
    }
    final items = List<Object?>.filled(total, null);
    for (var i = 0, k = 0; i < n; i++) {
      final list = v[i]! as List<Object?>;
      final size = sizes[i];
      for (var j = 0; j < size; j++) {
        items[k++] = list[j];
      }
    }
    final column = _column(items, depth + 1);
    final out = Output(column.rest.length + 16);
    writeSizes(sizes, out);
    out
      ..byte(column.tag)
      ..append(column.rest);
    return _Column(Tag.list, out);
  }

  _Column _objects(List<Object?> v, int depth) {
    final n = v.length;
    final gatherer = _Gatherer(_tables)..gather(v);
    final fields = gatherer.fields;
    final total = gatherer.total;
    if (_isBetterAsMap(fields, n, total) || (n == 1 && gatherer.hasControl)) {
      return _map(v, depth);
    }
    if (n == 1) {
      final out = Output();
      for (final field in fields) {
        _recordField(field.name, field.values[0], depth, out);
      }
      return _Column(Tag.object, out..byte(Tag.recordEnd));
    }
    if (n <= 16 &&
        total > 0 &&
        fields.length * n >= 2 * total &&
        !gatherer.hasControl) {
      final out = Output();
      for (final object in v) {
        (object! as Map<Object?, Object?>).forEach(
            (key, value) => _recordField(_nameOf(key), value, depth, out));
        out.byte(Tag.recordEnd);
      }
      return _Column(Tag.records, out);
    }
    final out = Output()..varint(fields.length);
    for (final field in fields) {
      final column = _column(field.values, depth + 1);
      var tag = column.tag;
      var rest = column.rest;
      if (field.count < n) {
        tag |= Tag.hasAbsent;
        rest = Output(rest.length + n ~/ 8 + 1);
        writeFlags(field.absent(n), rest);
        rest.append(column.rest);
      }
      _name(field.name, out);
      if (_together || rest.length < _minSized) {
        out
          ..byte(tag)
          ..append(rest);
      } else {
        _sized(tag | Tag.hasSize, rest, out, inRecord: false);
      }
    }
    return _Column(Tag.object, out);
  }

  static void _name(String name, Output out) {
    final utf8 = Output(3 * name.length)..text(name);
    out
      ..varint(utf8.length)
      ..append(utf8);
  }

  static void _sized(int tag, Output rest, Output out,
      {required bool inRecord}) {
    final at = out.length;
    out
      ..byte(tag)
      ..varint(rest.length);
    final start = out.length;
    out.append(rest);
    final isLeaf = rest.blocks.isEmpty;
    if (!isLeaf || rest.length >= _minBlock) {
      if (out.blocks.isEmpty) {
        out.blocks = [];
      }
      out.blocks.add(
          Block(at, start, out.length, isLeaf: isLeaf, inRecord: inRecord));
    }
  }

  _Column _map(List<Object?> v, int depth) {
    final names = <Object?>[];
    final values = <Object?>[];
    final sizes = Uint32List(v.length);
    for (var i = 0; i < v.length; i++) {
      final before = names.length;
      (v[i]! as Map<Object?, Object?>).forEach((key, value) {
        names.add(_nameOf(key));
        values.add(value);
      });
      sizes[i] = names.length - before;
    }
    final keys = _texts(names);
    final column = _column(values, depth + 1);
    final out = Output(keys.rest.length + column.rest.length + 16);
    writeSizes(sizes, out);
    out
      ..byte(keys.tag)
      ..append(keys.rest)
      ..byte(column.tag)
      ..append(column.rest);
    return _Column(Tag.map, out);
  }

  bool _isBetterAsMap(List<_Field> fields, int n, int total) {
    final k = fields.length;
    if (k <= 32) {
      return false;
    }
    if (k * n > 8 * total) {
      return true;
    }
    if (total >= 4 * k) {
      return false;
    }
    if (k > 1024) {
      return true;
    }
    var known = _Kind.nothing;
    for (final field in fields) {
      for (final value in field.values) {
        final kind = _kindOf(_simplify(value));
        if (kind == _Kind.nothing) {
          continue;
        }
        if (known != _Kind.nothing && known != kind) {
          return false;
        }
        known = kind;
      }
    }
    return true;
  }

  void _recordField(String name, Object? raw, int depth, Output out) {
    out.text(name);
    final x = _simplify(raw);
    final column = _column([x], depth + 1);
    if (column.tag == Tag.text) {
      final text = Output()
        ..text(x is DateTime ? x.toIso8601String() : x! as String);
      if ((_together || text.length < _minSizedRecord) && !text.hasZero) {
        out
          ..byte(Tag.text)
          ..append(text)
          ..byte(0);
        return;
      }
    }
    if (column.tag == Tag.text ||
        (!_together && column.rest.length >= _minSizedRecord)) {
      _sized(column.tag | Tag.recordSize, column.rest, out, inRecord: true);
    } else {
      out
        ..byte(column.tag)
        ..append(column.rest);
    }
  }
}

final class _Rebuilder {
  _Rebuilder(this.source, this.blocks);

  final Uint8List source;
  final List<Block> blocks;
  int _next = 0;

  void copy(int start, int end, Output out) {
    var p = start;
    while (_next < blocks.length && blocks[_next].tag < end) {
      final block = blocks[_next++];
      out.appendRange(source, p, block.tag);
      p = block.end;
      final tag = source[block.tag];
      if (!block.isLeaf) {
        final inner = Output(block.end - block.start);
        copy(block.start, block.end, inner);
        out
          ..byte(tag)
          ..varint(inner.length)
          ..append(inner);
        continue;
      }
      final size = block.end - block.start;
      final packed = Output(size ~/ 3 + 64)..varint(size);
      if (!Writer._isDense(source, block.start, block.end)) {
        deflate(source, block.start, block.end, 6, packed);
        if (packed.length < size) {
          if (block.inRecord) {
            out
              ..byte(Tag.recordBlock)
              ..byte(tag & ~Tag.recordSize);
          } else {
            out.byte(tag | compressed);
          }
          out
            ..varint(packed.length)
            ..append(packed);
          continue;
        }
      }
      out.appendRange(source, block.tag, block.end);
    }
    out.appendRange(source, p, end);
  }
}
