import 'package:rojson/rojson.dart';

final class Order {
  Order(this.id, this.customer);

  factory Order.fromJson(Map<String, dynamic> json) =>
      Order(json['id'] as int, json['customer'] as String);

  final int id;
  final String customer;

  Map<String, dynamic> toJson() => {'id': id, 'customer': customer};
}

void main() {
  final bytes = rojson.encode([Order(1, 'Kelly'), Order(2, 'Lucas')]);
  final orders = rojson.decodeList(bytes, Order.fromJson);
  print(orders.first.customer);
  print(rojson.decode(bytes, fields: ['id']));
}
