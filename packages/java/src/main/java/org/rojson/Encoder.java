package org.rojson;

import static org.rojson.WireFormat.*;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.time.DateTimeException;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.zip.CRC32;
import java.util.zip.Deflater;

final class Encoder {
    private static final int MIN_SIZED_FIELD = 64, MIN_SIZED_RECORD_FIELD = 1024;
    private static final int MIN_ZERO_TERMINATED_TOTAL = 48, MIN_ZERO_TERMINATED_AVERAGE = 6;
    private static final int MAX_SINGLE_BLOCK = 65536, MIN_COMPRESSIBLE = 48;

    private boolean singleBlock;
    private long sizeBudget;

    private record EncodedColumn(int type, ByteWriter payload) {
    }

    static byte[] encode(Object value, boolean compress) {
        Encoder encoder = new Encoder();
        value = TypeMapper.simplify(value);
        if (compress) {
            encoder.sizeBudget = MAX_SINGLE_BLOCK;
            encoder.spendSize(value, 0);
            encoder.singleBlock = encoder.sizeBudget >= 0;
        }
        EncodedColumn root = encoder.encodeColumn(Arrays.asList(value), 0);
        ByteWriter body = new ByteWriter(root.payload.size + 1).putByte(root.type).put(root.payload);
        ByteWriter out = null;
        if (compress && body.size >= MIN_COMPRESSIBLE && !isIncompressible(body)) {
            ByteWriter deflated = new ByteWriter(body.size / 4 + 64).put(new byte[] {'R', 'O', 'J', (byte) (FORMAT_VERSION | COMPRESSED)});
            deflate(body.buffer, 0, body.size, body.size > 1 << 20 ? 3 : 6, deflated.putVarint(body.size));
            if (deflated.size < body.size + 4) {
                out = deflated;
            }
        }
        if (out == null) {
            out = new ByteWriter(body.size + 8).put(new byte[] {'R', 'O', 'J', FORMAT_VERSION}).put(body);
        }
        CRC32 crc = new CRC32();
        crc.update(out.buffer, 0, out.size);
        long checksum = crc.getValue();
        for (int i = 0; i < 4; i++) {
            out.putByte((int) (checksum >> 8 * i));
        }
        return out.toByteArray();
    }

    private void spendSize(Object x, int depth) {
        if (x instanceof String s) {
            sizeBudget -= s.length();
        } else if (x instanceof byte[] b) {
            sizeBudget -= b.length;
        } else {
            sizeBudget--;
            if (depth > MAX_DEPTH) {
                return;
            }
            Iterable<?> items = x instanceof List<?> l ? l : x instanceof Map<?, ?> m ? m.values() : List.of();
            for (Object y : items) {
                if (sizeBudget < 0) {
                    return;
                }
                spendSize(TypeMapper.simplify(y), depth + 1);
            }
        }
    }

    private static int deflate(byte[] b, int start, int length, int level, ByteWriter out) {
        Deflater d = new Deflater(level, true);
        try {
            d.setInput(b, start, length);
            d.finish();
            int before = out.size;
            while (!d.finished()) {
                out.reserve(8192);
                out.size += d.deflate(out.buffer, out.size, out.buffer.length - out.size);
            }
            return out.size - before;
        } finally {
            d.end();
        }
    }

    private static boolean isIncompressible(ByteWriter c) {
        if (c.size < 65536) {
            return false;
        }
        for (int i = 0; i < 5; i++) {
            if (deflate(c.buffer, (c.size - 8192) / 4 * i, 8192, 6, new ByteWriter(9000)) < 0.99 * 8192) {
                return false;
            }
        }
        return deflate(c.buffer, (c.size - 32768) / 2, 32768, 6, new ByteWriter(33000)) >= 0.99 * 32768;
    }

