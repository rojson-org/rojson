package rojson

import (
	"math"
	"math/bits"
	"strings"
	"unicode/utf8"
)

const (
	minSized       = 64
	minSizedRecord = 1024
	minZeroEnded   = 48
	meanZeroEnded  = 6
	maxTogether    = 64 << 10
	sampleRows     = 1024
)

type writer struct {
	b        []byte
	together bool
	scratch  []uint64
	blocks   []block
}

type marks struct {
	absent []bool
	nulls  []bool
}

func (w *writer) varint(x uint64) {
	for x > 127 {
		w.b = append(w.b, byte(x)|128)
		x >>= 7
	}
	w.b = append(w.b, byte(x))
}

func varintSize(x uint64) int {
	return (bits.Len64(x|1) + 6) / 7
}

func zigzag(x int64) uint64 {
	return uint64(x)<<1 ^ uint64(x>>63)
}

func (w *writer) extend(n int) []byte {
	start := len(w.b)
	if cap(w.b)-start < n {
		grown := make([]byte, start, max(2*cap(w.b), start+n))
		copy(grown, w.b)
		w.b = grown
	}
	w.b = w.b[:start+n]
	return w.b[start:]
}

func widthOf(top uint64) int {
	n := bits.Len64(top)
	if n <= 2 {
		return n
	}
	return 1 << bits.Len(uint(n-1))
}

func uintsSize(n int, top uint64) int {
	switch n {
	case 0:
		return 0
	case 1:
		return varintSize(top)
	}
	return 1 + (n*widthOf(top)+7)/8
}

func (w *writer) uints(v []uint64, top uint64) {
	n := len(v)
	if n < 2 {
		for _, x := range v {
			w.varint(x)
		}
		return
	}
	width := widthOf(top)
	w.b = append(w.b, byte(width))
	if width == 0 {
		return
	}
	out := w.extend((n*width + 7) / 8)
	if width < 8 {
		clear(out)
		shift := 3 - bits.Len(uint(width-1))
		mask := 1<<shift - 1
		for i, x := range v {
			out[i>>shift] |= byte(x) << ((i & mask) * width)
		}
		return
	}
	for j := 0; j < width; j += 8 {
		plane := out[:n]
		out = out[n:]
		for i, x := range v {
			plane[i] = byte(x >> j)
		}
	}
}

func (w *writer) temporary(n int) []uint64 {
	if cap(w.scratch) < n {
		w.scratch = make([]uint64, n+n/4)
	}
	return w.scratch[:n]
}

func (w *writer) lengths(sizes []int) {
	v := w.temporary(len(sizes))
	top := uint64(0)
	for i, s := range sizes {
		v[i] = uint64(s)
		top |= v[i]
	}
	w.uints(v, top)
}

func (w *writer) positions(v []uint32, top int) {
	t := w.temporary(len(v))
	for i, x := range v {
		t[i] = uint64(x)
	}
	w.uints(t, uint64(top))
}

func (w *writer) bitmap(v []bool) {
	out := w.extend((len(v) + 7) / 8)
	clear(out)
	for i, x := range v {
		if x {
			out[i/8] |= 1 << (i % 8)
		}
	}
}

type intPlan struct {
	delta bool
	base  int64
	top   uint64
	size  int
}

func planInts(v []int64) intPlan {
	if len(v) == 0 {
		return intPlan{}
	}
	if len(v) == 1 {
		return intPlan{size: varintSize(zigzag(v[0]))}
	}
	low, high := v[0], v[0]
	lowStep, highStep := int64(math.MaxInt64), int64(math.MinInt64)
	overflow := int64(0)
	previous := v[0]
	for _, x := range v[1:] {
		low, high = min(low, x), max(high, x)
		step := x - previous
		overflow |= (x ^ previous) & (x ^ step)
		lowStep, highStep = min(lowStep, step), max(highStep, step)
		previous = x
	}
	plain := intPlan{base: low, top: uint64(high) - uint64(low)}
	plain.size = 1 + varintSize(zigzag(low)) + uintsSize(len(v), plain.top)
	if overflow < 0 {
		return plain
	}
	delta := intPlan{delta: true, base: lowStep, top: uint64(highStep) - uint64(lowStep)}
	delta.size = 1 + varintSize(zigzag(v[0])) + varintSize(zigzag(lowStep)) + uintsSize(len(v)-1, delta.top)
	if delta.size < plain.size {
		return delta
	}
	return plain
}

