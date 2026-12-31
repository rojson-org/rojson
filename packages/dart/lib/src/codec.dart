import 'dart:convert';
import 'dart:typed_data';

import 'exception.dart';
import 'format.dart';
import 'reader.dart';
import 'writer.dart';

/// The default [RojsonCodec].
const RojsonCodec rojson = RojsonCodec();

/// Converts between Dart values and ROJSON bytes.
///
/// Accepts `null`, [bool], [int], [BigInt], [double], [String], [Uint8List],
/// [DateTime], [List] and [Map] with [String] keys. Any other object is passed
/// to `toEncodable`, or to its own `toJson()`.
///
/// Decoded values are `null`, [bool], [int], [BigInt], [double], [String],
/// [Uint8List], `List<dynamic>` and `Map<String, dynamic>`. An integer is a
/// [BigInt] only when it does not fit an [int] without loss.
final class RojsonCodec extends Codec<Object?, List<int>> {
  /// Creates a codec with default options for encoding and decoding.
  const RojsonCodec({
    bool compress = true,
    Object? Function(dynamic object)? toEncodable,
    Iterable<String>? fields,
    int? maxValues,
    int? maxBytes,
  })  : _compress = compress,
        _toEncodable = toEncodable,
        _fields = fields,
        _maxValues = maxValues,
        _maxBytes = maxBytes;

  /// Media type for HTTP headers.
  static const String contentType = 'application/vnd.rojson';

  /// Version of the format this package reads and writes.
  static const String formatVersion = '0.5';

  final bool _compress;
  final Object? Function(dynamic object)? _toEncodable;
  final Iterable<String>? _fields;
  final int? _maxValues;
  final int? _maxBytes;

  @override
  RojsonEncoder get encoder =>
      RojsonEncoder(compress: _compress, toEncodable: _toEncodable);

  @override
  RojsonDecoder get decoder => RojsonDecoder(
      fields: _fields, maxValues: _maxValues, maxBytes: _maxBytes);

  /// Converts [input] to ROJSON bytes.
  ///
  /// Throws a [RojsonException] if a value cannot be represented.
  @override
  Uint8List encode(Object? input,
          {Object? Function(dynamic object)? toEncodable}) =>
      RojsonEncoder(
              compress: _compress, toEncodable: toEncodable ?? _toEncodable)
          .convert(input);

  /// Converts ROJSON bytes to Dart values.
  ///
  /// With [fields], opens only those fields of the outermost object, or list
  /// of objects. Throws a [RojsonException] if the content is invalid or above
  /// the limits.
  @override
  dynamic decode(List<int> encoded, {Iterable<String>? fields}) =>
      RojsonDecoder(
              fields: fields ?? _fields,
              maxValues: _maxValues,
              maxBytes: _maxBytes)
          .convert(encoded);

  /// Decodes a list of objects, converting each one with [fromJson].
  List<T> decodeList<T>(
      List<int> encoded, T Function(Map<String, dynamic> json) fromJson,
      {Iterable<String>? fields}) {
    final value = decode(encoded, fields: fields);
    if (value is! List) {
      throw const RojsonException('The document is not a list');
    }
    return [
      for (final item in value)
        item is Map<String, dynamic>
            ? fromJson(item)
            : throw const RojsonException(
                'The list has an item that is not an object'),
    ];
  }
}

/// Converts Dart values to ROJSON bytes.
final class RojsonEncoder extends Converter<Object?, List<int>> {
  /// Creates an encoder.
  ///
  /// With [compress], content is compressed when that makes it smaller.
  /// Objects that are not directly supported are passed to [toEncodable], which
  /// by default calls their `toJson()`.
  const RojsonEncoder({this.compress = true, this.toEncodable});

  /// Whether content is compressed when that makes it smaller.
  final bool compress;

  /// Converts objects that are not directly supported.
  final Object? Function(dynamic object)? toEncodable;

  @override
  Uint8List convert(Object? input) =>
      Writer.document(input, compress: compress, toEncodable: toEncodable);

  /// Accepts a single value; the document is emitted when it is added.
  @override
  Sink<Object?> startChunkedConversion(Sink<List<int>> sink) =>
      _EncoderSink(this, sink);
}

/// Converts ROJSON bytes to Dart values.
final class RojsonDecoder extends Converter<List<int>, dynamic> {
  /// Creates a decoder.
  ///
  /// With [fields], opens only those fields of the outermost object, or list of
  /// objects. [maxValues] and [maxBytes] limit what the content may expand to.
  const RojsonDecoder({this.fields, this.maxValues, this.maxBytes});

  /// Names of the fields to open, or `null` for all.
  final Iterable<String>? fields;

  /// Limit for the total number of values.
  ///
  /// When `null`, 262,144 plus 8 per byte of input, up to 50 million.
  final int? maxValues;

  /// Limit, in bytes, for the inflated content, and for the document itself
  /// when it arrives in a stream.
  ///
  /// When `null`, 16 MiB plus 64 per byte of input, up to 1 GiB.
  final int? maxBytes;

  @override
  dynamic convert(List<int> input) => Reader.document(_bytesOf(input),
      fields: fields?.toSet(), maxValues: maxValues, maxBytes: maxBytes);

  /// Buffers one document, up to [maxBytes] or 1 GiB, and emits its value when closed.
  @override
  ByteConversionSink startChunkedConversion(Sink<dynamic> sink) =>
      _DecoderSink(this, sink);
}

Uint8List _bytesOf(List<int> input) {
  if (input is Uint8List) {
    return input;
  }
  final out = Uint8List(input.length);
  for (var i = 0; i < out.length; i++) {
    final x = input[i];
    if (x < 0 || x > 255) {
      throw const RojsonException('Input has a value that is not a byte');
    }
    out[i] = x;
  }
  return out;
}

final class _EncoderSink implements Sink<Object?> {
  _EncoderSink(this._encoder, this._sink);

  final RojsonEncoder _encoder;
  final Sink<List<int>> _sink;
  bool _isDone = false;

  @override
  void add(Object? data) {
    if (_isDone) {
      throw StateError(
          'Only one value per document: use RojsonSequenceEncoder');
    }
    _isDone = true;
    _sink.add(_encoder.convert(data));
  }

  @override
  void close() => _sink.close();
}

final class _DecoderSink extends ByteConversionSink {
  _DecoderSink(this._decoder, this._sink);

  final RojsonDecoder _decoder;
  final Sink<dynamic> _sink;
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (_buffer.length + chunk.length >
        (_decoder.maxBytes ?? maxDocumentBytes)) {
      _buffer.clear();
      throw const RojsonException('Document above the byte limit');
    }
    _buffer.add(_bytesOf(chunk));
  }

  @override
  void close() {
    _sink.add(_decoder.convert(_buffer.takeBytes()));
    _sink.close();
  }
}
