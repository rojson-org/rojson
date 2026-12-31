package org.rojson;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Random;
import java.util.UUID;

public final class RojsonTest {
    private static final class Json {
        final String s;
        int position;

        Json(String s) {
            this.s = s;
        }

        static Object parse(String s) {
            return new Json(s).value();
        }

        void skipSpaces() {
            while (position < s.length() && s.charAt(position) <= ' ') {
                position++;
            }
        }

        boolean accept(char c) {
            skipSpaces();
            if (s.charAt(position) != c) {
                return false;
            }
            position++;
            return true;
        }

        Object value() {
            skipSpaces();
            char c = s.charAt(position);
            if (accept('{')) {
                Map<String, Object> map = new LinkedHashMap<>();
                while (!accept('}')) {
                    accept(',');
                    skipSpaces();
                    String k = text();
                    accept(':');
                    map.put(k, value());
                }
                if (map.size() == 1 && map.get("$bytes") instanceof String h) {
                    return HexFormat.of().parseHex(h);
                }
                return map.size() == 1 && map.get("$float") instanceof String name
                        ? (Object) Map.of("NaN", Double.NaN, "inf", 1 / 0.0, "-inf", -1 / 0.0).get(name) : map;
            }
            if (accept('[')) {
                List<Object> list = new ArrayList<>();
                while (!accept(']')) {
                    accept(',');
                    list.add(value());
                }
                return list;
            }
            if (c == '"') {
                return text();
            }
            int start = position;
            while (position < s.length() && ",]} \n".indexOf(s.charAt(position)) < 0) {
                position++;
            }
            String token = s.substring(start, position);
            return switch (token) {
                case "null" -> null;
                case "true" -> true;
                case "false" -> false;
                default -> token.matches("-?[0-9]+") ? TypeMapper.simplify(new BigInteger(token)) : (Object) Double.valueOf(token);
            };
        }

        String text() {
            StringBuilder text = new StringBuilder();
            for (position++; s.charAt(position) != '"'; position++) {
                char c = s.charAt(position);
                if (c == '\\') {
                    c = s.charAt(++position);
                    int i = "bfnrt".indexOf(c);
                    if (c == 'u') {
                        c = (char) Integer.parseInt(s.substring(position + 1, position + 5), 16);
                        position += 4;
                    } else if (i >= 0) {
                        c = "\b\f\n\r\t".charAt(i);
                    }
                }
                text.append(c);
            }
            position++;
            return text.toString();
        }

        static void write(Object x, StringBuilder out) {
            if (x instanceof String s) {
                out.append('"');
                for (char c : s.toCharArray()) {
                    out.append(c < ' ' || c > '~' || c == '"' || c == '\\' ? String.format("\\u%04x", (int) c) : String.valueOf(c));
                }
                out.append('"');
            } else if (x instanceof byte[] bytes) {
                out.append("{\"$bytes\":\"").append(HexFormat.of().formatHex(bytes)).append("\"}");
            } else if (x instanceof Double d && (d.isNaN() || d.isInfinite())) {
                out.append("{\"$float\":\"").append(d.isNaN() ? "NaN" : d > 0 ? "inf" : "-inf").append("\"}");
            } else if (x instanceof List<?> list) {
                char sep = '[';
                for (Object y : list) {
                    out.append(sep);
                    write(y, out);
                    sep = ',';
                }
                out.append(list.isEmpty() ? "[]" : "]");
            } else if (x instanceof Map<?, ?> map) {
                char sep = '{';
                for (Map.Entry<?, ?> e : map.entrySet()) {
                    out.append(sep);
                    write(e.getKey(), out);
                    write(e.getValue(), out.append(':'));
                    sep = ',';
                }
                out.append(map.isEmpty() ? "{}" : "}");
            } else {
                out.append(x);
            }
        }
    }

    private static boolean same(Object a, Object b) {
        if (a instanceof Map<?, ?> x && b instanceof Map<?, ?> y) {
            return x.keySet().equals(y.keySet()) && x.keySet().stream().allMatch(k -> same(x.get(k), y.get(k)));
        }
        if (a instanceof List<?> x && b instanceof List<?> y) {
            if (x.size() != y.size()) {
                return false;
            }
            for (int i = 0; i < x.size(); i++) {
                if (!same(x.get(i), y.get(i))) {
                    return false;
                }
            }
            return true;
        }
        return a instanceof byte[] x && b instanceof byte[] y ? Arrays.equals(x, y) : Objects.equals(a, b);
    }

    private static void require(boolean ok, String name) {
        if (!ok) {
            throw new AssertionError("failed: " + name);
        }
    }

