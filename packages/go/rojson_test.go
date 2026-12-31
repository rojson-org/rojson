package rojson_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"math/big"
	"net/netip"
	"os"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rojson-org/rojson-go"
	"github.com/rojson-org/rojson-go/internal/marked"
)

func TestConformance(t *testing.T) {
	kit := loadKit(t)
	for _, c := range kit.Valid {
		t.Run(c.Name, func(t *testing.T) {
			want := c.value(t)
			if got := decode[any](t, c.bytes(t)); !marked.Equal(got, want) {
				t.Fatalf("got %s", marked.Append(nil, got))
			}
			for _, compress := range []bool{true, false} {
				data := encode(t, want, rojson.Compress(compress))
				if got := decode[any](t, data); !marked.Equal(got, want) {
					t.Fatalf("after encoding with Compress(%v): %s", compress, marked.Append(nil, got))
				}
			}
		})
	}
	for _, c := range kit.Invalid {
		t.Run(c.Name, func(t *testing.T) {
			var v any
			if err := rojson.Unmarshal(c.bytes(t), &v); !isDataError(err) {
				t.Fatalf("got error %v and value %v", err, v)
			}
		})
	}
	t.Logf("%d valid, %d invalid", len(kit.Valid), len(kit.Invalid))
}

func TestConformanceKitIsCurrent(t *testing.T) {
	shared, err := os.ReadFile("../../spec/conformance.json")
	if err != nil {
		t.Skip("shared conformance kit not available")
	}
	local, err := os.ReadFile("testdata/conformance.json")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(shared, local) {
		t.Fatal("testdata/conformance.json differs from ../../spec/conformance.json")
	}
}

func TestOrders(t *testing.T) {
	for _, n := range []int{0, 1, 2, 17, 400, 12000} {
		orders := makeOrders(n)
		for _, compress := range []bool{true, false} {
			data := encode(t, orders, rojson.Compress(compress))
			if got := decode[[]order](t, data); !reflect.DeepEqual(got, orders) {
				t.Fatalf("%d orders changed with Compress(%v)", n, compress)
			}
			got := decode[any](t, data)
			if n < 1000 && !reflect.DeepEqual(asJSON(t, got), asJSON(t, orders)) {
				t.Fatalf("%d orders changed as any", n)
			}
			if again := decode[any](t, encode(t, got, rojson.Compress(compress))); !marked.Equal(got, again) {
				t.Fatalf("%d orders changed when written again", n)
			}
		}
	}
}

func asJSON(t *testing.T, v any) any {
	t.Helper()
	text, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var out any
	if err := json.Unmarshal(text, &out); err != nil {
		t.Fatal(err)
	}
	return out
}

type base struct {
	ID      int64
	Shared  string `json:"shared"`
	Shadows int
}

type Tracking struct {
	Code string `json:"code,omitempty"`
}

type level uint8

func (l level) MarshalText() ([]byte, error) {
	return []byte(fmt.Sprintf("level-%d", uint8(l))), nil
}

func (l *level) UnmarshalText(b []byte) error {
	_, err := fmt.Sscanf(string(b), "level-%d", (*uint8)(l))
	return err
}

type celsius float64

func (c celsius) MarshalROJSON() (any, error) {
	if math.IsNaN(float64(c)) {
		return nil, errors.New("no temperature")
	}
	return map[string]any{"celsius": float64(c)}, nil
}

func (c *celsius) UnmarshalROJSON(v any) error {
	m, ok := v.(map[string]any)
	if !ok {
		return errors.New("not a temperature")
	}
	x, ok := m["celsius"].(float64)
	if !ok {
		return errors.New("no temperature")
	}
	*c = celsius(x)
	return nil
}

