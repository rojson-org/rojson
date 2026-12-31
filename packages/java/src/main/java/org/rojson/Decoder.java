package org.rojson;

import static org.rojson.WireFormat.*;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.zip.CRC32;
import java.util.zip.DataFormatException;
import java.util.zip.Inflater;

final class Decoder {
    private static final int TEXT_TYPES = 1 << TEXT | 1 << DICTIONARY | 1 << DATE | 1 << UUID;
    private static final int SCALAR_TYPES = 1 << INT | 1 << FLOAT | 1 << DECIMAL | 1 << TEXT | 1 << BIG_INT | 1 << DATE | 1 << UUID | 1 << BYTES;
    private static final int DATE_LAYOUTS = 0b1100_1100_1110_1111;
    private static final int LONG_NAME = 64;
    private static final Object ABSENT = new Object();
    private static final byte[] HEX_DIGITS = "0123456789abcdef".getBytes(StandardCharsets.US_ASCII);

    private static final class Budget {
        long values, bytes;
    }

    private byte[] data;
    private int position, end;
    private final Budget budget;
    private boolean compressed;

    private Decoder(byte[] data, int position, int end, Budget budget, boolean compressed) {
        this.data = data;
        this.position = position;
        this.end = end;
        this.budget = budget;
        this.compressed = compressed;
    }

    static Object decode(byte[] data, Set<String> fields, Long maxValues, Long maxBytes) {
        int n = data.length;
        if (n < 3 || data[0] != 'R' || data[1] != 'O' || data[2] != 'J') {
            throw new RojsonException("not a ROJSON document");
        }
        if (n > 3 && data[3] == 'S') {
            throw new RojsonException("this is a stream: use Rojson.reader().stream");
        }
        if (n < 4 || (data[3] & ~COMPRESSED & 0xff) != FORMAT_VERSION) {
            throw new RojsonException("unsupported format version");
        }
        CRC32 crc = new CRC32();
        crc.update(data, 0, Math.max(n - 4, 0));
        long checksum = 0;
        for (int i = 1; n >= 9 && i <= 4; i++) {
            checksum = checksum << 8 | data[n - i] & 0xff;
        }
        if (n < 9 || checksum != crc.getValue()) {
            throw new RojsonException("checksum mismatch: truncated or corrupted data");
        }
        Budget budget = new Budget();
        budget.values = Math.min(maxValues == null ? Math.min(50_000_000, 262_144 + 8L * n) : maxValues, Integer.MAX_VALUE - 16);
        budget.bytes = Math.min(maxBytes == null ? Math.min(1L << 30, (16L << 20) + 64L * n) : maxBytes, Integer.MAX_VALUE - 16);
        Decoder decoder = new Decoder(data, 4, n - 4, budget, false);
        if ((data[3] & COMPRESSED) != 0) {
            decoder.decompress();
        }
        Object root = decoder.readColumn(1, 0, fields, decoder.nextByte())[0];
        decoder.expectEnd();
        return root;
    }

    private static RojsonException truncated() {
        return new RojsonException("truncated data");
    }

    private void spendName(String name, long uses) {
        if (name.length() * 3L <= LONG_NAME) {
            return;
        }
        long length = 0;
        for (int i = 0; i < name.length(); i++) {
            char c = name.charAt(i);
            length += c < 0x80 ? 1 : c < 0x800 || Character.isSurrogate(c) ? 2 : 3;
        }
        if (length <= LONG_NAME) {
            return;
        }
        if (length * uses > budget.bytes) {
            throw new RojsonException("field names above the byte limit");
        }
        budget.bytes -= length * uses;
    }

    private void spendValues(long n) {
        if (n > budget.values) {
            throw new RojsonException("too many values: above the limit");
        }
        budget.values -= n;
    }

    private int take(long n) {
        if (n < 0 || n > end - position) {
            throw truncated();
        }
        int start = position;
        position += (int) n;
        return start;
    }

    private int nextByte() {
        if (position >= end) {
            throw truncated();
        }
        return data[position++] & 0xff;
    }

    private long readVarint() {
        long n = 0;
        for (int d = 0; d < 70; d += 7) {
            int x = nextByte();
            if (d == 63 && x > 1) {
                break;
            }
            n |= (long) (x & 127) << d;
            if (x < 128) {
                return n;
            }
        }
        throw new RojsonException("varint above 64 bits");
    }

