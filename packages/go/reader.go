package rojson

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"math"
	"math/bits"
	"slices"
	"unicode/utf8"
)

const (
	unset          = -1
	hardLimit      = math.MaxInt32 - 16
	topValues      = 50_000_000
	baseValues     = 262_144
	valuesPerByte  = 8
	topBytes       = 1 << 30
	baseBytes      = 16 << 20
	bytesPerByte   = 64
	memoryPerValue = 256
	longName       = 64
	columnCost     = 256
	fewNames       = 16
	pageSize       = 64
)

type quota struct {
	values int64
	bytes  int64
	memory int64
}

func (q *quota) spendValues(n int64) {
	if n > q.values {
		overLimit("too many values")
	}
	q.values -= n
}

func (q *quota) spendBytes(n int64) {
	if n > q.bytes {
		overLimit("opened data too large")
	}
	q.bytes -= n
}

func (q *quota) spendName(name string, uses int64) {
	if len(name) > longName {
		q.spendBytes(int64(len(name)) * uses)
	}
}

func (q *quota) spendMemory(n, size int64) {
	if n > 0 && size > q.memory/n {
		overLimit("too much memory")
	}
	q.memory -= n * size
}

func newQuota(size, maxValues, maxBytes int64) *quota {
	if maxValues == unset {
		maxValues = min(topValues, baseValues+valuesPerByte*size)
	}
	if maxBytes == unset {
		maxBytes = min(topBytes, baseBytes+bytesPerByte*size)
	}
	q := &quota{values: min(maxValues, hardLimit), bytes: min(maxBytes, hardLimit)}
	q.memory = q.bytes + bytesPerByte*size + memoryPerValue*q.values
	return q
}

type arena struct {
	columns []column
	ints    []int64
	texts   []string
	floats  []float64
}

func carve[T any](page *[]T, n int) []T {
	if n > pageSize/4 {
		return make([]T, n)
	}
	if len(*page) < n {
		*page = make([]T, pageSize)
	}
	out := (*page)[:n:n]
	*page = (*page)[n:]
	return out
}

type reader struct {
	b        []byte
	p        int
	quota    *quota
	arena    *arena
	inflated bool
	skipping bool
}

type nameSet map[string]struct{}

func truncated() {
	invalid("truncated data")
}

func open(b []byte, only nameSet, maxValues, maxBytes int64) (*column, *quota) {
	if len(b) < 3 || b[0] != 'R' || b[1] != 'O' || b[2] != 'J' {
		invalid("not a ROJSON document")
	}
	if len(b) > 3 && b[3] == 'S' {
		invalid("this is a stream, use StreamReader")
	}
	if len(b) < 4 || b[3]&^deflated != formatVersion {
		invalid("unsupported format version")
	}
	end := len(b) - 4
	if len(b) < 9 || binary.LittleEndian.Uint32(b[end:]) != crc32.ChecksumIEEE(b[:end]) {
		invalid("checksum mismatch")
	}
	q := newQuota(int64(len(b)), maxValues, maxBytes)
	r := reader{b: b[headerSize:end:end], quota: q, arena: &arena{}}
	if b[3]&deflated != 0 {
		r.inflate()
	}
	c := r.column(1, 0, only, r.byte())
	r.finish()
	return c, q
}

func (r *reader) take(n int64) []byte {
	if n < 0 || n > int64(len(r.b)-r.p) {
		truncated()
	}
	out := r.b[r.p : r.p+int(n)]
	r.p += int(n)
	return out
}

func (r *reader) byte() byte {
	if r.p >= len(r.b) {
		truncated()
	}
	x := r.b[r.p]
	r.p++
	return x
}

func (r *reader) varint() uint64 {
	n := uint64(0)
	for shift := 0; shift < 70; shift += 7 {
		x := r.byte()
		if shift == 63 && x > 1 {
			break
		}
		n |= uint64(x&127) << shift
		if x < 128 {
			return n
		}
	}
	invalid("varint above 64 bits")
	return 0
}

func (r *reader) size() int64 {
	n := r.varint()
	if n > math.MaxInt64 {
		truncated()
	}
	return int64(n)
}

func (r *reader) zigzag() int64 {
	n := r.varint()
	return int64(n>>1) ^ -int64(n&1)
}

func (r *reader) finish() {
	if r.p != len(r.b) {
		invalid("trailing bytes")
	}
}

