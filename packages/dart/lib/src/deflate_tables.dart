import 'dart:typed_data';

final Uint8List codeLengthOrder = Uint8List.fromList([
  ...[16, 17, 18, 0, 8],
  for (var i = 7; i > 0; i--) ...[i, 16 - i],
]);

final Uint8List lengthExtra = Uint8List.fromList(
    [for (var i = 0; i < 29; i++) i < 8 || i == 28 ? 0 : (i - 4) >> 2]);

final Uint8List distanceExtra =
    Uint8List.fromList([for (var i = 0; i < 30; i++) i < 4 ? 0 : (i - 2) >> 1]);

final Uint16List lengthBase = _bases(lengthExtra, 3)..[28] = 258;

final Uint16List distanceBase = _bases(distanceExtra, 1);

Uint16List _bases(Uint8List extra, int first) {
  final out = Uint16List(extra.length);
  var base = first;
  for (var i = 0; i < out.length; i++) {
    out[i] = base;
    base += 1 << extra[i];
  }
  return out;
}

int fixedLiteralLength(int symbol) => symbol < 144
    ? 8
    : symbol < 256
        ? 9
        : symbol < 280
            ? 7
            : 8;
