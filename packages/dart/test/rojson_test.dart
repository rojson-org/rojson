@TestOn('vm || node')
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:rojson/rojson.dart';
import 'package:rojson/src/crc32.dart';
import 'package:rojson/src/deflate_dart.dart' as portable;
import 'package:rojson/src/inflate.dart';
import 'package:rojson/src/output.dart';
import 'package:test/test.dart';

import 'support/files_node.dart' if (dart.library.io) 'support/files_io.dart';
import 'support/json.dart';

final Matcher isRejected = throwsA(isA<RojsonException>());

Uint8List document(List<int> body, {int version = 5}) {
  final content = Uint8List.fromList([0x52, 0x4f, 0x4a, version, ...body]);
  return seal(content);
}

Uint8List seal(Uint8List content) {
  final crc = crc32(content, content.length);
  return Uint8List.fromList([
    ...content,
    for (var shift = 0; shift < 32; shift += 8) crc >>> shift & 0xff
  ]);
}

List<int> varint(int x) => (Output()..varint(x)).take();

List<int> field(String name, List<int> rest) =>
    [name.length, ...ascii.encode(name), ...rest];

List<Map<String, dynamic>> orders(int n, [int seed = 1]) {
  final r = Random(seed);
  return [
    for (var i = 0; i < n; i++)
      {
        'id': 1000 + i,
        'created': DateTime.utc(2026, 1, 1)
            .add(Duration(seconds: 97 * i))
            .toIso8601String(),
        'customer': {'name': 'Kelly ${r.nextInt(50)}', 'city': 'Zürich'},
        'items': [
          for (var k = 0; k <= r.nextInt(3); k++)
            {
              'sku': 'SKU-${r.nextInt(300)}',
              'quantity': 1 + r.nextInt(5),
              'price': r.nextInt(9999) / 100
            },
        ],
        'paid': r.nextBool(),
        if (i % 3 == 0) 'note': i % 2 == 0 ? null : 'nota $i',
      },
  ];
}

final class Order {
  Order(this.id, this.customer);

  factory Order.fromJson(Map<String, dynamic> json) =>
      Order(json['id'] as int, json['customer'] as String);

  final int id;
  final String customer;

  Map<String, dynamic> toJson() => {'id': id, 'customer': customer};
}

