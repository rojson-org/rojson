package rojson

import (
	"encoding"
	"encoding/json"
	"errors"
	"math"
	"math/big"
	"reflect"
	"strconv"
	"strings"
	"time"
)

const (
	cellCost  = 16
	mapCost   = 48
	entryCost = 40
	valueCost = 24
	bigCost   = 48
)

type builder struct {
	quota  *quota
	strict bool
	path   []string
}

func expand(nulls []bool, v []any) []any {
	if nulls == nil {
		return v
	}
	out := make([]any, len(nulls))
	i := 0
	for row, null := range nulls {
		if !null {
			out[row] = v[i]
			i++
		}
	}
	return out
}

func boxed[T any](v []T) []any {
	out := make([]any, len(v))
	for i, x := range v {
		out[i] = x
	}
	return out
}

func (b *builder) textsOf(c *column) []string {
	if c.kind == kindDate {
		b.quota.spendMemory(int64(len(c.ints)), 48)
		return c.layout.texts(c.ints)
	}
	return c.texts
}

func (b *builder) spendCopy(c *column, size int) {
	if c.index != nil {
		b.quota.spendBytes(int64(size))
	}
}

func (b *builder) bigOf(s string) any {
	if len(s) < 19 {
		if x, err := strconv.ParseInt(s, 10, 64); err == nil {
			return x
		}
	}
	x, _ := new(big.Int).SetString(s, 10)
	if x.IsInt64() {
		return x.Int64()
	}
	return x
}

func (b *builder) values(c *column) []any {
	b.quota.spendMemory(int64(c.rows()), cellCost)
	return expand(c.nulls, b.present(c))
}

func (b *builder) present(c *column) []any {
	var out []any
	switch c.kind {
	case kindInt:
		b.quota.spendMemory(int64(len(c.ints)), 8)
		out = boxed(c.ints)
	case kindFloat:
		b.quota.spendMemory(int64(len(c.floats)), 8)
		out = boxed(c.floats)
	case kindText, kindUUID, kindDate:
		b.quota.spendMemory(int64(c.n), 16)
		out = boxed(b.textsOf(c))
	case kindBig:
		b.quota.spendMemory(int64(len(c.texts)), bigCost)
		out = make([]any, len(c.texts))
		for i, s := range c.texts {
			out[i] = b.bigOf(s)
		}
	case kindBool:
		out = boxed(c.bools)
	case kindBytes:
		b.quota.spendMemory(int64(len(c.blobs)), 24)
		out = boxed(c.blobs)
	case kindList:
		b.quota.spendMemory(int64(c.n), 24)
		items := b.values(c.items)
		out = make([]any, c.n)
		start := 0
		for i, size := range c.sizes {
			end := start + size
			out[i] = items[start:end:end]
			start = end
		}
		return out
	case kindObject:
		return b.objects(c)
	case kindMap:
		return b.maps(c)
	case kindMixed:
		parts := make([][]any, len(c.nested.parts))
		for i, part := range c.nested.parts {
			parts[i] = b.values(part)
		}
		out = make([]any, c.n)
		for i, t := range c.nested.tags {
			out[i] = parts[t][0]
			parts[t] = parts[t][1:]
		}
		return out
	case kindRecords:
		out = make([]any, c.n)
		for i, part := range c.nested.parts {
			out[i] = b.objects(part)[0]
		}
		return out
	default:
		return make([]any, c.n)
	}
	if c.index != nil {
		unique := out
		out = make([]any, c.n)
		for i, k := range c.index {
			out[i] = unique[k]
		}
	}
	return out
}

func (b *builder) objects(c *column) []any {
	fields := c.nested.fields
	b.quota.spendMemory(int64(c.n), mapCost)
	columns := make([][]any, len(fields))
	for i := range fields {
		f := &fields[i]
		b.quota.spendMemory(int64(f.values.rows()), entryCost+int64(len(f.name)))
		columns[i] = b.values(f.values)
	}
	out := make([]any, c.n)
	for row := range out {
		m := make(map[string]any, len(fields))
		for i := range fields {
			f := &fields[i]
			if f.absent != nil && f.absent[row] {
				continue
			}
			m[f.name] = columns[i][0]
			columns[i] = columns[i][1:]
		}
		out[row] = m
	}
	return out
}

func (b *builder) maps(c *column) []any {
	b.quota.spendMemory(int64(c.n), mapCost)
	values := b.values(c.items)
	out := make([]any, c.n)
	k := 0
	for row, size := range c.sizes {
		m := make(map[string]any, size)
		for _, id := range c.index[k : k+size] {
			if c.nested.hidden == nil || !c.nested.hidden[id] {
				name := c.nested.keys[id]
				b.quota.spendMemory(1, entryCost+int64(len(name)))
				m[name] = values[k]
			}
			k++
		}
		out[row] = m
	}
	return out
}