type everything struct {
	base
	*Tracking
	Shadows    string            `rojson:"shadows" json:"ignored"`
	Bool       bool              `json:"bool"`
	Int8       int8              `json:"int8"`
	Uint64     uint64            `json:"uint64"`
	Float32    float32           `json:"float32"`
	Float64    float64           `json:"float64"`
	Raw        []byte            `json:"raw"`
	Digest     [4]byte           `json:"digest"`
	When       time.Time         `json:"when"`
	Maybe      *time.Time        `json:"maybe"`
	Big        *big.Int          `json:"big"`
	BigValue   big.Int           `json:"bigValue"`
	Level      level             `json:"level"`
	Levels     map[level]int     `json:"levels"`
	Address    netip.Addr        `json:"address"`
	Heat       celsius           `json:"heat"`
	JSON       json.RawMessage   `json:"json"`
	Number     json.Number       `json:"number"`
	Names      map[string]string `json:"names"`
	Years      map[int]*string   `json:"years"`
	Matrix     [][]int           `json:"matrix"`
	Pair       [2]string         `json:"pair"`
	Any        any               `json:"any"`
	Pointer    **int             `json:"pointer"`
	Zero       time.Time         `json:"zero,omitzero"`
	Omitted    []int             `json:"omitted,omitempty"`
	Skipped    string            `json:"-"`
	Dash       string            `json:"-,"`
	unexported int
}

func newEverything(i int) everything {
	seven := 7
	pointer := &seven
	name := fmt.Sprint("ano ", i)
	when := time.Date(2026, 12, 30, 11, i%60, 0, 123000000, time.FixedZone("", -3*3600))
	return everything{
		base:     base{ID: int64(i), Shared: "x", Shadows: 3},
		Tracking: &Tracking{Code: fmt.Sprint("BR", i)},
		Shadows:  "visible",
		Bool:     i%2 == 0,
		Int8:     int8(-i),
		Uint64:   math.MaxUint64 - uint64(i),
		Float32:  0.1,
		Float64:  float64(i) / 3,
		Raw:      []byte{0xff, 0, byte(i)},
		Digest:   [4]byte{1, 2, 3, byte(i)},
		When:     when,
		Maybe:    &when,
		Big:      new(big.Int).Lsh(big.NewInt(int64(i)), 100),
		BigValue: *big.NewInt(int64(i)),
		Level:    level(i),
		Levels:   map[level]int{1: i, 2: 2},
		Address:  netip.MustParseAddr("192.168.0.1"),
		Heat:     36.5,
		JSON:     json.RawMessage(`{"a":[1,2.5,"x"]}`),
		Number:   "12.50",
		Names:    map[string]string{"de": "Größe", "en": "Size"},
		Years:    map[int]*string{2026: &name, -1: nil},
		Matrix:   [][]int{{1, 2}, {}, {i}},
		Pair:     [2]string{"a", "b"},
		Any:      []any{int64(1), "a", nil, 2.5},
		Pointer:  &pointer,
		Dash:     "-",
	}
}

func compareEverything(t *testing.T, got, want everything) {
	t.Helper()
	if !got.When.Equal(want.When) || !got.Maybe.Equal(*want.Maybe) || got.When.Format(time.RFC3339Nano) != want.When.Format(time.RFC3339Nano) {
		t.Fatalf("times: got %v, want %v", got.When, want.When)
	}
	if got.Big.Cmp(want.Big) != 0 || got.BigValue.Cmp(&want.BigValue) != 0 {
		t.Fatalf("big integers: got %v, want %v", got.Big, want.Big)
	}
	if got.Number != "12.5" {
		t.Fatalf("number: got %s", got.Number)
	}
	got.When, got.Maybe, got.Big, got.BigValue, got.Number = want.When, want.Maybe, want.Big, want.BigValue, want.Number
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got  %+v\nwant %+v", got, want)
	}
}

func TestTypes(t *testing.T) {
	one := newEverything(5)
	compareEverything(t, decode[everything](t, encode(t, one)), one)
	compareEverything(t, *decode[*everything](t, encode(t, &one)), one)
	list := make([]everything, 100)
	for i := range list {
		list[i] = newEverything(i)
	}
	for i, x := range decode[[]everything](t, encode(t, list)) {
		compareEverything(t, x, list[i])
	}
	m := decode[map[string]any](t, encode(t, one))
	if m["shadows"] != "visible" || m["Shadows"] != int64(3) || m["ID"] != int64(5) || m["code"] != "BR5" || m["-"] != "-" {
		t.Fatalf("field names: %v", m)
	}
	for _, name := range []string{"ignored", "zero", "omitted", "Skipped", "unexported"} {
		if _, ok := m[name]; ok {
			t.Fatalf("field %s should be absent", name)
		}
	}
}