    private interface Action {
        void run() throws Exception;
    }

    private static void rejects(Action action, String name) throws Exception {
        try {
            action.run();
        } catch (RojsonException e) {
            return;
        }
        throw new AssertionError("should reject: " + name);
    }

    enum Status { OPEN, PAID }

    record Item(String sku, int quantity, BigDecimal price) {
    }

    record Order(long id, UUID key, Status status, Instant createdAt, LocalDate deliveryDate, List<Item> items, Map<String, Integer> ratings,
            Optional<String> coupon, byte[] photo, double[] measurements, boolean paid) {
    }

    public static class Person {
        private String name;
        public Integer age;
        public transient String secret = "never written";

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
        }
    }

    record IntegerHolder(BigInteger v) {
    }

    record DecimalHolder(BigDecimal v) {
    }

    record Pair(int a, String b) {
    }

    public static void main(String[] args) throws Exception {
        if (args.length > 0) {
            exchange(args[0]);
            return;
        }
        Map<?, ?> kit = (Map<?, ?>) Json.parse(Files.readString(Path.of(System.getProperty("kit", "spec/conformance.json"))));
        HexFormat hex = HexFormat.of();
        for (Object entry : (List<?>) kit.get("valid")) {
            Map<?, ?> testCase = (Map<?, ?>) entry;
            Object value = Json.parse((String) testCase.get("json"));
            String name = (String) testCase.get("name");
            require(same(Rojson.decode(hex.parseHex((String) testCase.get("hex"))), value), name);
            require(same(Rojson.decode(Rojson.encode(value)), value), name + ", rewritten");
            require(same(Rojson.decode(Rojson.encode(value, false)), value), name + ", rewritten without compression");
        }
        for (Object entry : (List<?>) kit.get("invalid")) {
            Map<?, ?> testCase = (Map<?, ?>) entry;
            rejects(() -> Rojson.decode(hex.parseHex((String) testCase.get("hex"))), (String) testCase.get("name"));
        }

        List<Object> rows = new ArrayList<>();
        for (long i = 0; i < 5000; i++) {
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("id", i);
            row.put("t", "text " + i % 9);
            row.put("v", i / 4.0);
            row.put("q", i % 7 == 0 ? null : i);
            if (i % 3 == 0) {
                row.put("日本", List.of(i, "x"));
            }
            rows.add(row);
        }
        byte[] encoded = Rojson.encode(rows);
        require(same(Rojson.decode(encoded), rows), "table");
        require(((List<?>) Rojson.reader().fields("v").decode(encoded)).get(2).equals(Map.of("v", 0.5)), "one field");
        rejects(() -> Rojson.reader().maxValues(100).decode(encoded), "maxValues");
        rejects(() -> Rojson.reader().maxBytes(100).decode(encoded), "maxBytes");
        rejects(() -> Rojson.decode(Rojson.encode(Map.of("v", "9".repeat(5000))), IntegerHolder.class), "integer with too many digits");
        rejects(() -> Rojson.decode(Rojson.encode(Map.of("v", "1E+1000000000")), DecimalHolder.class), "huge exponent");
        require(Rojson.decode(Rojson.encode(Map.of("v", "9".repeat(4300))), IntegerHolder.class).v().bitLength() > 14000, "integer at the limit");
        for (int i = 0; i < Math.min(500, encoded.length); i++) {
            byte[] cut = Arrays.copyOf(encoded, i);
            rejects(() -> Rojson.decode(cut), "truncated");
        }

        Order order = new Order(7, UUID.randomUUID(), Status.PAID, Instant.parse("2026-12-30T14:00:00.250Z"), LocalDate.of(2027, 1, 5),
                List.of(new Item("A-1", 2, new BigDecimal("59.90"))), Map.of("service", 5), Optional.of("SAVE10"), new byte[] {-1, 0, 1},
                new double[] {1.5, 2}, true);
        Order copy = Rojson.decodeList(Rojson.encode(List.of(order, order)), Order.class).get(1);
        require(copy.id == 7 && copy.key.equals(order.key) && copy.status == Status.PAID && copy.createdAt.equals(order.createdAt) && copy.deliveryDate.equals(order.deliveryDate)
                && copy.items.get(0).price.compareTo(order.items.get(0).price) == 0 && copy.items.get(0).quantity == 2 && copy.ratings.equals(order.ratings)
                && copy.coupon.equals(order.coupon) && Arrays.equals(copy.photo, order.photo) && Arrays.equals(copy.measurements, order.measurements) && copy.paid, "record");
        Person person = new Person();
        person.setName("Kelly");
        person.age = 25;
        require(same(Rojson.decode(Rojson.encode(person)), Map.of("name", "Kelly", "age", 25L)), "class with getters");
        Person personCopy = Rojson.decode(Rojson.encode(person), Person.class);
        require("Kelly".equals(personCopy.getName()) && personCopy.age == 25, "class with setters");
        require(Rojson.decode(Rojson.encode(Map.of("b", "x")), Pair.class).equals(new Pair(0, "x")), "absent field");
        rejects(() -> Rojson.decode(Rojson.encode(Map.of("a", 1L << 40)), Pair.class), "int out of range");
        rejects(() -> Rojson.decode(Rojson.encode(Map.of("a", "x")), Pair.class), "text into int");
        require(Rojson.decode(Rojson.encode(LocalDateTime.of(2026, 1, 2, 3, 0))).equals("2026-01-02T03:00:00"), "LocalDateTime");
        require(Rojson.decode(Rojson.encode(OffsetDateTime.parse("2026-01-02T03:00-03:00"))).equals("2026-01-02T03:00:00-03:00"), "OffsetDateTime");
        require(Rojson.decode(Rojson.encode(0.1f)).equals(0.1), "float");
        require(same(Rojson.decode(Rojson.encode(new long[] {Long.MIN_VALUE, Long.MAX_VALUE, 0})), List.of(Long.MIN_VALUE, Long.MAX_VALUE, 0L)), "extremes");
        require(same(Rojson.decode(Rojson.encode(Map.of(5, "a"))), Map.of("5", "a")), "numeric key");

        List<Object> cycle = new ArrayList<>();
        cycle.add(cycle);
        Map<Object, Object> nullKey = new LinkedHashMap<>();
        nullKey.put(null, 1);
        Map<Object, Object> duplicateKey = new LinkedHashMap<>();
        duplicateKey.put(1, 1);
        duplicateKey.put("1", 2);
        for (Object invalid : new Object[] {"\ud800", Map.of("\ud800", 1), new Object(), cycle, nullKey, duplicateKey, new BigDecimal("0.12345678901234567890"),
                (Runnable) () -> { }, BigInteger.TEN.pow(5000)}) {
            rejects(() -> Rojson.encode(invalid), String.valueOf(invalid.getClass()));
            rejects(() -> Rojson.encode(List.of(Map.of("a", invalid))), invalid.getClass() + " in a list");
        }

        byte[] photo = new byte[200_000];
        new Random(1).nextBytes(photo);
        byte[] photoDocument = Rojson.encode(Map.of("photo", photo));
        require(photoDocument.length < 200_100 && same(Rojson.decode(photoDocument), Map.of("photo", photo)), "photo");

        ByteArrayOutputStream sink = new ByteArrayOutputStream();
        try (Rojson.StreamWriter writer = Rojson.streamWriter(sink, false)) {
            for (Object x : rows.subList(0, 2500)) {
                writer.write(x);
            }
        }
        try (Rojson.StreamWriter writer = Rojson.streamWriter(sink, true)) {
            for (Object x : rows.subList(2500, 5000)) {
                writer.write(x);
            }
        }
        byte[] all = sink.toByteArray();
        require(same(collect(all), rows), "stream");
        rejects(() -> Rojson.decode(all), "stream in place of a document");
        rejects(() -> collect(Arrays.copyOf(all, all.length - 1)), "truncated stream");
        System.out.println("OK: " + ((List<?>) kit.get("valid")).size() + " valid cases, " + ((List<?>) kit.get("invalid")).size() + " invalid");
    }

    private static List<Object> collect(byte[] encoded) throws IOException {
        List<Object> list = new ArrayList<>();
        Iterator<Object> records = Rojson.reader().stream(new ByteArrayInputStream(encoded), Object.class);
        records.forEachRemaining(list::add);
        return list;
    }

    private static void exchange(String mode) throws IOException {
        StringBuilder out = new StringBuilder();
        for (String line : new String(System.in.readAllBytes(), StandardCharsets.UTF_8).split("\n", -1)) {
            if (mode.equals("read")) {
                try {
                    Json.write(Rojson.decode(HexFormat.of().parseHex(line)), out);
                } catch (RojsonException e) {
                    out.append("ERROR");
                }
            } else {
                out.append(HexFormat.of().formatHex(Rojson.encode(Json.parse(line), mode.equals("write"))));
            }
            out.append('\n');
        }
        System.out.write(out.toString().getBytes(StandardCharsets.UTF_8));
        System.out.flush();
    }
}