func (c *column) describe() string {
	switch c.kind {
	case kindNull:
		return "null"
	case kindInt, kindBig:
		return "integer"
	case kindFloat:
		return "float"
	case kindText, kindDate, kindUUID:
		return "text"
	case kindBool:
		return "bool"
	case kindList:
		return "list"
	case kindBytes:
		return "bytes"
	case kindMixed:
		return "mixed values"
	}
	return "object"
}

func (b *builder) mismatch(value string, t reflect.Type) {
	fail(&UnmarshalTypeError{Value: value, Type: t, Field: strings.Join(b.path, ".")})
}

func (b *builder) rejected(err error) {
	if len(b.path) == 0 {
		fail(err)
	}
	fail(&fieldError{strings.Join(b.path, "."), err})
}

type fieldError struct {
	field string
	err   error
}

func (e *fieldError) Error() string {
	return "rojson: field " + e.field + ": " + e.err.Error()
}

func (e *fieldError) Unwrap() error {
	return e.err
}

func clearNull(v reflect.Value) {
	switch v.Kind() {
	case reflect.Interface, reflect.Pointer, reflect.Map, reflect.Slice:
		v.SetZero()
	}
}

func (b *builder) assign(c *column, to cells) {
	if c.kind == kindNull {
		for i := range to.n {
			clearNull(to.at(i))
		}
		return
	}
	if c.nulls != nil {
		for i, null := range c.nulls {
			if null {
				clearNull(to.at(i))
			}
		}
		b.quota.spendMemory(int64(c.n), valueCost)
		to = to.without(c.nulls)
	}
	if to.n == 0 {
		return
	}
	info := infoOf(to.typ)
	switch info.decode {
	case classInterface:
		b.interfaces(c, to)
		return
	case classPointer:
		b.pointers(c, to)
		return
	case classCustom:
		for i, x := range b.present(c) {
			if err := to.at(i).Addr().Interface().(Unmarshaler).UnmarshalROJSON(x); err != nil {
				b.rejected(err)
			}
		}
		return
	case classJSON:
		b.throughJSON(c, to)
		return
	}
	switch c.kind {
	case kindMixed:
		b.mixed(c, to)
		return
	case kindRecords:
		for i, part := range c.nested.parts {
			b.assign(part, listed(to.typ, []reflect.Value{to.at(i)}))
		}
		return
	}
	switch info.decode {
	case classStruct:
		b.structs(c, to, info)
	case classMap:
		b.mapsInto(c, to)
	case classSlice, classArray:
		b.lists(c, to)
	case classBytes, classByteArray:
		b.bytes(c, to)
	default:
		b.scalars(c, to, info.decode)
	}
}

func (b *builder) interfaces(c *column, to cells) {
	if to.typ.NumMethod() != 0 {
		b.mismatch(c.describe(), to.typ)
	}
	b.quota.spendMemory(int64(c.n), cellCost)
	for i, x := range b.present(c) {
		if x == nil {
			to.at(i).SetZero()
		} else {
			to.at(i).Set(reflect.ValueOf(x))
		}
	}
}

func (b *builder) pointers(c *column, to cells) {
	elem := to.typ.Elem()
	b.quota.spendMemory(int64(to.n), int64(elem.Size())+valueCost)
	fresh := reflect.MakeSlice(reflect.SliceOf(elem), to.n, to.n)
	rows := make([]reflect.Value, to.n)
	for i := range rows {
		p := to.at(i)
		if p.IsNil() {
			p.Set(fresh.Index(i).Addr())
		}
		rows[i] = p.Elem()
	}
	inner := *c
	inner.nulls = nil
	b.assign(&inner, listed(elem, rows))
}

func (b *builder) throughJSON(c *column, to cells) {
	for i, x := range b.present(c) {
		text, err := json.Marshal(x)
		if err == nil {
			b.spendCopy(c, len(text))
			err = to.at(i).Addr().Interface().(json.Unmarshaler).UnmarshalJSON(text)
		}
		if err != nil {
			b.rejected(err)
		}
	}
}

func (b *builder) mixed(c *column, to cells) {
	b.quota.spendMemory(int64(c.n), valueCost)
	rows := make([][]reflect.Value, len(c.nested.parts))
	for i, t := range c.nested.tags {
		rows[t] = append(rows[t], to.at(i))
	}
	for i, part := range c.nested.parts {
		if len(rows[i]) > 0 {
			b.assign(part, listed(to.typ, rows[i]))
		}
	}
}

