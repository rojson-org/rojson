package rojson_test

import (
	"bytes"
	"compress/flate"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/rojson-org/rojson-go"
	"github.com/rojson-org/rojson-go/internal/marked"
)

func uvarint[T int | uint64](n T) []byte {
	return binary.AppendUvarint(nil, uint64(n))
}

func join(parts ...any) []byte {
	var out []byte
	for _, p := range parts {
		switch p := p.(type) {
		case int:
			out = append(out, byte(p))
		case string:
			out = append(out, p...)
		case []byte:
			out = append(out, p...)
		}
	}
	return out
}

func packed(t testing.TB, body []byte) []byte {
	t.Helper()
	var b bytes.Buffer
	b.Write(join("ROJ", 0x85, uvarint(len(body))))
	w, err := flate.NewWriter(&b, flate.BestCompression)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(body); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return seal(b.Bytes())
}

type huge struct {
	A [4096]int64 `json:"a"`
}

type parsed struct{ n int }

func (p *parsed) UnmarshalText(b []byte) error {
	for _, x := range b {
		p.n += int(x)
	}
	return nil
}

func TestAmplification(t *testing.T) {
	const rows = 120000
	megabyte := strings.Repeat("x", 1<<20)
	ones := bytes.Repeat([]byte{0xff}, rows/8)
	var names []byte
	for i := range 60000 {
		names = append(names, join(4, []byte(fmt.Sprintf("%04x", i))[:4], 0)...)
	}
	list := func(n int, items ...any) []byte { return join(7, uvarint(n), join(items...)) }
	cases := []struct {
		name string
		body []byte
		into func() any
	}{
		{"constant integers", join(7, uvarint(uint64(1)<<40), 1, 0, 0, 0), nil},
		{"constant integers within limits", list(200000, 1, 0, 0, 0), nil},
		{"arithmetic sequence", list(200000, 1, 1, 0, 2, 0), nil},
		{"nulls", list(200000, 0), nil},
		{"empty objects", list(200000, 8, 0), nil},
		{"empty objects into large structs", list(200000, 8, 0), func() any { return new([]huge) }},
		{"empty objects into pointers to large structs", list(200000, 8, 0), func() any { return new([]*huge) }},
		{"long field name", list(rows, 8, 1, uvarint(1<<20), megabyte, 0), nil},
		{"long field name into maps", list(rows, 8, 1, uvarint(1<<20), megabyte, 1, 0, 0, 0), func() any { return new([]map[string]int) }},
		{"long name in a map dictionary", list(rows, 13, 1, ones, 5, 1, 4, uvarint(1<<20), megabyte, 0, 0), nil},
		{"long name in a map dictionary into maps", list(rows, 13, 1, ones, 5, 1, 4, uvarint(1<<20), megabyte, 0, 1, 0, 0, 0), func() any { return new([]map[string]int) }},
		{"dictionary of one long text", list(rows, 5, 1, 4, uvarint(1<<20), megabyte, 0), nil},
		{"dictionary of one long text into parsers", list(rows, 5, 1, 4, uvarint(1<<20), megabyte, 0), func() any { return new([]parsed) }},
		{"dictionary of long bytes", list(rows, 5, 1, 14, uvarint(1<<20), megabyte, 0), nil},
		{"dictionary of long bytes into slices", list(rows, 5, 1, 14, uvarint(1<<20), megabyte, 0), func() any { return new([][]byte) }},
		{"dictionary of long bytes into arrays", list(rows, 5, 1, 14, uvarint(1<<20), megabyte, 0), func() any { return new([][1 << 20]byte) }},
		{"dictionary of a big integer", list(rows, 5, 1, 10, uvarint(4300), strings.Repeat("9", 4300), 0), nil},
		{"fields without rows", list(0, 8, uvarint(uint64(1)<<62)), nil},
		{"many fields without rows", list(0, 8, uvarint(60000), names), nil},
		{"many types without values", join(9, uvarint(uint64(1)<<62)), nil},
		{"many records", list(200000, 15, bytes.Repeat([]byte{0x1f}, 200000)), nil},
		{"large declared text", join(4, uvarint(uint64(1)<<62)), nil},
		{"large declared sizes", list(2, 4, 64, bytes.Repeat([]byte{0xff}, 16)), nil},
		{"lists of lists of nothing", list(100000, 7, 0, 7, 7, 7, 0), nil},
	}
	for _, c := range cases {
		for name, data := range map[string][]byte{"open": document(c.body...), "deflated": packed(t, c.body)} {
			t.Run(c.name+"/"+name, func(t *testing.T) {
				var target any = new(any)
				if c.into != nil {
					target = c.into()
				}
				var before, after runtime.MemStats
				runtime.GC()
				runtime.ReadMemStats(&before)
				start := time.Now()
				err := rojson.Unmarshal(data, target)
				elapsed := time.Since(start)
				runtime.ReadMemStats(&after)
				used := after.TotalAlloc - before.TotalAlloc
				t.Logf("%d bytes in, %d KiB allocated, %v, error: %v", len(data), used>>10, elapsed.Round(time.Millisecond), err)
				if limit := uint64(400<<20 + 1024*len(data)); used > limit {
					t.Errorf("allocated %d bytes for an input of %d", used, len(data))
				}
				if elapsed > 20*time.Second {
					t.Errorf("took %v", elapsed)
				}
			})
		}
	}
}

