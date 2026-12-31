package shop;

import java.net.URI;
import java.net.http.*;
import java.util.*;
import org.rojson.Rojson;

public class Client {
    public static void main(String[] args) throws Exception {
        var http = HttpClient.newHttpClient();
        var url = URI.create("http://localhost:8000/orders");

        var request = HttpRequest.newBuilder(url).header("Accept", Rojson.CONTENT_TYPE).build();
        byte[] bytes = http.send(request, HttpResponse.BodyHandlers.ofByteArray()).body();
        List<Order> orders = Rojson.decodeList(bytes, Order.class);
        System.out.println(orders.get(0).customer().name());

        var post = HttpRequest.newBuilder(url).header("Content-Type", Rojson.CONTENT_TYPE)
            .POST(HttpRequest.BodyPublishers.ofByteArray(Rojson.encode(orders))).build();
        bytes = http.send(post, HttpResponse.BodyHandlers.ofByteArray()).body();
        System.out.println(((Map<?, ?>) Rojson.decode(bytes)).get("received"));
    }
}
