import 'dart:convert';
import 'dart:typed_data';

import 'package:rojson/rojson.dart';

const bool isJavaScript = identical(0, 0.0);

Uint8List fromHex(String s) => Uint8List.fromList([
      for (var i = 0; i + 1 < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);

String toHex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Object? parseJson(String s) => _Parser(s).document();

String formatJson(Object? x) => switch (x) {
      Uint8List() => '{"\$bytes":"${toHex(x)}"}',
      BigInt() => '$x',
      double() when x.isNaN => r'{"$float":"NaN"}',
      double() when x.isInfinite => '{"\$float":"${x < 0 ? '-inf' : 'inf'}"}',
      num() when x is! int || isJavaScript && x.abs() > 9007199254740991 =>
        _formatDouble(x),
      List() => '[${x.map(formatJson).join(',')}]',
      Map() =>
        '{${x.entries.map((e) => '${jsonEncode(e.key)}:${formatJson(e.value)}').join(',')}}',
      _ => jsonEncode(x),
    };

String _formatDouble(num x) {
  final s = '$x';
  return isJavaScript && x is int && !s.contains('e') ? '$s.0' : s;
}

bool isSame(Object? a, Object? b) {
  if (a is Uint8List || b is Uint8List) {
    return a is Uint8List && b is Uint8List && toHex(a) == toHex(b);
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => isSame(a[i], b[i]));
  }
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && isSame(a[k], b[k]));
  }
  if (a is double && b is double) {
    return a.isNaN ? b.isNaN : a == b && a.isNegative == b.isNegative;
  }
  return a.runtimeType == b.runtimeType && a == b;
}

String answer(String mode, String line) {
  if (mode != 'read') {
    return toHex(
        RojsonCodec(compress: mode == 'write').encode(parseJson(line)));
  }
  try {
    return formatJson(rojson.decode(fromHex(line)));
  } on RojsonException {
    return 'ERROR';
  }
}

final class _Parser {
  _Parser(this._s);

  static final RegExp _number = RegExp(r'-?\d+(\.\d+)?([eE][+-]?\d+)?');
  static final RegExp _text = RegExp(r'"(?:[^"\\]|\\.)*"');
  static final RegExp _space = RegExp(r'\s*');

  final String _s;
  int _p = 0;

  Object? document() {
    final x = _value();
    _skipSpace();
    if (_p != _s.length) {
      throw FormatException('Unexpected text', _s, _p);
    }
    return x;
  }

  void _skipSpace() => _p = _space.matchAsPrefix(_s, _p)!.end;

  String _peek() {
    _skipSpace();
    return _s[_p];
  }

  bool _accept(String c) {
    final found = _peek() == c;
    _p += found ? 1 : 0;
    return found;
  }

  Object? _word(String word, Object? value) {
    if (!_s.startsWith(word, _p)) {
      throw FormatException('Unexpected text', _s, _p);
    }
    _p += word.length;
    return value;
  }

  String _string() {
    _skipSpace();
    final match = _text.matchAsPrefix(_s, _p)!;
    _p = match.end;
    return jsonDecode(match[0]!) as String;
  }

  Object? _value() {
    switch (_peek()) {
      case 'n':
        return _word('null', null);
      case 't':
        return _word('true', true);
      case 'f':
        return _word('false', false);
      case '"':
        return _string();
      case '[':
        _p++;
        final out = <dynamic>[];
        if (_accept(']')) {
          return out;
        }
        do {
          out.add(_value());
        } while (_accept(','));
        _p++;
        return out;
      case '{':
        _p++;
        return _object();
      default:
        final match = _number.matchAsPrefix(_s, _p)!;
        _p = match.end;
        if (match[1] != null || match[2] != null) {
          return double.parse(match[0]!);
        }
        final x = BigInt.parse(match[0]!);
        return (isJavaScript ? x.abs().bitLength <= 53 : x.isValidInt)
            ? x.toInt()
            : x;
    }
  }

  Object? _object() {
    final out = <String, dynamic>{};
    if (_accept('}')) {
      return out;
    }
    do {
      final name = _string();
      _accept(':');
      out[name] = _value();
    } while (_accept(','));
    _p++;
    if (out.length == 1) {
      final marked = out.values.first;
      if (out.keys.first == r'$bytes') {
        return fromHex(marked as String);
      }
      if (out.keys.first == r'$float') {
        return switch (marked) {
          'NaN' => double.nan,
          'inf' => double.infinity,
          _ => double.negativeInfinity,
        };
      }
    }
    return out;
  }
}
