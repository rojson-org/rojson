#:package Rojson@0.5.0
using System.Net.Http.Headers;
using Rojson;

using var http = new HttpClient();
var url = "http://localhost:8000/orders";
var contentType = RojsonSerializer.ContentType;

http.DefaultRequestHeaders.Accept.ParseAdd(contentType);
var orders = RojsonSerializer.Deserialize<List<Order>>(await http.GetByteArrayAsync(url))!;
Console.WriteLine(orders[0].Customer.Name);

var body = new ByteArrayContent(RojsonSerializer.Serialize(orders, new() { CamelCase = true }));
body.Headers.ContentType = new MediaTypeHeaderValue(contentType);
var response = await http.PostAsync(url, body);
response.EnsureSuccessStatusCode();
var receipt = RojsonSerializer.Deserialize<Receipt>(await response.Content.ReadAsByteArrayAsync())!;
Console.WriteLine(receipt.Received);

record Customer(string Name);
record Order(long Id, Customer Customer, decimal Total);
record Receipt(int Received);