func (r *reader) inflate() {
	size := r.size()
	r.quota.spendBytes(size)
	packed := r.b[r.p:]
	if size > maxExpansion*int64(len(packed)) {
		invalid("broken deflate block")
	}
	out, ok := inflate(packed, int(size))
	if !ok {
		invalid("broken deflate block")
	}
	r.b, r.p, r.inflated = out, 0, true
}

func (r *reader) uints(out []int64) int {
	n := len(out)
	if n < 2 {
		if n == 1 {
			out[0] = int64(r.varint())
		}
		return 64
	}
	width := int(r.byte())
	if width > 64 || width&(width-1) != 0 {
		invalid("invalid width %d", width)
	}
	if width == 0 {
		return 0
	}
	in := r.take((int64(n)*int64(width) + 7) / 8)
	switch width {
	case 8:
		for i, x := range in[:n] {
			out[i] = int64(x)
		}
	case 16:
		low, high := in[:n], in[n:][:n]
		for i := range out {
			out[i] = int64(low[i]) | int64(high[i])<<8
		}
	case 32:
		a, b, c, d := in[:n], in[n:][:n], in[2*n:][:n], in[3*n:][:n]
		for i := range out {
			out[i] = int64(uint32(a[i]) | uint32(b[i])<<8 | uint32(c[i])<<16 | uint32(d[i])<<24)
		}
	case 64:
		joinPlanes(in, out)
	default:
		shift := 3 - bits.Len(uint(width-1))
		mask, bitsMask := 1<<shift-1, byte(1<<width-1)
		for i := range out {
			out[i] = int64(in[i>>shift] >> ((i & mask) * width) & bitsMask)
		}
	}
	return width
}

func joinPlanes(in []byte, out []int64) {
	n := len(out)
	a, b, c, d := in[:n], in[n:][:n], in[2*n:][:n], in[3*n:][:n]
	e, f, g, h := in[4*n:][:n], in[5*n:][:n], in[6*n:][:n], in[7*n:][:n]
	for i := range out {
		low := uint32(a[i]) | uint32(b[i])<<8 | uint32(c[i])<<16 | uint32(d[i])<<24
		high := uint32(e[i]) | uint32(f[i])<<8 | uint32(g[i])<<16 | uint32(h[i])<<24
		out[i] = int64(uint64(low) | uint64(high)<<32)
	}
}

func (r *reader) temporary(n int) []int64 {
	r.unbacked(n)
	return carve(&r.arena.ints, n)
}

func (r *reader) unbacked(n int) {
	if n > 1 && (r.p >= len(r.b) || r.b[r.p] == 0) {
		r.quota.spendMemory(int64(n), 8)
	}
}

func (r *reader) bitmap(n int) ([]bool, int) {
	in := r.take((int64(n) + 7) / 8)
	out := make([]bool, n)
	count := 0
	for i := range out {
		if in[i>>3]>>(i&7)&1 != 0 {
			out[i] = true
			count++
		}
	}
	return out, count
}

func outOfRange() {
	invalid("integer out of range")
}

func (r *reader) ints(n int) []int64 {
	out := carve(&r.arena.ints, n)
	if n < 2 {
		if n == 1 {
			out[0] = r.zigzag()
		}
		return out
	}
	mode := r.byte()
	if mode > 1 {
		invalid("invalid integer mode %d", mode)
	}
	if mode == 0 {
		low := r.zigzag()
		r.unbacked(n)
		r.uints(out)
		limit := uint64(math.MaxInt64) - uint64(low)
		for i, x := range out {
			if uint64(x) > limit {
				outOfRange()
			}
			out[i] = low + x
		}
		return out
	}
	v, low := r.zigzag(), r.zigzag()
	r.unbacked(n)
	width := r.uints(out[1:])
	out[0] = v
	if width <= 32 && n <= 1<<29 && v > -1<<62 && v < 1<<62 && low > -1<<31 && low < 1<<31 {
		for i, x := range out[1:] {
			v += low + x
			out[i+1] = v
		}
		return out
	}
	for i, x := range out[1:] {
		sum, carry := bits.Add64(uint64(v), uint64(low), 0)
		high := uint64(v>>63) + uint64(low>>63) + carry
		sum, carry = bits.Add64(sum, uint64(x), 0)
		high += carry
		v = int64(sum)
		if high != uint64(v>>63) {
			outOfRange()
		}
		out[i+1] = v
	}
	return out
}

