import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rojson/rojson.dart';

T _measure<T>(String name, T Function() run) {
  final times = <int>[];
  late T out;
  final total = Stopwatch()..start();
  while (times.length < 5 || total.elapsedMilliseconds < 1500) {
    final watch = Stopwatch()..start();
    out = run();
    times.add(watch.elapsedMicroseconds);
  }
  times.sort();
  final ms = (times.first / 1000).toStringAsFixed(1);
  final size = out is List<int> ? '${out.length} bytes' : '';
  stdout.writeln('${name.padRight(28)}${ms.padLeft(8)} ms  $size');
  return out;
}

void main(List<String> arguments) {
  final data = jsonDecode(File(arguments.first).readAsStringSync());
  final jsonCodec = json.fuse(utf8);
  final text = _measure('JSON encode', () => jsonCodec.encode(data));
  _measure('JSON decode', () => jsonCodec.decode(text));
  final zlibCodec = ZLibCodec(level: 6);
  final packed = _measure(
      'JSON + zlib encode', () => zlibCodec.encode(jsonCodec.encode(data)));
  _measure(
      'JSON + zlib decode', () => jsonCodec.decode(zlibCodec.decode(packed)));
  final Uint8List bytes = _measure('ROJSON encode', () => rojson.encode(data));
  _measure('ROJSON decode', () => rojson.decode(bytes));
  _measure('ROJSON decode, one field',
      () => rojson.decode(bytes, fields: ['total']));
  const open = RojsonCodec(compress: false);
  final plain = _measure('ROJSON open encode', () => open.encode(data));
  _measure('ROJSON open decode', () => open.decode(plain));
  _measure(
      'ROJSON open, one field', () => open.decode(plain, fields: ['total']));
}
