import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'codec.dart';
import 'exception.dart';
import 'format.dart';
import 'output.dart';

const RojsonException _truncated =
    RojsonException('Truncated or invalid sequence');

/// Writes a stream of records as a ROJSON sequence.
///
/// ```dart
/// await records.transform(const RojsonSequenceEncoder()).pipe(file.openWrite());
/// ```
final class RojsonSequenceEncoder<T>
    extends StreamTransformerBase<T, List<int>> {
  /// Creates an encoder that groups records in blocks of [batchSize].
  ///
  /// Use [append] to continue a sequence that already exists.
  const RojsonSequenceEncoder({
    this.batchSize = 1000,
    this.append = false,
    this.encoder = const RojsonEncoder(),
  }) : assert(batchSize > 0, 'batchSize must be positive');

  /// Records per block.
  final int batchSize;

  /// Whether to omit the signature that starts a sequence.
  final bool append;

  /// Encoder used for each block.
  final RojsonEncoder encoder;

  @override
  Stream<List<int>> bind(Stream<T> stream) async* {
    if (!append) {
      yield Uint8List.fromList(const [...magic, sequenceMark]);
    }
    var batch = <T>[];
    await for (final record in stream) {
      batch.add(record);
      if (batch.length >= batchSize) {
        yield _block(batch);
        batch = [];
      }
    }
    if (batch.isNotEmpty) {
      yield _block(batch);
    }
  }

  Uint8List _block(List<T> batch) {
    final document = encoder.convert(batch);
    final out = Output(document.length + 10)..varint(document.length);
    return (out..appendRange(document, 0, document.length)).take();
  }
}

/// Reads the records of a ROJSON sequence, keeping one block in memory.
///
/// ```dart
/// final records = file.openRead().transform(const RojsonSequenceDecoder());
/// ```
final class RojsonSequenceDecoder
    extends StreamTransformerBase<List<int>, dynamic> {
  /// Creates a decoder. The limits of [decoder] apply to each block.
  const RojsonSequenceDecoder({this.decoder = const RojsonDecoder()});

  /// Decoder used for each block.
  final RojsonDecoder decoder;

  @override
  Stream<dynamic> bind(Stream<List<int>> stream) async* {
    final blocks = _BlockReader(decoder.maxBytes ?? maxDocumentBytes);
    await for (final chunk in stream) {
      for (var start = 0; start < chunk.length;) {
        start = blocks.add(chunk, start);
        final document = blocks.takeDocument();
        if (document != null) {
          yield* Stream.fromIterable(_records(document));
        }
      }
    }
    if (!blocks.isAtBoundary) {
      throw _truncated;
    }
  }

  List<dynamic> _records(Uint8List document) {
    final value = decoder.convert(document);
    return value is List
        ? value
        : throw const RojsonException('Sequence block is not a list');
  }
}

final class _BlockReader {
  _BlockReader(this._maxBytes);

  final int _maxBytes;
  int _signature = 0;
  int _size = 0;
  int _factor = 1;
  bool _hasSize = false;
  Output _block = Output(0);

  bool get isAtBoundary => _signature == 4 && !_hasSize && _factor == 1;

  int add(List<int> chunk, int start) {
    var p = start;
    for (; _signature < 4 && p < chunk.length; p++, _signature++) {
      final expected = _signature < 3 ? magic[_signature] : sequenceMark;
      if (chunk[p] != expected) {
        throw const RojsonException('Not a ROJSON sequence');
      }
    }
    while (!_hasSize && p < chunk.length) {
      final x = chunk[p++];
      _size += (x & 127) * _factor;
      if (_size > _maxBytes) {
        throw const RojsonException('Sequence block above the byte limit');
      }
      if (x < 128) {
        _hasSize = true;
      } else if (_factor >= 1 << 28) {
        throw _truncated;
      } else {
        _factor *= 128;
      }
    }
    final size = min(_size - _block.length, chunk.length - p);
    if (_hasSize && size > 0) {
      _block.reserve(size);
      _block.bytes.setRange(_block.length, _block.length + size, chunk, p);
      _block.length += size;
      p += size;
    }
    return p;
  }

  Uint8List? takeDocument() {
    if (!_hasSize || _block.length < _size) {
      return null;
    }
    final document = _block.view();
    _block = Output(0);
    _size = 0;
    _factor = 1;
    _hasSize = false;
    return document;
  }
}