func (r *reader) lengths(n int) ([]int64, []byte) {
	sizes := r.temporary(n)
	r.uints(sizes)
	left := int64(len(r.b) - r.p)
	total := int64(0)
	for _, s := range sizes {
		if s < 0 || s > left-total {
			truncated()
		}
		total += s
	}
	return sizes, r.take(total)
}

func brokenText() {
	invalid("invalid UTF-8")
}

func (r *reader) text(n int64) string {
	b := r.take(n)
	if !utf8.Valid(b) {
		brokenText()
	}
	return string(b)
}

func (r *reader) textUnlessSkipping(n int64) string {
	if !r.skipping {
		return r.text(n)
	}
	if !utf8.Valid(r.take(n)) {
		brokenText()
	}
	return ""
}

func (r *reader) untilZero() string {
	n := bytes.IndexByte(r.b[r.p:], 0)
	if n < 0 {
		truncated()
	}
	s := r.textUnlessSkipping(int64(n))
	r.p++
	return s
}

func (r *reader) texts(n int) []string {
	if n > 1 && r.p < len(r.b) && r.b[r.p] == zeroEnded {
		return r.zeroEnded(n)
	}
	sizes, blob := r.lengths(n)
	if !utf8.Valid(blob) {
		brokenText()
	}
	start := 0
	for _, s := range sizes {
		start += int(s)
		if start < len(blob) && !utf8.RuneStart(blob[start]) {
			brokenText()
		}
	}
	if r.skipping {
		return nil
	}
	out := carve(&r.arena.texts, n)
	all := string(blob)
	start = 0
	for i, s := range sizes {
		end := start + int(s)
		out[i] = all[start:end]
		start = end
	}
	return out
}

func (r *reader) zeroEnded(n int) []string {
	r.p++
	if n > len(r.b)-r.p {
		truncated()
	}
	ends := carve(&r.arena.ints, n)
	b := r.b[r.p:]
	p := 0
	for i := range ends {
		k := bytes.IndexByte(b[p:], 0)
		if k < 0 {
			truncated()
		}
		ends[i] = int64(p + k)
		p += k + 1
	}
	all := r.textUnlessSkipping(int64(p))
	if r.skipping {
		return nil
	}
	out := carve(&r.arena.texts, n)
	start := 0
	for i, end := range ends {
		out[i] = all[start:end]
		start = int(end) + 1
	}
	return out
}

func (r *reader) newColumn(k kind, n int) *column {
	r.quota.spendMemory(1, columnCost)
	if len(r.arena.columns) == 0 {
		r.arena.columns = make([]column, fewNames)
	}
	c := &r.arena.columns[0]
	r.arena.columns = r.arena.columns[1:]
	c.kind, c.n = k, n
	return c
}

func (r *reader) column(n, depth int, only nameSet, tag byte) *column {
	if depth > maxDepth {
		invalid("more than %d levels", maxDepth)
	}
	r.quota.spendValues(int64(n))
	if tag&hasNulls == 0 {
		return r.payload(tag, n, depth, only)
	}
	nulls, count := r.bitmap(n)
	return withNulls(r.payload(tag&^hasNulls, n-count, depth, only), nulls)
}