    private long readLength() {
        long n = readVarint();
        if (n < 0) {
            throw new RojsonException("length above the limit");
        }
        return n;
    }

    private long readZigzag() {
        long n = readVarint();
        return n >>> 1 ^ -(n & 1);
    }

    private String readText(long length) {
        int start = take(length);
        return utf8(data, start, (int) length);
    }

    private long[] readUints(int n) {
        long[] v = new long[n];
        if (n < 2) {
            if (n == 1) {
                v[0] = readVarint();
            }
            return v;
        }
        int width = nextByte();
        if (width > 64 || (width & width - 1) != 0) {
            throw new RojsonException("invalid width: " + width);
        }
        if (width == 0) {
            return v;
        }
        int start = take(((long) n * width + 7) / 8);
        if (width < 8) {
            int perByte = 8 / width, mask = (1 << width) - 1;
            for (int i = 0; i < n; i++) {
                v[i] = data[start + i / perByte] >> i % perByte * width & mask;
            }
            return v;
        }
        for (int j = 0; j < width; j += 8) {
            for (int i = 0; i < n; i++) {
                v[i] |= (data[start++] & 0xffL) << j;
            }
        }
        return v;
    }

    private boolean[] readBitmap(int n) {
        int start = take((n + 7L) / 8);
        boolean[] v = new boolean[n];
        for (int i = 0; i < n; i++) {
            v[i] = (data[start + i / 8] >> i % 8 & 1) != 0;
        }
        return v;
    }

    private static int countSet(boolean[] v) {
        int n = 0;
        for (boolean x : v) {
            n += x ? 1 : 0;
        }
        return n;
    }

    private long[] readInts(int n) {
        if (n < 2) {
            return n == 0 ? new long[0] : new long[] {readZigzag()};
        }
        int mode = nextByte();
        if (mode > 1) {
            throw new RojsonException("invalid integer mode: " + mode);
        }
        long v = mode == 1 ? readZigzag() : 0;
        long min = readZigzag();
        long[] u = readUints(n - mode), out = mode == 1 ? new long[n] : u;
        if (mode == 1) {
            out[0] = v;
        }
        for (int i = 0; i < u.length; i++) {
            long x = u[i], result = v + min + x;
            double approximate = (double) v + min + (x < 0 ? x + 0x1p64 : x);
            if (Math.abs(approximate - result) > 0x1p62) {
                throw new RojsonException("integer out of range");
            }
            out[i + mode] = result;
            if (mode == 1) {
                v = result;
            }
        }
        return out;
    }

    private String[] readTexts(int n) {
        String[] out = new String[n];
        if (n > 1 && position < end && data[position] == ZERO_TERMINATED) {
            position++;
            for (int i = 0; i < n; i++) {
                out[i] = readZeroTerminated();
            }
            return out;
        }
        int[] lengths = readLengths(n);
        for (int i = 0; i < n; i++) {
            out[i] = readText(lengths[i]);
        }
        return out;
    }

    private String readZeroTerminated() {
        int terminator = position;
        while (terminator < end && data[terminator] != 0) {
            terminator++;
        }
        if (terminator == end) {
            throw truncated();
        }
        String s = utf8(data, position, terminator - position);
        position = terminator + 1;
        return s;
    }

    private int[] readLengths(int n) {
        long[] u = readUints(n);
        int[] lengths = new int[n];
        long total = 0;
        for (int i = 0; i < n; i++) {
            if (u[i] < 0 || (total += u[i]) > end - position || total < 0) {
                throw truncated();
            }
            lengths[i] = (int) u[i];
        }
        return lengths;
    }

