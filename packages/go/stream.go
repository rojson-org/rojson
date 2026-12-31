package rojson

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"iter"
	"math/big"
	"reflect"
)

const (
	streamHeader = "ROJS"
	batchRecords = 1000
	batchBytes   = 8 << 20
)

// StreamWriter writes a sequence of records in blocks, so that only one block is kept in memory.
type StreamWriter struct {
	w       io.Writer
	options encodeOptions
	started bool
	pending []any
	weight  int
	err     error
}

// NewStreamWriter returns a writer that starts a new sequence in w.
func NewStreamWriter(w io.Writer, options ...EncodeOption) *StreamWriter {
	return &StreamWriter{w: w, options: encodeOptionsOf(options)}
}

// NewStreamAppender returns a writer that adds records to a sequence that already exists. The output must be positioned
// at the end of the sequence.
func NewStreamAppender(w io.Writer, options ...EncodeOption) *StreamWriter {
	return &StreamWriter{w: w, options: encodeOptionsOf(options), started: true}
}

// Write adds a record to the sequence. The record is copied, so the caller may change it afterwards.
func (s *StreamWriter) Write(record any) (err error) {
	if s.err != nil {
		return s.err
	}
	defer rescue(&err)
	copier := copier{}
	s.pending = append(s.pending, copier.dynamic(record))
	s.weight += copier.weight
	if len(s.pending) >= batchRecords || s.weight >= batchBytes {
		return s.block()
	}
	return nil
}

func (s *StreamWriter) emit(b []byte) error {
	if s.err == nil {
		_, s.err = s.w.Write(b)
	}
	return s.err
}

func (s *StreamWriter) block() (err error) {
	if s.err != nil {
		return s.err
	}
	if !s.started {
		s.started = true
		if err := s.emit([]byte(streamHeader)); err != nil {
			return err
		}
	}
	if len(s.pending) == 0 {
		return nil
	}
	b, err := Marshal(s.pending, func(o *encodeOptions) { *o = s.options })
	clear(s.pending)
	s.pending, s.weight = s.pending[:0], 0
	if err != nil {
		s.err = err
		return err
	}
	return s.emit(append(binary.AppendUvarint(make([]byte, 0, len(b)+binary.MaxVarintLen64), uint64(len(b))), b...))
}

// Flush writes the records that are still in memory. It must be called after the last record.
func (s *StreamWriter) Flush() error {
	return s.block()
}

type copier struct {
	weight int
	depth  int
}

func (c *copier) dynamic(x any) any {
	switch y := x.(type) {
	case nil, bool, int, int64, float64:
		c.weight += 8
		return x
	case string:
		c.weight += len(y)
		return x
	}
	return c.value(reflect.ValueOf(x)).Interface()
}

func (c *copier) value(v reflect.Value) reflect.Value {
	t := v.Type()
	if infoOf(t).flat {
		c.weight += int(t.Size())
		if t.Kind() == reflect.String {
			c.weight += v.Len()
		}
		return v
	}
	if t == bigType {
		out := new(big.Int).Set(interfaceOf(v, nil).(*big.Int))
		c.weight += out.BitLen() / 8
		return reflect.ValueOf(out).Elem()
	}
	if c.depth++; c.depth > maxHops {
		unsupported("cyclic pointers")
	}
	defer func() { c.depth-- }()
	switch v.Kind() {
	case reflect.Interface:
		if v.IsNil() {
			return v
		}
		return c.value(v.Elem())
	case reflect.Pointer:
		if v.IsNil() {
			return v
		}
		p := reflect.New(t.Elem())
		p.Elem().Set(c.value(v.Elem()))
		return p.Convert(t)
	case reflect.Struct:
		out := reflect.New(t).Elem()
		out.Set(v)
		for i := range t.NumField() {
			if f := t.Field(i); f.IsExported() && !infoOf(f.Type).flat {
				out.Field(i).Set(c.value(v.Field(i)))
			} else if f.Type.Kind() == reflect.String {
				c.weight += v.Field(i).Len()
			}
		}
		c.weight += int(t.Size())
		return out
	case reflect.Slice:
		if v.IsNil() {
			return v
		}
		out := reflect.MakeSlice(t, v.Len(), v.Len())
		if infoOf(t.Elem()).flat && t.Elem().Kind() != reflect.String {
			reflect.Copy(out, v)
			c.weight += v.Len() * int(t.Elem().Size())
			return out
		}
		for i := range v.Len() {
			out.Index(i).Set(c.value(v.Index(i)))
		}
		return out
	case reflect.Array:
		out := reflect.New(t).Elem()
		for i := range v.Len() {
			out.Index(i).Set(c.value(v.Index(i)))
		}
		return out
	case reflect.Map:
		if v.IsNil() {
			return v
		}
		out := reflect.MakeMapWithSize(t, v.Len())
		for it := v.MapRange(); it.Next(); {
			c.weight += 16
			out.SetMapIndex(it.Key(), c.value(it.Value()))
		}
		return out
	}
	return v
}

