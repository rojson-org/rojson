struct Order: Codable {
    struct Customer: Codable {
        let name: String
    }

    let id: Int
    let customer: Customer
    let total: Double
}

struct Receipt: Decodable {
    let received: Int
}