    private String[] readDates(int n) {
        int layout = nextByte();
        String offset = readText(readLength());
        if (layout > 15 || (DATE_LAYOUTS >> layout & 1) == 0 || !OFFSET_PATTERN.matcher(offset).matches()) {
            throw new RojsonException("invalid date layout");
        }
        if (layout == 0 && !offset.isEmpty()) {
            throw new RojsonException("date without time cannot have an offset");
        }
        int type = layout & 3;
        long perDay = UNITS_PER_DAY[type], perSecond = perDay / 86400, currentDay = Long.MIN_VALUE;
        char separator = (layout & 4) != 0 ? ' ' : 'T';
        String date = null, zeros = type == 2 ? "000" : "000000";
        long[] v = readInts(n);
        String[] out = new String[n];
        for (int i = 0; i < n; i++) {
            long day = Math.floorDiv(v[i], perDay), rest = v[i] - day * perDay;
            if (day < -719162 || day >= 2932897) {
                throw new RojsonException("date out of range");
            }
            if (day != currentDay) {
                currentDay = day;
                date = LocalDate.ofEpochDay(day).toString();
            }
            if (type == 0) {
                out[i] = date;
                continue;
            }
            int second = (int) (rest / perSecond), fraction = (int) (rest % perSecond);
            StringBuilder text = new StringBuilder(32).append(date).append(separator);
            appendTwoDigits(text, second / 3600).append(':');
            appendTwoDigits(text, second / 60 % 60).append(':');
            appendTwoDigits(text, second % 60);
            if (type > 1 && (fraction != 0 || (layout & 8) == 0)) {
                String digits = Integer.toString(fraction);
                text.append('.').append(zeros, 0, zeros.length() - digits.length()).append(digits);
            }
            out[i] = text.append(offset).toString();
        }
        return out;
    }

    private static StringBuilder appendTwoDigits(StringBuilder t, int x) {
        return t.append((char) ('0' + x / 10)).append((char) ('0' + x % 10));
    }

    private void decompress() {
        long length = readLength();
        if (length > budget.bytes) {
            throw new RojsonException("opened data above the byte limit");
        }
        budget.bytes -= length;
        if (length > 1032L * (end - position)) {
            throw new RojsonException("invalid compressed block");
        }
        byte[] out = new byte[(int) length + 1];
        Inflater inflater = new Inflater(true);
        try {
            inflater.setInput(data, position, end - position);
            int written = 0;
            while (!inflater.finished() && written < out.length) {
                int step = inflater.inflate(out, written, out.length - written);
                if (step == 0 && !inflater.finished()) {
                    break;
                }
                written += step;
            }
            if (written != length || !inflater.finished() || inflater.getRemaining() != 0) {
                throw new RojsonException("invalid compressed block");
            }
        } catch (DataFormatException e) {
            throw new RojsonException("invalid compressed block", e);
        } finally {
            inflater.end();
        }
        data = out;
        position = 0;
        end = (int) length;
        compressed = true;
    }

    private void expectEnd() {
        if (position != end) {
            throw new RojsonException("trailing bytes");
        }
    }

    private static Object[] expand(boolean[] marks, Object[] v, Object filler) {
        Object[] out = new Object[marks.length];
        for (int i = 0, k = 0; i < out.length; i++) {
            out[i] = marks[i] ? filler : v[k++];
        }
        return out;
    }

    private Object[] readColumn(int n, int depth, Set<String> fields, int type) {
        if (depth > MAX_DEPTH) {
            throw new RojsonException("more than " + MAX_DEPTH + " levels");
        }
        spendValues(n);
        if ((type & HAS_NULLS) == 0) {
            return readValues(type, n, depth, fields);
        }
        boolean[] nulls = readBitmap(n);
        return expand(nulls, readValues(type & ~HAS_NULLS, n - countSet(nulls), depth, fields), null);
    }

    private static Object[] box(long[] v) {
        Object[] out = new Object[v.length];
        for (int i = 0; i < out.length; i++) {
            out[i] = v[i];
        }
        return out;
    }

