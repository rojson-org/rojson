/// Thrown when content is not valid ROJSON, exceeds a limit, or when a value
/// cannot be encoded.
class RojsonException extends FormatException {
  /// Creates an exception with a [message].
  const RojsonException(super.message);

  @override
  String toString() => 'RojsonException: $message';
}
