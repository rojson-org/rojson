require "minitest/autorun"
require "bigdecimal"
require "set"
require "stringio"
require "tempfile"
require_relative "../lib/rojson"
require_relative "markers"

class TestRojson < Minitest::Test
  Order = Struct.new(:id, :customer)
  Point = Data.define(:x, :y)
  Money = Class.new { def as_json = { "amount" => 5 } }

  KIT = JSON.parse(File.read(File.expand_path("../../../spec/conformance.json", __dir__)))

  def table(count = 5000)
    Array.new(count) do |index|
      row = { "id" => index, "text" => "text #{index % 9}", "value" => index / 4.0, "count" => index % 7 == 0 ? nil : index }
      row["rare"] = [index, "x"] if index % 3 == 0
      row
    end
  end

  def round_trip(value, **options)
    ROJSON.parse(ROJSON.generate(value), **options)
  end

  def checksummed(content)
    content + [Zlib.crc32(content)].pack("L<")
  end

  def assert_same(expected, actual, message = nil)
    assert canonical(Markers.mark(expected)) == canonical(Markers.mark(actual)), message
  end

  def canonical(value)
    case value
    when Array then value.map { |item| canonical(item) }
    when Hash then value.transform_values { |item| canonical(item) }
    when Float then [value.class, [value].pack("G")]
    else value
    end
  end

  def test_valid_cases
    refute_empty KIT["valid"]
    KIT["valid"].each do |entry|
      value = Markers.from_json(entry["json"])
      assert_same value, ROJSON.parse([entry["hex"]].pack("H*")), entry["name"]
      [true, false].each do |compress|
        assert_same value, ROJSON.parse(ROJSON.generate(value, compress: compress)), entry["name"]
      end
    end
  end

  def test_invalid_cases
    refute_empty KIT["invalid"]
    KIT["invalid"].each do |entry|
      assert_raises(ROJSON::ParserError, entry["name"]) { ROJSON.parse([entry["hex"]].pack("H*")) }
    end
  end

  def test_table
    rows = table
    bytes = ROJSON.generate(rows)
    assert_equal rows, ROJSON.parse(bytes)
    assert_equal rows.map { |row| row.slice("value") }, ROJSON.parse(bytes, fields: ["value"])
    assert_equal rows.map { |row| row.slice("rare") }, ROJSON.parse(bytes, fields: [:rare])
    assert_equal({ id: 3, text: "text 3" }, ROJSON.parse(bytes, symbolize_names: true, fields: %i[id text])[3])
    assert_equal Array.new(rows.size) { {} }, ROJSON.parse(bytes, fields: [])
  end

  def test_large_document_is_compressed_by_field
    random = Random.new(3)
    rows = Array.new(20_000) { |index| { "a" => random.rand(10**9), "b" => random.rand(10**9), "c" => "line #{index}" } }
    bytes = ROJSON.generate(rows)
    assert_equal 0x05, bytes.getbyte(3)
    assert_operator bytes.bytesize, :<, ROJSON.generate(rows, compress: false).bytesize
    assert_equal rows, ROJSON.parse(bytes)
    assert_equal rows.map { |row| row.slice("b") }, ROJSON.parse(bytes, fields: ["b"])
  end

  def test_every_compressed_size
    random = Random.new(1)
    3000.times do
      text = random.bytes(random.rand(1..40)).unpack1("H*") * random.rand(1..60)
      text = text[0, random.rand(1..text.size)]
      assert_equal text, round_trip(text)
    end
  end

  def test_incompressible_bytes
    photo = Random.new(5).bytes(200_000)
    bytes = ROJSON.generate({ "photo" => photo })
    assert_operator bytes.bytesize, :<, 200_100
    assert_equal photo, ROJSON.parse(bytes)["photo"]
  end

  def test_encodings
    result = round_trip(["größe", "\xff\x00".b, "", "".b, "caf\xe9".dup.force_encoding("ISO-8859-1")])
    assert_equal ["größe", "\xff\x00".b, "", "".b, "café"], result
    assert_equal [Encoding::UTF_8, Encoding::BINARY, Encoding::UTF_8, Encoding::BINARY, Encoding::UTF_8], result.map(&:encoding)
    assert_equal Encoding::BINARY, ROJSON.generate(1).encoding
  end

  def test_strings_are_frozen
    value = { "a" => "x", "b" => ["ab\0", "2026-01-01", "é" * 2000], "c" => ["ab", "cd"] * 50, "d" => "\0".b }
    [true, false].each do |compress|
      result = ROJSON.parse(ROJSON.generate(value, compress: compress))
      assert_equal value, result
      assert(result.values.flatten.all?(&:frozen?))
    end
  end

  def test_numbers
    integers = [-(1 << 63), (1 << 63) - 1, 0, 1 << 64, 10**4299 - 1, 1 - 10**4298]
    assert_equal integers, round_trip(integers)
    integers.each { |integer| assert_equal integer, round_trip(integer) }
    assert_same [1, 1.0, -0.0, 0.0, 5e-324, 1e300], round_trip([1, 1.0, -0.0, 0.0, 5e-324, 1e300])
    assert_same [0.1, -0.0], round_trip([0.1, -0.0])
    assert_predicate round_trip(Float::NAN), :nan?
  end

  def test_ruby_types
    assert_equal [{ "id" => 1, "customer" => "Kelly" }], round_trip([Order.new(1, "Kelly")])
    assert_equal({ "x" => 1, "y" => nil }, round_trip(Point.new(x: 1, y: nil)))
    assert_equal [{ "amount" => 5 }] * 2, round_trip([Money.new, Money.new])
    assert_equal ["ok", [1, 2], "59.9"], round_trip([:ok, Set[1, 2], BigDecimal("59.90")])
    assert_equal [{ "a" => 1 }, { "a" => 2 }], round_trip([{ a: 1 }, { "a" => 2 }])
    assert_equal({ "1" => 2 }, round_trip({ 1 => 2 }))
  end

  def test_times
    assert_equal "2026-12-30T11:59:00.123-03:00", round_trip(Time.new(2026, 12, 30, 11, 59, 0.123r, "-03:00"))
    assert_equal "2026-01-02T03:04:05Z", round_trip(Time.utc(2026, 1, 2, 3, 4, 5))
    assert_equal "2026-01-02T03:04:05.000001Z", round_trip(Time.utc(2026, 1, 2, 3, 4, 5, 1))
    assert_equal "1900-01-01T03:06:28Z", round_trip(Time.new(1900, 1, 1, 0, 0, 0, -11_188))
    assert_equal %w[1500-01-01 2026-12-30], round_trip([Date.new(1500, 1, 1), Date.new(2026, 12, 30)])
    assert_equal "1500-01-01T01:02:03.500+02:00", round_trip(DateTime.new(1500, 1, 1, 1, 2, 3.5r, "+02:00"))
  end

  def test_almost_dates
    [["2026-02-30"], ["2026-13-01"], ["0000-01-01"], ["2026-01-01T24:00:00"], ["2026-01-01T23:59:60Z"],
     ["2026-01-01", "2026-01-01T00:00:00"], ["2026-01-01T00:00:00Z", "2026-01-01T00:00:00+00:00"],
     ["2026-01-01T00:00:00", "2026-01-01T00:00:00Z"], ["２０２６-01-01"], ["2026-01-01\n"],
     ["0001-01-01", "9999-12-31"], ["1969-12-31T23:59:59.999999Z"], ["2026-01-01T00:00:00.1234Z"],
     ["2026-01-01T00:00:00.001", "x"], ["2026-01-01 00:00:00", "2026-01-01T00:00:00"],
     ["2026-01-01T00:00:00.001", "2026-01-01T00:00:00.000001"],
     ["2026-01-01T00:00:00", "2026-01-01T00:00:00.500", "2026-01-01T00:00:00.000"]].each do |values|
      assert_equal values, round_trip(values)
      assert_equal values * 40, round_trip(values * 40)
    end
  end

  def test_unsupported_values
    cycle = []
    cycle << cycle << cycle
    deep = 200.times.reduce(1) { |inner, _| [inner] }
    ["\xff", { "\xff" => 1 }, { a: 1, "a" => 2 }, Object.new, $stdin, StringIO.new, 1..2, -> {}, String, cycle, deep,
     10**5000, -10**4299].each do |value|
      assert_raises(ROJSON::GeneratorError) { ROJSON.generate(value) }
      assert_raises(ROJSON::GeneratorError) { ROJSON.generate([{ "a" => value }] * 2, compress: false) }
    end
  end

  def test_nesting_limit
    limit = 128.times.reduce(1) { |inner, _| [inner] }
    assert_equal limit, Fiber.new { round_trip(limit) }.resume
    assert_raises(ROJSON::GeneratorError) { ROJSON.generate([limit]) }
  end

  def test_class_names_are_plain_data
    value = { "json_class" => "TestRojson::Order", "v" => [1, 2], "__proto__" => { "^o" => "Object" } }
    result = round_trip(value)
    assert_equal value, result
    assert_instance_of Hash, result
  end

  def test_limits
    bytes = ROJSON.generate(table)
    assert_raises(ROJSON::ParserError) { ROJSON.parse(bytes, max_values: 100) }
    assert_raises(ROJSON::ParserError) { ROJSON.parse(bytes, max_bytes: 100) }
  end

  def test_default_limits_depend_on_the_size
    nulls = checksummed("ROJ\x05\x07\xa0\x8d\x06\x00".b)
    assert_raises(ROJSON::ParserError) { ROJSON.parse(checksummed("ROJ\x05\x07\x80\x80\x20\x00".b)) }
    assert_equal 100_000, ROJSON.parse(nulls).size
    repeated = ROJSON.generate("a" * (40 << 20))
    assert_raises(ROJSON::ParserError) { ROJSON.parse(repeated) }
    assert_equal 40 << 20, ROJSON.parse(repeated, max_bytes: 41 << 20).size
  end

  def test_declared_fields_are_charged
    fields = Array.new(100) { |index| "\x02#{format("%02x", index)}\x00" }.join
    document = checksummed("ROJ\x05\x07\x00\x08\x64".b + fields)
    assert_equal [], ROJSON.parse(document, max_values: 101)
    assert_raises(ROJSON::ParserError) { ROJSON.parse(document, max_values: 100) }
  end

  def test_arguments
    bytes = ROJSON.generate([1])
    assert_raises(TypeError) { ROJSON.parse(nil) }
    assert_raises(TypeError) { ROJSON.parse(bytes, fields: "id") }
    assert_raises(ROJSON::ParserError) { ROJSON.parse("") }
    assert_raises(ROJSON::ParserError) { ROJSON.parse("#{bytes}x") }
  end

  def test_files
    Tempfile.create("rojson") do |file|
      ROJSON.dump(table, file)
      file.flush
      assert_equal table, ROJSON.load_file(file.path)
      file.rewind
      assert_equal table, ROJSON.load(file)
      file.rewind
      assert_raises(ROJSON::ParserError) { ROJSON.load(file, max_bytes: 100) }
    end
    assert_equal [1], ROJSON.load(ROJSON.dump([1]))
  end

  def test_stream
    rows = table
    io = StringIO.new(String.new)
    ROJSON::StreamWriter.open(io) { |stream| rows.first(2500).each { |row| stream << row } }
    ROJSON::StreamWriter.open(io, append: true, batch: 7) { |stream| rows.drop(2500).each { |row| stream.write(row) } }
    content = io.string
    assert_equal rows, ROJSON::StreamReader.new(StringIO.new(content)).to_a
    assert_equal rows.first(3), ROJSON::StreamReader.new(StringIO.new(content)).first(3)
    assert_equal [{ id: 0 }], ROJSON::StreamReader.new(StringIO.new(content), fields: ["id"], symbolize_names: true).first(1)
    assert_raises(ROJSON::ParserError) { ROJSON.parse(content) }
    assert_raises(ROJSON::ParserError) { ROJSON::StreamReader.new(StringIO.new(content[0..-2])).to_a }
    assert_raises(ROJSON::ParserError) { ROJSON::StreamReader.new(StringIO.new(content), max_bytes: 50).to_a }
    assert_raises(ROJSON::ParserError) { ROJSON::StreamReader.new(StringIO.new(content), max_values: 50).to_a }
  end

  def test_invalid_streams
    ["", "ROJ", "ROJT", "ROJS\x80", "ROJS\x05abc", "ROJS#{"\xff" * 9}\x01", "ROJS\xff\xff\xff\xff\x7f",
     "ROJS".b + "\x0a".b + ROJSON.generate(1)].each do |content|
      assert_raises(ROJSON::ParserError) { ROJSON::StreamReader.new(StringIO.new(content.b)).to_a }
    end
    assert_equal [], ROJSON::StreamReader.new(StringIO.new("ROJS")).to_a
  end
end
