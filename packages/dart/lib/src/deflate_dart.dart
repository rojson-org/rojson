import 'dart:math';
import 'dart:typed_data';

import 'deflate_tables.dart';
import 'output.dart';

const int _window = 32768;
const int _hashSize = 32768;
const int _blockTokens = 16384;
const int _longest = 258;
const int _goodLength = 32;

void deflate(Uint8List source, int start, int end, int level, Output out) =>
    _Deflater(source, start, end, level, out).run();

final Uint8List _lengthSymbols = _symbols(lengthBase, 259);
final Uint8List _nearDistances = _symbols(distanceBase, 257);

Uint8List _symbols(List<int> bases, int size) {
  final out = Uint8List(size);
  for (var i = 0, symbol = 0; i < size; i++) {
    while (symbol + 1 < bases.length && bases[symbol + 1] <= i) {
      symbol++;
    }
    out[i] = symbol;
  }
  return out;
}

int _distanceSymbol(int distance) => distance <= 256
    ? _nearDistances[distance]
    : 14 + _nearDistances[((distance - 1) >> 7) + 1];

final class _Code {
  _Code(Uint32List frequencies, int limit)
      : lengths = Uint8List(frequencies.length),
        codes = Uint16List(frequencies.length) {
    final used = [
      for (var i = 0; i < frequencies.length; i++)
        if (frequencies[i] > 0) i,
    ]..sort((a, b) {
        final order = frequencies[a] - frequencies[b];
        return order != 0 ? order : a - b;
      });
    if (used.length < 2) {
      for (final symbol in used) {
        lengths[symbol] = 1;
      }
      _assign();
      return;
    }
    final n = used.length;
    final weight = List<int>.filled(2 * n - 1, 0);
    final parent = List<int>.filled(2 * n - 1, 0);
    for (var i = 0; i < n; i++) {
      weight[i] = frequencies[used[i]];
    }
    var leaf = 0;
    var node = n;
    for (var next = n; next < 2 * n - 1; next++) {
      for (var k = 0; k < 2; k++) {
        final pick = leaf < n && (node == next || weight[leaf] <= weight[node])
            ? leaf++
            : node++;
        weight[next] += weight[pick];
        parent[pick] = next;
      }
    }
    final depth = List<int>.filled(2 * n - 1, 0);
    final count = List<int>.filled(limit + 1, 0);
    for (var i = 2 * n - 3; i >= 0; i--) {
      depth[i] = depth[parent[i]] + 1;
      if (i < n) {
        count[min(depth[i], limit)]++;
      }
    }
    var total = 0;
    for (var bits = 1; bits <= limit; bits++) {
      total += count[bits] << (limit - bits);
    }
    for (; total > 1 << limit; total--) {
      count[limit]--;
      var bits = limit - 1;
      while (count[bits] == 0) {
        bits--;
      }
      count[bits]--;
      count[bits + 1] += 2;
    }
    var i = 0;
    for (var bits = limit; bits > 0; bits--) {
      for (var k = count[bits]; k > 0; k--) {
        lengths[used[i++]] = bits;
      }
    }
    _assign();
  }

  _Code.fixed(this.lengths) : codes = Uint16List(lengths.length) {
    _assign();
  }

  final Uint8List lengths;
  final Uint16List codes;

  void _assign() {
    final next = List<int>.filled(17, 0);
    for (final bits in lengths) {
      if (bits > 0) {
        next[bits + 1]++;
      }
    }
    for (var bits = 1, code = 0; bits <= 15; bits++) {
      code = (code + next[bits]) << 1;
      next[bits] = code;
    }
    for (var i = 0; i < lengths.length; i++) {
      final bits = lengths[i];
      if (bits == 0) {
        continue;
      }
      var code = next[bits]++;
      var reversed = 0;
      for (var k = 0; k < bits; k++, code >>= 1) {
        reversed = reversed << 1 | code & 1;
      }
      codes[i] = reversed;
    }
  }

  int cost(Uint32List frequencies) {
    var bits = 0;
    for (var i = 0; i < frequencies.length; i++) {
      bits += frequencies[i] * lengths[i];
    }
    return bits;
  }
}

final _Code _fixedLiterals =
    _Code.fixed(Uint8List.fromList(List.generate(288, fixedLiteralLength)));
