module ROJSON
  # Writes records little by little, in blocks, to a file, socket or any object that responds to +write+.
  #
  #   File.open("events.rojson", "wb") do |file|
  #     ROJSON::StreamWriter.open(file) { |stream| stream << { id: 1 } << { id: 2 } }
  #   end
  class StreamWriter
    # Yields a writer and flushes it at the end. Does not close +io+.
    def self.open(io, **options)
      stream = new(io, **options)
      yield stream
      stream.flush
    end

    # +batch+ is the number of records in each block. To add records to existing content, use +append+.
    def initialize(io, batch: 1000, append: false, compress: true)
      raise ArgumentError, "batch must be a positive integer" unless batch.is_a?(Integer) && batch > 0

      @io = io
      @batch = batch
      @compress = compress
      @records = []
      @io.binmode if @io.respond_to?(:binmode)
      @io.write(Format::STREAM_SIGNATURE) unless append
    end

    # Adds a record. It is written when its block is complete, or by flush or close.
    def write(record)
      @records << record
      write_block if @records.size >= @batch
      self
    end
    alias << write

    # Writes the pending records.
    def flush
      write_block unless @records.empty?
      @io.flush if @io.respond_to?(:flush)
      self
    end

    # Writes the pending records and closes the underlying object.
    def close
      flush
      @io.close
    end

    private

    def write_block
      block = ROJSON.generate(@records, compress: @compress)
      @io.write(Encoder.varint(block.bytesize) + block)
      @records = []
    end
  end
end