func (b *builder) into(name string, c *column, to cells) {
	b.path = append(b.path, name)
	b.assign(c, to)
	b.path = b.path[:len(b.path)-1]
}

func (b *builder) fieldCells(f *structField, to *cells) cells {
	if len(f.path) == 1 {
		return to.child(f.path[0], f.typ)
	}
	rows := make([]reflect.Value, to.n)
	for i := range rows {
		rows[i] = f.allocate(to.at(i))
	}
	return listed(f.typ, rows)
}

func (b *builder) unknownField(name string) {
	if b.strict {
		b.path = append(b.path, clip(name))
		b.rejected(errUnknownField)
	}
}

var errUnknownField = errors.New("unknown field")

func (b *builder) structs(c *column, to cells, info *typeInfo) {
	switch c.kind {
	case kindObject:
		b.quota.spendMemory(int64(to.n), valueCost)
		to = to.direct()
		for i := range c.nested.fields {
			f := &c.nested.fields[i]
			k, ok := info.indexes[f.name]
			if !ok {
				b.unknownField(f.name)
				continue
			}
			target := to
			if f.absent != nil {
				b.quota.spendMemory(int64(f.values.rows()), valueCost)
				target = to.without(f.absent)
			}
			if target.n > 0 {
				b.into(f.name, f.values, b.fieldCells(&info.fields[k], &target))
			}
		}
	case kindMap:
		b.structsFromMaps(c, to, info)
	default:
		b.mismatch(c.describe(), to.typ)
	}
}

func (b *builder) structsFromMaps(c *column, to cells, info *typeInfo) {
	keys := c.nested.keys
	b.quota.spendMemory(int64(len(c.index)), valueCost)
	targets := make([]int, len(keys))
	for id, name := range keys {
		targets[id] = -1
		if c.nested.hidden != nil && c.nested.hidden[id] {
			continue
		}
		if k, ok := info.indexes[name]; ok {
			targets[id] = k
		} else {
			b.unknownField(name)
		}
	}
	rows := make([][]reflect.Value, len(keys))
	positions := make([][]int32, len(keys))
	k := 0
	for row, size := range c.sizes {
		if size == 0 {
			continue
		}
		v := to.at(row)
		for _, id := range c.index[k : k+size] {
			if targets[id] >= 0 {
				rows[id] = append(rows[id], v)
				positions[id] = append(positions[id], int32(k))
			}
			k++
		}
	}
	for id, target := range targets {
		if len(rows[id]) > 0 {
			holders := listed(to.typ, rows[id])
			b.into(keys[id], c.items.pick(positions[id]), b.fieldCells(&info.fields[target], &holders))
		}
	}
}

func (b *builder) key(name string, t reflect.Type) reflect.Value {
	k := reflect.New(t).Elem()
	if u, ok := k.Addr().Interface().(encoding.TextUnmarshaler); ok {
		if err := u.UnmarshalText([]byte(name)); err != nil {
			b.rejected(err)
		}
		return k
	}
	switch baseClass(t) {
	case classString:
		k.SetString(name)
		return k
	case classInt:
		if x, err := strconv.ParseInt(name, 10, 64); err == nil && !k.OverflowInt(x) && strconv.FormatInt(x, 10) == name {
			k.SetInt(x)
			return k
		}
	case classUint:
		if x, err := strconv.ParseUint(name, 10, 64); err == nil && !k.OverflowUint(x) && strconv.FormatUint(x, 10) == name {
			k.SetUint(x)
			return k
		}
	case classInterface:
		if t.NumMethod() == 0 {
			k.Set(reflect.ValueOf(name))
			return k
		}
	}
	b.mismatch("field name", t)
	return k
}

func (b *builder) keys(names []string, hidden []bool, t reflect.Type) []reflect.Value {
	out := make([]reflect.Value, len(names))
	taken := make(map[any]struct{}, len(names))
	for i, name := range names {
		if hidden != nil && hidden[i] {
			continue
		}
		out[i] = b.key(name, t)
		k := out[i].Interface()
		if _, twice := taken[k]; twice {
			b.mismatch("different field names with the same key", t)
		}
		taken[k] = struct{}{}
	}
	return out
}