    private Object[] readValues(int type, int n, int depth, Set<String> fields) {
        switch (type) {
            case NULL:
                return new Object[n];
            case INT:
                return box(readInts(n));
            case FLOAT: {
                int start = take(8L * n);
                Object[] out = new Object[n];
                for (int i = 0; i < n; i++) {
                    long x = 0;
                    for (int j = 7; j >= 0; j--) {
                        x = x << 8 | data[start + j * n + i] & 0xff;
                    }
                    out[i] = Double.longBitsToDouble(x);
                }
                return out;
            }
            case DECIMAL: {
                int scale = nextByte();
                if (scale > MAX_SCALE) {
                    throw new RojsonException("invalid scale: " + scale);
                }
                long[] v = readInts(n);
                Object[] out = new Object[n];
                for (int i = 0; i < n; i++) {
                    if (v[i] > MAX_SAFE_INTEGER || v[i] < -MAX_SAFE_INTEGER) {
                        throw new RojsonException("integer out of range");
                    }
                    out[i] = v[i] / POWERS_OF_TEN[scale];
                }
                return out;
            }
            case TEXT:
                return readTexts(n);
            case DICTIONARY: {
                long count = readLength();
                if (count > n) {
                    throw new RojsonException("dictionary larger than its column");
                }
                spendValues(count);
                int t = nextByte();
                if (t > 15 || (SCALAR_TYPES >> t & 1) == 0) {
                    throw new RojsonException("dictionary of non-scalar values");
                }
                Object[] distinct = readValues(t, (int) count, depth, null), out = new Object[n];
                long[] indices = readUints(n);
                for (int i = 0; i < n; i++) {
                    if (indices[i] < 0 || indices[i] >= count) {
                        throw new RojsonException("index outside the dictionary");
                    }
                    out[i] = distinct[(int) indices[i]];
                }
                return out;
            }
            case BOOL: {
                boolean[] v = readBitmap(n);
                Object[] out = new Object[n];
                for (int i = 0; i < n; i++) {
                    out[i] = v[i];
                }
                return out;
            }
            case LIST: {
                int[] lengths = readCounts(n);
                Object[] v = readColumn(sum(lengths), depth + 1, fields, nextByte()), out = new Object[n];
                for (int i = 0, k = 0; i < n; i++) {
                    out[i] = new ArrayList<>(Arrays.asList(v).subList(k, k += lengths[i]));
                }
                return out;
            }
            case OBJECT:
                return readObjects(n, depth, fields);
            case MIXED:
                return readMixed(n, depth, fields);
            case BIG_INT: {
                String[] v = readTexts(n);
                Object[] out = new Object[n];
                for (int i = 0; i < n; i++) {
                    if (v[i].length() > MAX_DIGITS || !BIG_INT_PATTERN.matcher(v[i]).matches()) {
                        throw new RojsonException("invalid big integer");
                    }
                    out[i] = TypeMapper.simplify(new BigInteger(v[i]));
                }
                return out;
            }
            case DATE:
                return readDates(n);
            case UUID: {
                int k = take(16L * n);
                Object[] out = new Object[n];
                byte[] h = new byte[36];
                for (int i = 0; i < n; i++) {
                    for (int j = 0; j < 36; ) {
                        if (j == 8 || j == 13 || j == 18 || j == 23) {
                            h[j++] = '-';
                        }
                        h[j++] = HEX_DIGITS[data[k] >> 4 & 15];
                        h[j++] = HEX_DIGITS[data[k++] & 15];
                    }
                    out[i] = new String(h, StandardCharsets.ISO_8859_1);
                }
                return out;
            }
            case MAP:
                return readMaps(n, depth, fields);
            case BYTES: {
                int[] lengths = readLengths(n);
                Object[] out = new Object[n];
                for (int i = 0; i < n; i++) {
                    int start = take(lengths[i]);
                    out[i] = Arrays.copyOfRange(data, start, position);
                }
                return out;
            }
            case RECORDS:
                if (n > 1) {
                    Object[] out = new Object[n];
                    for (int i = 0; i < n; i++) {
                        out[i] = readObjects(1, depth, fields)[0];
                    }
                    return out;
                }
                break;
            default:
        }
        throw new RojsonException("unknown type: " + type);
    }

    private int[] readCounts(int n) {
        long[] u = readUints(n);
        int[] out = new int[n];
        long total = 0;
        for (int i = 0; i < n; i++) {
            if (u[i] < 0 || u[i] > budget.values || (total += u[i]) > budget.values) {
                throw new RojsonException("too many values: above the limit");
            }
            out[i] = (int) u[i];
        }
        return out;
    }

    private static int sum(int[] v) {
        int s = 0;
        for (int x : v) {
            s += x;
        }
        return s;
    }

