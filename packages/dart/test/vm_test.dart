@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:rojson/rojson.dart';
import 'package:rojson/src/crc32.dart';
import 'package:test/test.dart';

import 'support/collisions.dart';

void main() {
  test('large objects keep working in another isolate', () async {
    final bytes = rojson.encode({for (var i = 0; i < 5000; i++) 'k$i': i});
    final value =
        await Isolate.run(() => rojson.decode(bytes)) as Map<String, dynamic>;
    expect(value['k4321'], 4321);
    value['new'] = 1;
    expect(value, hasLength(5001));
    final sent = await Isolate.run(() => value['k77']);
    expect(sent, 77);
  });

  test('names chosen to collide do not degrade', () {
    final names = collidingNames(16);
    expect({for (final name in names) name.hashCode}, hasLength(1));
    final watch = Stopwatch()..start();
    void check(String step) {
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)), reason: step);
      watch.reset();
    }

    final rows = [
      for (final name in names) {name: 1},
    ];
    final bytes = rojson.encode(rows);
    check('encode rows');
    expect(rojson.decode(bytes), hasLength(names.length));
    check('decode rows');
    final texts = rojson.encode([...names, ...names, ...names]);
    check('encode texts');
    expect(rojson.decode(texts), hasLength(3 * names.length));
    check('decode texts');
    final fields = (BytesBuilder()
          ..add([0x52, 0x4f, 0x4a, 5, 13, names.length & 127 | 128])
          ..add([names.length >> 7 & 127 | 128, names.length >> 14]))
        .takeBytes();
    final keys = const RojsonCodec(compress: false).encode(names);
    final content = Uint8List.fromList([
      ...fields,
      ...keys.sublist(8, keys.length - 4),
      0,
    ]);
    final crc = crc32(content, content.length);
    final object = rojson.decode([
      ...content,
      for (var shift = 0; shift < 32; shift += 8) crc >>> shift & 0xff
    ]);
    expect(object, hasLength(names.length));
    check('decode one object');
    expect(rojson.decode(rojson.encode(object)), hasLength(names.length));
    check('encode one object');
  });
}
