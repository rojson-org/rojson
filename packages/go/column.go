package rojson

const (
	formatVersion = 5
	deflated      = 0x80

	maxDepth  = 128
	maxDigits = 4300
	maxScale  = 9
	maxExact  = 1<<53 - 1

	hasNulls  = 0x10
	hasAbsent = 0x20
	hasSize   = 0x40

	recordBlock = 0x0f
	recordSize  = 0x10
	recordEnd   = 0x1f

	zeroEnded = 3
)

type kind byte

const (
	kindNull kind = iota
	kindInt
	kindFloat
	kindDecimal
	kindText
	kindDictionary
	kindBool
	kindList
	kindObject
	kindMixed
	kindBig
	kindDate
	kindUUID
	kindMap
	kindBytes
	kindRecords
)

const (
	textualKinds = 1<<kindText | 1<<kindDictionary | 1<<kindDate | 1<<kindUUID
	scalarKinds  = 1<<kindInt | 1<<kindFloat | 1<<kindDecimal | 1<<kindText | 1<<kindBig | 1<<kindDate | 1<<kindUUID | 1<<kindBytes
)

var powers = [maxScale + 1]float64{1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9}

type column struct {
	kind   kind
	layout dateLayout
	n      int
	nulls  []bool
	index  []uint32
	ints   []int64
	floats []float64
	texts  []string
	bools  []bool
	blobs  [][]byte
	sizes  []int
	items  *column
	nested *nested
}

type nested struct {
	fields []field
	tags   []uint32
	parts  []*column
	keys   []string
	hidden []bool
}

type field struct {
	name   string
	absent []bool
	values *column
}

func (c *column) rows() int {
	if c.nulls != nil {
		return len(c.nulls)
	}
	return c.n
}

func (c *column) slot(i int) int {
	if c.index != nil {
		return int(c.index[i])
	}
	return i
}

func pickFrom[T any](v []T, rows []int32) []T {
	out := make([]T, len(rows))
	for i, r := range rows {
		out[i] = v[r]
	}
	return out
}

func compact(marks []bool, rows []int32) ([]bool, []int32) {
	if marks == nil {
		return nil, rows
	}
	before := make([]int32, len(marks))
	count := int32(0)
	for i, m := range marks {
		before[i] = count
		if !m {
			count++
		}
	}
	kept := make([]int32, 0, len(rows))
	for _, r := range rows {
		if !marks[r] {
			kept = append(kept, before[r])
		}
	}
	return pickFrom(marks, rows), kept
}

func spread(sizes []int, rows []int32) ([]int, []int32) {
	starts := make([]int, len(sizes))
	total := 0
	for i, s := range sizes {
		starts[i] = total
		total += s
	}
	var inner []int32
	for _, r := range rows {
		for k := range sizes[r] {
			inner = append(inner, int32(starts[r]+k))
		}
	}
	return pickFrom(sizes, rows), inner
}

func (c *column) pick(rows []int32) *column {
	out := *c
	out.nulls, rows = compact(c.nulls, rows)
	out.n = len(rows)
	if c.index != nil && c.kind != kindMap {
		out.index = pickFrom(c.index, rows)
		return &out
	}
	switch c.kind {
	case kindInt, kindDate:
		out.ints = pickFrom(c.ints, rows)
	case kindFloat:
		out.floats = pickFrom(c.floats, rows)
	case kindText, kindUUID, kindBig:
		out.texts = pickFrom(c.texts, rows)
	case kindBool:
		out.bools = pickFrom(c.bools, rows)
	case kindBytes:
		out.blobs = pickFrom(c.blobs, rows)
	case kindList:
		out.sizes, rows = spread(c.sizes, rows)
		out.items = c.items.pick(rows)
	case kindMap:
		out.sizes, rows = spread(c.sizes, rows)
		out.index = pickFrom(c.index, rows)
		out.items = c.items.pick(rows)
	case kindObject:
		fields := make([]field, len(c.nested.fields))
		for i, f := range c.nested.fields {
			absent, present := compact(f.absent, rows)
			fields[i] = field{f.name, absent, f.values.pick(present)}
		}
		out.nested = &nested{fields: fields}
	case kindMixed:
		out.nested = &nested{tags: pickFrom(c.nested.tags, rows), parts: make([]*column, len(c.nested.parts))}
		inner := make([][]int32, len(c.nested.parts))
		seen := make([]int32, len(c.nested.parts))
		position := make([]int32, len(c.nested.tags))
		for i, t := range c.nested.tags {
			position[i] = seen[t]
			seen[t]++
		}
		for _, r := range rows {
			t := c.nested.tags[r]
			inner[t] = append(inner[t], position[r])
		}
		for t, part := range c.nested.parts {
			out.nested.parts[t] = part.pick(inner[t])
		}
	case kindRecords:
		out.nested = &nested{parts: pickFrom(c.nested.parts, rows)}
	}
	return &out
}
