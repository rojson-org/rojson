package shop;

import java.io.IOException;
import java.io.InputStream;
import java.math.BigDecimal;
import java.util.List;
import java.util.Map;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import org.rojson.Rojson;
import org.rojson.RojsonException;

@SpringBootApplication
@RestController
public class Server {
    private static final int MAX_SIZE = 10 << 20;
    private static final Rojson.Reader DECODER = Rojson.reader().maxValues(1_000_000).maxBytes(50_000_000);
    private static final List<Order> ORDERS = List.of(
        new Order(1, new Order.Customer("Kelly"), new BigDecimal("59.90")),
        new Order(2, new Order.Customer("Lucas"), new BigDecimal("12.50")));

    public static void main(String[] args) {
        SpringApplication.run(Server.class, args);
    }

    @GetMapping("/orders")
    ResponseEntity<?> list(@RequestHeader(value = "Accept", defaultValue = "") String accept) {
        var response = ResponseEntity.ok().header("Vary", "Accept");
        return accept.contains(Rojson.CONTENT_TYPE)
            ? response.header("Content-Type", Rojson.CONTENT_TYPE).body(Rojson.encode(ORDERS))
            : response.header("Content-Type", "application/json").body(ORDERS);
    }

    @PostMapping("/orders")
    ResponseEntity<byte[]> receive(InputStream input) throws IOException {
        byte[] body = input.readNBytes(MAX_SIZE + 1);
        if (body.length > MAX_SIZE) {
            throw new ResponseStatusException(HttpStatus.valueOf(413));
        }
        List<Order> received = DECODER.decodeList(body, Order.class);
        return ResponseEntity.ok()
            .header("Content-Type", Rojson.CONTENT_TYPE)
            .body(Rojson.encode(Map.of("received", received.size())));
    }

    @ExceptionHandler
    ResponseEntity<?> invalid(RojsonException e) {
        return ResponseEntity.badRequest().header("Content-Type", "application/json").body(Map.of("error", "invalid content"));
    }
}
