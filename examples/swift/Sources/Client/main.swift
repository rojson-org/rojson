import Foundation

guard let url = URL(string: "http://localhost:8000") else {
    throw URLError(.badURL)
}

let shop = Shop(url: url)
let orders = try await shop.orders()
if let first = orders.first {
    print(first.customer.name)
}
print(try await shop.send(orders).received)