func TestMixedStaticTypes(t *testing.T) {
	type point struct {
		X int `json:"x"`
	}
	n := 4
	v := []any{point{1}, map[string]any{"x": 2}, &point{3}, map[string]int{"x": n}, []int{1}, []any{"a"}, [2]bool{true, false}, &n, (*point)(nil),
		uint8(5), int32(-6), float32(0.5), uint64(math.MaxUint64), json.Number("7"), time.Unix(0, 0).UTC(), level(1), celsius(1), nil, []byte("b"), [1]byte{1}}
	got := string(marked.Append(nil, decode[any](t, encode(t, v))))
	want := `[{"x":1},{"x":2},{"x":3},{"x":4},[1],["a"],[true,false],4,null,5,-6,0.5,18446744073709551615,7,"1970-01-01T00:00:00Z","level-1",{"celsius":1.0},null,{"$bytes":"62"},{"$bytes":"01"}]`
	if got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
}

func TestSparseObjects(t *testing.T) {
	type wide struct {
		A int            `json:"a,omitempty"`
		B int            `json:"b,omitempty"`
		C int            `json:"c,omitempty"`
		D []int          `json:"d,omitempty"`
		E map[string]int `json:"e,omitempty"`
	}
	few := []wide{{A: 1}, {B: 2}, {C: 3}, {D: []int{4}}, {E: map[string]int{"\x01": 5}}, {}}
	if got := decode[[]wide](t, encode(t, few)); !reflect.DeepEqual(got, few) {
		t.Fatalf("got %+v", got)
	}
	many := make([]map[string]int, 500)
	want := make([]wide, len(many))
	for i := range many {
		many[i] = map[string]int{fmt.Sprintf("k%d", i): i}
		if i%5 == 0 {
			many[i]["a"] = i + 1
			want[i].A = i + 1
		}
	}
	data := encode(t, many)
	if got := decode[[]map[string]int](t, data); !reflect.DeepEqual(got, many) {
		t.Fatal("sparse maps changed")
	}
	if got := decode[[]wide](t, data); !reflect.DeepEqual(got, want) {
		t.Fatal("sparse maps changed as structs")
	}
	if got := decode[[]wide](t, data, rojson.Fields("b")); !reflect.DeepEqual(got, make([]wide, len(many))) {
		t.Fatal("fields not filtered in a map")
	}
	nested := make([]map[string]any, 300)
	for i := range nested {
		nested[i] = map[string]any{fmt.Sprint("k", i): 1, "d": []any{int64(i), int64(i)}, "e": map[string]any{"x": int64(i)}}
		if i%3 == 0 {
			nested[i]["d"] = nil
		}
	}
	for i, x := range decode[[]wide](t, encode(t, nested)) {
		if x.E["x"] != i || (i%3 == 0) != (x.D == nil) || (x.D != nil && !slices.Equal(x.D, []int{i, i})) {
			t.Fatalf("row %d: %+v", i, x)
		}
	}
}

func TestMergesLikeJSON(t *testing.T) {
	type inner struct{ A, B int }
	type outer struct {
		In   inner
		P    *inner
		M    map[string]int
		S    []int
		Keep string
	}
	v := outer{In: inner{1, 1}, P: &inner{1, 1}, M: map[string]int{"x": 1}, S: []int{1, 2, 3}, Keep: "kept"}
	p := v.P
	data := encode(t, map[string]any{"In": map[string]any{"A": 9}, "P": map[string]any{"B": 9}, "M": map[string]any{"y": 2}, "S": []any{5}, "Keep": nil})
	if err := rojson.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	want := outer{In: inner{9, 1}, P: &inner{1, 9}, M: map[string]int{"x": 1, "y": 2}, S: []int{5}, Keep: "kept"}
	if !reflect.DeepEqual(v, want) || v.P != p {
		t.Fatalf("got %+v", v)
	}
}

