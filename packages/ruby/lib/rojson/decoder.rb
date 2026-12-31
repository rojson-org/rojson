module ROJSON
  class Decoder
    include Format

    WIDTHS = [0, 1, 2, 4, 8, 16, 32, 64].freeze
    PAIRS = (0..255).map { |byte| [byte & 3, byte >> 2 & 3, byte >> 4 & 3, byte >> 6].freeze }.freeze
    NAME_TYPES = [TEXT, DICTIONARY, DATE, UUID].freeze
    SCALAR_TYPES = [INTEGER, FLOAT, DECIMAL, TEXT, BIG_INTEGER, DATE, UUID, BYTES].freeze
    DATE_FORMATS = [0, 1, 2, 3, 5, 6, 7, 10, 11, 14, 15].freeze
    OFFSET_PATTERN = /\A(?:Z|[+-]\d\d:\d\d)?\z/
    BIG_INTEGER_PATTERN = /\A(?:0|-?[1-9][0-9]*)\z/
    BASE_VALUES = 262_144
    VALUES_PER_BYTE = 8
    BASE_BYTES = 16 << 20
    BYTES_PER_BYTE = 64
    FIRST_DAY = -719_162
    LAST_DAY = 2_932_896
    ONE = "1".ord
    TWO_DIGITS = (0..59).map { |number| format("%02d", number).freeze }.freeze
    THREE_DIGITS = (0..999).map { |number| format("%03d", number).freeze }.freeze
    INFLATE_INPUT = 64 << 10
    LONG_NAME = 64
    ZERO_SCAN = 32

    def initialize(source, symbolize_names, fields, max_values, max_bytes)
      raise TypeError, "fields must be a list of names" if fields && !fields.respond_to?(:to_ary)

      @bytes = String.try_convert(source)&.b or raise TypeError, "no implicit conversion of #{source.class} into String"
      @symbolize_names = symbolize_names
      @fields = fields&.to_h { |name| [name.to_s.encode(Encoding::UTF_8), true] }
      size = @bytes.bytesize
      @values_left = max_values || [MAX_VALUES, BASE_VALUES + VALUES_PER_BYTE * size].min
      @bytes_left = max_bytes || [MAX_BYTES, BASE_BYTES + BYTES_PER_BYTE * size].min
      @compressed = false
      @skipping = false
    end

    def document
      open_content
      value = column(1, 0, @fields)[0]
      expect_end
      value
    end

    private

    def open_content
      invalid "not a ROJSON document" unless @bytes.start_with?(SIGNATURE)
      invalid "this is a ROJSON sequence: use ROJSON::StreamReader" if @bytes.start_with?(STREAM_SIGNATURE)
      version = @bytes.getbyte(3)
      invalid "unsupported version" unless version && version & ~COMPRESSED == VERSION_BYTE

      size = @bytes.bytesize
      unless size >= 9 && Zlib.crc32(@bytes.byteslice(0, size - 4)) == @bytes.unpack1("L<", offset: size - 4)
        invalid "checksum mismatch: truncated or corrupted content"
      end
      @position = 4
      @limit = size - 4
      return if version == VERSION_BYTE

      @bytes = inflate(@limit)
      @position = 0
      @limit = @bytes.bytesize
      @compressed = true
    end

    def invalid(message)
      raise ParserError, message
    end

    def truncated
      invalid "truncated content"
    end

    def expect_end
      invalid "unexpected bytes after the content" if @position != @limit
    end

    def spend(count)
      invalid "too many values: limit exceeded" if count > @values_left
      @values_left -= count
    end

    def spend_name(name, uses)
      size = name.bytesize
      return if size <= LONG_NAME

      size *= uses
      invalid "field names exceed the byte limit" if size > @bytes_left
      @bytes_left -= size
    end

    def advance(count)
      start = @position
      truncated if count > @limit - start
      @position = start + count
      start
    end

    def skip(count)
      advance(count)
      nil
    end

    def take(count)
      @bytes.byteslice(advance(count), count)
    end

    def byte
      @bytes.getbyte(advance(1))
    end

    def varint
      number = byte
      return number if number < 128

      number &= 127
      7.step(63, 7) do |shift|
        part = byte
        number |= (part & 127) << shift
        next if part > 127

        break if number > 0xffff_ffff_ffff_ffff
        return number
      end
      invalid "varint exceeds 64 bits"
    end

    def zigzag
      number = varint
      number.odd? ? -(number + 1 >> 1) : number >> 1
    end

    def utf8(bytes)
      text = bytes.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text : invalid("invalid UTF-8")
    end

    def unsigned(count)
      return count == 0 ? [] : [varint] if count < 2

      bits = byte
      invalid "invalid width: #{bits}" unless WIDTHS.include?(bits)
      return Array.new(count, 0) if bits == 0

      start = advance((count * bits + 7) / 8)
      case bits
      when 1 then @bytes.unpack1("b#{count}", offset: start).unpack("C*").map! { |digit| digit & 1 }
      when 2 then @bytes.unpack("C#{(count + 3) / 4}", offset: start).flat_map { |four| PAIRS[four] }.first(count)
      when 4 then @bytes.unpack1("h#{count}", offset: start).tr("a-f", ":-?").unpack("C*").map! { |digit| digit & 15 }
      when 8 then @bytes.unpack("C#{count}", offset: start)
      else join_planes(@bytes.unpack("C#{count * bits / 8}", offset: start), count, bits)
      end
    end

    def join_planes(planes, count, bits)
      return Array.new(count) { |index| planes[index] | planes[index + count] << 8 } if bits == 16

      low = join_four(planes, count, 0)
      return low if bits == 32

      high = join_four(planes, count, 4 * count)
      Array.new(count) { |index| low[index] | high[index] << 32 }
    end

    def join_four(planes, count, start)
      second = start + count
      third = second + count
      fourth = third + count
      Array.new(count) do |index|
        planes[start + index] | planes[second + index] << 8 | planes[third + index] << 16 | planes[fourth + index] << 24
      end
    end

    def bits(count)
      count == 0 ? "" : @bytes.unpack1("b#{count}", offset: advance((count + 7) / 8))
    end

    def integers(count, low = INT64_MIN, high = INT64_MAX)
      return [] if count == 0

      values = count == 1 ? [zigzag] : integer_column(count)
      smallest, largest = values.minmax
      invalid "integer out of range" if smallest < low || largest > high
      values
    end

    def integer_column(count)
      mode = byte
      invalid "invalid integer mode: #{mode}" if mode > 1

      first = value = zigzag
      return offsets(unsigned(count), first) if mode == 0

      low = zigzag
      unsigned(count - 1).map! { |step| value += step + low }.unshift(first)
    end

    def offsets(values, low)
      low == 0 ? values : values.map! { |value| value + low }
    end

    def skipping
      outer = @skipping
      @skipping = true
      yield
      @skipping = outer
      nil
    end

    def building
      outer = @skipping
      @skipping = false
      value = yield
      @skipping = outer
      value
    end

    def floats(count)
      return skip(8 * count) if @skipping
      return take(8).unpack("E") if count == 1

      planes = @bytes.unpack("C#{8 * count}", offset: advance(8 * count))
      low = join_four(planes, count, 0)
      high = join_four(planes, count, 4 * count)
      low.zip(high).flatten(1).pack("L<*").unpack("E*")
    end

    def decimals(count)
      scale = byte
      invalid "invalid scale: #{scale}" if scale > MAX_SCALE

      factor = 10.0**scale
      values = integers(count, -SAFE_INTEGER, SAFE_INTEGER)
      values.map! { |value| value / factor } unless @skipping
    end

    def texts(count)
      return zero_terminated(count) if count > 1 && @position < @limit && @bytes.getbyte(@position) == ZERO_TERMINATED

      sizes, start = chunk_sizes(count)
      joined = utf8(@bytes.byteslice(start, @position - start))
      return if @skipping && joined.ascii_only?

      values = slices(joined, sizes)
      invalid "invalid UTF-8" unless joined.ascii_only? || values.all?(&:valid_encoding?)
      values
    end

    def zero_terminated(count)
      @position += 1
      window = count * ZERO_SCAN
      loop do
        window = [window, @limit - @position].min
        parts = @bytes.byteslice(@position, window).split("\0", count + 1)
        if parts.size > count
          joined = utf8(take(parts.sum(&:bytesize) - parts.last.bytesize + count - 1))
          @position += 1
          return @skipping ? nil : joined.split("\0", -1).each(&:freeze)
        end
        truncated if window == @limit - @position
        window *= 4
      end
    end

    def chunk_sizes(count)
      sizes = unsigned(count)
      [sizes, advance(sizes.sum)]
    end

    def slices(joined, sizes)
      position = 0
      sizes.map do |size|
        start = position
        position += size
        joined.byteslice(start, size).freeze
      end
    end

    def chunks(count)
      sizes, start = chunk_sizes(count)
      return if @skipping

      slices(@bytes.byteslice(start, @position - start), sizes)
    end

    def big_integers(count)
      building { texts(count) }.map! do |text|
        invalid "invalid integer" unless text.bytesize <= MAX_DIGITS && BIG_INTEGER_PATTERN.match?(text)
        text.to_i unless @skipping
      end
    end

    def uuids(count)
      return skip(16 * count) if @skipping

      digits = take(16 * count).unpack1("H*").force_encoding(Encoding::UTF_8)
      Array.new(count) do |index|
        start = 32 * index
        "#{digits[start, 8]}-#{digits[start + 8, 4]}-#{digits[start + 12, 4]}-#{digits[start + 16, 4]}-" \
          "#{digits[start + 20, 12]}".freeze
      end
    end

    def dates(count)
      format = byte
      suffix = utf8(take(varint))
      unless DATE_FORMATS.include?(format) && OFFSET_PATTERN.match?(suffix) && (format > 0 || suffix.empty?)
        invalid "invalid date format"
      end

      units = UNITS_PER_DAY[format & 3]
      values = integers(count, FIRST_DAY * units, (LAST_DAY + 1) * units - 1)
      return if @skipping

      days = Hash.new { |cache, day| cache[day] = Time.at(day * 86_400).utc.strftime("%Y-%m-%d").freeze }
      return values.map! { |day| days[day] } if format == 0

      timestamps(values, format, suffix, days)
    end

    def timestamps(values, format, suffix, days)
      separator = format & 4 == 0 ? "T" : " "
      scale = UNITS_PER_DAY[format & 3] / 86_400
      optional = format & 8 != 0
      values.map! do |value|
        second = value / scale
        minute = second / 60
        fraction = value % scale
        point = thousandths = millionths = nil
        unless scale == 1 || (optional && fraction == 0)
          point = "."
          millionths = THREE_DIGITS[fraction % 1000] if scale > 1000
          thousandths = THREE_DIGITS[scale > 1000 ? fraction / 1000 : fraction]
        end
        "#{days[minute / 1440]}#{separator}#{TWO_DIGITS[minute / 60 % 24]}:#{TWO_DIGITS[minute % 60]}:" \
          "#{TWO_DIGITS[second % 60]}#{point}#{thousandths}#{millionths}#{suffix}".freeze
      end
    end

    def inflate(limit)
      size = varint
      invalid "decompressed content exceeds the byte limit" if size > @bytes_left

      @bytes_left -= size
      opened = String.new(encoding: Encoding::BINARY)
      inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
      append = lambda do |output|
        opened << output
        corrupted_block if opened.bytesize > size
      end
      start = @position
      until inflater.finished? || start >= limit
        part = @bytes.byteslice(start, [INFLATE_INPUT, limit - start].min)
        start += part.bytesize
        inflater.inflate(part, &append)
      end
      inflater.finish(&append) unless inflater.finished?
      corrupted_block unless inflater.finished? && inflater.total_in == limit - @position && opened.bytesize == size
      opened
    rescue Zlib::Error
      corrupted_block
    ensure
      inflater&.reset
      inflater&.close
    end

    def corrupted_block
      invalid "invalid compressed block"
    end

    def within_block(size, compressed)
      finish = advance(size) + size
      bytes = @bytes
      limit = @limit
      @position = finish - size
      if compressed
        invalid "compressed block inside another" if @compressed

        @bytes = inflate(finish)
        @position = 0
        @limit = @bytes.bytesize
        @compressed = true
      else
        @limit = finish
      end
      value = yield
      expect_end
      @compressed = false if compressed
      @bytes = bytes
      @limit = limit
      @position = finish
      value
    end

    def column(count, depth, fields = nil, type = nil)
      invalid "nested deeper than #{MAX_DEPTH} levels" if depth > MAX_DEPTH
      spend(count)
      type ||= byte
      return payload(type, count, depth, fields) if type & HAS_NULLS == 0

      nulls = bits(count)
      values = payload(type & ~HAS_NULLS, count - nulls.count("1"), depth, fields)
      return if @skipping

      index = -1
      nulls.each_byte.map { |digit| digit == ONE ? nil : values[index += 1] }
    end

    def payload(type, count, depth, fields)
      case type
      when NULL then @skipping ? nil : Array.new(count)
      when INTEGER then integers(count)
      when FLOAT then floats(count)
      when DECIMAL then decimals(count)
      when TEXT then texts(count)
      when DICTIONARY then dictionary(count, depth)
      when BOOLEAN then booleans(count)
      when LIST then lists(count, depth, fields)
      when OBJECT then count == 1 ? [record(depth, fields)] : objects(count, depth, fields)
      when MIXED then mixed(count, depth, fields)
      when BIG_INTEGER then big_integers(count)
      when DATE then dates(count)
      when UUID then uuids(count)
      when MAP then maps(count, depth, fields)
      when BYTES then chunks(count)
      when RECORDS then records(count, depth, fields)
      else unknown_type(type)
      end
    end

    def booleans(count)
      return skip((count + 7) / 8) if @skipping

      bits(count).each_byte.map { |digit| digit == ONE }
    end

    def unknown_type(type)
      invalid "unknown type: #{type}"
    end

    def dictionary(count, depth)
      size = varint
      invalid "dictionary larger than its column" if size > count

      spend(size)
      type = byte
      invalid "a dictionary only holds simple values" unless SCALAR_TYPES.include?(type)

      values = payload(type, size, depth, nil)
      indexes = unsigned(count)
      invalid "index out of the dictionary" if count > 0 && indexes.max >= size

      indexes.map! { |index| values[index] } unless @skipping
    end

    def lists(count, depth, fields)
      sizes = unsigned(count)
      items = column(sizes.sum, depth + 1, fields)
      return if @skipping

      position = 0
      sizes.map! do |size|
        start = position
        position += size
        items[start, size]
      end
    end

    def mixed(count, depth, fields)
      size = varint
      invalid "too many types in a mixed column" if size > count

      tags = unsigned(count)
      invalid "index out of the mixed column" if count > 0 && tags.max >= size
      truncated if size > @limit - @position

      counts = tags.tally
      groups = Array.new(size) { |tag| column(counts.fetch(tag, 0), depth + 1, fields) }
      return if @skipping

      positions = Array.new(size, -1)
      tags.map! { |tag| groups[tag][positions[tag] += 1] }
    end

    def maps(count, depth, fields)
      sizes = unsigned(count)
      total = sizes.sum
      spend(total)
      type = byte
      invalid "a field name must be text" unless NAME_TYPES.include?(type)

      names = building { payload(type, total, depth, nil) }
      invalid "a field name must be text" unless names.all?(String)

      names.each { |name| spend_name(name, 1) }

      values = column(total, depth + 1)
      return check_names(names, sizes) if @skipping

      selected = names.map { |name| fields.key?(name) } if fields
      names = names.map { |name| key(name) }
      position = 0
      sizes.map! do |size|
        range = position...(position += size)
        map = {}
        range.each { |index| map[names[index]] = values[index] }
        invalid "duplicate field name" if map.size != size

        range.each { |index| map.delete(names[index]) unless selected[index] } if selected
        map
      end
    end

    def check_names(names, sizes)
      position = 0
      sizes.each do |size|
        invalid "duplicate field name" if names[position, size].uniq.size != size
        position += size
      end
      nil
    end

    def key(name)
      @symbolize_names ? name.to_sym : -name
    end

    def records(count, depth, fields)
      unknown_type(RECORDS) if count < 2

      rows = Array.new(@skipping ? 0 : count)
      count.times do |index|
        row = record(depth, fields)
        rows[index] = row unless @skipping
      end
      rows
    end

    def record(depth, fields)
      seen = {}
      result = {}
      loop do
        finish = @bytes.byteindex(CONTROL, @position)
        truncated if finish.nil? || finish >= @limit

        name = utf8(take(finish - @position))
        type = byte
        if type == RECORD_END
          invalid "field name without a value" unless name.empty?
          return result
        end

        mark_seen(seen, name)
        wanted = fields.nil? || fields.key?(name)
        if wanted && !@skipping
          result[key(name)] = record_value(type, depth, true)
        else
          skipping { record_value(type, depth, wanted) }
        end
      end
    end

    def record_value(type, depth, wanted)
      if type == TEXT
        spend(1)
        return zero_terminated_text.freeze
      end
      compressed = type == RECORD_BLOCK
      if compressed
        type = byte
        unknown_type(type) if type >= RECORD_BLOCK
      elsif type < RECORD_SIZE
        return column(1, depth + 1, nil, type)&.first
      end
      size = varint
      return advance(size) unless wanted

      within_block(size, compressed) { column(1, depth + 1, nil, type & ~RECORD_SIZE)&.first }
    end

    def zero_terminated_text
      finish = @bytes.byteindex("\0", @position)
      truncated if finish.nil? || finish >= @limit

      text = utf8(take(finish - @position))
      @position += 1
      text
    end

    def mark_seen(seen, name)
      invalid "duplicate field name" if seen.key?(name)
      seen[name] = true
    end

    def objects(count, depth, fields)
      seen = {}
      rows = nil
      dense = []
      declared = varint
      spend(declared)
      declared.times do
        name = utf8(take(varint))
        type = byte
        mark_seen(seen, name)
        spend_name(name, count)
        wanted = fields.nil? || fields.key?(name)
        next skipping { field(type, count, depth, wanted) } if @skipping || !wanted

        values, absent = field(type, count, depth, true)
        next dense << [key(name), values] unless absent

        rows = add_columns(rows, count, dense)
        dense = []
        scatter(rows, key(name), values, absent)
      end
      add_columns(rows, count, dense) unless @skipping
    end

    def field(type, count, depth, wanted)
      compressed = type & COMPRESSED != 0
      if type & HAS_SIZE == 0
        invalid "compressed block without a size" if compressed
        return field_values(type, count, depth)
      end

      size = varint
      return advance(size) unless wanted

      within_block(size, compressed) { field_values(type, count, depth) }
    end

    def field_values(type, count, depth)
      if type & HAS_ABSENT != 0
        spend((count + 7) / 8)
        absent = bits(count)
        count -= absent.count("1")
      end
      [column(count, depth + 1, nil, type & (HAS_NULLS | 0x0f)), absent]
    end

    def add_columns(rows, count, columns)
      unless rows
        rows = first_rows(count, *columns.first(3))
        columns = columns.drop(3)
      end
      columns.each do |key, values|
        index = -1
        rows.each { |row| row[key] = values[index += 1] }
      end
      rows
    end

    def first_rows(count, first = nil, second = nil, third = nil)
      return Array.new(count) { {} } unless first

      a, a_values = first
      return Array.new(count) { |index| { a => a_values[index] } } unless second

      b, b_values = second
      return Array.new(count) { |index| { a => a_values[index], b => b_values[index] } } unless third

      c, c_values = third
      Array.new(count) { |index| { a => a_values[index], b => b_values[index], c => c_values[index] } }
    end

    def scatter(rows, key, values, absent)
      index = row = -1
      rows[row][key] = values[index += 1] while (row = absent.byteindex("0", row + 1))
    end

    private_constant(*constants(false))
  end
  private_constant :Decoder
end
