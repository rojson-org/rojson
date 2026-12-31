require "json"
require_relative "../lib/rojson"
require_relative "markers"

$stdin.set_encoding(Encoding::UTF_8)
decoding = ARGV.fetch(0) == "read"
compress = ARGV[0] == "write"

$stdin.each_line(chomp: true) do |line|
  if decoding
    begin
      puts Markers.to_json(ROJSON.parse([line].pack("H*")))
    rescue ROJSON::ParserError
      puts "ERROR"
    end
  else
    puts ROJSON.generate(Markers.from_json(line), compress: compress).unpack1("H*")
  end
end
