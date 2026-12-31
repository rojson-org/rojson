module ROJSON
  # Base class of the errors raised by this library.
  class Error < StandardError; end

  # The content is invalid, corrupted or exceeds a limit.
  class ParserError < Error; end

  # The value cannot be represented.
  class GeneratorError < Error; end
end
