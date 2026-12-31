module ROJSON
  module Format
    NULL, INTEGER, FLOAT, DECIMAL, TEXT, DICTIONARY, BOOLEAN, LIST, OBJECT, MIXED, BIG_INTEGER, DATE, UUID, MAP,
      BYTES, RECORDS = (0..15).to_a

    SIGNATURE = "ROJ".b.freeze
    STREAM_SIGNATURE = "ROJS".b.freeze
    VERSION_BYTE = 0x05
    COMPRESSED = 0x80
    HAS_NULLS = 0x10
    HAS_ABSENT = 0x20
    HAS_SIZE = 0x40

    RECORD_BLOCK = 0x0f
    RECORD_SIZE = 0x10
    RECORD_END = 0x1f

    ZERO_TERMINATED = 0x03
    MAX_DEPTH = 128
    MAX_DIGITS = 4300
    MAX_SCALE = 9
    SAFE_INTEGER = (1 << 53) - 1
    INT64_MIN = -(1 << 63)
    INT64_MAX = (1 << 63) - 1
    UNITS_PER_DAY = [1, 86_400, 86_400_000, 86_400_000_000].freeze
    CONTROL = /[\x00-\x1f]/

  end
  private_constant :Format
end