    private static ByteWriter writeUints(long[] v, ByteWriter out) {
        int n = v.length;
        if (n < 2) {
            return n == 0 ? out : out.putVarint(v[0]);
        }
        long combined = 0;
        for (long x : v) {
            combined |= x;
        }
        int bits = 64 - Long.numberOfLeadingZeros(combined);
        int width = bits <= 2 ? bits : Integer.highestOneBit(bits * 2 - 1);
        out.putByte(width);
        if (width == 0) {
            return out;
        }
        int length = (int) (((long) n * width + 7) / 8);
        out.reserve(length);
        byte[] b = out.buffer;
        int p = out.size;
        if (width < 8) {
            int perByte = 8 / width;
            Arrays.fill(b, p, p + length, (byte) 0);
            for (int i = 0; i < n; i++) {
                b[p + i / perByte] |= (byte) (v[i] << i % perByte * width);
            }
        } else {
            for (int j = 0; j < width; j += 8) {
                for (int i = 0; i < n; i++) {
                    b[p++] = (byte) (v[i] >>> j);
                }
            }
        }
        out.size += length;
        return out;
    }

    private static ByteWriter writeUints(int[] v, ByteWriter out) {
        return writeUints(Arrays.stream(v).asLongStream().toArray(), out);
    }

    private static ByteWriter writeBitmap(boolean[] v, ByteWriter out) {
        byte[] b = new byte[(v.length + 7) / 8];
        for (int i = 0; i < v.length; i++) {
            if (v[i]) {
                b[i / 8] |= (byte) (1 << i % 8);
            }
        }
        return out.put(b);
    }

    private static ByteWriter writeInts(long[] v, ByteWriter out) {
        int n = v.length;
        if (n < 2) {
            return n == 0 ? out : out.putZigzag(v[0]);
        }
        long min = v[0], minDelta = Long.MAX_VALUE;
        boolean deltasFit = true;
        for (int i = 1; i < n; i++) {
            min = Math.min(min, v[i]);
            long d = v[i] - v[i - 1];
            deltasFit &= ((v[i] ^ v[i - 1]) & (v[i] ^ d)) >= 0;
            minDelta = Math.min(minDelta, d);
        }
        long[] u = new long[n];
        for (int i = 0; i < n; i++) {
            u[i] = v[i] - min;
        }
        ByteWriter best = writeUints(u, new ByteWriter().putByte(0).putZigzag(min));
        if (deltasFit) {
            u = new long[n - 1];
            for (int i = 1; i < n; i++) {
                u[i - 1] = v[i] - v[i - 1] - minDelta;
            }
            ByteWriter delta = writeUints(u, new ByteWriter().putByte(1).putZigzag(v[0]).putZigzag(minDelta));
            if (delta.size < best.size) {
                best = delta;
            }
        }
        return out.put(best);
    }

    private static byte[] utf8(String s) {
        for (int i = 0; i < s.length(); i++) {
            if (Character.isSurrogate(s.charAt(i))) {
                if (!Character.isHighSurrogate(s.charAt(i)) || i + 1 == s.length() || !Character.isLowSurrogate(s.charAt(i + 1))) {
                    throw new RojsonException("text with a lone surrogate");
                }
                i++;
            }
        }
        return s.getBytes(StandardCharsets.UTF_8);
    }

    private ByteWriter writeTexts(List<String> v, ByteWriter out) {
        byte[][] b = new byte[v.size()][];
        long total = 0;
        boolean zero = false;
        for (int i = 0; i < b.length; i++) {
            b[i] = utf8(v.get(i));
            total += b[i].length;
            zero = zero || v.get(i).indexOf('\0') >= 0;
        }
        if (singleBlock && b.length > 1 && !zero && total + b.length >= MIN_ZERO_TERMINATED_TOTAL && total >= (long) MIN_ZERO_TERMINATED_AVERAGE * b.length) {
            out.putByte(ZERO_TERMINATED);
            for (byte[] x : b) {
                out.put(x).putByte(0);
            }
            return out;
        }
        return writeBlobs(b, out);
    }

    private static ByteWriter writeBlobs(byte[][] v, ByteWriter out) {
        long[] lengths = new long[v.length];
        for (int i = 0; i < v.length; i++) {
            lengths[i] = v[i].length;
        }
        writeUints(lengths, out);
        for (byte[] x : v) {
            out.put(x);
        }
        return out;
    }

    private static ByteWriter encodeDecimals(double[] v) {
        long[] out = new long[v.length];
        for (int scale = 0, i = 0; ; ) {
            double power = POWERS_OF_TEN[scale];
            for (; i < v.length; i++) {
                double scaled = Math.rint(v[i] * power);
                if (!(Math.abs(scaled) <= MAX_SAFE_INTEGER) || (v[i] == 0 && 1 / v[i] < 0)) {
                    return null;
                }
                if (scaled / power != v[i]) {
                    break;
                }
                out[i] = (long) scaled;
            }
            if (i == v.length) {
                return writeInts(out, new ByteWriter().putByte(scale));
            }
            if (++scale > MAX_SCALE) {
                return null;
            }
            i = 0;
        }
    }

