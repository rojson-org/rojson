import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rojson/rojson.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf_router/shelf_router.dart';

const contentType = RojsonCodec.contentType;
const maxSize = 10 << 20;
const decoder = RojsonCodec(maxValues: 1000000, maxBytes: 50000000);

const orders = [
  {
    'id': 1,
    'customer': {'name': 'Kelly'},
    'total': 59.9,
  },
  {
    'id': 2,
    'customer': {'name': 'Lucas'},
    'total': 12.5,
  },
];

Response list(Request request) {
  if (request.headers['accept']?.contains(contentType) ?? false) {
    return Response.ok(
      rojson.encode(orders),
      headers: {'Content-Type': contentType, 'Vary': 'Accept'},
    );
  }
  return Response.ok(
    jsonEncode(orders),
    headers: {'Content-Type': 'application/json', 'Vary': 'Accept'},
  );
}

Response error(int status, String text) => Response(
  status,
  body: jsonEncode({'error': text}),
  headers: {'Content-Type': 'application/json'},
);

Future<Response> receive(Request request) async {
  if ((request.contentLength ?? 0) > maxSize) {
    return error(413, 'content above 10 MB');
  }
  final body = BytesBuilder(copy: false);
  var size = 0;
  await for (final chunk in request.read()) {
    size += chunk.length;
    if (size <= maxSize) {
      body.add(chunk);
    }
  }
  if (size > maxSize) {
    return error(413, 'content above 10 MB');
  }
  final Object? received;
  try {
    received = decoder.decode(body.takeBytes());
  } on RojsonException {
    return error(400, 'invalid content');
  }
  if (received is! List) {
    return error(400, 'expected a list of orders');
  }
  return Response.ok(
    rojson.encode({'received': received.length}),
    headers: {'Content-Type': contentType},
  );
}

Future<void> main() async {
  final routes = Router()
    ..get('/orders', list)
    ..post('/orders', receive);
  await io.serve(routes.call, InternetAddress.anyIPv4, 8000);
}
