package org.rojson;

import java.util.Arrays;

final class ByteWriter {
    private static final int MAX_SIZE = Integer.MAX_VALUE - 16;

    byte[] buffer;
    int size;

    ByteWriter() {
        this(64);
    }

    ByteWriter(int capacity) {
        buffer = new byte[capacity];
    }

    void reserve(int extra) {
        if (buffer.length - size < extra) {
            long capacity = Math.max((long) size + extra, 2L * buffer.length);
            if ((long) size + extra > MAX_SIZE) {
                throw new RojsonException("document larger than 2 GB");
            }
            buffer = Arrays.copyOf(buffer, (int) Math.min(capacity, MAX_SIZE));
        }
    }

    ByteWriter putByte(int x) {
        reserve(1);
        buffer[size++] = (byte) x;
        return this;
    }

    ByteWriter put(byte[] bytes) {
        return put(bytes, 0, bytes.length);
    }

    ByteWriter put(byte[] bytes, int start, int length) {
        reserve(length);
        System.arraycopy(bytes, start, buffer, size, length);
        size += length;
        return this;
    }

    ByteWriter put(ByteWriter other) {
        return put(other.buffer, 0, other.size);
    }

    ByteWriter putVarint(long x) {
        reserve(10);
        while ((x & ~127L) != 0) {
            buffer[size++] = (byte) (x & 127 | 128);
            x >>>= 7;
        }
        buffer[size++] = (byte) x;
        return this;
    }

    ByteWriter putZigzag(long x) {
        return putVarint(x << 1 ^ x >> 63);
    }

    ByteWriter putSized(byte[] bytes) {
        return putVarint(bytes.length).put(bytes);
    }

    byte[] toByteArray() {
        return Arrays.copyOf(buffer, size);
    }
}
