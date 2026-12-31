package org.rojson;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.UncheckedIOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;
import java.util.NoSuchElementException;
import java.util.Set;

/**
 * Writes and reads data in the ROJSON format.
 *
 * <pre>{@code
 * byte[] bytes = Rojson.encode(orders);
 * List<Order> restored = Rojson.decodeList(bytes, Order.class);
 * Object ids = Rojson.reader().fields("id").decode(bytes);
 * }</pre>
 *
 * <p>Without a target class, data comes back as {@code Map<String, Object>}, {@code List<Object>}, {@code String},
 * {@code Long}, {@code BigInteger}, {@code Double}, {@code Boolean}, {@code byte[]} and {@code null}.
 */
public final class Rojson {
    /** The format version that this library writes and reads. */
    public static final String FORMAT = "0.5";

    /** The content type for HTTP. */
    public static final String CONTENT_TYPE = "application/vnd.rojson";

    private static final byte[] STREAM_SIGNATURE = {'R', 'O', 'J', 'S'};

    private Rojson() {
    }

    /**
     * Converts a value to ROJSON bytes, compressed if that makes them smaller.
     *
     * <p>Accepts records, classes with getters or public fields, maps, collections, arrays, numbers, text, java.time
     * values, UUIDs, enums and byte arrays.
     *
     * @throws RojsonException if a type is not supported, or if a text has a lone surrogate
     */
    public static byte[] encode(Object value) {
        return encode(value, true);
    }

    /** Converts a value to ROJSON bytes, with or without compression. */
    public static byte[] encode(Object value, boolean compress) {
        return Encoder.encode(value, compress);
    }

    /** Converts ROJSON bytes to maps, lists and simple values. */
    public static Object decode(byte[] data) {
        return reader().decode(data);
    }

    /** Converts ROJSON bytes to a record or another class. Fields that do not exist in the class are ignored. */
    public static <T> T decode(byte[] data, Class<T> type) {
        return reader().decode(data, type);
    }

    /** Converts ROJSON bytes to a list of records or other classes. The document must be a list. */
    public static <T> List<T> decodeList(byte[] data, Class<T> type) {
        return reader().decodeList(data, type);
    }

    /** Returns a reader that lets you choose fields and limits. */
    public static Reader reader() {
        return new Reader(null, null, null);
    }

    /** Writes records a few at a time. To add records to an existing stream, set {@code append} to true. */
    public static StreamWriter streamWriter(OutputStream out, boolean append) throws IOException {
        return new StreamWriter(out, 1000, append);
    }

    /** Reading options. A reader never changes: each option returns a new one. */
    public static final class Reader {
        private final Set<String> fields;
        private final Long maxValues, maxBytes;

        private Reader(Set<String> fields, Long maxValues, Long maxBytes) {
            this.fields = fields;
            this.maxValues = maxValues;
            this.maxBytes = maxBytes;
        }

        /** Opens only these fields. They belong to the outermost object, or to each object in the outermost list. */
        public Reader fields(String... names) {
            return new Reader(Set.copyOf(Arrays.asList(names)), maxValues, maxBytes);
        }

        /** Sets the most values that a read may open. The default is 262,144 plus 8 per byte received, up to 50 million. */
        public Reader maxValues(long limit) {
            return new Reader(fields, limit, maxBytes);
        }

        /** Sets the most bytes that decompression may produce. The default is 16 MiB plus 64 per byte received, up to 1 GiB. */
        public Reader maxBytes(long limit) {
            return new Reader(fields, maxValues, limit);
        }

        /**
         * Converts ROJSON bytes to maps, lists and simple values.
         *
         * @throws RojsonException if the data is invalid or above the limits
         */
        public Object decode(byte[] data) {
            return Decoder.decode(data, fields, maxValues, maxBytes);
        }

        /** Converts ROJSON bytes to a record or another class. */
        @SuppressWarnings("unchecked")
        public <T> T decode(byte[] data, Class<T> type) {
            return (T) TypeMapper.convert(decode(data), type);
        }

        /** Converts ROJSON bytes to a list of records or other classes. The document must be a list. */
        @SuppressWarnings("unchecked")
        public <T> List<T> decodeList(byte[] data, Class<T> type) {
            Object root = decode(data);
            if (!(root instanceof List<?> list)) {
                throw new RojsonException("the document root is not a list");
            }
            list.replaceAll(x -> convertItem(x, type));
            return (List<T>) list;
        }

        @SuppressWarnings("unchecked")
        private static <X> X convertItem(Object x, Class<?> type) {
            return (X) TypeMapper.convert(x, type);
        }

        /** Reads the records that {@link StreamWriter} wrote, one by one. Only one block stays in memory. */
        public <T> Iterator<T> stream(InputStream in, Class<T> type) throws IOException {
            if (!Arrays.equals(in.readNBytes(STREAM_SIGNATURE.length), STREAM_SIGNATURE)) {
                throw new RojsonException("not a ROJSON stream");
            }
            return new Iterator<>() {
                private Iterator<T> block = List.<T>of().iterator();

                @Override
                public boolean hasNext() {
                    try {
                        while (!block.hasNext()) {
                            byte[] bytes = nextBlock(in);
                            if (bytes == null) {
                                return false;
                            }
                            block = decodeList(bytes, type).iterator();
                        }
                        return true;
                    } catch (IOException e) {
                        throw new UncheckedIOException(e);
                    }
                }

                @Override
                public T next() {
                    if (!hasNext()) {
                        throw new NoSuchElementException();
                    }
                    return block.next();
                }
            };
        }

        private byte[] nextBlock(InputStream in) throws IOException {
            long length = 0;
            for (int shift = 0; ; shift += 7) {
                int x = in.read();
                if (x < 0 && shift == 0) {
                    return null;
                }
                if (x < 0 || shift > 49) {
                    throw new RojsonException("truncated or invalid stream");
                }
                length |= (long) (x & 127) << shift;
                if (x < 128) {
                    break;
                }
            }
            if (length > Math.min(maxBytes == null ? 1L << 30 : maxBytes, Integer.MAX_VALUE - 16)) {
                throw new RojsonException("stream block above the byte limit");
            }
            byte[] bytes = in.readNBytes((int) length);
            if (bytes.length != length) {
                throw new RojsonException("truncated stream");
            }
            return bytes;
        }
    }

    /** Writes records in blocks of 1000. To write the last ones, close it or call {@link #flush}. */
    public static final class StreamWriter implements AutoCloseable {
        private final OutputStream out;
        private final int batchSize;
        private final List<Object> pending = new ArrayList<>();

        private StreamWriter(OutputStream out, int batchSize, boolean append) throws IOException {
            this.out = out;
            this.batchSize = batchSize;
            if (!append) {
                out.write(STREAM_SIGNATURE);
            }
        }

        /** Adds a record. Every 1000 records, a block is written. */
        public void write(Object record) throws IOException {
            pending.add(record);
            if (pending.size() >= batchSize) {
                writeBlock();
            }
        }

        private void writeBlock() throws IOException {
            if (!pending.isEmpty()) {
                byte[] bytes = encode(pending);
                ByteWriter block = new ByteWriter(bytes.length + 10).putSized(bytes);
                out.write(block.buffer, 0, block.size);
                pending.clear();
            }
        }

        /** Writes the pending records and flushes the output stream. */
        public void flush() throws IOException {
            writeBlock();
            out.flush();
        }

        /** Writes the pending records and closes the output stream. */
        @Override
        public void close() throws IOException {
            writeBlock();
            out.close();
        }
    }
}