func TestIntegersKeepPrecision(t *testing.T) {
	large := strings.Repeat("9", 4300)
	x, _ := new(big.Int).SetString(large, 10)
	if got := decode[*big.Int](t, encode(t, x)); got.Cmp(x) != 0 {
		t.Fatal("4300 digits changed")
	}
	for _, y := range []any{new(big.Int).Add(x, big.NewInt(1)), new(big.Int).Neg(x), new(big.Int).Lsh(big.NewInt(1), 1<<20)} {
		_, err := rojson.Marshal(y)
		wantError[*rojson.UnsupportedValueError](t, err)
	}
	data := encode(t, int64(1<<53+1))
	var f float64
	wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(data, &f))
	var i32 int32
	wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(data, &i32))
	var u uint
	wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(encode(t, -1), &u))
	var i int
	wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(encode(t, 1.0), &i))
	if got := decode[any](t, encode(t, []any{1, 1.0, math.Copysign(0, -1)})); !marked.Equal(got, []any{int64(1), 1.0, math.Copysign(0, -1)}) {
		t.Fatalf("got %v", got)
	}
}

func TestTextIsNeverParsedAsInteger(t *testing.T) {
	data := encode(t, strings.Repeat("9", 1<<20))
	for _, target := range []any{new(big.Int), new(*big.Int), new(json.Number), new(int), new(float64)} {
		wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(data, target))
	}
}

func TestTimes(t *testing.T) {
	at := func(s string) time.Time {
		x, err := time.Parse(time.RFC3339Nano, s)
		if err != nil {
			t.Fatal(err)
		}
		return x
	}
	for _, texts := range [][]string{
		{"2026-12-30T11:59:00Z", "0001-01-01T00:00:00Z", "9999-12-31T23:59:59Z"},
		{"2026-12-30T11:59:00.5-03:00", "2026-12-30T11:59:00.000001-03:00"},
		{"2026-12-30T11:59:00Z", "2026-12-30T11:59:00.123456789+05:30"},
		{"1969-12-31T23:59:59.999Z", "2024-02-29T00:00:00Z"},
	} {
		times := make([]time.Time, len(texts))
		for i, s := range texts {
			times[i] = at(s)
		}
		data := encode(t, times)
		for i, x := range decode[[]time.Time](t, data) {
			if !x.Equal(times[i]) || x.Format(time.RFC3339Nano) != texts[i] {
				t.Fatalf("got %v, want %v", x, texts[i])
			}
		}
		for i, s := range decode[[]string](t, data) {
			if !at(s).Equal(times[i]) {
				t.Fatalf("got %s, want %s", s, texts[i])
			}
		}
	}
	for s, want := range map[string]string{
		"2026-12-30": "2026-12-30T00:00:00Z", "2026-12-30 11:59:00": "2026-12-30T11:59:00Z", "2026-12-30T11:59:00.25+01:00": "2026-12-30T11:59:00.25+01:00",
	} {
		if got := decode[time.Time](t, encode(t, s)); got.Format(time.RFC3339Nano) != want {
			t.Fatalf("%s: got %v", s, got)
		}
	}
	for _, s := range []string{"", "2026-02-30", "2026-12-30T11:59:00+99:99", "2026-12-30T24:00:00Z"} {
		var x time.Time
		wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(encode(t, s), &x))
	}
	for _, x := range []time.Time{time.Date(10000, 1, 1, 0, 0, 0, 0, time.UTC), time.Date(0, 1, 1, 0, 0, 0, 0, time.UTC), time.Date(2026, 1, 1, 0, 0, 0, 0, time.FixedZone("", 30))} {
		_, err := rojson.Marshal(x)
		wantError[*rojson.UnsupportedValueError](t, err)
	}
}