final _Code _fixedDistances = _Code.fixed(Uint8List(30)..fillRange(0, 30, 5));

final class _Deflater {
  _Deflater(this.source, this.start, this.end, int level, this.out)
      : chain = level > 3 ? 128 : 16,
        isLazy = level > 3;

  final Uint8List source;
  final int start;
  final int end;
  final Output out;
  final int chain;
  final bool isLazy;
  final Int32List head = Int32List(_hashSize);
  final Int32List previous = Int32List(_window);
  final Uint16List lengths = Uint16List(_blockTokens);
  final Uint16List distances = Uint16List(_blockTokens);
  Uint32List literalCounts = Uint32List(286);
  Uint32List distanceCounts = Uint32List(30);
  int tokens = 0;
  int extraBits = 0;
  int buffer = 0;
  int available = 0;
  int matchDistance = 0;

  void run() {
    var blockStart = start;
    var p = start;
    var pending = 0;
    var pendingDistance = 0;
    while (p < end) {
      var length = 0;
      if (end - p >= 3) {
        if (pending < _goodLength) {
          length = match(p, pending);
        }
        insert(p);
      }
      if (pending > 0 && length <= pending) {
        token(pending, pendingDistance);
        for (final stop = p + pending - 1; ++p < stop;) {
          if (end - p >= 3) {
            insert(p);
          }
        }
        pending = 0;
      } else {
        if (pending > 0) {
          token(source[p - 1], 0);
        }
        if (length > 0 && isLazy) {
          pending = length;
          pendingDistance = matchDistance;
          p++;
        } else if (length > 0) {
          token(length, matchDistance);
          for (final stop = p + length; ++p < stop;) {
            if (end - p >= 3) {
              insert(p);
            }
          }
        } else {
          pending = 0;
          token(source[p++], 0);
        }
      }
      if (tokens >= _blockTokens - 2) {
        final covered = pending > 0 ? p - 1 : p;
        flush(blockStart, covered, isLast: false);
        blockStart = covered;
      }
    }
    if (pending > 0) {
      token(source[p - 1], 0);
    }
    flush(blockStart, end, isLast: true);
    if (available > 0) {
      out.byte(buffer);
    }
  }

  int hash(int p) =>
      (source[p] << 10 ^ source[p + 1] << 5 ^ source[p + 2]) & (_hashSize - 1);

  void insert(int p) {
    final h = hash(p);
    previous[p & (_window - 1)] = head[h];
    head[h] = p + 1;
  }

  int match(int p, int longerThan) {
    final limit = min(_longest, end - p);
    var best = max(longerThan, 2);
    var found = 0;
    if (best >= limit) {
      return 0;
    }
    final oldest = max(start, p - _window + 1);
    var candidate = head[hash(p)] - 1;
    for (var tries = chain; candidate >= oldest && tries > 0; tries--) {
      if (source[candidate + best] == source[p + best]) {
        var n = 0;
        while (n < limit && source[candidate + n] == source[p + n]) {
          n++;
        }
        if (n > best) {
          best = found = n;
          matchDistance = p - candidate;
          if (n == limit) {
            break;
          }
        }
      }
      final older = previous[candidate & (_window - 1)] - 1;
      if (older >= candidate) {
        break;
      }
      candidate = older;
    }
    return found == 3 && matchDistance > 4096 ? 0 : found;
  }

  void token(int length, int distance) {
    lengths[tokens] = length;
    distances[tokens++] = distance;
    if (distance == 0) {
      literalCounts[length]++;
      return;
    }
    final lengthSymbol = _lengthSymbols[length];
    final distanceSymbol = _distanceSymbol(distance);
    literalCounts[257 + lengthSymbol]++;
    distanceCounts[distanceSymbol]++;
    extraBits += lengthExtra[lengthSymbol] + distanceExtra[distanceSymbol];
  }

  void bits(int x, int count) {
    buffer |= x << available;
    available += count;
    while (available >= 8) {
      out.byte(buffer & 0xff);
      buffer >>>= 8;
      available -= 8;
    }
  }

