import 'dart:typed_data';

import 'format.dart';

const int _sample = 1024;

final class Dictionary {
  Dictionary._(this.rows, this.indexes);

  final List<int> rows;
  final Uint32List indexes;

  static Dictionary? of(
      int n, int Function(int) hashAt, bool Function(int, int) same) {
    if (n < 2) {
      return null;
    }
    var size = 16;
    while (size < n) {
      size *= 2;
    }
    final slots = Int32List(size);
    final hashes = Uint32List(n ~/ 2 + 1);
    final indexes = Uint32List(n);
    final rows = <int>[];
    final mask = size - 1;
    var budget = 8 * n + _sample;
    for (var i = 0; i < n; i++) {
      final hash = hashAt(i) & 0xffffffff;
      var slot = (hash ^ hash >>> 7 ^ hash >>> 17) & mask;
      while (true) {
        final k = slots[slot] - 1;
        if (k < 0) {
          if (2 * (rows.length + 1) > n ||
              rows.length == _sample && i == _sample) {
            return null;
          }
          slots[slot] = rows.length + 1;
          hashes[rows.length] = hash;
          indexes[i] = rows.length;
          rows.add(i);
          break;
        }
        if (hashes[k] == hash && same(rows[k], i)) {
          indexes[i] = k;
          break;
        }
        if (--budget < 0) {
          return null;
        }
        slot = (slot + 1) & mask;
      }
    }
    return Dictionary._(rows, indexes);
  }

  static Dictionary? ofTexts(List<Object?> v) => of(v.length,
      (i) => v[i].hashCode, (a, b) => identical(v[a], v[b]) || v[a] == v[b]);

  static Dictionary? ofIntegers(List<Object?> v) {
    if (isJavaScript) {
      return v.every((x) => x is int)
          ? of(v.length, (i) => v[i]! as int, (a, b) => v[a] == v[b])
          : null;
    }
    final x = v as Int64List;
    return of(x.length, (i) => x[i] ^ x[i] >>> 32, (a, b) => x[a] == x[b]);
  }

  static Dictionary? ofFloats(Float64List v) {
    final words = Uint32List.sublistView(v);
    return of(
        v.length,
        (i) => words[2 * i] ^ words[2 * i + 1],
        (a, b) =>
            words[2 * a] == words[2 * b] &&
            words[2 * a + 1] == words[2 * b + 1]);
  }

  static Dictionary? ofBytes(List<Object?> v) => of(
      v.length,
      (i) => _hashOf(v[i]! as Uint8List),
      (a, b) => _areEqual(v[a]! as Uint8List, v[b]! as Uint8List));

  static int _hashOf(Uint8List b) {
    var hash = b.length;
    for (var i = 0; i < b.length; i++) {
      hash = (hash ^ b[i]) * 31 & 0x3fffffff;
    }
    return hash;
  }

  static bool _areEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  List<Object?> pick(List<Object?> v) => [for (final row in rows) v[row]];

  List<int> pickIntegers(List<int> v) {
    if (isJavaScript) {
      return [for (final row in rows) v[row]];
    }
    return Int64List.fromList([for (final row in rows) v[row]]);
  }

  Float64List pickFloats(Float64List v) =>
      Float64List.fromList([for (final row in rows) v[row]]);
}