func TestDateTextsStayIdentical(t *testing.T) {
	for _, v := range [][]string{
		{"2026-02-30"}, {"2026-13-01"}, {"0000-01-01"}, {"2026-01-01T24:00:00"}, {"2026-01-01T23:59:60Z"}, {"2026-01-01", "2026-01-01T00:00:00"},
		{"2026-01-01T00:00:00Z", "2026-01-01T00:00:00+00:00"}, {"２０２６-01-01"}, {"2026-01-01\n"}, {"0001-01-01", "9999-12-31"}, {"1969-12-31T23:59:59.999999Z"},
		{"2026-01-01T00:00:00.1234Z"}, {"2026-01-01T00:00:00.001", "x"}, {"1900-02-29"}, {"2000-02-29", "1900-02-28"}, {"2026-01-01T00:00:00+99:99"},
		{"2026-01-01T00:00:00", "2026-01-01T00:00:00.000"}, {"2026-01-01 00:00:00", "2026-01-01T00:00:00"}, {"2026-01-01T"}, {"2026-01-01T00:00:00."},
	} {
		for _, compress := range []bool{true, false} {
			if got := decode[[]string](t, encode(t, v, rojson.Compress(compress))); !slices.Equal(got, v) {
				t.Fatalf("got %q, want %q", got, v)
			}
		}
	}
}

func TestEveryEleventhDay(t *testing.T) {
	var days []string
	for d := time.Date(1, 1, 1, 0, 0, 0, 0, time.UTC); d.Year() < 10000; d = d.AddDate(0, 0, 11) {
		days = append(days, d.Format(time.DateOnly))
	}
	data := encode(t, days)
	if got := decode[[]string](t, data, rojson.MaxValues(1<<20)); !slices.Equal(got, days) {
		t.Fatal("dates changed")
	}
}

func TestFields(t *testing.T) {
	orders := makeOrders(3000)
	for _, compress := range []bool{true, false} {
		data := encode(t, orders, rojson.Compress(compress))
		for i, x := range decode[[]order](t, data, rojson.Fields("id", "customer", "missing")) {
			if want := (order{ID: orders[i].ID, Customer: orders[i].Customer}); !reflect.DeepEqual(x, want) {
				t.Fatalf("got %+v", x)
			}
		}
		for i, x := range decode[[]map[string]any](t, data, rojson.Fields("total")) {
			if len(x) != 1 || x["total"] != orders[i].Total {
				t.Fatalf("got %v", x)
			}
		}
		if got := decode[[]map[string]any](t, data, rojson.Fields()); len(got) != len(orders) || len(got[0]) != 0 {
			t.Fatal("no fields were requested")
		}
	}
	one := encode(t, map[string]any{"a": map[string]any{"b": 1}, "b": 2})
	if got := decode[any](t, one, rojson.Fields("b")); !marked.Equal(got, map[string]any{"b": int64(2)}) {
		t.Fatalf("got %v", got)
	}
}

func TestSkippedFieldsOfEveryKind(t *testing.T) {
	for _, c := range loadKit(t).Valid {
		v := c.value(t)
		for _, row := range []any{map[string]any{"skip": v, "keep": int64(7)}, []any{map[string]any{"skip": v, "keep": int64(7)}, map[string]any{"skip": v, "keep": int64(8)}}} {
			want := any(map[string]any{"keep": int64(7)})
			if _, ok := row.([]any); ok {
				want = []any{want, map[string]any{"keep": int64(8)}}
			}
			for _, compress := range []bool{true, false} {
				data, err := rojson.Marshal(row, rojson.Compress(compress))
				if err != nil {
					wantError[*rojson.UnsupportedValueError](t, err)
					continue
				}
				if got := decode[any](t, data, rojson.Fields("keep")); !marked.Equal(got, want) {
					t.Fatalf("%s: got %v", c.Name, got)
				}
			}
		}
	}
}

