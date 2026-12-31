package rojson

import (
	"errors"
	"fmt"
	"reflect"
)

// ErrInvalid is matched, through errors.Is, by the error returned for data that is not a valid ROJSON document.
var ErrInvalid = errors.New("rojson: invalid data")

// ErrLimit is matched, through errors.Is, by the error returned for data above the limits set by MaxValues or MaxBytes.
var ErrLimit = errors.New("rojson: limit exceeded")

// UnsupportedTypeError is returned by Marshal for a type that has no ROJSON representation.
type UnsupportedTypeError struct {
	Type reflect.Type
}

// Error implements the error interface.
func (e *UnsupportedTypeError) Error() string {
	return "rojson: unsupported type: " + e.Type.String()
}

// UnsupportedValueError is returned by Marshal for a value that has no ROJSON representation, such as text that is not
// valid UTF-8 or data nested in more than 128 levels.
type UnsupportedValueError struct {
	Reason string
}

// Error implements the error interface.
func (e *UnsupportedValueError) Error() string {
	return "rojson: unsupported value: " + e.Reason
}

// UnmarshalTypeError describes a value that does not fit the Go type it was meant for.
type UnmarshalTypeError struct {
	Value string
	Type  reflect.Type
	Field string
}

// Error implements the error interface.
func (e *UnmarshalTypeError) Error() string {
	if e.Field == "" {
		return "rojson: cannot unmarshal " + e.Value + " into Go value of type " + e.Type.String()
	}
	return "rojson: cannot unmarshal " + e.Value + " into Go field " + e.Field + " of type " + e.Type.String()
}

// InvalidUnmarshalError is returned when the destination of a decoding call is not a non-nil pointer.
type InvalidUnmarshalError struct {
	Type reflect.Type
}

// Error implements the error interface.
func (e *InvalidUnmarshalError) Error() string {
	if e.Type == nil {
		return "rojson: destination is nil"
	}
	if e.Type.Kind() != reflect.Pointer {
		return "rojson: destination is not a pointer: " + e.Type.String()
	}
	return "rojson: destination is a nil pointer: " + e.Type.String()
}

type failure struct {
	err error
}

func fail(err error) {
	panic(failure{err})
}

func invalid(format string, args ...any) {
	fail(fmt.Errorf("%w: %s", ErrInvalid, fmt.Sprintf(format, args...)))
}

func overLimit(what string) {
	fail(fmt.Errorf("%w: %s", ErrLimit, what))
}

func unsupported(reason string) {
	fail(&UnsupportedValueError{reason})
}

func rescue(err *error) {
	switch x := recover().(type) {
	case nil:
	case failure:
		*err = x.err
	default:
		panic(x)
	}
}
