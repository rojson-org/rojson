package shop

import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.serialization.jackson.jackson
import io.ktor.server.application.install
import io.ktor.server.engine.embeddedServer
import io.ktor.server.netty.Netty
import io.ktor.server.plugins.bodylimit.RequestBodyLimit
import io.ktor.server.plugins.contentnegotiation.ContentNegotiation
import io.ktor.server.request.header
import io.ktor.server.request.receive
import io.ktor.server.response.header
import io.ktor.server.response.respond
import io.ktor.server.response.respondBytes
import io.ktor.server.routing.get
import io.ktor.server.routing.post
import io.ktor.server.routing.routing
import java.math.BigDecimal
import org.rojson.Rojson
import org.rojson.RojsonException

val CONTENT_TYPE = ContentType.parse(Rojson.CONTENT_TYPE)

val decoder: Rojson.Reader = Rojson.reader().maxValues(1_000_000).maxBytes(50_000_000)

val orders = listOf(
    Order(1, Customer("Kelly"), BigDecimal("59.90")),
    Order(2, Customer("Lucas"), BigDecimal("12.50")),
)

fun main() {
    embeddedServer(Netty, port = 8000) {
        install(ContentNegotiation) { jackson() }
        install(RequestBodyLimit) { bodyLimit { 10L shl 20 } }
        routing {
            get("/orders") {
                call.response.header(HttpHeaders.Vary, HttpHeaders.Accept)
                if (Rojson.CONTENT_TYPE in call.request.header(HttpHeaders.Accept).orEmpty()) {
                    call.respondBytes(Rojson.encode(orders), CONTENT_TYPE)
                } else {
                    call.respond(orders)
                }
            }
            post("/orders") {
                try {
                    val received = decoder.decodeList(call.receive<ByteArray>(), Order::class.java)
                    call.respondBytes(Rojson.encode(mapOf("received" to received.size)), CONTENT_TYPE)
                } catch (_: RojsonException) {
                    call.respond(HttpStatusCode.BadRequest, mapOf("error" to "invalid content"))
                }
            }
        }
    }.start(wait = true)
}
