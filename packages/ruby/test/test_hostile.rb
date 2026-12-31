require "minitest/autorun"
require_relative "../lib/rojson"

class TestHostile < Minitest::Test
  ROUNDS = Integer(ENV.fetch("ROUNDS", 3_000))
  SEED = Integer(ENV.fetch("SEED", 1))
  LIMITS = { max_values: 50_000, max_bytes: 200_000 }.freeze

  def setup
    @random = Random.new(SEED)
  end

  def value(depth = 0)
    case @random.rand(depth > 2 ? 11 : 15)
    when 0 then nil
    when 1 then @random.rand(-9..9)
    when 2 then @random.rand(2**70) - 2**69
    when 3 then @random.rand
    when 4 then @random.rand(100_000) / 100.0
    when 5 then ["größe", "a\0b", "🙂", "", "long and repeated text"].sample(random: @random)
    when 6 then @random.rand(2) == 0
    when 7 then format("%04d-%02d-%02d", @random.rand(1..9999), @random.rand(1..12), @random.rand(1..28))
    when 8 then "2026-01-02T03:04:05.#{format("%06d", @random.rand(1_000_000))}-03:00"
    when 9 then @random.bytes(@random.rand(6))
    when 10 then "f81d4fae-7dec-11d0-a765-00a0c91e6bf6"
    when 11 then Array.new(@random.rand(5)) { value(depth + 1) }
    when 12 then { "a" => value(depth + 1), "b" => value(depth + 1) }
    when 13 then Array.new(40) { |index| ["k#{index * @random.rand(1..9)}", index] }.to_h
    else Array.new(3) { { "x" => value(depth + 1), "y" => 1 } }
    end
  end

  def document
    Array.new(@random.rand(1..20)) { { "c" => value, "d" => @random.rand(1000) }.first(@random.rand(1..2)).to_h }
  end

  def checksummed(content)
    content + [Zlib.crc32(content)].pack("L<")
  end

  def compressed(body)
    size = varint(body.bytesize)
    checksummed("ROJ\x85".b + size + Zlib::Deflate.new(6, -15).deflate(body, Zlib::FINISH))
  end

  def mutate(bytes, first)
    @random.rand(1..3).times { bytes.setbyte(@random.rand(first...bytes.bytesize), @random.rand(256)) }
    bytes
  end

  def verdict(bytes)
    ROJSON.parse(bytes, fields: @random.rand(3) == 0 ? ["c"] : nil, **LIMITS)
    1
  rescue ROJSON::ParserError
    0
  end

  def varint(number)
    number < 128 ? [number].pack("C") : [number & 127 | 128].pack("C") + varint(number >> 7)
  end

  def test_mutated
    accepted = 0
    ROUNDS.times do |round|
      content = ROJSON.generate(document, compress: round.odd?)[0...-4]
      accepted += verdict(checksummed(mutate(content, 4)))
    end
    assert_includes 1...ROUNDS, accepted
  end

  def test_mutated_before_compression
    accepted = 0
    ROUNDS.times do
      body = ROJSON.generate(document, compress: false)[4...-4]
      accepted += verdict(compressed(mutate(body, 0)))
    end
    assert_includes 1...ROUNDS, accepted
  end

  def test_truncated
    (ROUNDS / 100).times do |round|
      content = ROJSON.generate(document, compress: round.odd?)
      content.bytesize.times do |size|
        assert_equal 0, verdict(content[0, size])
        verdict(checksummed(content[0, size])) if size > 4
      end
    end
  end

  def test_small_inputs_with_huge_declarations
    list = "\x07".b + varint(49_000)
    ["\x01\x00\xfe\xff\xff\xff\xff\xff\xff\xff\xff\x01\x00", "\x01\x01\x00\x02\x00", "\x04\x00", "\x07\x00\x00", "\x08\x00",
     "\x0b\x03\x06-03:00\x00\x0a\x00", "\x05\x01\x04\x02ab\x00", "\x0d\x00\x04\x00", "\x09\x01\x00\x00"].each do |payload|
      verdict(checksummed("ROJ\x05".b + list + payload.b))
    end
    [2**31, 2**32, 2**62, 2**63, 2**64 - 1].each do |count|
      size = varint(count)
      ["\x07#{size}\x00", "\x04#{size}", "\x0e#{size}", "\x07\x00\x08#{size}", "\x07\x02\x05#{size}", "\x07\x02\x09#{size}",
       "\x0d#{size}\x04", "\x0b\x01#{size}"].each do |payload|
        assert_equal 0, verdict(checksummed("ROJ\x05".b + payload.b))
      end
      assert_equal 0, verdict(checksummed("ROJ\x85".b + size + "\x03\x00".b))
    end
  end
end
