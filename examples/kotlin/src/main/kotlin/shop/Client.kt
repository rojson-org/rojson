package shop

import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import org.rojson.Rojson

@JvmRecord
data class Receipt(val received: Int)

fun main() {
    val http = HttpClient.newHttpClient()
    val url = URI.create("http://localhost:8000/orders")

    val get = HttpRequest.newBuilder(url).header("Accept", Rojson.CONTENT_TYPE).build()
    val response = http.send(get, HttpResponse.BodyHandlers.ofByteArray())
    val orders = Rojson.decodeList(response.body(), Order::class.java)
    println(orders.first().customer.name)

    val post = HttpRequest.newBuilder(url)
        .header("Content-Type", Rojson.CONTENT_TYPE)
        .POST(HttpRequest.BodyPublishers.ofByteArray(Rojson.encode(orders)))
        .build()
    val receipt = http.send(post, HttpResponse.BodyHandlers.ofByteArray())
    println(Rojson.decode(receipt.body(), Receipt::class.java).received)
}