func (w *writer) ints(v []int64, p intPlan) {
	if len(v) < 2 {
		for _, x := range v {
			w.varint(zigzag(x))
		}
		return
	}
	if !p.delta {
		w.b = append(w.b, 0)
		w.varint(zigzag(p.base))
		t := w.temporary(len(v))
		for i, x := range v {
			t[i] = uint64(x) - uint64(p.base)
		}
		w.uints(t, p.top)
		return
	}
	w.b = append(w.b, 1)
	w.varint(zigzag(v[0]))
	w.varint(zigzag(p.base))
	t := w.temporary(len(v) - 1)
	previous := v[0]
	for i, x := range v[1:] {
		t[i] = uint64(x) - uint64(previous) - uint64(p.base)
		previous = x
	}
	w.uints(t, p.top)
}

type scalar struct {
	kind   kind
	size   int
	n      int
	ints   []int64
	plan   intPlan
	scale  byte
	layout dateLayout
	floats []float64
	texts  []string
	blobs  [][]byte
	zeros  bool
	top    uint64
}

func intScalar(k kind, v []int64, scale byte, layout dateLayout) scalar {
	s := scalar{kind: k, n: len(v), ints: v, plan: planInts(v), scale: scale, layout: layout}
	s.size = s.plan.size
	switch k {
	case kindDecimal:
		s.size++
	case kindDate:
		s.size += 2 + len(layout.zone)
	}
	return s
}

func (w *writer) textScalar(k kind, v []string) scalar {
	s := scalar{kind: k, n: len(v), texts: v}
	total := 0
	for _, x := range v {
		total += len(x)
		s.top |= uint64(len(x))
	}
	if w.together && len(v) > 1 && total+len(v) >= minZeroEnded && total >= meanZeroEnded*len(v) {
		s.zeros = true
		for _, x := range v {
			if strings.IndexByte(x, 0) >= 0 {
				s.zeros = false
				break
			}
		}
	}
	if s.zeros {
		s.size = 1 + total + len(v)
	} else {
		s.size = uintsSize(len(v), s.top) + total
	}
	return s
}

func (w *writer) scalarOf(c *column) scalar {
	switch c.kind {
	case kindInt, kindDate:
		return intScalar(c.kind, c.ints, 0, c.layout)
	case kindFloat:
		if ints, scale, ok := decimals(c.floats); ok {
			return intScalar(kindDecimal, ints, scale, dateLayout{})
		}
		return scalar{kind: kindFloat, n: c.n, floats: c.floats, size: 8 * c.n}
	case kindBytes:
		s := scalar{kind: kindBytes, n: c.n, blobs: c.blobs}
		for _, x := range c.blobs {
			s.size += len(x)
			s.top |= uint64(len(x))
		}
		s.size += uintsSize(c.n, s.top)
		return s
	case kindBig:
		return w.textScalar(kindBig, c.texts)
	}
	if allUUID(c.texts) {
		return scalar{kind: kindUUID, n: c.n, texts: c.texts, size: 16 * c.n}
	}
	if ints, layout, ok := parseDates(c.texts); ok {
		return intScalar(kindDate, ints, 0, layout)
	}
	return w.textScalar(kindText, c.texts)
}

func decimals(v []float64) ([]int64, byte, bool) {
	var out []int64
	for scale := 0; scale <= maxScale; scale++ {
		m := powers[scale]
		i := 0
		for ; i < len(v); i++ {
			x := v[i]
			y := math.RoundToEven(x * m)
			if !(math.Abs(y) <= maxExact) || (x == 0 && math.Signbit(x)) {
				return nil, 0, false
			}
			if y/m != x {
				break
			}
			if out == nil {
				out = make([]int64, len(v))
			}
			out[i] = int64(y)
		}
		if i == len(v) {
			return out, byte(scale), true
		}
	}
	return nil, 0, false
}

func allUUID(v []string) bool {
	for _, s := range v {
		if len(s) != 36 || s[8] != '-' || s[13] != '-' || s[18] != '-' || s[23] != '-' {
			return false
		}
		for i := 0; i < 36; i++ {
			if hexValue[s[i]] < 0 && i != 8 && i != 13 && i != 18 && i != 23 {
				return false
			}
		}
	}
	return true
}

var hexValue = func() (t [256]int8) {
	for i := range t {
		t[i] = -1
	}
	for i, c := range "0123456789abcdef" {
		t[c] = int8(i)
	}
	return t
}()