func TestDecodingErrors(t *testing.T) {
	data := encode(t, map[string]any{"a": map[string]any{"b": []any{1, 2}}, "c": "x"})
	var v struct {
		A struct{ B []string } `json:"a"`
		C string               `json:"c"`
	}
	if err := rojson.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	var w struct {
		A struct {
			B []string `json:"b"`
		} `json:"a"`
	}
	if e := wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(data, &w)); e.Field != "a.b" || e.Value != "integer" {
		t.Fatalf("got %v", e)
	}
	if err := rojson.Unmarshal(data, &v, rojson.DisallowUnknownFields()); err == nil || !strings.Contains(err.Error(), "a.b") {
		t.Fatalf("got %v", err)
	}
	for _, target := range []any{nil, v, (*int)(nil)} {
		wantError[*rojson.InvalidUnmarshalError](t, rojson.Unmarshal(data, target))
	}
	for _, target := range []any{new(chan int), new(fmt.Stringer), new(func()), new([]int), new(map[bool]int), new([3]int), new(bool), new(big.Int), new(time.Time), new(level), new([]byte)} {
		if err := rojson.Unmarshal(data, target); err == nil {
			t.Fatalf("%T accepted an object", target)
		}
	}
	var heat celsius
	if err := rojson.Unmarshal(data, &heat); err == nil || !strings.Contains(err.Error(), "no temperature") {
		t.Fatalf("got %v", err)
	}
}

type folded struct{ s string }

func (f *folded) UnmarshalText(b []byte) error {
	f.s = strings.ToLower(string(b))
	return nil
}

func TestNamesNeverShareAMember(t *testing.T) {
	for _, m := range []map[string]any{{"1": 1, "01": 2}, {"+1": 2}} {
		var v map[int]int
		wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(encode(t, m), &v))
	}
	var keys map[folded]int
	wantError[*rojson.UnmarshalTypeError](t, rojson.Unmarshal(encode(t, map[string]any{"a": 1, "A": 2}), &keys))
	var v struct {
		Name string `json:"name"`
	}
	if err := rojson.Unmarshal(encode(t, map[string]any{"NAME": "x", "Name": "y"}), &v); err != nil || v.Name != "" {
		t.Fatalf("got %+v, %v", v, err)
	}
	got := decode[map[string]any](t, encode(t, map[string]any{"__proto__": 1, "json_class": "Object"}))
	if len(got) != 2 {
		t.Fatalf("got %v", got)
	}
}

func TestEncodingErrors(t *testing.T) {
	type node struct{ Next *node }
	cycle := &node{}
	cycle.Next = cycle
	var self any
	self = &self
	deep := any(nil)
	for range 200 {
		deep = []any{deep}
	}
	for _, v := range []any{"\xff", map[string]any{"\xff": 1}, []map[string]any{{"\xff": 1}, {"\xff": 2}}, cycle, self, deep, json.Number("x"), json.Number("01"), json.Number("1e999"), make(chan int), func() {}, 1i, celsius(math.NaN()), map[bool]int{true: 1}, map[any]any{1: 1, "1": 2}} {
		for _, x := range []any{v, []any{map[string]any{"a": v}}, []any{v, "x"}, map[string]any{"x": []any{1, v}}} {
			if _, err := rojson.Marshal(x); err == nil {
				t.Fatalf("%T was accepted", v)
			}
		}
	}
}

func TestDepth(t *testing.T) {
	nest := func(n int) any {
		v := any("x")
		for range n {
			v = []any{v}
		}
		return v
	}
	if got := decode[any](t, encode(t, nest(128))); !marked.Equal(got, nest(128)) {
		t.Fatal("128 levels changed")
	}
	_, err := rojson.Marshal(nest(129))
	wantError[*rojson.UnsupportedValueError](t, err)
}

func TestEncodingIsDeterministic(t *testing.T) {
	v := decode[any](t, encode(t, makeOrders(50)))
	want := encode(t, v)
	for range 20 {
		if !bytes.Equal(encode(t, v), want) {
			t.Fatal("same value, different bytes")
		}
	}
}

func TestInputIsNotRetained(t *testing.T) {
	v := []any{"text", []byte("bytes"), map[string]any{"name": []any{"a", "b"}}}
	data := encode(t, v, rojson.Compress(false))
	got := decode[any](t, data)
	before := marked.Append(nil, got)
	clear(data)
	if !bytes.Equal(marked.Append(nil, got), before) {
		t.Fatal("decoded value changed with the input")
	}
	lists := decode[[][]int](t, encode(t, [][]int{{1}, {2}}))
	_ = append(lists[0], 9)
	if lists[1][0] != 2 {
		t.Fatal("append reached the next list")
	}
}

