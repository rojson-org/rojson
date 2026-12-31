import 'package:http/http.dart' as http;
import 'package:rojson/rojson.dart';

const contentType = RojsonCodec.contentType;
final url = Uri.parse('http://localhost:8000/orders');

class Order {
  Order(this.id, this.customer, this.total);

  factory Order.fromJson(Map<String, dynamic> json) => Order(
    json['id'] as int,
    json['customer']['name'] as String,
    (json['total'] as num).toDouble(),
  );

  final int id;
  final String customer;
  final double total;

  Map<String, dynamic> toJson() => {
    'id': id,
    'customer': {'name': customer},
    'total': total,
  };
}

void check(http.Response response) {
  if (response.statusCode != 200) {
    throw http.ClientException('response ${response.statusCode}', url);
  }
}

Future<void> main() async {
  final response = await http.get(url, headers: {'Accept': contentType});
  check(response);
  final orders = rojson.decodeList(response.bodyBytes, Order.fromJson);
  print(orders.first.customer);

  final receipt = await http.post(
    url,
    headers: {'Content-Type': contentType},
    body: rojson.encode(orders),
  );
  check(receipt);
  print(rojson.decode(receipt.bodyBytes)['received']);
}