func TestDefaultLimits(t *testing.T) {
	list := func(n int) []byte { return document(join(7, uvarint(n), 0)...) }
	size := len(list(1 << 18))
	allowed := 262144 + 8*size - 1
	var v any
	if err := rojson.Unmarshal(list(allowed), &v); err != nil {
		t.Fatal(err)
	}
	if err := rojson.Unmarshal(list(allowed+1), &v); !errors.Is(err, rojson.ErrLimit) {
		t.Fatalf("got %v", err)
	}
	if err := rojson.Unmarshal(list(1000000), &v, rojson.MaxValues(1000001)); err != nil {
		t.Fatal(err)
	}
	for _, n := range []int64{0, -1, -5, 9} {
		if err := rojson.Unmarshal(list(10), &v, rojson.MaxValues(n)); !errors.Is(err, rojson.ErrLimit) {
			t.Fatalf("MaxValues(%d): got %v", n, err)
		}
	}
	zeros := func(n int) []byte { return packed(t, join(14, uvarint(n), make([]byte, n))) }
	data := zeros(18 << 20)
	if err := rojson.Unmarshal(data, &v); !errors.Is(err, rojson.ErrLimit) {
		t.Fatalf("got %v", err)
	}
	if err := rojson.Unmarshal(data, &v, rojson.MaxBytes(32<<20)); err != nil {
		t.Fatal(err)
	}
	if err := rojson.Unmarshal(zeros(1000), &v, rojson.MaxBytes(-1)); !errors.Is(err, rojson.ErrLimit) {
		t.Fatalf("got %v", err)
	}
}

func TestDeclaredFieldsCostValues(t *testing.T) {
	object := func(rows int) []byte {
		return document(join(7, uvarint(rows), 8, 3, 1, "a", 0, 1, "b", 0, 1, "c", 0)...)
	}
	for rows, cost := range map[int]int64{0: 1 + 3, 2: 1 + 2 + 3 + 3*2} {
		for _, options := range [][]rojson.DecodeOption{nil, {rojson.Fields("z")}} {
			var v any
			if err := rojson.Unmarshal(object(rows), &v, append(options, rojson.MaxValues(cost))...); err != nil {
				t.Fatalf("%d rows: %v", rows, err)
			}
			if err := rojson.Unmarshal(object(rows), &v, append(options, rojson.MaxValues(cost-1))...); !errors.Is(err, rojson.ErrLimit) {
				t.Fatalf("%d rows: got %v", rows, err)
			}
		}
	}
}

func TestSharedDictionaryEntries(t *testing.T) {
	data := document(join(7, uvarint(100), 5, 1, 14, 3, "abc", 0)...)
	v := decode[[][]byte](t, data)
	if &v[0][0] != &v[99][0] || cap(v[0]) != 3 {
		t.Fatal("dictionary entry was copied")
	}
}

func mutate(r *rand.Rand, body []byte) []byte {
	out := bytes.Clone(body)
	for range 1 + r.IntN(3) {
		if len(out) == 0 {
			break
		}
		i := r.IntN(len(out))
		switch r.IntN(6) {
		case 0:
			out[i] ^= 1 << r.IntN(8)
		case 1:
			out = out[:i]
		case 2:
			out = append(out[:i:i], out[min(i+1+r.IntN(4), len(out)):]...)
		case 3:
			out = append(out[:i:i], append([]byte{byte(r.Uint32()), 0xff, 0xff, 0x7f}[:1+r.IntN(4)], out[i:]...)...)
		default:
			out[i] = byte(r.Uint32())
		}
	}
	return out
}

func inflated(data []byte) []byte {
	body := data[4 : len(data)-4]
	if data[3]&0x80 == 0 {
		return body
	}
	_, n := binary.Uvarint(body)
	out, err := io.ReadAll(io.LimitReader(flate.NewReader(bytes.NewReader(body[max(n, 0):])), 1<<20))
	if err != nil {
		return body
	}
	return out
}

func hostileSeeds(t testing.TB) [][]byte {
	t.Helper()
	var seeds [][]byte
	for _, c := range loadKit(t).Valid {
		seeds = append(seeds, c.bytes(t))
		if data, err := rojson.Marshal(c.value(t)); err == nil {
			seeds = append(seeds, data)
		}
	}
	for _, c := range loadKit(t).Invalid {
		if data := c.bytes(t); len(data) > 8 && data[3]&0x7f == 5 {
			seeds = append(seeds, seal(bytes.Clone(data[:len(data)-4])))
		}
	}
	list := make([]everything, 40)
	for i := range list {
		list[i] = newEverything(i)
	}
	return append(seeds, encode(t, list), encode(t, list, rojson.Compress(false)), encode(t, makeOrders(30)), encode(t, makeOrders(30), rojson.Compress(false)))
}

