// Package rojson encodes and decodes ROJSON, a binary columnar format with the data model of JSON plus raw bytes.
//
// The package follows encoding/json: Marshal and Unmarshal convert whole values, and struct fields are described by
// tags. The key "rojson" is read first and "json" is used when it is absent, with the options omitempty and omitzero.
// Field names are matched exactly.
//
// Unmarshal stores these types in an empty interface:
//
//	nil             null
//	bool            booleans
//	int64           integers of up to 64 bits
//	*big.Int        larger integers
//	float64         floating-point numbers
//	string          text, including dates and UUIDs
//	[]byte          bytes
//	[]any           lists
//	map[string]any  objects
//
// A time.Time is written as ISO 8601 text and can be read back into a time.Time. A []byte is written as bytes, not as
// base64. Types that implement encoding.TextMarshaler or json.Marshaler keep their JSON representation. Values decoded
// from one document may share memory when they are equal or belong to the same column.
package rojson

import (
	"bytes"
	"io"
	"reflect"
)

const (
	// ContentType is the media type of ROJSON documents in HTTP.
	ContentType = "application/vnd.rojson"
	// FormatVersion is the version of the format that this package reads and writes.
	FormatVersion = "0.5"
	// Version is the version of this package.
	Version = "0.5.0"
)

type encodeOptions struct {
	raw bool
}

// EncodeOption changes how Marshal, Encoder and StreamWriter write data.
type EncodeOption func(*encodeOptions)

// Compress sets whether data is compressed when that makes it smaller. The default is true.
func Compress(enabled bool) EncodeOption {
	return func(o *encodeOptions) { o.raw = !enabled }
}

func encodeOptionsOf(options []EncodeOption) encodeOptions {
	var o encodeOptions
	for _, set := range options {
		set(&o)
	}
	return o
}

type decodeOptions struct {
	only      nameSet
	maxValues int64
	maxBytes  int64
	strict    bool
}

// DecodeOption changes how Unmarshal, Decoder and StreamReader read data.
type DecodeOption func(*decodeOptions)

// Fields limits decoding to the named fields of the outermost object, or of each object in the outermost list. Other
// fields are skipped, and their content is not checked beyond the checksum when it can be skipped by size.
func Fields(names ...string) DecodeOption {
	return func(o *decodeOptions) {
		o.only = make(nameSet, len(names))
		for _, name := range names {
			o.only[name] = struct{}{}
		}
	}
}

// MaxValues limits the number of values in a document. Without this option the limit follows the size of the document:
// 262,144 values plus 8 for each byte received, up to 50 million. The estimated memory of the decoded values is limited
// in proportion to MaxValues and MaxBytes.
func MaxValues(n int64) DecodeOption {
	return func(o *decodeOptions) { o.maxValues = max(n, 0) }
}

// MaxBytes limits the bytes that a document may produce when inflated, and also the size of what Decoder and
// StreamReader read before decoding. Without this option the inflated bytes are limited to 16 MiB plus 64 for each byte
// received, up to 1 GiB, and the size read is limited to 1 GiB.
func MaxBytes(n int64) DecodeOption {
	return func(o *decodeOptions) { o.maxBytes = max(n, 0) }
}

// DisallowUnknownFields makes decoding fail when an object has a field that the destination struct does not have.
func DisallowUnknownFields() DecodeOption {
	return func(o *decodeOptions) { o.strict = true }
}

func decodeOptionsOf(options []DecodeOption) decodeOptions {
	o := decodeOptions{maxValues: unset, maxBytes: unset}
	for _, set := range options {
		set(&o)
	}
	return o
}

func (o decodeOptions) inputLimit() int64 {
	if o.maxBytes == unset {
		return topBytes
	}
	return min(o.maxBytes, hardLimit)
}

// Marshal returns the ROJSON document that represents v.
func Marshal(v any, options ...EncodeOption) (data []byte, err error) {
	defer rescue(&err)
	return encode(v, !encodeOptionsOf(options).raw), nil
}

// Unmarshal decodes a ROJSON document into the value pointed to by v. When it returns an error, the value may have been
// partially filled.
func Unmarshal(data []byte, v any, options ...DecodeOption) error {
	return decodeOptionsOf(options).decode(data, v)
}

func (o decodeOptions) decode(data []byte, v any) (err error) {
	defer rescue(&err)
	target, err := destination(v)
	if err != nil {
		return err
	}
	c, q := open(data, o.only, o.maxValues, o.maxBytes)
	b := builder{quota: q, strict: o.strict}
	b.assign(c, listed(target.Type(), []reflect.Value{target}))
	return nil
}

func destination(v any) (reflect.Value, error) {
	p := reflect.ValueOf(v)
	if p.Kind() != reflect.Pointer || p.IsNil() {
		return reflect.Value{}, &InvalidUnmarshalError{reflect.TypeOf(v)}
	}
	return p.Elem(), nil
}

// Encoder writes a ROJSON document to an output stream.
type Encoder struct {
	w       io.Writer
	options encodeOptions
}

// NewEncoder returns an encoder that writes to w.
func NewEncoder(w io.Writer, options ...EncodeOption) *Encoder {
	return &Encoder{w, encodeOptionsOf(options)}
}

// Encode writes the document that represents v. A document has no end mark, so an output stream holds a single one; use
// StreamWriter for a sequence.
func (e *Encoder) Encode(v any) (err error) {
	defer rescue(&err)
	_, err = e.w.Write(encode(v, !e.options.raw))
	return err
}

// Decoder reads a ROJSON document from an input stream.
type Decoder struct {
	r       io.Reader
	options decodeOptions
}

// NewDecoder returns a decoder that reads from r.
func NewDecoder(r io.Reader, options ...DecodeOption) *Decoder {
	return &Decoder{r, decodeOptionsOf(options)}
}

// Decode reads the input to its end, up to the limit set by MaxBytes, and decodes the document into the value pointed to
// by v. It returns io.EOF if there is nothing to read.
func (d *Decoder) Decode(v any) error {
	limit := d.options.inputLimit()
	var b bytes.Buffer
	n, err := b.ReadFrom(io.LimitReader(d.r, limit+1))
	if err != nil {
		return err
	}
	if n == 0 {
		return io.EOF
	}
	if n > limit {
		return limitError("document too large")
	}
	return d.options.decode(b.Bytes(), v)
}
