import 'dart:collection';
import 'dart:math';

import 'format.dart';

const int _plainLimit = 64;

final class KeyedHash {
  KeyedHash._(this._k0, this._k1);

  factory KeyedHash.random() {
    final r = Random.secure();
    int word() => r.nextInt(0x100000000) << 32 | r.nextInt(0x100000000);
    return KeyedHash._(word(), word());
  }

  final int _k0;
  final int _k1;

  int of(String s) {
    var v0 = _k0 ^ (0x736f6d65 << 32 | 0x70736575);
    var v1 = _k1 ^ (0x646f7261 << 32 | 0x6e646f6d);
    var v2 = _k0 ^ (0x6c796765 << 32 | 0x6e657261);
    var v3 = _k1 ^ (0x74656462 << 32 | 0x79746573);
    final n = s.length;
    final words = n ~/ 4 + 1;
    for (var w = 0, i = 0; w < words + 3; w++) {
      var m = 0;
      if (w < words) {
        for (var shift = 0; shift < 64 && i < n; shift += 16, i++) {
          m |= s.codeUnitAt(i) << shift;
        }
        if (w == words - 1) {
          m |= n << 48;
        }
      } else if (w == words) {
        v2 ^= 0xff;
      }
      v3 ^= m;
      v0 += v1;
      v1 = (v1 << 13 | v1 >>> 51) ^ v0;
      v0 = v0 << 32 | v0 >>> 32;
      v2 += v3;
      v3 = (v3 << 16 | v3 >>> 48) ^ v2;
      v0 += v3;
      v3 = (v3 << 21 | v3 >>> 43) ^ v0;
      v2 += v1;
      v1 = (v1 << 17 | v1 >>> 47) ^ v2;
      v2 = v2 << 32 | v2 >>> 32;
      v0 ^= m;
    }
    return (v0 ^ v1 ^ v2 ^ v3) & 0x3fffffff;
  }
}

bool _same(String a, String b) => a == b;

final class NameTables {
  KeyedHash? _hash;

  bool _isPlain(int size) => isJavaScript || size <= _plainLimit;

  Map<String, V> map<V>(int size) {
    if (_isPlain(size)) {
      return <String, V>{};
    }
    final hash = _hash ??= KeyedHash.random();
    return LinkedHashMap<String, V>(equals: _same, hashCode: hash.of);
  }

  Map<String, V> grown<V>(Map<String, V> names) =>
      !isJavaScript && names.length == _plainLimit
          ? (map<V>(_plainLimit + 1)..addAll(names))
          : names;
}
