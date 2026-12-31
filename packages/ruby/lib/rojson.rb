require "date"
require "zlib"
require_relative "rojson/version"
require_relative "rojson/errors"
require_relative "rojson/format"
require_relative "rojson/encoder"
require_relative "rojson/decoder"
require_relative "rojson/stream_writer"
require_relative "rojson/stream_reader"

# Reads and writes ROJSON, a binary columnar format with the JSON data model plus raw bytes.
#
#   bytes = ROJSON.generate([{ id: 1, name: "Kelly" }])
#   ROJSON.parse(bytes)                          # => [{"id"=>1, "name"=>"Kelly"}]
#   ROJSON.parse(bytes, symbolize_names: true)   # => [{id: 1, name: "Kelly"}]
#   ROJSON.parse(bytes, fields: ["id"])          # => [{"id"=>1}]
module ROJSON
  # Version of the format read and written by this library.
  FORMAT = "0.5".freeze
  # Media type for HTTP.
  CONTENT_TYPE = "application/vnd.rojson".freeze
  # Highest default limit of values in one document.
  MAX_VALUES = 50_000_000
  # Highest default limit of bytes that decompression may produce in one document.
  MAX_BYTES = 1 << 30

  READ_SIZE = 1 << 20
  private_constant :READ_SIZE

  class << self
    # Converts a value to ROJSON and returns a binary string.
    #
    # Accepts nil, booleans, integers of up to 4300 digits, floats, strings, symbols, arrays, hashes, sets, times,
    # dates and BigDecimal (written as text). Strings in Encoding::BINARY are stored as bytes. Other objects are
    # converted with +as_json+, +to_ary+ or +to_h+. Times keep microseconds.
    #
    # With +compress+, the result is compressed when that makes it smaller.
    #
    # Raises GeneratorError if a value has no representation.
    def generate(value, compress: true)
      Encoder.new(value, compress).document
    end

    # Converts a value to ROJSON. With +io+, writes the result to it and returns +io+.
    def dump(value, io = nil, compress: true)
      bytes = generate(value, compress: compress)
      return bytes unless io

      io.binmode if io.respond_to?(:binmode)
      io.write(bytes)
      io
    end

    # Converts ROJSON back to Ruby values. Text returns in UTF-8, bytes in Encoding::BINARY, dates as ISO 8601 text.
    # The strings are frozen, because equal values may share one string.
    #
    # +fields+ opens only these fields of the outermost object, or list of objects. +max_values+ and +max_bytes+
    # limit the values and the decompressed bytes of the document. By default they depend on the size of the
    # source: 262,144 values plus 8 per byte, up to MAX_VALUES, and 16 MiB plus 64 times the size, up to MAX_BYTES.
    #
    # Raises ParserError if the content is invalid or exceeds a limit.
    def parse(source, symbolize_names: false, fields: nil, max_values: nil, max_bytes: nil)
      Decoder.new(source, symbolize_names, fields, max_values, max_bytes).document
    end

    # Like parse, and also accepts an object that responds to +read+, from which it reads up to +max_bytes+, or
    # MAX_BYTES if not given.
    def load(source, max_bytes: nil, **options)
      source = read_all(source, max_bytes || MAX_BYTES) if source.respond_to?(:read)
      parse(source, max_bytes: max_bytes, **options)
    end

    # Reads the file at +path+. Accepts the options of parse.
    def load_file(path, **options)
      File.open(path, "rb") { |file| load(file, **options) }
    end

    private

    def read_all(io, max_bytes)
      bytes = String.new
      while (part = io.read(READ_SIZE)) && !part.empty?
        bytes << part
        raise ParserError, "content exceeds the byte limit" if bytes.bytesize > max_bytes
      end
      bytes
    end
  end
end
