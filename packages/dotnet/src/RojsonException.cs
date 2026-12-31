namespace Rojson;

/// <summary>The data is invalid or above the limits, or a value cannot be written.</summary>
public sealed class RojsonException : Exception
{
    /// <summary>Creates the exception with a message.</summary>
    public RojsonException(string message, Exception? innerException = null) : base(message, innerException) { }
}
