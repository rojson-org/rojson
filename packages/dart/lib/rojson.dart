/// Encoder and decoder for ROJSON, a binary columnar format with the JSON data
/// model plus bytes.
///
/// ```dart
/// final bytes = rojson.encode([{'id': 1, 'name': 'Kelly'}]);
/// final orders = rojson.decode(bytes);
/// ```
library;

export 'src/codec.dart';
export 'src/exception.dart';
export 'src/sequence.dart';