void main() {
  final kit =
      jsonDecode(readText('../../spec/conformance.json')) as Map<String, dynamic>;

  group('conformance', () {
    for (final item in kit['valid'] as List) {
      final {'name': String name, 'json': String text, 'hex': String hex} =
          item as Map;
      test('accepts $name', () {
        final expected = parseJson(text);
        expect(isSame(rojson.decode(fromHex(hex)), expected), isTrue);
        for (final compress in [true, false]) {
          final bytes = RojsonCodec(compress: compress).encode(expected);
          expect(isSame(rojson.decode(bytes), expected), isTrue);
        }
      });
    }
    for (final item in kit['invalid'] as List) {
      final {'name': String name, 'hex': String hex} = item as Map;
      test('rejects $name', () {
        expect(() => rojson.decode(fromHex(hex)), isRejected);
      });
    }
  });

  group('encode', () {
    test('uses toJson and toEncodable', () {
      final list = [Order(1, 'Kelly'), Order(2, 'Lucas')];
      final volta = rojson.decodeList(rojson.encode(list), Order.fromJson);
      expect(volta.map((x) => x.customer), ['Kelly', 'Lucas']);
      expect(
          rojson.decode(rojson.encode({'at': const Duration(seconds: 2)},
              toEncodable: (x) => (x as Duration).inSeconds)),
          {'at': 2});
      expect(() => rojson.encode(Object()), isRejected);
      expect(() => rojson.encode([const Duration()], toEncodable: (x) => x),
          isRejected);
      expect(() => rojson.encode({1: 2}), isRejected);
      expect(() => rojson.encode('\ud800'), isRejected);
      expect(() => rojson.encode({'\udc00': 1}), isRejected);
    });

    test('writes DateTime as ISO text', () {
      final dates = [
        DateTime.utc(2026, 12, 30, 11, 59, 0, 123),
        DateTime(2026, 1, 2, 3, 4, 5)
      ];
      expect(rojson.decode(rojson.encode(dates)),
          [for (final d in dates) d.toIso8601String()]);
      final precise = [
        DateTime.utc(2026, 1, 1, 0, 0, 0, 1),
        DateTime.utc(2026, 1, 1, 0, 0, 0, 1, isJavaScript ? 0 : 7),
      ];
      final volta = rojson.decode(rojson.encode(precise)) as List;
      expect(volta.map((x) => DateTime.parse(x as String)), precise);
    });

    test('keeps integers exact', () {
      final values = [
        BigInt.two.pow(53) + BigInt.one,
        BigInt.two.pow(63) - BigInt.one,
        -BigInt.two.pow(63),
        0,
        -7,
      ];
      for (final list in [
        values,
        [...values, BigInt.two.pow(64)],
        [BigInt.from(10).pow(4299)],
      ]) {
        final volta = rojson.decode(rojson.encode(list)) as List;
        expect([for (final x in volta) '$x'], [for (final x in list) '$x']);
      }
      expect(() => rojson.encode(BigInt.from(10).pow(4300)), isRejected);
      expect(() => rojson.encode(-BigInt.from(10).pow(4299)), isRejected);
    });

    test('rejects cycles and excessive depth', () {
      final cycle = <dynamic>[];
      cycle
        ..add(cycle)
        ..add(cycle);
      expect(() => rojson.encode(cycle), isRejected);
      expect(
          () => const RojsonCodec(compress: false).encode(cycle), isRejected);
      Object? nested(int depth) {
        Object? x = 1;
        for (var i = 0; i < depth; i++) {
          x = [x];
        }
        return x;
      }

      expect(isSame(rojson.decode(rojson.encode(nested(128))), nested(128)),
          isTrue);
      expect(() => rojson.encode(nested(129)), isRejected);
      expect(() => rojson.encode({'a': nested(128)}), isRejected);
    });

    test('keeps content that is already compressed', () {
      final r = Random(1);
      final photo =
          Uint8List.fromList([for (var i = 0; i < 200000; i++) r.nextInt(256)]);
      final bytes = rojson.encode({'photo': photo, 'name': 'x'});
      expect(bytes.length, lessThan(200100));
      expect((rojson.decode(bytes) as Map)['photo'], photo);
    });

    test('compresses large columns separately', () {
      final list = [
        for (var i = 0; i < 20000; i++)
          {
            'a': 'text ${i * 7919 % 10007} of ${i % 97}',
            'b': 'outro ${i * 31 % 8009}',
            'c': i
          },
      ];
      final bytes = rojson.encode(list);
      expect(bytes[3], 5);
      expect(
          bytes.length,
          lessThan(
              const RojsonCodec(compress: false).encode(list).length ~/ 2));
      expect(isSame(rojson.decode(bytes), list), isTrue);
      expect(
          isSame(rojson.decode(bytes, fields: ['b']), [
            for (final x in list) {'b': x['b']}
          ]),
          isTrue);
    });
  });

  group('decode', () {
    final list = orders(3000);
    final bytes = rojson.encode(list);

    test('restores nested orders', () {
      expect(isSame(rojson.decode(bytes), list), isTrue);
      expect((rojson.decode(bytes) as List).first, isA<Map<String, dynamic>>());
    });

    test('opens only the requested fields', () {
      expect(rojson.decode(bytes, fields: ['id']), [
        for (final x in list) {'id': x['id']}
      ]);
      expect(rojson.decode(bytes, fields: []),
          [for (final _ in list) <String, dynamic>{}]);
      expect(
          const RojsonCodec(fields: ['id'])
              .decode(rojson.encode({'id': 1, 'b': 2})),
          {'id': 1});
    });

    test('checks fields that are skipped', () {
      List<int> withField(List<int> rest) => [
            ...[7, 2, 8, 2],
            ...field('a', [1, 0, 2, 0]),
            ...field('b', rest),
          ];
      expect(
          rojson.decode(document(withField([4, 1, 1, 0x41])), fields: ['a']), [
        {'a': 1},
        {'a': 1},
      ]);
      for (final rest in [
        [4, 1, 1, 0xff],
        [4, 9, 1, 0x41],
        [1, 2, 2, 0],
        [3, 10, 0, 2, 0],
        [11, 0, 0, 0, 255, 255, 255, 255, 15, 0],
        [10, 1, 3, 0x41, 0x42],
        [5, 3, 1, 0, 2, 0, 0],
        [5, 1, 1, 2, 1, 2],
        [8, 2, 1, 0x61, 1, 0, 2, 0, 1, 0x61, 1, 0, 2, 0],
      ]) {
        expect(() => rojson.decode(document(withField(rest)), fields: ['a']),
            isRejected,
            reason: '$rest');
        expect(() => rojson.decode(document(withField(rest))), isRejected,
            reason: '$rest');
      }
    });

    test('enforces limits', () {
      expect(() => const RojsonCodec(maxValues: 100).decode(bytes), isRejected);
      expect(() => const RojsonCodec(maxBytes: 100).decode(bytes), isRejected);
      final many = document([7, ...varint(300000), 0]);
      expect(() => rojson.decode(many), isRejected);
      expect(
          const RojsonCodec(maxValues: 300001).decode(many), hasLength(300000));
    });

    test('charges each declared field', () {
      final fields = [
        for (var i = 0; i < 300; i++) ...[2, 0x41 + i ~/ 26, 0x41 + i % 26, 0],
      ];
      final empty = document([7, 0, 8, ...varint(300), ...fields]);
      expect(const RojsonCodec(maxValues: 301).decode(empty), isEmpty);
      expect(() => const RojsonCodec(maxValues: 300).decode(empty), isRejected);
      expect(
          () => const RojsonCodec(maxValues: 300, fields: ['x']).decode(empty),
          isRejected);
      expect(() => rojson.decode(document([7, 0, 8, ...varint(1099511627776)])),
          isRejected);
    });

    test('rejects declared sizes the input does not back', () {
      for (final body in [
        [4, ...varint(1 << 30)],
        [14, ...varint(1125899906842624)],
        [7, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1, 1],
        [7, ...varint(200000), 2],
        [7, ...varint(200000), 12],
        [7, 2, 7, 64, ...List.filled(16, 255), 0],
        [8, 0x61, 0x14, ...varint(1 << 31)],
      ]) {
        expect(() => rojson.decode(document(body)), isRejected,
            reason: '$body');
      }
      expect(
          () => rojson
              .decode(document([...varint(1 << 29), 3, 0], version: 0x85)),
          isRejected);
    });

    test('shares repeated dictionary entries', () {
      final body = [
        7,
        ...varint(200000),
        5,
        1,
        14,
        ...varint(10000),
        ...List.filled(10000, 7),
        0
      ];
      final volta = rojson.decode(document(body)) as List;
      expect(identical(volta.first, volta.last), isTrue);
    });

    test('treats special names as data', () {
      final value = {
        '__proto__': 1,
        'constructor': 'x',
        'hashCode': null,
        'json_class': 'Object'
      };
      expect(rojson.decode(rojson.encode(value)), value);
      expect(rojson.decode(rojson.encode([value, value])), [value, value]);
    });

    test('survives mutated and truncated input', () {
      final r = Random(7);
      final small = orders(40);
      final sources = [
        rojson.encode(small),
        const RojsonCodec(compress: false).encode(small),
        const RojsonCodec(compress: false)
            .encode({for (var i = 0; i < 60; i++) 'u${i * 7919}': i}),
        rojson.encode([
          1,
          'a',
          2.5,
          null,
          [1, 2],
          {'x': BigInt.two.pow(80)},
          Uint8List(3)
        ]),
      ];
      var accepted = 0;
      for (var i = 0; i < (isJavaScript ? 6000 : 40000); i++) {
        final source = sources[i % sources.length];
        var body = Uint8List.fromList(source.sublist(0, source.length - 4));
        for (var k = r.nextInt(3); k >= 0; k--) {
          body[4 + r.nextInt(body.length - 4)] = r.nextInt(256);
        }
        if (r.nextInt(4) == 0) {
          body = body.sublist(0, 4 + r.nextInt(body.length - 4));
        }
        try {
          rojson.decode(seal(body),
              fields: i % 5 == 0 ? const ['id', 'items'] : null);
          accepted++;
        } on RojsonException {
          continue;
        }
      }
      expect(accepted, greaterThan(0));
      for (var i = 0; i < sources[0].length; i++) {
        expect(() => rojson.decode(sources[0].sublist(0, i)), isRejected);
      }
    });
  });

  group('deflate', () {
    test('portable compressor round-trips', () {
      final r = Random(3);
      for (var i = 0; i < 300; i++) {
        final n = i < 20 ? i : r.nextInt(i < 290 ? 3000 : 150000);
        final alphabet = 1 << r.nextInt(9);
        final data = Uint8List(n);
        for (var p = 0; p < n;) {
          if (p > 10 && r.nextInt(3) == 0) {
            final distance = 1 + r.nextInt(min(p, 40000));
            for (var k = r.nextInt(400); k > 0 && p < n; k--, p++) {
              data[p] = data[p - distance];
            }
          } else {
            data[p++] = r.nextInt(alphabet);
          }
        }
        for (final level in [3, 6]) {
          final out = Output();
          portable.deflate(data, 0, n, level, out);
          final back = inflate(out.take(), 0, out.length, n);
          expect(Uint8List.sublistView(back, 0, n), data);
        }
      }
    });
  });

  group('streams', () {
    final list = orders(2500);

    Stream<List<int>> chunks(Uint8List bytes, int size) async* {
      for (var i = 0; i < bytes.length; i += size) {
        yield bytes.sublist(i, min(i + size, bytes.length));
      }
    }

    Future<Uint8List> collect(Stream<List<int>> stream) async {
      final out = BytesBuilder();
      await stream.forEach(out.add);
      return out.takeBytes();
    }

    test('sequence round-trips in any chunk size', () async {
      final first = Stream.fromIterable(list.take(1500))
          .transform(const RojsonSequenceEncoder());
      final rest = Stream.fromIterable(list.skip(1500))
          .transform(const RojsonSequenceEncoder(append: true, batchSize: 300));
      final bytes =
          Uint8List.fromList([...await collect(first), ...await collect(rest)]);
      for (final size in [1, 1000, bytes.length]) {
        final volta = await chunks(bytes, size)
            .transform(const RojsonSequenceDecoder())
            .toList();
        expect(isSame(volta, list), isTrue);
      }
      final ids = await chunks(bytes, 4096)
          .transform(const RojsonSequenceDecoder(
              decoder: RojsonDecoder(fields: ['id'])))
          .toList();
      expect(ids.last, {'id': list.last['id']});
      expect(() => rojson.decode(bytes), isRejected);
      for (final cut in [0, 3, 5, bytes.length - 1]) {
        await expectLater(
            chunks(bytes.sublist(0, cut), 700)
                .transform(const RojsonSequenceDecoder())
                .drain<void>(),
            isRejected);
      }
    });

    test('sequence rejects oversized and invalid blocks', () async {
      Future<void> read(List<int> tail, {int? maxBytes}) => Stream.value(
              [0x52, 0x4f, 0x4a, 0x53, ...tail])
          .transform(
              RojsonSequenceDecoder(decoder: RojsonDecoder(maxBytes: maxBytes)))
          .drain<void>();
      await read([]);
      final one = rojson.encode(1);
      await expectLater(read([...varint(one.length), ...one]), isRejected);
      await expectLater(read(varint(1 << 31)), isRejected);
      await expectLater(read(varint(1 << 29)), isRejected);
      await expectLater(
          read([...varint(50), 1, 2, 3], maxBytes: 40), isRejected);
      await expectLater(read(List.filled(12, 0x80)), isRejected);
    });

    test('a single document can arrive in chunks', () async {
      final bytes = rojson.encode(list);
      expect(
          isSame(
              await chunks(bytes, 999).transform(rojson.decoder).single, list),
          isTrue);
      await expectLater(
          chunks(bytes, 999)
              .transform(const RojsonDecoder(maxBytes: 2000))
              .drain<void>(),
          isRejected);
      final sent =
          await collect(Stream<Object?>.value(list).transform(rojson.encoder));
      expect(sent, bytes);
    });

    test('codec fuses with others', () {
      expect(rojson.fuse(base64).decode(rojson.fuse(base64).encode({'a': 1})),
          {'a': 1});
    });
  });
}