    private static int digits(String s, int p, int n) {
        int x = 0;
        for (int end = p + n; p < end; p++) {
            int c = s.charAt(p) - '0';
            if (c < 0 || c > 9) {
                return -1;
            }
            x = 10 * x + c;
        }
        return x;
    }

    private static long epochDay(String s) {
        int year = digits(s, 0, 4), month = digits(s, 5, 2), day = digits(s, 8, 2);
        if (year < 1 || month < 1 || day < 1 || s.charAt(4) != '-' || s.charAt(7) != '-') {
            return Long.MIN_VALUE;
        }
        try {
            return LocalDate.of(year, month, day).toEpochDay();
        } catch (DateTimeException e) {
            return Long.MIN_VALUE;
        }
    }

    private static ByteWriter encodeDates(List<String> v) {
        String first = v.get(0);
        int n = v.size();
        long[] out = new long[n];
        if (first.length() < 10 || epochDay(first) == Long.MIN_VALUE) {
            return null;
        }
        if (first.length() == 10) {
            for (int i = 0; i < n; i++) {
                if (v.get(i).length() != 10 || (out[i] = epochDay(v.get(i))) == Long.MIN_VALUE) {
                    return null;
                }
            }
            return writeInts(out, new ByteWriter().putByte(0).putByte(0));
        }
        char separator = first.charAt(10);
        if (first.length() < 19 || (separator != 'T' && separator != ' ')) {
            return null;
        }
        int p = 19;
        if (p < first.length() && first.charAt(p) == '.') {
            for (p++; p < first.length() && first.charAt(p) >= '0' && first.charAt(p) <= '9'; ) {
                p++;
            }
        }
        String offset = first.substring(p);
        if (!OFFSET_PATTERN.matcher(offset).matches()) {
            return null;
        }
        int wholeLength = 19 + offset.length(), fractionDigits = 0;
        boolean omitsZeroFraction = false;
        for (String s : v) {
            int extra = s.length() - wholeLength - 1;
            if (extra == -1) {
                omitsZeroFraction = true;
            } else if ((extra != 3 && extra != 6) || (fractionDigits != 0 && extra != fractionDigits) || s.charAt(19) != '.') {
                return null;
            } else {
                fractionDigits = extra;
            }
        }
        omitsZeroFraction = omitsZeroFraction && fractionDigits != 0;
        long unitsPerSecond = (long) POWERS_OF_TEN[fractionDigits];
        for (int i = 0; i < n; i++) {
            String s = v.get(i);
            boolean hasFraction = s.length() != wholeLength;
            long day = epochDay(s);
            int hour = digits(s, 11, 2), minute = digits(s, 14, 2), second = digits(s, 17, 2);
            int fraction = hasFraction ? digits(s, 20, fractionDigits) : 0;
            if (day == Long.MIN_VALUE || hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 || fraction < 0
                    || s.charAt(10) != separator || s.charAt(13) != ':' || s.charAt(16) != ':' || !s.endsWith(offset)
                    || (omitsZeroFraction && hasFraction && fraction == 0)) {
                return null;
            }
            out[i] = (86400 * day + 3600 * hour + 60 * minute + second) * unitsPerSecond + fraction;
        }
        int layout = 1 + fractionDigits / 3 + (separator == ' ' ? 4 : 0) + (omitsZeroFraction ? 8 : 0);
        return writeInts(out, new ByteWriter().putByte(layout).putSized(offset.getBytes(StandardCharsets.US_ASCII)));
    }

    private static ByteWriter encodeUuids(List<String> v) {
        ByteWriter out = new ByteWriter(16 * v.size());
        for (String s : v) {
            if (s.length() != 36) {
                return null;
            }
            int high = -1;
            for (int i = 0; i < 36; i++) {
                char c = s.charAt(i);
                if (i == 8 || i == 13 || i == 18 || i == 23) {
                    if (c != '-') {
                        return null;
                    }
                    continue;
                }
                int x = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
                if (x < 0) {
                    return null;
                }
                if (high < 0) {
                    high = x;
                } else {
                    out.putByte(high << 4 | x);
                    high = -1;
                }
            }
        }
        return out;
    }