func tryAll(t testing.TB, data []byte) {
	t.Helper()
	var v any
	err := rojson.Unmarshal(data, &v)
	if err != nil && !isDataError(err) {
		t.Fatalf("unexpected error %v for %x", err, data)
	}
	if err == nil {
		again, err := rojson.Marshal(v)
		if err != nil {
			t.Fatalf("cannot write again: %v for %x", err, data)
		}
		var w any
		if err := rojson.Unmarshal(again, &w, rojson.MaxValues(1<<30), rojson.MaxBytes(1<<30)); err != nil {
			t.Fatalf("cannot read again: %v for %x", err, data)
		}
		if !marked.Equal(v, w) {
			t.Fatalf("value changed when written again: %x", data)
		}
	}
	for _, target := range []any{new([]everything), new([]order), new(map[string]any), new([]map[string]string), new([][]int), new([][]byte), new([]time.Time), new([]*float64), new([]folded), new([]celsius)} {
		if typed := rojson.Unmarshal(data, target); err != nil && typed == nil {
			t.Fatalf("%T accepted invalid data %x", target, data)
		}
	}
	_ = rojson.Unmarshal(data, &v, rojson.Fields("id", "items", "a"))
	_ = drain(append(append([]byte("ROJS"), uvarint(len(data))...), data...))
}

func TestHostileInput(t *testing.T) {
	count := 60000
	if testing.Short() {
		count = 3000
	}
	r := rand.New(rand.NewPCG(1, 2))
	seeds := hostileSeeds(t)
	for i := range count {
		data := seeds[r.IntN(len(seeds))]
		switch i % 3 {
		case 0:
			tryAll(t, document(mutate(r, inflated(data))...))
		case 1:
			tryAll(t, packed(t, mutate(r, inflated(data))))
		default:
			tryAll(t, seal(append(bytes.Clone(data[:4]), mutate(r, data[4:len(data)-4])...)))
		}
	}
}

func TestTruncatedInput(t *testing.T) {
	data := encode(t, makeOrders(20))
	open := encode(t, makeOrders(20), rojson.Compress(false))
	for _, b := range [][]byte{data, open} {
		for i := range b {
			var v any
			if err := rojson.Unmarshal(b[:i], &v); !errors.Is(err, rojson.ErrInvalid) {
				t.Fatalf("cut at %d: %v", i, err)
			}
			if i >= 4 && i < len(b)-4 {
				if err := rojson.Unmarshal(seal(bytes.Clone(b[:i])), &v); !isDataError(err) {
					t.Fatalf("cut at %d and sealed again: %v", i, err)
				}
			}
			changed := bytes.Clone(b)
			changed[i] ^= 0x55
			if err := rojson.Unmarshal(changed, &v); !errors.Is(err, rojson.ErrInvalid) {
				t.Fatalf("byte %d changed: %v", i, err)
			}
		}
	}
}

func FuzzUnmarshal(f *testing.F) {
	for _, data := range hostileSeeds(f) {
		f.Add(bytes.Clone(data[3:len(data)-4]), false)
		f.Add(inflated(data), true)
	}
	f.Fuzz(func(t *testing.T, body []byte, open bool) {
		if open {
			tryAll(t, document(body...))
			return
		}
		tryAll(t, seal(append([]byte("ROJ"), body...)))
	})
}

func FuzzStream(f *testing.F) {
	var b bytes.Buffer
	w := rojson.NewStreamWriter(&b)
	for _, o := range makeOrders(3) {
		if err := w.Write(o); err != nil {
			f.Fatal(err)
		}
		if err := w.Flush(); err != nil {
			f.Fatal(err)
		}
	}
	f.Add(b.Bytes())
	f.Fuzz(func(t *testing.T, data []byte) {
		if err := drain(data); err != nil && !isDataError(err) {
			t.Fatalf("unexpected error %v", err)
		}
	})
}

func FuzzMarshal(f *testing.F) {
	for _, c := range loadKit(f).Valid {
		f.Add(c.JSON)
	}
	f.Fuzz(func(t *testing.T, text string) {
		v, err := marked.Parse(text)
		if err != nil {
			t.Skip()
		}
		data, err := rojson.Marshal(v)
		if err != nil {
			var value *rojson.UnsupportedValueError
			if !errors.As(err, &value) {
				t.Fatal(err)
			}
			return
		}
		var got any
		if err := rojson.Unmarshal(data, &got, rojson.MaxValues(1<<30), rojson.MaxBytes(1<<30)); err != nil || !marked.Equal(got, v) {
			t.Fatalf("%q changed: %v", text, err)
		}
	})
}