    @SuppressWarnings({"unchecked", "rawtypes"})
    private Object[] readObjects(int n, int depth, Set<String> fields) {
        List<String> names = new ArrayList<>();
        List<Object[]> columns = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        long count = n == 1 ? -1 : readLength();
        spendValues(Math.max(count, 0));
        for (; count != 0; count--) {
            String name;
            int type;
            if (n == 1) {
                int start = position;
                while (position < end && (data[position] & 0xff) >= 0x20) {
                    position++;
                }
                name = utf8(data, start, position - start);
                type = nextByte();
                if (type == RECORD_END) {
                    if (!name.isEmpty()) {
                        throw new RojsonException("field name without a value");
                    }
                    break;
                }
                if (type == RECORD_COMPRESSED) {
                    type = nextByte();
                    if (type >= RECORD_COMPRESSED) {
                        throw new RojsonException("unknown type: " + type);
                    }
                    type |= HAS_LENGTH | COMPRESSED;
                } else if ((type & RECORD_HAS_LENGTH) != 0) {
                    type = type & ~RECORD_HAS_LENGTH | HAS_LENGTH;
                }
            } else {
                name = readText(readLength());
                type = nextByte();
            }
            if (!seen.add(name)) {
                throw new RojsonException("repeated field: " + name);
            }
            if (n > 1) {
                spendName(name, n);
            }
            boolean wanted = fields == null || fields.contains(name);
            Object[] v;
            if ((type & HAS_LENGTH) != 0) {
                int start = take(readLength());
                if (!wanted) {
                    continue;
                }
                Decoder nested = new Decoder(data, start, position, budget, compressed);
                if ((type & COMPRESSED) != 0) {
                    if (compressed) {
                        throw new RojsonException("nested compressed block");
                    }
                    nested.decompress();
                }
                v = nested.readField(type, n, depth);
                nested.expectEnd();
            } else if ((type & COMPRESSED) != 0) {
                throw new RojsonException("compressed block without a size");
            } else if (n == 1 && type == TEXT) {
                spendValues(1);
                v = new Object[] {readZeroTerminated()};
            } else {
                v = readField(type, n, depth);
            }
            if (wanted) {
                names.add(name);
                columns.add(v);
            }
        }
        LinkedHashMap[] out = new LinkedHashMap[n];
        int capacity = names.size() * 4 / 3 + 1;
        for (int i = 0; i < n; i++) {
            out[i] = new LinkedHashMap<String, Object>(capacity);
        }
        for (int c = 0; c < columns.size(); c++) {
            Object[] v = columns.get(c);
            String name = names.get(c);
            for (int i = 0; i < n; i++) {
                if (v[i] != ABSENT) {
                    out[i].put(name, v[i]);
                }
            }
        }
        return out;
    }

    private Object[] readField(int type, int n, int depth) {
        int plainType = type & ~(HAS_ABSENT | HAS_LENGTH | COMPRESSED);
        if ((type & HAS_ABSENT) == 0) {
            return readColumn(n, depth + 1, null, plainType);
        }
        spendValues((n + 7L) / 8);
        boolean[] absent = readBitmap(n);
        return expand(absent, readColumn(n - countSet(absent), depth + 1, null, plainType), ABSENT);
    }

    private Object[] readMaps(int n, int depth, Set<String> fields) {
        int[] lengths = readCounts(n);
        int total = sum(lengths);
        spendValues(total);
        int type = nextByte();
        if (type > 15 || (TEXT_TYPES >> type & 1) == 0) {
            throw new RojsonException("field name must be text");
        }
        Object[] names = readValues(type, total, depth, null);
        for (Object k : names) {
            if (!(k instanceof String)) {
                throw new RojsonException("field name must be text");
            }
            spendName((String) k, 1);
        }
        Object[] values = readColumn(total, depth + 1, null, nextByte()), out = new Object[n];
        for (int i = 0, k = 0; i < n; i++) {
            Map<String, Object> m = new LinkedHashMap<>();
            for (int last = k + lengths[i]; k < last; k++) {
                m.put((String) names[k], values[k]);
            }
            if (m.size() != lengths[i]) {
                throw new RojsonException("repeated field");
            }
            if (fields != null) {
                m.keySet().retainAll(fields);
            }
            out[i] = m;
        }
        return out;
    }

    private Object[] readMixed(int n, int depth, Set<String> fields) {
        long count = readLength();
        if (count > n) {
            throw new RojsonException("too many types in a mixed column");
        }
        long[] marks = readUints(n);
        int[] counts = new int[(int) count], positions = new int[(int) count];
        for (long mark : marks) {
            if (mark < 0 || mark >= count) {
                throw new RojsonException("index outside the mixed column");
            }
            counts[(int) mark]++;
        }
        Object[][] parts = new Object[(int) count][];
        for (int i = 0; i < count; i++) {
            if (depth >= MAX_DEPTH) {
                throw new RojsonException("more than " + MAX_DEPTH + " levels");
            }
            parts[i] = readColumn(counts[i], depth + 1, fields, nextByte());
        }
        Object[] out = new Object[n];
        for (int i = 0; i < n; i++) {
            int mark = (int) marks[i];
            out[i] = parts[mark][positions[mark]++];
        }
        return out;
    }
}
