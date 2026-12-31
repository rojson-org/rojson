module ROJSON
  # Reads, one by one, the records written by StreamWriter. Keeps one block in memory.
  #
  #   File.open("events.rojson", "rb") do |file|
  #     ROJSON::StreamReader.new(file).each { |record| puts record["id"] }
  #   end
  class StreamReader
    include Enumerable

    MAX_SIZE_SHIFT = 49
    READ_SIZE = 1 << 20
    private_constant :MAX_SIZE_SHIFT, :READ_SIZE

    # Accepts the options of ROJSON.parse. The limits apply to each block, and +max_bytes+ also to its stored
    # size, which cannot exceed MAX_BYTES if not given.
    def initialize(io, max_bytes: nil, **options)
      @io = io
      @max_bytes = max_bytes
      @options = options
      @started = false
    end

    # Yields each record. Raises ParserError if the content is invalid, truncated or exceeds a limit.
    def each(&block)
      return enum_for(:each) unless block

      start
      while (size = block_size)
        records = ROJSON.parse(read(size), max_bytes: @max_bytes, **@options)
        raise ParserError, "a sequence block must be a list" unless records.is_a?(Array)

        records.each(&block)
      end
      self
    end

    private

    def start
      return if @started

      raise ParserError, "not a ROJSON sequence" unless @io.read(4) == Format::STREAM_SIGNATURE
      @started = true
    end

    def block_size
      size = 0
      0.step(MAX_SIZE_SHIFT, 7) do |shift|
        part = @io.read(1)
        return if part.nil? && shift == 0
        raise ParserError, "truncated sequence" if part.nil?

        size |= (part.getbyte(0) & 127) << shift
        next if part.getbyte(0) > 127
        raise ParserError, "sequence block exceeds the byte limit" if size > (@max_bytes || MAX_BYTES)

        return size
      end
      raise ParserError, "invalid sequence block size"
    end

    def read(size)
      bytes = String.new(encoding: Encoding::BINARY)
      while bytes.bytesize < size
        part = @io.read([READ_SIZE, size - bytes.bytesize].min)
        raise ParserError, "truncated sequence" if part.nil? || part.empty?

        bytes << part
      end
      bytes
    end
  end
end