  void flush(int from, int to, {required bool isLast}) {
    final last = isLast ? 1 : 0;
    literalCounts[256] = 1;
    final literals = _Code(literalCounts, 15);
    final distance = _Code(distanceCounts, 15);
    var literalSize = 286;
    while (literals.lengths[literalSize - 1] == 0) {
      literalSize--;
    }
    var distanceSize = 30;
    while (distanceSize > 1 && distance.lengths[distanceSize - 1] == 0) {
      distanceSize--;
    }
    final header = _runs([
      ...literals.lengths.take(literalSize),
      ...distance.lengths.take(distanceSize),
    ]);
    final headerCounts = Uint32List(19);
    var headerExtra = 0;
    for (final run in header) {
      headerCounts[run.symbol]++;
      headerExtra += _runBits(run.symbol);
    }
    final headerCode = _Code(headerCounts, 7);
    var orderSize = 19;
    while (orderSize > 4 &&
        headerCode.lengths[codeLengthOrder[orderSize - 1]] == 0) {
      orderSize--;
    }
    final dynamicCost = 14 +
        3 * orderSize +
        headerCode.cost(headerCounts) +
        headerExtra +
        literals.cost(literalCounts) +
        distance.cost(distanceCounts);
    final fixedCost = _fixedLiterals.cost(literalCounts) +
        _fixedDistances.cost(distanceCounts);
    final storedCost = 8 * (to - from) + 40 * ((to - from) ~/ 65535 + 1);
    if (storedCost < min(dynamicCost, fixedCost) + extraBits) {
      _stored(from, to, last);
    } else if (fixedCost <= dynamicCost) {
      bits(last | 2, 3);
      _body(_fixedLiterals, _fixedDistances);
    } else {
      bits(last | 4, 3);
      bits(literalSize - 257, 5);
      bits(distanceSize - 1, 5);
      bits(orderSize - 4, 4);
      for (var i = 0; i < orderSize; i++) {
        bits(headerCode.lengths[codeLengthOrder[i]], 3);
      }
      for (final run in header) {
        bits(headerCode.codes[run.symbol], headerCode.lengths[run.symbol]);
        bits(run.extra, _runBits(run.symbol));
      }
      _body(literals, distance);
    }
    literalCounts = Uint32List(286);
    distanceCounts = Uint32List(30);
    tokens = 0;
    extraBits = 0;
  }

  void _stored(int from, int to, int last) {
    do {
      final size = min(to - from, 65535);
      bits(from + size == to ? last : 0, 3);
      if (available > 0) {
        bits(0, 8 - available);
      }
      bits(size, 16);
      bits(size ^ 0xffff, 16);
      out.appendRange(source, from, from + size);
      from += size;
    } while (from < to);
  }

  void _body(_Code literals, _Code distance) {
    for (var i = 0; i < tokens; i++) {
      final length = lengths[i];
      final back = distances[i];
      if (back == 0) {
        bits(literals.codes[length], literals.lengths[length]);
        continue;
      }
      final lengthSymbol = _lengthSymbols[length];
      final distanceSymbol = _distanceSymbol(back);
      bits(literals.codes[257 + lengthSymbol],
          literals.lengths[257 + lengthSymbol]);
      bits(length - lengthBase[lengthSymbol], lengthExtra[lengthSymbol]);
      bits(distance.codes[distanceSymbol], distance.lengths[distanceSymbol]);
      bits(back - distanceBase[distanceSymbol], distanceExtra[distanceSymbol]);
    }
    bits(literals.codes[256], literals.lengths[256]);
  }
}

typedef _Run = ({int symbol, int extra});

int _runBits(int symbol) =>
    switch (symbol) { 16 => 2, 17 => 3, 18 => 7, _ => 0 };

List<_Run> _runs(List<int> lengths) {
  final out = <_Run>[];
  for (var i = 0; i < lengths.length;) {
    final value = lengths[i];
    var n = 1;
    while (i + n < lengths.length && lengths[i + n] == value) {
      n++;
    }
    i += n;
    if (value > 0) {
      out.add((symbol: value, extra: 0));
      n--;
    }
    while (n >= 3) {
      final size = min(n, value > 0 ? 6 : 138);
      out.add(value > 0
          ? (symbol: 16, extra: size - 3)
          : size > 10
              ? (symbol: 18, extra: size - 11)
              : (symbol: 17, extra: size - 3));
      n -= size;
    }
    for (; n > 0; n--) {
      out.add((symbol: value, extra: 0));
    }
  }
  return out;
}
