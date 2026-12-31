import Foundation
import Rojson

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Shop {
    let url: URL
    var session = URLSession.shared

    func orders() async throws -> [Order] {
        var request = URLRequest(url: url.appendingPathComponent("orders"))
        request.setValue(Rojson.contentType, forHTTPHeaderField: "Accept")
        return try RojsonDecoder().decode([Order].self, from: try await data(request))
    }

    func send(_ orders: [Order]) async throws -> Receipt {
        var request = URLRequest(url: url.appendingPathComponent("orders"))
        request.httpMethod = "POST"
        request.setValue(Rojson.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = try RojsonEncoder().encode(orders)
        return try RojsonDecoder().decode(Receipt.self, from: try await data(request))
    }

    private func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