    @SuppressWarnings("unchecked")
    private EncodedColumn encodePlain(List<?> v, int kind) {
        int n = v.size();
        switch (kind) {
            case INT: {
                long[] x = new long[n];
                for (int i = 0; i < n; i++) {
                    if (v.get(i) instanceof BigInteger) {
                        List<String> s = new ArrayList<>(n);
                        for (Object y : v) {
                            s.add(y.toString());
                            if (s.get(s.size() - 1).length() > MAX_DIGITS) {
                                throw new RojsonException("integer too large");
                            }
                        }
                        return new EncodedColumn(BIG_INT, writeTexts(s, new ByteWriter()));
                    }
                    x[i] = (Long) v.get(i);
                }
                return new EncodedColumn(INT, writeInts(x, new ByteWriter()));
            }
            case FLOAT: {
                double[] x = new double[n];
                for (int i = 0; i < n; i++) {
                    x[i] = (Double) v.get(i);
                }
                ByteWriter d = encodeDecimals(x);
                if (d != null) {
                    return new EncodedColumn(DECIMAL, d);
                }
                ByteWriter out = new ByteWriter(8 * n);
                for (int j = 0; j < 64; j += 8) {
                    for (double y : x) {
                        out.buffer[out.size++] = (byte) (Double.doubleToLongBits(y) >>> j);
                    }
                }
                return new EncodedColumn(FLOAT, out);
            }
            case BYTES:
                return new EncodedColumn(BYTES, writeBlobs(v.toArray(new byte[0][]), new ByteWriter()));
            default:
                List<String> s = (List<String>) v;
                ByteWriter u = encodeUuids(s);
                if (u != null) {
                    return new EncodedColumn(UUID, u);
                }
                ByteWriter d = encodeDates(s);
                return d != null ? new EncodedColumn(DATE, d) : new EncodedColumn(TEXT, writeTexts(s, new ByteWriter()));
        }
    }

    private EncodedColumn encodeScalars(List<?> v, int kind) {
        EncodedColumn plain = encodePlain(v, kind);
        int n = v.size();
        if (n < 2 || plain.payload.size <= n || kind == BYTES) {
            return plain;
        }
        if (n > 1024 && new HashSet<>(v.subList(0, 1024)).size() == 1024) {
            return plain;
        }
        Map<Object, Integer> positions = new HashMap<>();
        List<Object> distinct = new ArrayList<>();
        long[] indices = new long[n];
        for (int i = 0; i < n; i++) {
            Integer k = positions.get(v.get(i));
            if (k == null) {
                k = distinct.size();
                if (2 * (k + 1) > n) {
                    return plain;
                }
                distinct.add(v.get(i));
                positions.put(v.get(i), k);
            }
            indices[i] = k;
        }
        EncodedColumn u = encodePlain(distinct, kind);
        ByteWriter dictionary = writeUints(indices, new ByteWriter(u.payload.size + n + 16).putVarint(distinct.size()).putByte(u.type).put(u.payload));
        return dictionary.size < plain.payload.size ? new EncodedColumn(DICTIONARY, dictionary) : plain;
    }

    private static int kindOf(Object x) {
        return x instanceof String ? TEXT : x instanceof Long || x instanceof BigInteger ? INT : x instanceof Double ? FLOAT
                : x instanceof Boolean ? BOOL : x instanceof List ? LIST : x instanceof byte[] ? BYTES : OBJECT;
    }

    private EncodedColumn encodeColumn(List<?> raw, int depth) {
        if (depth > MAX_DEPTH) {
            throw new RojsonException("more than " + MAX_DEPTH + " levels");
        }
        int n = raw.size();
        List<Object> v = new ArrayList<>(n);
        boolean[] nulls = new boolean[n];
        int i = 0;
        for (Object x : raw) {
            x = TypeMapper.simplify(x);
            if (x == null) {
                nulls[i] = true;
            } else {
                v.add(x);
            }
            i++;
        }
        if (v.isEmpty()) {
            return new EncodedColumn(NULL, new ByteWriter(0));
        }
        EncodedColumn c = encodeValues(v, depth);
        return v.size() == n ? c : new EncodedColumn(c.type | HAS_NULLS, writeBitmap(nulls, new ByteWriter(c.payload.size + n / 8 + 1)).put(c.payload));
    }