func (b *builder) mapsInto(c *column, to cells) {
	if c.kind != kindObject && c.kind != kindMap {
		b.mismatch(c.describe(), to.typ)
	}
	keyType, elem := to.typ.Key(), to.typ.Elem()
	if to.typ == anyMapType {
		for i, x := range b.present(c) {
			v := to.at(i)
			if v.IsNil() {
				v.Set(reflect.ValueOf(x))
				continue
			}
			m := v.Interface().(map[string]any)
			for name, y := range x.(map[string]any) {
				m[name] = y
			}
		}
		return
	}
	cost := entryCost + int64(elem.Size()) + int64(keyType.Size())
	b.quota.spendMemory(int64(c.n), mapCost)
	rows := make([]reflect.Value, c.n)
	for i := range rows {
		rows[i] = to.at(i)
		if rows[i].IsNil() {
			rows[i].Set(reflect.MakeMap(to.typ))
		}
	}
	store := func(names string, values *column) reflect.Value {
		n := values.rows()
		b.quota.spendMemory(int64(n), cost+int64(len(names)))
		fresh := reflect.MakeSlice(reflect.SliceOf(elem), n, n)
		if n > 0 {
			b.into(clip(names), values, contiguous(elem, fresh))
		}
		return fresh
	}
	if c.kind == kindObject {
		fields := c.nested.fields
		names := make([]string, len(fields))
		for i := range fields {
			names[i] = fields[i].name
		}
		keys := b.keys(names, nil, keyType)
		for i := range fields {
			f, key := &fields[i], keys[i]
			fresh := store(f.name, f.values)
			k := 0
			for row, m := range rows {
				if f.absent == nil || !f.absent[row] {
					m.SetMapIndex(key, fresh.Index(k))
					k++
				}
			}
		}
		return
	}
	keys := b.keys(c.nested.keys, c.nested.hidden, keyType)
	fresh := store("", c.items)
	k := 0
	for row, size := range c.sizes {
		for _, id := range c.index[k : k+size] {
			if keys[id].IsValid() {
				b.quota.spendMemory(1, int64(len(c.nested.keys[id])))
				rows[row].SetMapIndex(keys[id], fresh.Index(k))
			}
			k++
		}
	}
}

func (b *builder) lists(c *column, to cells) {
	if c.kind != kindList {
		b.mismatch(c.describe(), to.typ)
	}
	elem := to.typ.Elem()
	total := c.items.rows()
	if to.typ == anySliceType {
		items := b.values(c.items)
		start := 0
		for i, size := range c.sizes {
			end := start + size
			to.at(i).Set(reflect.ValueOf(items[start:end:end]))
			start = end
		}
		return
	}
	b.quota.spendMemory(int64(total), int64(elem.Size())+valueCost)
	fresh := reflect.MakeSlice(reflect.SliceOf(elem), total, total)
	b.assign(c.items, contiguous(elem, fresh))
	start := 0
	for i, size := range c.sizes {
		end := start + size
		v := to.at(i)
		if to.typ.Kind() == reflect.Array {
			v.SetZero()
			reflect.Copy(v, fresh.Slice(start, end))
		} else {
			v.Set(fresh.Slice3(start, end, end))
		}
		start = end
	}
}

func (b *builder) bytes(c *column, to cells) {
	if c.kind == kindList {
		b.lists(c, to)
		return
	}
	if c.kind != kindBytes {
		b.mismatch(c.describe(), to.typ)
	}
	array := to.typ.Kind() == reflect.Array
	for i := range to.n {
		blob := c.blobs[c.slot(i)]
		v := to.at(i)
		if !array {
			v.SetBytes(blob)
			continue
		}
		if len(blob) != to.typ.Len() {
			b.mismatch(strconv.Itoa(len(blob))+" bytes", to.typ)
		}
		copy(v.Bytes(), blob)
	}
}