func (r *reader) payload(tag byte, n, depth int, only nameSet) *column {
	c := r.newColumn(kind(tag), n)
	switch kind(tag) {
	case kindNull:
	case kindInt:
		c.ints = r.ints(n)
	case kindFloat:
		bitsOf := make([]int64, n)
		joinPlanes(r.take(8*int64(n)), bitsOf)
		c.floats = carve(&r.arena.floats, n)
		for i, x := range bitsOf {
			c.floats[i] = math.Float64frombits(uint64(x))
		}
	case kindDecimal:
		scale := r.byte()
		if scale > maxScale {
			invalid("invalid scale %d", scale)
		}
		c.kind = kindFloat
		c.floats = carve(&r.arena.floats, n)
		for i, x := range r.ints(n) {
			if x > maxExact || x < -maxExact {
				outOfRange()
			}
			c.floats[i] = float64(x) / powers[scale]
		}
	case kindText:
		c.texts = r.texts(n)
	case kindDictionary:
		q := r.size()
		if q > int64(n) {
			invalid("dictionary larger than its column")
		}
		r.quota.spendValues(q)
		inner := r.byte()
		if inner > 15 || scalarKinds>>inner&1 == 0 {
			invalid("dictionary of non-scalar values")
		}
		c = r.payload(inner, int(q), depth, nil)
		c.index = r.indexes(n, q)
		c.n = n
	case kindBool:
		c.bools, _ = r.bitmap(n)
	case kindList:
		var total int
		c.sizes, total = r.counts(n)
		c.items = r.column(total, depth+1, only, r.byte())
	case kindObject:
		c.nested = &nested{fields: r.fields(n, depth, only)}
	case kindMixed:
		r.mixed(c, depth, only)
	case kindBig:
		skipping := r.skipping
		r.skipping = false
		c.texts = r.texts(n)
		r.skipping = skipping
		for _, s := range c.texts {
			if len(s) > maxDigits || !validBig(s) {
				invalid("invalid big integer")
			}
		}
	case kindDate:
		r.dates(c)
	case kindUUID:
		if b := r.take(16 * int64(n)); !r.skipping {
			c.texts = uuids(b)
		}
	case kindMap:
		r.entries(c, depth, only)
	case kindBytes:
		sizes, blob := r.lengths(n)
		if r.skipping {
			break
		}
		blob = slices.Clone(blob)
		c.blobs = make([][]byte, n)
		start := 0
		for i, s := range sizes {
			end := start + int(s)
			c.blobs[i] = blob[start:end:end]
			start = end
		}
	case kindRecords:
		if n < 2 {
			invalid("records in a column of %d values", n)
		}
		parts := make([]*column, 0, min(n, len(r.b)-r.p))
		for range n {
			part := r.newColumn(kindObject, 1)
			part.nested = &nested{fields: r.fields(1, depth, only)}
			parts = append(parts, part)
		}
		c.nested = &nested{parts: parts}
	default:
		invalid("unknown type %d", tag)
	}
	return c
}

func (r *reader) indexes(n int, count int64) []uint32 {
	raw := r.temporary(n)
	r.uints(raw)
	out := make([]uint32, n)
	for i, x := range raw {
		if x < 0 || x >= count {
			invalid("index out of range")
		}
		out[i] = uint32(x)
	}
	return out
}

func (r *reader) counts(n int) ([]int, int) {
	raw := r.temporary(n)
	r.uints(raw)
	out := make([]int, n)
	total := int64(0)
	for i, x := range raw {
		if x < 0 || x > r.quota.values-total {
			overLimit("too many values")
		}
		total += x
		out[i] = int(x)
	}
	return out, int(total)
}

func (r *reader) dates(c *column) {
	code := r.byte()
	zone := r.text(r.size())
	if code > 15 || validLayouts>>code&1 == 0 || !validZone(zone) || (code == 0 && zone != "") {
		invalid("invalid date layout")
	}
	c.layout = dateLayout{code, zone}
	c.ints = r.ints(c.n)
	unit := c.layout.unitsPerDay()
	for _, x := range c.ints {
		if x < minDay*unit || x >= (maxDay+1)*unit {
			invalid("date out of range")
		}
	}
}

func uuids(b []byte) []string {
	const hex = "0123456789abcdef"
	n := len(b) / 16
	buf := make([]byte, 0, 36*n)
	for i, x := range b {
		switch i & 15 {
		case 4, 6, 8, 10:
			buf = append(buf, '-')
		}
		buf = append(buf, hex[x>>4], hex[x&15])
	}
	all := string(buf)
	out := make([]string, n)
	for i := range out {
		out[i] = all[36*i : 36*i+36]
	}
	return out
}

func (r *reader) mixed(c *column, depth int, only nameSet) {
	count := r.size()
	if count > int64(c.n) {
		invalid("too many types in a mixed column")
	}
	tags := r.indexes(c.n, count)
	if count > int64(len(r.b)-r.p) {
		truncated()
	}
	sizes := make([]int, count)
	for _, t := range tags {
		sizes[t]++
	}
	parts := make([]*column, count)
	for i, n := range sizes {
		parts[i] = r.column(n, depth+1, only, r.byte())
	}
	c.nested = &nested{tags: tags, parts: parts}
}

