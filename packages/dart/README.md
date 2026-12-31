# ROJSON for Dart and Flutter

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. Requires Dart 3.3 (Flutter 3.19) or newer, has no dependencies, and runs on Android, iOS, desktop, servers and the web.

```sh
dart pub add rojson
```

In Flutter, use `flutter pub add rojson`.

```dart
import 'package:rojson/rojson.dart';

final bytes = rojson.encode([Order(1, 'Kelly'), Order(2, 'Lucas')]);

rojson.decode(bytes);
rojson.decode(bytes, fields: ['id']);
rojson.decodeList(bytes, Order.fromJson);
```

- Objects use `toJson()` or `toEncodable`, as in `dart:convert`. Existing `fromJson` factories keep working.
- Bytes, such as images: `Uint8List`. `DateTime` becomes ISO 8601 text.
- An integer that does not fit in `int` comes back as `BigInt`. On the web this applies from 2^53, and `1.0` is written as `1`.
- Streaming: `RojsonSequenceEncoder` and `RojsonSequenceDecoder`, for use with `Stream.transform`.
- Limits for third-party data: `RojsonCodec(maxValues: ..., maxBytes: ...)`. Without them, the limits depend on the size of the input.
- Errors: `RojsonException`, which is also a `FormatException`.
- Over HTTP: `RojsonCodec.contentType`.

Tests: `dart test` and, compiled to JavaScript, `dart test -p node`.

## License

[MIT](LICENSE)