    private EncodedColumn encodeValues(List<Object> v, int depth) {
        int n = v.size();
        int[] kinds = new int[n];
        int[] partOfKind = new int[16];
        Arrays.fill(partOfKind, -1);
        List<List<Object>> parts = new ArrayList<>();
        int firstKind = kindOf(v.get(0));
        boolean mixed = false;
        for (int i = 0; i < n; i++) {
            kinds[i] = kindOf(v.get(i));
            mixed |= kinds[i] != firstKind;
        }
        if (mixed) {
            for (int i = 0; i < n; i++) {
                int c = kinds[i];
                if (partOfKind[c] < 0) {
                    partOfKind[c] = parts.size();
                    parts.add(new ArrayList<>());
                }
                parts.get(kinds[i] = partOfKind[c]).add(v.get(i));
            }
            ByteWriter out = writeUints(kinds, new ByteWriter().putVarint(parts.size()));
            for (List<Object> p : parts) {
                EncodedColumn c = encodeColumn(p, depth + 1);
                out.putByte(c.type).put(c.payload);
            }
            return new EncodedColumn(MIXED, out);
        }
        switch (firstKind) {
            case BOOL: {
                boolean[] x = new boolean[n];
                for (int i = 0; i < n; i++) {
                    x[i] = (Boolean) v.get(i);
                }
                return new EncodedColumn(BOOL, writeBitmap(x, new ByteWriter()));
            }
            case LIST: {
                long[] lengths = new long[n];
                List<Object> items = new ArrayList<>();
                for (int i = 0; i < n; i++) {
                    List<?> l = (List<?>) v.get(i);
                    int before = items.size();
                    items.addAll(l);
                    lengths[i] = items.size() - before;
                }
                EncodedColumn c = encodeColumn(items, depth + 1);
                return new EncodedColumn(LIST, writeUints(lengths, new ByteWriter(c.payload.size + 16)).putByte(c.type).put(c.payload));
            }
            case OBJECT:
                return encodeObjects(v, depth);
            default:
                return encodeScalars(v, firstKind);
        }
    }

    private static final class Field {
        final String name;
        final List<Object> values;
        int denseRows = -1;
        int lastRow = -1;
        int[] rows;
        int rowCount;

        Field(String name, int n) {
            this.name = name;
            values = new ArrayList<>(n);
        }

        void add(int row, Object value) {
            if (lastRow == row) {
                throw new RojsonException("different keys with the same text: " + name);
            }
            lastRow = row;
            if (denseRows < 0 && values.size() != row) {
                denseRows = values.size();
                rows = new int[4];
            }
            if (denseRows >= 0) {
                if (rowCount == rows.length) {
                    rows = Arrays.copyOf(rows, 2 * rowCount);
                }
                rows[rowCount++] = row;
            }
            values.add(value);
        }

        boolean[] absent(int n) {
            boolean[] out = new boolean[n];
            Arrays.fill(out, denseRows < 0 ? values.size() : denseRows, n, true);
            for (int i = 0; i < rowCount; i++) {
                out[rows[i]] = false;
            }
            return out;
        }
    }

    private static boolean hasControlCharacter(String s) {
        for (int i = 0; i < s.length(); i++) {
            if (s.charAt(i) < 0x20) {
                return true;
            }
        }
        return false;
    }

    private static String fieldName(Object k) {
        if (k instanceof String s) {
            return s;
        }
        if (k instanceof Enum<?> e) {
            return e.name();
        }
        if (k instanceof Number || k instanceof java.util.UUID || k instanceof Character || k instanceof Boolean) {
            return k.toString();
        }
        throw new RojsonException("field name must be text: " + (k == null ? "null" : k.getClass().getName()));
    }

