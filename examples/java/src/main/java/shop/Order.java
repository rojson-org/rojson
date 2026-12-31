package shop;

import java.math.BigDecimal;

public record Order(long id, Customer customer, BigDecimal total) {
    public record Customer(String name) {}
}