// StreamReader reads a sequence of records written by StreamWriter, one block at a time.
type StreamReader struct {
	r       *bufio.Reader
	options decodeOptions
	started bool
	block   []byte
	next    int
	batch   reflect.Value
	err     error
}

// NewStreamReader returns a reader for the sequence in r. The limits set by the options apply to each block.
func NewStreamReader(r io.Reader, options ...DecodeOption) *StreamReader {
	return &StreamReader{r: bufio.NewReader(r), options: decodeOptionsOf(options)}
}

// Read stores the next record in the value pointed to by v, replacing its content. It returns io.EOF after the last
// record.
func (s *StreamReader) Read(v any) error {
	target, err := destination(v)
	if err != nil {
		return err
	}
	if s.err != nil {
		return s.err
	}
	for !s.batch.IsValid() || s.next >= s.batch.Len() {
		if s.err = s.load(target.Type()); s.err != nil {
			return s.err
		}
	}
	if s.batch.Type().Elem() != target.Type() {
		if err := s.decode(target.Type()); err != nil {
			return err
		}
	}
	item := s.batch.Index(s.next)
	target.Set(item)
	item.SetZero()
	s.next++
	return nil
}

func limitError(what string) (err error) {
	defer rescue(&err)
	overLimit(what)
	return nil
}

func invalidError(what string) (err error) {
	defer rescue(&err)
	invalid("%s", what)
	return nil
}

func unexpectedEnd(err error) error {
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return invalidError("truncated stream")
	}
	return err
}

func (s *StreamReader) load(t reflect.Type) error {
	s.batch, s.block, s.next = reflect.Value{}, nil, 0
	if !s.started {
		var header [len(streamHeader)]byte
		if _, err := io.ReadFull(s.r, header[:]); err != nil {
			return unexpectedEnd(err)
		}
		if string(header[:]) != streamHeader {
			return invalidError("not a ROJSON stream")
		}
		s.started = true
	}
	size := uint64(0)
	for shift := 0; ; shift += 7 {
		x, err := s.r.ReadByte()
		if err == io.EOF && shift == 0 {
			return io.EOF
		}
		if err != nil {
			return unexpectedEnd(err)
		}
		if shift > 56 {
			return limitError("block too large")
		}
		size |= uint64(x&127) << shift
		if x < 128 {
			break
		}
	}
	if size > uint64(s.options.inputLimit()) {
		return limitError("block too large")
	}
	var b bytes.Buffer
	if _, err := io.CopyN(&b, s.r, int64(size)); err != nil {
		return unexpectedEnd(err)
	}
	s.block = b.Bytes()
	return s.decode(t)
}

func (s *StreamReader) decode(t reflect.Type) (err error) {
	defer rescue(&err)
	c, q := open(s.block, s.options.only, s.options.maxValues, s.options.maxBytes)
	if c.kind != kindList {
		invalid("stream block is not a list")
	}
	batch := reflect.New(reflect.SliceOf(t)).Elem()
	b := builder{quota: q, strict: s.options.strict}
	b.lists(c, listed(batch.Type(), []reflect.Value{batch}))
	s.batch = batch
	return nil
}

// ReadStream returns an iterator over the records of the sequence in r. It stops after the first error.
func ReadStream[T any](r io.Reader, options ...DecodeOption) iter.Seq2[T, error] {
	return func(yield func(T, error) bool) {
		s := NewStreamReader(r, options...)
		for {
			var record T
			err := s.Read(&record)
			if err == io.EOF {
				return
			}
			if !yield(record, err) || err != nil {
				return
			}
		}
	}
}