func distinct[K comparable, T any](v []T, key func(T) K) ([]T, []uint32) {
	n := len(v)
	seen := make(map[K]uint32, min(n/2, 64))
	var unique []T
	index := make([]uint32, n)
	for i, x := range v {
		k := key(x)
		p, ok := seen[k]
		if !ok {
			p = uint32(len(unique))
			if 2*(len(unique)+1) > n || (i == sampleRows-1 && len(unique) == i) {
				return nil, nil
			}
			unique = append(unique, x)
			seen[k] = p
		}
		index[i] = p
	}
	return unique, index
}

func same[T any](x T) T {
	return x
}

func (w *writer) dictionaryOf(s *scalar) (scalar, []uint32) {
	var none scalar
	switch s.kind {
	case kindInt, kindDecimal, kindDate:
		if v, index := distinct(s.ints, same); index != nil {
			return intScalar(s.kind, v, s.scale, s.layout), index
		}
	case kindFloat:
		if v, index := distinct(s.floats, math.Float64bits); index != nil {
			return scalar{kind: kindFloat, n: len(v), floats: v, size: 8 * len(v)}, index
		}
	case kindUUID:
		if v, index := distinct(s.texts, same); index != nil {
			return scalar{kind: kindUUID, n: len(v), texts: v, size: 16 * len(v)}, index
		}
	case kindBytes:
		if v, index := distinct(s.blobs, func(b []byte) string { return string(b) }); index != nil {
			return w.scalarOf(&column{kind: kindBytes, n: len(v), blobs: v}), index
		}
	default:
		if v, index := distinct(s.texts, same); index != nil {
			return w.textScalar(s.kind, v), index
		}
	}
	return none, nil
}

func (w *writer) scalar(c *column, m marks) {
	s := w.scalarOf(c)
	if s.n > 1 && s.size > s.n {
		if u, index := w.dictionaryOf(&s); index != nil {
			q := uint64(u.n)
			if varintSize(q)+1+u.size+uintsSize(s.n, q-1) < s.size {
				w.head(kindDictionary, m)
				w.varint(q)
				w.b = append(w.b, byte(u.kind))
				w.payload(&u)
				w.positions(index, u.n-1)
				return
			}
		}
	}
	w.head(s.kind, m)
	w.payload(&s)
}

func (w *writer) payload(s *scalar) {
	switch s.kind {
	case kindInt:
		w.ints(s.ints, s.plan)
	case kindDecimal:
		w.b = append(w.b, s.scale)
		w.ints(s.ints, s.plan)
	case kindDate:
		w.b = append(w.b, s.layout.code)
		w.varint(uint64(len(s.layout.zone)))
		w.b = append(w.b, s.layout.zone...)
		w.ints(s.ints, s.plan)
	case kindFloat:
		out := w.extend(8 * s.n)
		for j := range 8 {
			plane := out[j*s.n:][:s.n]
			for i, x := range s.floats {
				plane[i] = byte(math.Float64bits(x) >> (8 * j))
			}
		}
	case kindUUID:
		out := w.extend(16 * s.n)
		k := 0
		for _, x := range s.texts {
			for i := 0; i < 36; i += 2 {
				if x[i] == '-' {
					i++
				}
				out[k] = byte(hexValue[x[i]])<<4 | byte(hexValue[x[i+1]])
				k++
			}
		}
	case kindBytes:
		v := w.temporary(s.n)
		for i, x := range s.blobs {
			v[i] = uint64(len(x))
		}
		w.uints(v, s.top)
		for _, x := range s.blobs {
			w.b = append(w.b, x...)
		}
	default:
		w.strings(s)
	}
}

func checkText(s string) {
	if !utf8.ValidString(s) {
		unsupported("text is not valid UTF-8")
	}
}

func (w *writer) strings(s *scalar) {
	if s.zeros {
		w.b = append(w.b, zeroEnded)
		for _, x := range s.texts {
			checkText(x)
			w.b = append(w.b, x...)
			w.b = append(w.b, 0)
		}
		return
	}
	v := w.temporary(s.n)
	for i, x := range s.texts {
		v[i] = uint64(len(x))
	}
	w.uints(v, s.top)
	for _, x := range s.texts {
		checkText(x)
		w.b = append(w.b, x...)
	}
}

func (w *writer) head(k kind, m marks) {
	t := byte(k)
	if m.absent != nil {
		t |= hasAbsent
	}
	if m.nulls != nil {
		t |= hasNulls
	}
	w.b = append(w.b, t)
	if m.absent != nil {
		w.bitmap(m.absent)
	}
	if m.nulls != nil {
		w.bitmap(m.nulls)
	}
}

