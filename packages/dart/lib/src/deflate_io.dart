import 'dart:io';
import 'dart:typed_data';

import 'output.dart';

void deflate(Uint8List source, int start, int end, int level, Output out) {
  final filter = RawZLibFilter.deflateFilter(level: level, raw: true);
  filter.process(source, start, end);
  for (var chunk = filter.processed(end: true);
      chunk != null;
      chunk = filter.processed(end: true)) {
    out.reserve(chunk.length);
    out.bytes.setRange(out.length, out.length + chunk.length, chunk);
    out.length += chunk.length;
  }
}