func (b *builder) scalars(c *column, to cells, want class) {
	switch want {
	case classText:
		b.texts(c, to)
		return
	case classTime:
		b.times(c, to)
		return
	case classBig:
		b.bigs(c, to)
		return
	case classNumber:
		b.numbers(c, to)
		return
	}
	switch {
	case c.kind == kindBool && want == classBool:
		for i := range to.n {
			to.at(i).SetBool(c.bools[i])
		}
	case want == classString && (c.kind == kindText || c.kind == kindUUID || c.kind == kindDate):
		texts := b.textsOf(c)
		for i := range to.n {
			to.at(i).SetString(texts[c.slot(i)])
		}
	case c.kind == kindInt && want == classInt:
		narrow := to.typ.Size() < 8
		for i := range to.n {
			x := c.ints[c.slot(i)]
			v := to.at(i)
			if narrow && v.OverflowInt(x) {
				b.mismatch("integer "+strconv.FormatInt(x, 10), to.typ)
			}
			v.SetInt(x)
		}
	case c.kind == kindInt && want == classUint:
		for i := range to.n {
			x := c.ints[c.slot(i)]
			v := to.at(i)
			if x < 0 || v.OverflowUint(uint64(x)) {
				b.mismatch("integer "+strconv.FormatInt(x, 10), to.typ)
			}
			v.SetUint(uint64(x))
		}
	case c.kind == kindInt && want == classFloat:
		limit := int64(maxExact + 1)
		if to.typ.Size() == 4 {
			limit = 1 << 24
		}
		for i := range to.n {
			x := c.ints[c.slot(i)]
			if x > limit || x < -limit {
				b.mismatch("integer "+strconv.FormatInt(x, 10), to.typ)
			}
			to.at(i).SetFloat(float64(x))
		}
	case c.kind == kindBig && (want == classInt || want == classUint):
		for i := range to.n {
			b.narrowBig(c.texts[c.slot(i)], to.at(i), want)
		}
	case c.kind == kindFloat && want == classFloat:
		single := to.typ.Size() == 4
		for i := range to.n {
			x := c.floats[c.slot(i)]
			if single && math.Abs(x) > math.MaxFloat32 && !math.IsInf(x, 0) {
				b.mismatch("float "+strconv.FormatFloat(x, 'g', -1, 64), to.typ)
			}
			to.at(i).SetFloat(x)
		}
	case want == classUnsupported:
		fail(&UnsupportedTypeError{to.typ})
	default:
		b.mismatch(c.describe(), to.typ)
	}
}

func (b *builder) narrowBig(s string, v reflect.Value, want class) {
	if want == classInt {
		if x, err := strconv.ParseInt(s, 10, 64); err == nil && !v.OverflowInt(x) {
			v.SetInt(x)
			return
		}
	} else if x, err := strconv.ParseUint(s, 10, 64); err == nil && !v.OverflowUint(x) {
		v.SetUint(x)
		return
	}
	b.mismatch("integer "+clip(s), v.Type())
}

func (b *builder) texts(c *column, to cells) {
	if c.kind != kindText && c.kind != kindUUID && c.kind != kindDate {
		b.mismatch(c.describe(), to.typ)
	}
	texts := b.textsOf(c)
	for i := range to.n {
		s := texts[c.slot(i)]
		b.spendCopy(c, len(s))
		if err := to.at(i).Addr().Interface().(encoding.TextUnmarshaler).UnmarshalText([]byte(s)); err != nil {
			b.rejected(err)
		}
	}
}

func (b *builder) times(c *column, to cells) {
	set := func(v reflect.Value, t time.Time) {
		*v.Addr().Interface().(*time.Time) = t
	}
	switch c.kind {
	case kindDate:
		loc, offset, ok := c.layout.location()
		if !ok {
			b.mismatch("text with zone "+c.layout.zone, to.typ)
		}
		for i := range to.n {
			set(to.at(i), c.layout.time(c.ints[c.slot(i)], loc, offset))
		}
	case kindText:
		for i := range to.n {
			s := c.texts[c.slot(i)]
			t, ok := parseTime(s)
			if !ok {
				b.mismatch("text "+strconv.Quote(clip(s)), to.typ)
			}
			set(to.at(i), t)
		}
	default:
		b.mismatch(c.describe(), to.typ)
	}
}

func (b *builder) bigs(c *column, to cells) {
	if c.kind != kindInt && c.kind != kindBig {
		b.mismatch(c.describe(), to.typ)
	}
	for i := range to.n {
		z := to.at(i).Addr().Interface().(*big.Int)
		if c.kind == kindInt {
			z.SetInt64(c.ints[c.slot(i)])
			continue
		}
		s := c.texts[c.slot(i)]
		b.spendCopy(c, len(s))
		z.SetString(s, 10)
	}
}

func (b *builder) numbers(c *column, to cells) {
	for i := range to.n {
		v := to.at(i)
		switch c.kind {
		case kindInt:
			v.SetString(strconv.FormatInt(c.ints[c.slot(i)], 10))
		case kindBig:
			v.SetString(c.texts[c.slot(i)])
		case kindFloat:
			x := c.floats[c.slot(i)]
			if math.IsNaN(x) || math.IsInf(x, 0) {
				b.mismatch("float "+strconv.FormatFloat(x, 'g', -1, 64), to.typ)
			}
			s := strconv.FormatFloat(x, 'g', -1, 64)
			if !strings.ContainsAny(s, ".e") {
				s += ".0"
			}
			v.SetString(s)
		default:
			b.mismatch(c.describe(), to.typ)
		}
	}
}
