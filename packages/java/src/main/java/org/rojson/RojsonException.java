package org.rojson;

/** The data is invalid or above the limits, or a value cannot be written. */
public final class RojsonException extends RuntimeException {
    private static final long serialVersionUID = 1L;

    public RojsonException(String message) {
        super(message);
    }

    public RojsonException(String message, Throwable cause) {
        super(message, cause);
    }
}