func TestCompactOutput(t *testing.T) {
	ids := make([]map[string]int, 100000)
	for i := range ids {
		ids[i] = map[string]int{"id": 1000 + i}
	}
	data := encode(t, ids, rojson.Compress(false))
	if len(data) >= 40 || len(decode[any](t, data).([]any)) != len(ids) {
		t.Fatalf("sequence takes %d bytes", len(data))
	}
	noise := make([]byte, 200000)
	x := uint32(1)
	for i := range noise {
		x = x*1664525 + 1013904223
		noise[i] = byte(x >> 24)
	}
	data = encode(t, map[string]any{"photo": noise, "again": []any{noise, noise, noise}})
	if len(data) > 401000 || !bytes.Equal(decode[map[string]any](t, data)["photo"].([]byte), noise) {
		t.Fatalf("incompressible bytes take %d bytes", len(data))
	}
}

func TestTinyDocuments(t *testing.T) {
	for n := range 700 {
		v := map[string]any{"a": strings.Repeat("ab", n), "b": strings.Repeat("é\x01", n%7) + fmt.Sprint(n*n)}
		if got := decode[any](t, encode(t, v)); !marked.Equal(got, v) {
			t.Fatalf("document %d changed", n)
		}
	}
}

func TestEncoderAndDecoder(t *testing.T) {
	var b bytes.Buffer
	if err := rojson.NewEncoder(&b).Encode(makeOrders(10)); err != nil {
		t.Fatal(err)
	}
	size := int64(b.Len())
	data := bytes.Clone(b.Bytes())
	d := rojson.NewDecoder(&b, rojson.Fields("id"))
	var v []order
	if err := d.Decode(&v); err != nil || len(v) != 10 || v[9].ID != 100009 {
		t.Fatalf("got %v, %v", v, err)
	}
	if err := d.Decode(&v); err != io.EOF {
		t.Fatalf("got %v, want EOF", err)
	}
	if err := rojson.NewDecoder(bytes.NewReader(data), rojson.MaxBytes(size-1)).Decode(&v); !errors.Is(err, rojson.ErrLimit) {
		t.Fatalf("got %v, want ErrLimit", err)
	}
}

func TestStream(t *testing.T) {
	orders := makeOrders(2500)
	var b bytes.Buffer
	write := func(w *rojson.StreamWriter, orders []order) {
		var reused order
		for _, reused = range orders {
			if err := w.Write(&reused); err != nil {
				t.Fatal(err)
			}
		}
		if err := w.Flush(); err != nil {
			t.Fatal(err)
		}
	}
	write(rojson.NewStreamWriter(&b), orders[:2100])
	write(rojson.NewStreamAppender(&b), orders[2100:])
	data := b.Bytes()

	var got []order
	for o, err := range rojson.ReadStream[order](bytes.NewReader(data)) {
		if err != nil {
			t.Fatal(err)
		}
		got = append(got, o)
	}
	if !reflect.DeepEqual(got, orders) {
		t.Fatal("stream changed")
	}

	r := rojson.NewStreamReader(bytes.NewReader(data))
	for i := range 6 {
		var o order
		var m map[string]any
		if i%2 == 0 {
			if err := r.Read(&o); err != nil || o.ID != orders[i].ID {
				t.Fatalf("got %v, %v", o, err)
			}
		} else if err := r.Read(&m); err != nil || m["id"] != orders[i].ID {
			t.Fatalf("got %v, %v", m, err)
		}
	}

	var v any
	if err := rojson.Unmarshal(data, &v); !errors.Is(err, rojson.ErrInvalid) {
		t.Fatalf("stream decoded as a document: %v", err)
	}
	for _, size := range []int{0, 1, 3, 5, 6, 100, len(data) - 1} {
		if err := drain(data[:size]); !errors.Is(err, rojson.ErrInvalid) {
			t.Fatalf("stream cut at %d: %v", size, err)
		}
	}
	if err := drain([]byte("ROJS")); err != nil {
		t.Fatalf("empty stream: %v", err)
	}
	for _, bad := range []string{"ROJS\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01", "ROJS\xff\xff\xff\xff\x7f", "ROJS\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff"} {
		if err := drain([]byte(bad)); !errors.Is(err, rojson.ErrLimit) {
			t.Fatalf("oversized block: %v", err)
		}
	}
	single := encode(t, 1)
	if err := drain(append([]byte{'R', 'O', 'J', 'S', byte(len(single))}, single...)); !errors.Is(err, rojson.ErrInvalid) {
		t.Fatalf("block without a list: %v", err)
	}
}