    private EncodedColumn encodeObjects(List<Object> v, int depth) {
        int n = v.size();
        List<Field> fields = new ArrayList<>();
        Map<String, Integer> fieldPositions = new HashMap<>();
        long total = 0;
        boolean hasControl = false;
        for (int i = 0; i < n; i++) {
            int j = 0;
            for (Map.Entry<?, ?> e : ((Map<?, ?>) v.get(i)).entrySet()) {
                String name = fieldName(e.getKey());
                if (j >= fields.size() || !fields.get(j).name.equals(name)) {
                    Integer k = fieldPositions.putIfAbsent(name, fields.size());
                    if (k == null) {
                        k = fields.size();
                        fields.add(new Field(name, i == 0 && fields.size() < 256 ? n : 4));
                        hasControl |= hasControlCharacter(name);
                    }
                    j = k;
                }
                fields.get(j++).add(i, e.getValue());
                total++;
            }
        }
        if (prefersMap(fields, n, total) || (n == 1 && hasControl)) {
            List<String> names = new ArrayList<>();
            List<Object> values = new ArrayList<>();
            long[] lengths = new long[n];
            for (int i = 0; i < n; i++) {
                for (Map.Entry<?, ?> e : ((Map<?, ?>) v.get(i)).entrySet()) {
                    names.add(fieldName(e.getKey()));
                    values.add(e.getValue());
                    lengths[i]++;
                }
            }
            EncodedColumn k = encodeScalars(names, TEXT), c = encodeColumn(values, depth + 1);
            return new EncodedColumn(MAP, writeUints(lengths, new ByteWriter(k.payload.size + c.payload.size + 16)).putByte(k.type).put(k.payload).putByte(c.type).put(c.payload));
        }
        if (n == 1) {
            ByteWriter out = new ByteWriter();
            for (Field c : fields) {
                writeRecordField(c.name, c.values.get(0), depth, out);
            }
            return new EncodedColumn(OBJECT, out.putByte(RECORD_END));
        }
        if (n <= 16 && total > 0 && (long) fields.size() * n >= 2 * total && !hasControl) {
            ByteWriter out = new ByteWriter();
            for (Object o : v) {
                for (Map.Entry<?, ?> e : ((Map<?, ?>) o).entrySet()) {
                    writeRecordField(fieldName(e.getKey()), e.getValue(), depth, out);
                }
                out.putByte(RECORD_END);
            }
            return new EncodedColumn(RECORDS, out);
        }
        ByteWriter out = new ByteWriter().putVarint(fields.size());
        for (Field field : fields) {
            EncodedColumn column = encodeColumn(field.values, depth + 1);
            int type = column.type;
            ByteWriter payload = column.payload;
            if (field.values.size() < n) {
                type |= HAS_ABSENT;
                payload = writeBitmap(field.absent(n), new ByteWriter(payload.size + n / 8 + 1)).put(payload);
            }
            out.putSized(utf8(field.name));
            if (!singleBlock && payload.size >= MIN_SIZED_FIELD) {
                out.putByte(type | HAS_LENGTH).putVarint(payload.size).put(payload);
            } else {
                out.putByte(type).put(payload);
            }
        }
        return new EncodedColumn(OBJECT, out);
    }

    private static boolean prefersMap(List<Field> fields, int n, long total) {
        long k = fields.size();
        if (k <= 32) {
            return false;
        }
        if (k * n > 8 * total) {
            return true;
        }
        if (total >= 4 * k) {
            return false;
        }
        int kind = -1;
        for (Field field : k > 1024 ? List.<Field>of() : fields) {
            for (Object x : field.values) {
                x = TypeMapper.simplify(x);
                if (x != null) {
                    if (kind >= 0 && kind != kindOf(x)) {
                        return false;
                    }
                    kind = kindOf(x);
                }
            }
        }
        return true;
    }

    private void writeRecordField(String name, Object x, int depth, ByteWriter out) {
        out.put(utf8(name));
        x = TypeMapper.simplify(x);
        EncodedColumn c = encodeColumn(Collections.singletonList(x), depth + 1);
        if (c.type == TEXT) {
            byte[] b = utf8((String) x);
            if ((singleBlock || b.length < MIN_SIZED_RECORD_FIELD) && ((String) x).indexOf('\0') < 0) {
                out.putByte(TEXT).put(b).putByte(0);
                return;
            }
        }
        if (c.type == TEXT || (!singleBlock && c.payload.size >= MIN_SIZED_RECORD_FIELD)) {
            out.putByte(c.type | RECORD_HAS_LENGTH).putVarint(c.payload.size).put(c.payload);
        } else {
            out.putByte(c.type).put(c.payload);
        }
    }
}