func (r *reader) entries(c *column, depth int, only nameSet) {
	var total int
	c.sizes, total = r.counts(c.n)
	r.quota.spendValues(int64(total))
	tag := r.byte()
	if tag > 15 || textualKinds>>tag&1 == 0 {
		invalid("field name is not text")
	}
	skipping := r.skipping
	r.skipping = false
	names := r.payload(tag, total, depth, nil)
	r.skipping = skipping
	var texts []string
	switch names.kind {
	case kindText, kindUUID:
		texts = names.texts
	case kindDate:
		r.quota.spendMemory(int64(len(names.ints)), 48)
		texts = names.layout.texts(names.ints)
	default:
		if total > 0 {
			invalid("field name is not text")
		}
	}
	ids := make(map[string]uint32, len(texts))
	keys := make([]string, 0, len(texts))
	resolved := make([]uint32, len(texts))
	for i, s := range texts {
		id, ok := ids[s]
		if !ok {
			id = uint32(len(keys))
			ids[s] = id
			keys = append(keys, s)
		}
		resolved[i] = id
	}
	c.index = resolved
	if names.index != nil {
		c.index = names.index
		for i, x := range c.index {
			c.index[i] = resolved[x]
		}
	}
	for _, id := range c.index {
		r.quota.spendName(keys[id], 1)
	}
	seen := make([]uint32, len(keys))
	k := 0
	for row, size := range c.sizes {
		for _, id := range c.index[k : k+size] {
			if seen[id] == uint32(row)+1 {
				invalid("duplicate field %q", clip(keys[id]))
			}
			seen[id] = uint32(row) + 1
		}
		k += size
	}
	c.items = r.column(total, depth+1, nil, r.byte())
	c.nested = &nested{keys: keys}
	if only != nil {
		c.nested.hidden = make([]bool, len(keys))
		for i, key := range keys {
			_, wanted := only[key]
			c.nested.hidden[i] = !wanted
		}
	}
}

func clip(s string) string {
	if len(s) > 64 {
		return s[:64]
	}
	return s
}

func (r *reader) recordName() (string, byte) {
	p := r.p
	for p < len(r.b) && r.b[p] >= 0x20 {
		p++
	}
	name := r.text(int64(p - r.p))
	tag := r.byte()
	switch {
	case tag == recordEnd:
		if name != "" {
			invalid("field name without a value")
		}
	case tag == recordBlock:
		tag = r.byte()
		if tag >= recordBlock {
			invalid("unknown type %d", tag)
		}
		tag |= hasSize | deflated
	case tag&recordSize != 0:
		tag = tag&^recordSize | hasSize
	}
	return name, tag
}

func (r *reader) fields(n, depth int, only nameSet) []field {
	record := n == 1
	left := int64(1)
	if !record {
		left = r.size()
		r.quota.spendValues(left)
	}
	var out []field
	var seen []string
	var many nameSet
	for left > 0 {
		var name string
		var tag byte
		if record {
			if name, tag = r.recordName(); tag == recordEnd {
				break
			}
		} else {
			left--
			name = r.text(r.size())
			tag = r.byte()
		}
		twice := false
		if many == nil {
			twice = slices.Contains(seen, name)
			seen = append(seen, name)
			if len(seen) > fewNames {
				many = make(nameSet, 4*fewNames)
				for _, s := range seen {
					many[s] = struct{}{}
				}
			}
		} else {
			before := len(many)
			many[name] = struct{}{}
			twice = len(many) == before
		}
		if twice {
			invalid("duplicate field %q", clip(name))
		}
		if n > 1 {
			r.quota.spendName(name, int64(n))
		}
		wanted := true
		if only != nil {
			_, wanted = only[name]
		}
		f := field{name: name}
		skipping := r.skipping
		r.skipping = skipping || !wanted
		switch {
		case tag&hasSize != 0:
			b := r.take(r.size())
			if !wanted {
				r.skipping = skipping
				continue
			}
			inner := reader{b: b, quota: r.quota, arena: r.arena, inflated: r.inflated, skipping: r.skipping}
			if tag&deflated != 0 {
				if inner.inflated {
					invalid("deflate block inside another")
				}
				inner.inflate()
			}
			inner.values(&f, tag, n, depth)
			inner.finish()
		case tag&deflated != 0:
			invalid("deflate block without a size")
		case record && tag == byte(kindText):
			r.quota.spendValues(1)
			f.values = r.newColumn(kindText, 1)
			f.values.texts = carve(&r.arena.texts, 1)
			f.values.texts[0] = r.untilZero()
		default:
			r.values(&f, tag, n, depth)
		}
		r.skipping = skipping
		if wanted {
			out = append(out, f)
		}
	}
	return out
}

func (r *reader) values(f *field, tag byte, n, depth int) {
	plain := tag &^ (hasAbsent | hasSize | deflated)
	if tag&hasAbsent != 0 {
		r.quota.spendValues((int64(n) + 7) / 8)
		var count int
		f.absent, count = r.bitmap(n)
		n -= count
	}
	f.values = r.column(n, depth+1, nil, plain)
}
