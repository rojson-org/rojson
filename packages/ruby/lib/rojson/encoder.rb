module ROJSON
  class Encoder
    include Format

    BYTE = (0..255).map { |byte| byte.chr.b.freeze }.freeze
    EMPTY = "".b.freeze
    ZERO = "\0".b.freeze
    PAIR_OF_BITS = %w[00 10 01 11].freeze
    SECONDS = (0..59).to_h { |second| [format("%02d", second).freeze, second] }.freeze
    ABSENT = Object.new.freeze

    DATE_PATTERN = /\A\d{4}-\d\d-\d\d(?:([T ])\d\d:\d\d:\d\d(\.\d{3}|\.\d{6})?(Z|[+-]\d\d:\d\d)?)?\z/
    UUID_PATTERN = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    UUID_SHAPE = "00000000-0000-0000-0000-000000000000".freeze

    MIN_SIZED = 64
    MIN_SIZED_IN_RECORD = 1024
    MIN_ZERO_TERMINATED = 48
    MEAN_ZERO_TERMINATED = 6
    MIN_COMPRESSED = 48
    MIN_SAMPLED = 64 << 10
    MAX_SINGLE_STREAM = 64 << 10
    MIN_BLOCK = 4 << 10
    MEAN_BLOCK = 32 << 10
    LEVEL = 6
    DICTIONARY_SAMPLE = 1024
    MAX_FIELDS_AS_COLUMNS = 32
    MAX_FIELDS_AT_ONCE = 64
    MAX_RECORDS = 16
    MAX_CONVERSIONS = 16
    MAX_BITS = 14_285
    FIRST_CYCLE_CHECK = 1 << 20

    Block = Struct.new(:type, :body, :in_record)

    def self.varint(number)
      return BYTE[number] if number < 128

      bytes = []
      while number > 127
        bytes << (number & 127 | 128)
        number >>= 7
      end
      bytes << number
      bytes.pack("C*")
    end

    def initialize(value, compress)
      @value = value
      @compress = compress
      @visited = 0
      @next_cycle_check = FIRST_CYCLE_CHECK
      @single_stream = compress && measure(value, 0, MAX_SINGLE_STREAM) >= 0
    end

    def document
      type, payload = column([@value], 0)
      body = BYTE[type] + plain(payload)
      content = compress_blocks(type, payload, body.bytesize) || compress_whole(body)
      content + [Zlib.crc32(content)].pack("L<")
    end

    private

    def header(flags)
      SIGNATURE + BYTE[VERSION_BYTE | flags]
    end

    def compress_whole(body)
      if @compress && body.bytesize >= MIN_COMPRESSED && (deflated = deflate(body))
        packed = varint(body.bytesize) + deflated
        return header(COMPRESSED) + packed if packed.bytesize < body.bytesize
      end
      header(0) + body
    end

    def compress_blocks(type, payload, size)
      return if payload.is_a?(String) || size < MAX_SINGLE_STREAM

      leaves = leaf_sizes(payload)
      total = leaves.sum
      return if leaves.size < 2 || total < size / 8 * 7 || total < leaves.size * MEAN_BLOCK

      header(0) + BYTE[type] + packed(payload)
    end

    def leaf_sizes(parts)
      parts.grep(Block).flat_map { |block| block.body.is_a?(String) ? [block.body.bytesize] : leaf_sizes(block.body) }
    end

    def plain(payload)
      return payload if payload.is_a?(String)

      payload.map { |part| part.is_a?(String) ? part : sized(part.type, plain(part.body), part.in_record) }.join
    end

    def packed(parts)
      parts.map do |part|
        if part.is_a?(String) then part
        elsif part.body.is_a?(String) then packed_leaf(part)
        else sized(part.type, packed(part.body), part.in_record)
        end
      end.join
    end

    def packed_leaf(block)
      deflated = deflate(block.body)
      content = varint(block.body.bytesize) + deflated if deflated
      unless content && content.bytesize < block.body.bytesize
        return sized(block.type, block.body, block.in_record)
      end

      type = block.in_record ? BYTE[RECORD_BLOCK] + BYTE[block.type] : BYTE[block.type | HAS_SIZE | COMPRESSED]
      type + with_size(content)
    end

    def sized(type, body, in_record)
      BYTE[type | (in_record ? RECORD_SIZE : HAS_SIZE)] + with_size(body)
    end

    def with_size(bytes)
      varint(bytes.bytesize) + bytes
    end

    def assemble(*parts)
      parts.flatten!
      parts.any?(Block) ? parts : parts.join
    end

    def deflate(bytes)
      deflate_raw(bytes) unless incompressible?(bytes)
    end

    def deflate_raw(bytes)
      deflater = Zlib::Deflate.new(LEVEL, -Zlib::MAX_WBITS)
      deflater.deflate(bytes, Zlib::FINISH)
    ensure
      deflater&.close
    end

    def incompressible?(bytes)
      size = bytes.bytesize
      return false if size < MIN_SAMPLED

      (0..4).all? { |index| resists?(bytes, (size - 8192) / 4 * index, 8192) } &&
        resists?(bytes, (size - 32_768) / 2, 32_768)
    end

    def resists?(bytes, start, size)
      deflate_raw(bytes.byteslice(start, size)).bytesize >= size * 0.99
    end

    def measure(value, depth, budget)
      too_deep if depth > MAX_DEPTH
      case value
      when String then budget - value.bytesize
      when Array then measure_all(value, depth + 1, budget - 1)
      when Hash then measure_all(value.values, depth + 1, budget - 1)
      else budget - 1
      end
    end

    def measure_all(values, depth, budget)
      values.each do |value|
        budget = measure(value, depth, budget)
        break if budget < 0
      end
      budget
    end

    def visit(count)
      @visited += count
      return if @visited < @next_cycle_check

      @next_cycle_check = @visited * 8
      measure(@value, 0, Float::INFINITY)
    end

    def too_deep
      raise GeneratorError, "data nested deeper than #{MAX_DEPTH} levels"
    end

    def varint(number)
      Encoder.varint(number)
    end

    def zigzag(number)
      varint(number >= 0 ? number << 1 : (-number << 1) - 1)
    end

    def width(high)
      high < 2 ? high : 1 << (high.bit_length - 1).bit_length
    end

    def unsigned_size(count, high)
      count < 2 ? varint(high).bytesize : 1 + (count * width(high) + 7) / 8
    end

    def unsigned(values, high = values.max)
      return values.empty? ? EMPTY : varint(values[0]) if values.size < 2

      bits = width(high)
      BYTE[bits] + case bits
                   when 0 then EMPTY
                   when 1 then bitmap(values)
                   when 2 then [values.map { |value| PAIR_OF_BITS[value] }.join].pack("b*")
                   when 4 then [values.pack("C*")].pack("h*")
                   else planes(values, bits)
                   end
    end

    def bitmap(bits)
      [bits.pack("C*")].pack("b*")
    end

    def planes(values, bits)
      bytes = values.pack("C*")
      8.step(bits - 8, 8) { |shift| bytes << values.map { |value| value >> shift }.pack("C*") }
      bytes
    end

    def float_planes(values)
      halves = values.pack("E*").unpack("L<*")
      low = Array.new(values.size) { |index| halves[2 * index] }
      high = Array.new(values.size) { |index| halves[2 * index + 1] }
      planes(low, 32) + planes(high, 32)
    end

    def integers(values)
      return zigzag(values[0]) if values.size < 2

      low, high = values.minmax
      base = zigzag(low)
      size = base.bytesize + unsigned_size(values.size, high - low)
      delta(values, size) || BYTE[0] + base + unsigned(low == 0 ? values : values.map { |value| value - low }, high - low)
    end

    def delta(values, limit)
      previous = values[0]
      steps = values.map do |value|
        step = value - previous
        previous = value
        step
      end
      steps.shift
      low, high = steps.minmax
      return if low < INT64_MIN || high > INT64_MAX

      start = zigzag(values[0]) + zigzag(low)
      return if start.bytesize + unsigned_size(steps.size, high - low) >= limit

      BYTE[1] + start + unsigned(low == 0 ? steps : steps.map { |step| step - low }, high - low)
    end

    def chunks(values)
      unsigned(values.map(&:bytesize)) + values.join.b
    end

    def texts(values, joined = values.join("\0"))
      count = values.size
      total = joined.bytesize - count + 1
      return chunks(values) unless @single_stream && count > 1 && total + count >= MIN_ZERO_TERMINATED &&
                                   total >= MEAN_ZERO_TERMINATED * count && joined.count("\0") == count - 1

      BYTE[ZERO_TERMINATED] + joined.b + ZERO
    end

    def utf8(values)
      return values if values.all? { |value| value.encoding.equal?(Encoding::UTF_8) }

      values.map { |value| value.encode(Encoding::UTF_8) }
    rescue EncodingError
      invalid_text
    end

    def invalid_text
      raise GeneratorError, "text is not valid in its encoding; to store bytes, use a string in Encoding::BINARY"
    end

    def decimals(values)
      (0..MAX_SCALE).each do |scale|
        scaled = scale_all(values, 10.0**scale)
        return if scaled.nil?
        return BYTE[scale] + integers(scaled) if scaled.size == values.size
      end
      nil
    end

    def scale_all(values, factor)
      scaled = []
      values.each do |value|
        product = value * factor
        return unless product.abs <= SAFE_INTEGER

        integer = product.round
        break if integer / factor != value
        return if integer == 0 && 1.0 / value < 0

        scaled << integer
      end
      scaled
    end

    def uuids(values, joined)
      return unless UUID_PATTERN.match?(values[0])
      return unless joined.tr("0-9a-f", "0") == Array.new(values.size, UUID_SHAPE).join("\0")

      [joined.delete("-\0")].pack("H*")
    end

    def dates(values, joined)
      match = DATE_PATTERN.match(values[0])
      return unless match && same_shape?(values, joined)

      days = Hash.new { |cache, text| cache[text] = day_number(text) }
      return timestamps(values, match[1], match[3] || "", days) if match[1]

      BYTE[0] + ZERO + integers(values.map { |value| days[value] || return })
    end

    def same_shape?(values, joined)
      shape = Array.new(values.size, values[0].tr("0-9", "0")).join("\0")
      joined.tr("0-9", "0") == shape || values.all?(DATE_PATTERN)
    end

    def timestamps(values, separator, suffix, days)
      whole = 19 + suffix.bytesize
      sizes = values.map(&:bytesize).uniq
      digits = [sizes.max - whole - 1, 0].max
      return unless [0, 3, 6].include?(digits) && (sizes - [whole, digits == 0 ? whole : whole + 1 + digits]).empty?

      optional = sizes.size > 1
      scale = 10**digits
      starts = Hash.new { |cache, text| cache[text] = (days[text.byteslice(0, 10)] if text.end_with?(separator)) }
      minutes = Hash.new { |cache, text| cache[text] = minute_of_day(text) }
      numbers = values.map do |value|
        day = starts[value.byteslice(0, 11)]
        minute = minutes[value.byteslice(11, 5)]
        second = SECONDS[value.byteslice(17, 2)]
        return unless day && minute && second && value.end_with?(suffix)

        number = (day * 86_400 + minute * 60 + second) * scale
        next number if value.bytesize == whole

        fraction = value.byteslice(20, digits).to_i
        return if optional && fraction == 0

        number + fraction
      end
      format = 1 + digits / 3 + (separator == " " ? 4 : 0) + (optional ? 8 : 0)
      BYTE[format] + with_size(suffix.b) + integers(numbers)
    end

    def day_number(text)
      return unless text.bytesize == 10

      year, month, day = text.split("-").map(&:to_i)
      return unless year > 0 && month > 0 && day > 0 && ::Date.valid_civil?(year, month, day, ::Date::GREGORIAN)

      Time.utc(year, month, day).to_i / 86_400
    end

    def minute_of_day(text)
      hour, minute = text.split(":").map(&:to_i)
      hour * 60 + minute if hour < 24 && minute < 60
    end

    def simple(kind, values)
      case kind
      when INTEGER then simple_integers(values)
      when FLOAT then simple_floats(values)
      when BYTES then [BYTES, chunks(values)]
      else simple_texts(values)
      end
    end

    def simple_integers(values)
      low, high = values.minmax
      return [INTEGER, integers(values)] if low >= INT64_MIN && high <= INT64_MAX

      digits = values.map { |value| value.bit_length > MAX_BITS ? too_long : value.to_s }
      too_long if digits.any? { |text| text.bytesize > MAX_DIGITS }
      [BIG_INTEGER, texts(digits)]
    end

    def too_long
      raise GeneratorError, "integer with more than #{MAX_DIGITS} characters"
    end

    def simple_floats(values)
      payload = decimals(values)
      payload ? [DECIMAL, payload] : [FLOAT, float_planes(values)]
    end

    def simple_texts(values)
      joined = values.join("\0")
      invalid_text unless joined.valid_encoding?
      if (payload = uuids(values, joined)) then [UUID, payload]
      elsif (payload = dates(values, joined)) then [DATE, payload]
      else [TEXT, texts(values, joined)]
      end
    end

    def scalar(kind, values)
      values = utf8(values) if kind == TEXT
      type, payload = direct = simple(kind, values)
      return direct if payload.bytesize <= values.size || too_varied?(values)

      keys = type == FLOAT ? values.pack("E*").unpack("Q<*") : values
      positions = {}
      indexes = keys.map { |key| positions[key] ||= positions.size }
      return direct if positions.size * 2 > values.size

      distinct = positions.keys
      inner_type, inner = simple(kind, type == FLOAT ? distinct.pack("Q<*").unpack("E*") : distinct)
      dictionary = varint(distinct.size) + BYTE[inner_type] + inner + unsigned(indexes, distinct.size - 1)
      dictionary.bytesize < payload.bytesize ? [DICTIONARY, dictionary] : direct
    end

    def too_varied?(values)
      values.size > DICTIONARY_SAMPLE && values.first(DICTIONARY_SAMPLE).uniq.size == DICTIONARY_SAMPLE
    end

    def basic(value)
      MAX_CONVERSIONS.times do
        case value
        when nil, true, false, Integer, Float, String, Array, Hash then return value
        end
        value = convert(value)
      end
      unsupported(value)
    end

    def convert(value)
      case value
      when Symbol then value.name
      when Time then time(value)
      when ::DateTime then datetime(value)
      when ::Date then value.iso8601
      when Struct then value.to_h
      when Proc, Method, UnboundMethod, Module, IO, Range then unsupported(value)
      else convert_object(value)
      end
    end

    def convert_object(value)
      if defined?(::BigDecimal) && value.is_a?(::BigDecimal) then value.to_s("F")
      elsif value.respond_to?(:as_json) then value.as_json
      elsif value.respond_to?(:to_ary) then value.to_ary
      elsif value.respond_to?(:read) then unsupported(value)
      elsif value.is_a?(Enumerable) then value.to_a
      elsif value.respond_to?(:to_h) then value.to_h
      else unsupported(value)
      end
    end

    def unsupported(value)
      raise GeneratorError, "unsupported type: #{value.class}"
    end

    def time(value)
      value = value.getutc unless value.utc_offset % 60 == 0
      time_text(value, value.usec, value.utc_offset == 0)
    end

    def datetime(value)
      value = value.new_offset(0) unless (value.offset * 1440).denominator == 1
      time_text(value, (value.sec_fraction * 1_000_000).to_i, value.offset == 0)
    end

    def time_text(value, microseconds, utc)
      fraction = if microseconds == 0 then ""
                 elsif microseconds % 1000 == 0 then ".%3N"
                 else ".%6N"
                 end
      value.strftime("%Y-%m-%dT%H:%M:%S#{fraction}#{utc ? "Z" : "%:z"}")
    end

    def column(values, depth)
      too_deep if depth > MAX_DEPTH
      present = values
      type = common_type(values)
      if type.nil? && values.include?(nil)
        present = values.compact
        type = common_type(present)
      end
      kind = common_kind(type, present) if type
      return general_column(values, depth) unless kind

      with_nulls(values, present, payload(kind, present, depth))
    end

    def common_type(values)
      type = case values[0]
             when Integer then Integer
             when String then String
             when Float then Float
             when Hash then Hash
             when Array then Array
             end
      type if type && values.all?(type)
    end

    def common_kind(type, values)
      return kind(values[0]) unless type.equal?(String)
      return TEXT if values.all? { |value| value.encoding.equal?(Encoding::UTF_8) }

      kinds = values.map { |value| kind(value) }.uniq
      kinds[0] if kinds.size == 1
    end

    def general_column(values, depth)
      values = values.map { |value| basic(value) }
      present = values.compact
      return [NULL, EMPTY] if present.empty?

      kinds = present.map { |value| kind(value) }
      distinct = kinds.uniq
      with_nulls(values, present, distinct.size == 1 ? payload(kinds[0], present, depth)
                                                     : mixed(present, kinds, distinct, depth))
    end

    def kind(value)
      case value
      when String then value.encoding.equal?(Encoding::BINARY) ? BYTES : TEXT
      when Integer then INTEGER
      when Float then FLOAT
      when Array then LIST
      when Hash then OBJECT
      else BOOLEAN
      end
    end

    def with_nulls(values, present, encoded)
      return encoded if values.size == present.size

      type, payload = encoded
      [type | HAS_NULLS, assemble(bitmap(values.map { |value| value.nil? ? 1 : 0 }), payload)]
    end

    def payload(kind, values, depth)
      case kind
      when BOOLEAN then [kind, bitmap(values.map { |value| value ? 1 : 0 })]
      when LIST then [kind, lists(values, depth)]
      when OBJECT then objects(values, depth)
      else scalar(kind, values)
      end
    end

    def tagged(encoded)
      [BYTE[encoded[0]], encoded[1]]
    end

    def mixed(values, kinds, distinct, depth)
      groups = distinct.to_h { |kind| [kind, []] }
      kinds.each_with_index { |kind, index| groups[kind] << values[index] }
      columns = groups.values.map { |group| tagged(column(group, depth + 1)) }
      [MIXED, assemble(varint(distinct.size), unsigned(kinds.map { |kind| distinct.index(kind) }), columns)]
    end

    def lists(values, depth)
      sizes = values.map(&:size)
      visit(sizes.sum)
      items = values.size == 1 ? values[0] : values.flatten(1)
      assemble(unsigned(sizes), tagged(column(items, depth + 1)))
    end

    def objects(values, depth)
      total = values.sum(&:size)
      visit(total)
      columns = uniform_columns(values)
      values, keys, names = with_names(values, columns)
      control = names.any?(CONTROL)
      return map(values, depth) if (values.size == 1 && control) || map?(values, names.size, total)
      return [OBJECT, record(values[0], depth)] if values.size == 1

      if values.size <= MAX_RECORDS && total > 0 && names.size * values.size >= 2 * total && !control
        return [RECORDS, assemble(values.map { |value| record(value, depth) })]
      end

      fields = names.each_with_index.map do |name, index|
        column = columns ? columns[index] : values.map { |value| value.fetch(keys[index], ABSENT) }
        [with_size(name.b), columns ? field(*column(column, depth + 1), false) : sparse_field(column, depth)]
      end
      [OBJECT, assemble(varint(names.size), fields)]
    end

    def uniform_columns(values)
      keys = values[0].keys
      count = keys.size
      return unless values.size > 1 && count.between?(1, MAX_FIELDS_AT_ONCE)
      return unless values.all? { |value| value.size == count }

      values.map { |value| value.fetch_values(*keys) }.transpose
    rescue KeyError
      nil
    end

    def with_names(values, uniform)
      keys = uniform ? values[0].keys : values.each_with_object({}) { |value, union| union.update(value) }.keys
      names = keys.map { |key| name(key) }
      return [values, keys, names] if names.uniq.size == names.size && (uniform || values.none?(&:compare_by_identity?))

      values = values.map do |value|
        renamed = value.to_h { |key, item| [name(key), item] }
        raise GeneratorError, "duplicate field name" if renamed.size < value.size

        renamed
      end
      names.uniq!
      [values, names, names]
    end

    def name(key)
      text = key.is_a?(Symbol) ? key.name : key.to_s
      text = text.encoding.equal?(Encoding::BINARY) ? text.dup.force_encoding(Encoding::UTF_8) : utf8([text])[0]
      text.valid_encoding? ? text : invalid_text
    end

    def map?(values, count, total)
      return false if count <= MAX_FIELDS_AS_COLUMNS
      return true if count * values.size > 8 * total
      return false if total >= 4 * count

      count > 1024 || values.flat_map(&:values).map { |value| basic(value) }.compact.map { |value| kind(value) }.uniq.size < 2
    end

    def map(values, depth)
      names = values.flat_map(&:keys).map { |key| name(key) }
      items = values.flat_map(&:values)
      [MAP, assemble(unsigned(values.map(&:size)), tagged(scalar(TEXT, names)), tagged(column(items, depth + 1)))]
    end

    def sparse_field(items, depth)
      present = items.reject { |item| ABSENT.equal?(item) }
      type, payload = column(present, depth + 1)
      return field(type, payload, false) if present.size == items.size

      absent = bitmap(items.map { |item| ABSENT.equal?(item) ? 1 : 0 })
      field(type | HAS_ABSENT, assemble(absent, payload), false)
    end

    def field(type, payload, in_record)
      return Block.new(type, payload, in_record) unless payload.is_a?(String)

      size = payload.bytesize
      return BYTE[type] + payload if @single_stream || size < (in_record ? MIN_SIZED_IN_RECORD : MIN_SIZED)

      @compress && size >= MIN_BLOCK ? Block.new(type, payload, in_record) : sized(type, payload, in_record)
    end

    def record(value, depth)
      fields = value.map { |key, item| [name(key).b, record_field(basic(item), depth + 1)] }
      assemble(fields, BYTE[RECORD_END])
    end

    def record_field(item, depth)
      type, payload = column([item], depth)
      return field(type, payload, true) unless type == TEXT

      text = utf8([item])[0].b
      return BYTE[TEXT] + text + ZERO if (@single_stream || text.bytesize < MIN_SIZED_IN_RECORD) && !text.include?(ZERO)

      sized(TEXT, payload, true)
    end

    private_constant(*constants(false))
  end
  private_constant :Encoder
end
