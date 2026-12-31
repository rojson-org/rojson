require "json"

module Markers
  FLOATS = { "NaN" => Float::NAN, "inf" => Float::INFINITY, "-inf" => -Float::INFINITY }.freeze

  module_function

  def from_json(text)
    restore(JSON.parse(text, max_nesting: false))
  end

  def to_json(value)
    JSON.generate(mark(value), max_nesting: 0, ascii_only: true)
  end

  def restore(value)
    case value
    when Array then value.map { |item| restore(item) }
    when Hash
      if value.keys == ["$bytes"] then [value["$bytes"]].pack("H*")
      elsif value.keys == ["$float"] then FLOATS.fetch(value["$float"])
      else value.transform_values { |item| restore(item) }
      end
    else value
    end
  end

  def mark(value)
    case value
    when Array then value.map { |item| mark(item) }
    when Hash then value.transform_values { |item| mark(item) }
    when String then value.encoding == Encoding::BINARY ? { "$bytes" => value.unpack1("H*") } : value
    when Float then value.finite? ? value : { "$float" => FLOATS.key(value) || "NaN" }
    else value
    end
  end
end