func (w *writer) column(c *column, absent []bool) {
	m := marks{absent, c.nulls}
	switch c.kind {
	case kindNull:
		w.head(kindNull, m)
	case kindBool:
		w.head(kindBool, m)
		w.bitmap(c.bools)
	case kindList:
		w.head(kindList, m)
		w.lengths(c.sizes)
		w.column(c.items, nil)
	case kindMap:
		w.head(kindMap, m)
		w.lengths(c.sizes)
		w.scalar(&column{kind: kindText, n: len(c.texts), texts: c.texts}, marks{})
		w.column(c.items, nil)
	case kindMixed:
		w.head(kindMixed, m)
		w.varint(uint64(len(c.nested.parts)))
		w.positions(c.nested.tags, len(c.nested.parts)-1)
		for _, part := range c.nested.parts {
			w.column(part, nil)
		}
	case kindRecords:
		w.head(kindRecords, m)
		for _, part := range c.nested.parts {
			w.record(part.nested.fields)
		}
	case kindObject:
		w.head(kindObject, m)
		if c.n == 1 {
			w.record(c.nested.fields)
			return
		}
		w.varint(uint64(len(c.nested.fields)))
		for i := range c.nested.fields {
			f := &c.nested.fields[i]
			checkText(f.name)
			w.varint(uint64(len(f.name)))
			w.b = append(w.b, f.name...)
			at, inside := len(w.b), len(w.blocks)
			w.column(f.values, f.absent)
			w.sized(at, inside, false)
		}
	default:
		w.scalar(c, m)
	}
}

func (w *writer) record(fields []field) {
	for i := range fields {
		f := &fields[i]
		checkText(f.name)
		w.b = append(w.b, f.name...)
		at, inside := len(w.b), len(w.blocks)
		w.column(f.values, nil)
		if w.b[at] == byte(kindText) {
			text := f.values.texts[0]
			if (w.together || len(text) < minSizedRecord) && strings.IndexByte(text, 0) < 0 {
				w.b = append(append(w.b[:at+1], text...), 0)
				continue
			}
		}
		w.sized(at, inside, true)
	}
	w.b = append(w.b, recordEnd)
}

func (w *writer) sized(at, inside int, record bool) {
	start := at + 1
	size := len(w.b) - start
	limit, flag := minSized, byte(hasSize)
	if record {
		limit, flag = minSizedRecord, recordSize
	}
	if text := record && w.b[at] == byte(kindText); !text && (w.together || size < limit) {
		return
	}
	w.b[at] |= flag
	shift := varintSize(uint64(size))
	w.extend(shift)
	copy(w.b[start+shift:], w.b[start:start+size])
	end := len(w.b)
	w.b = w.b[:start]
	w.varint(uint64(size))
	w.b = w.b[:end]
	for i := inside; i < len(w.blocks); i++ {
		w.blocks[i].start += shift
		w.blocks[i].body += shift
		w.blocks[i].end += shift
	}
	leaf := len(w.blocks) == inside
	if !leaf || size >= minBlock {
		w.blocks = append(w.blocks, block{start: start, body: start + shift, end: end, leaf: leaf, record: record})
	}
}

func (c *column) weigh(left int) int {
	left -= c.rows()
	if left < 0 {
		return left
	}
	for _, s := range c.texts {
		if left -= len(s); left < 0 {
			return left
		}
	}
	for _, b := range c.blobs {
		if left -= len(b); left < 0 {
			return left
		}
	}
	if c.kind == kindDate {
		left -= 20 * c.n
	}
	if c.items != nil {
		left = c.items.weigh(left)
	}
	if c.nested != nil {
		for i := range c.nested.fields {
			if left < 0 {
				return left
			}
			left = c.nested.fields[i].values.weigh(left)
		}
		for _, part := range c.nested.parts {
			if left < 0 {
				return left
			}
			left = part.weigh(left)
		}
	}
	return left
}

func encode(v any, compress bool) []byte {
	g := gatherer{}
	c := g.dynamic([]any{v}, 0)
	w := writer{b: make([]byte, 0, 512), together: compress && c.weigh(maxTogether) >= 0}
	w.b = append(w.b, 'R', 'O', 'J', formatVersion)
	w.column(c, nil)
	return w.finish(compress)
}
