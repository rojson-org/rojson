package org.rojson;

import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.util.regex.Pattern;

final class WireFormat {
    static final int NULL = 0, INT = 1, FLOAT = 2, DECIMAL = 3, TEXT = 4, DICTIONARY = 5, BOOL = 6, LIST = 7, OBJECT = 8,
            MIXED = 9, BIG_INT = 10, DATE = 11, UUID = 12, MAP = 13, BYTES = 14, RECORDS = 15;
    static final int FORMAT_VERSION = 5, COMPRESSED = 0x80;
    static final int HAS_NULLS = 0x10, HAS_ABSENT = 0x20, HAS_LENGTH = 0x40;
    static final int RECORD_COMPRESSED = 0x0f, RECORD_HAS_LENGTH = 0x10, RECORD_END = 0x1f;
    static final int ZERO_TERMINATED = 3;
    static final int MAX_DEPTH = 128, MAX_DIGITS = 4300, MAX_SCALE = 9;
    static final long MAX_SAFE_INTEGER = (1L << 53) - 1;
    static final double[] POWERS_OF_TEN = {1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9};
    static final long[] UNITS_PER_DAY = {1, 86400, 86400_000L, 86400_000_000L};
    static final Pattern BIG_INT_PATTERN = Pattern.compile("0|-?[1-9][0-9]*");
    static final Pattern OFFSET_PATTERN = Pattern.compile("(?:Z|[+-][0-9]{2}:[0-9]{2})?");

    private WireFormat() {
    }

    static String utf8(byte[] bytes, int start, int length) {
        int i = start, end = start + length;
        while (i < end && bytes[i] >= 0) {
            i++;
        }
        if (i == end) {
            return new String(bytes, start, length, StandardCharsets.ISO_8859_1);
        }
        try {
            return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes, start, length)).toString();
        } catch (CharacterCodingException e) {
            throw new RojsonException("invalid UTF-8", e);
        }
    }
}