func drain(data []byte) error {
	for _, err := range rojson.ReadStream[any](bytes.NewReader(data)) {
		if err != nil {
			return err
		}
	}
	return nil
}

func TestStreamWriterCopiesRecords(t *testing.T) {
	type record struct {
		Tags  []string
		Attrs map[string]any
		Next  *record
		Big   *big.Int
		Value big.Int
		At    time.Time
		Pair  [2][]int
	}
	r := &record{Tags: []string{"a"}, Attrs: map[string]any{"k": []any{"v"}}, Next: &record{Tags: []string{"n"}}, Big: big.NewInt(1), Value: *big.NewInt(1), Pair: [2][]int{{1}, {2}}}
	r.At = time.Unix(1, 0).UTC()
	r.Next.At = r.At
	want := decode[any](t, encode(t, r))
	var b bytes.Buffer
	w := rojson.NewStreamWriter(&b)
	if err := w.Write(r); err != nil {
		t.Fatal(err)
	}
	r.Tags[0], r.Attrs["k"].([]any)[0], r.Attrs["z"], r.Next.Tags[0], r.Pair[0][0] = "x", "x", 1, "x", 9
	r.Big.SetInt64(9)
	r.Value.SetInt64(9)
	if err := w.Flush(); err != nil {
		t.Fatal(err)
	}
	var got any
	if err := rojson.NewStreamReader(&b).Read(&got); err != nil || !marked.Equal(got, want) {
		t.Fatalf("got %s, %v", marked.Append(nil, got), err)
	}
	type loop struct{ Next *loop }
	l := &loop{}
	l.Next = l
	wantError[*rojson.UnsupportedValueError](t, w.Write(l))
}

func TestStreamWriterLimitsMemory(t *testing.T) {
	var b bytes.Buffer
	w := rojson.NewStreamWriter(&b, rojson.Compress(false))
	for i := range 10 {
		if err := w.Write(map[string]any{"i": i, "data": bytes.Repeat([]byte{byte(i)}, 3<<20)}); err != nil {
			t.Fatal(err)
		}
	}
	if b.Len() < 20<<20 {
		t.Fatalf("only %d bytes were written before Flush", b.Len())
	}
}

type brokenWriter struct{}

func (brokenWriter) Write([]byte) (int, error) { return 0, io.ErrClosedPipe }

func TestWriteErrors(t *testing.T) {
	if err := rojson.NewEncoder(brokenWriter{}).Encode(1); err != io.ErrClosedPipe {
		t.Fatalf("got %v", err)
	}
	w := rojson.NewStreamWriter(brokenWriter{})
	if err := errors.Join(w.Write(1), w.Flush()); !errors.Is(err, io.ErrClosedPipe) {
		t.Fatalf("got %v", err)
	}
	if err := w.Write(2); err != io.ErrClosedPipe {
		t.Fatalf("got %v", err)
	}
}

func TestConcurrentUse(t *testing.T) {
	orders := makeOrders(200)
	want := encode(t, orders)
	var wait sync.WaitGroup
	for range 8 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			for range 20 {
				data, err := rojson.Marshal(orders)
				if err != nil || !bytes.Equal(data, want) {
					t.Error("different bytes from concurrent use")
				}
				var v []order
				if err := rojson.Unmarshal(data, &v); err != nil || !reflect.DeepEqual(v, orders) {
					t.Error("different value from concurrent use")
				}
			}
		}()
	}
	wait.Wait()
}
