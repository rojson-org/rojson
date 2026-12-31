package rojson

import (
	"bytes"
	"encoding"
	"encoding/json"
	"math"
	"math/big"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	maxHops     = 1000
	mapFrom     = 32
	manyFields  = 1024
	fewRecords  = 16
	lookupSlack = 8
)

type gatherer struct {
	hops int
}

func (g *gatherer) enter() {
	if g.hops++; g.hops > maxHops {
		unsupported("cyclic pointers")
	}
}

func checkDepth(depth int) {
	if depth > maxDepth {
		unsupported("more than 128 levels")
	}
}

func nullColumn(n int) *column {
	return &column{kind: kindNull, n: n}
}

func (g *gatherer) typed(c cells, depth int) *column {
	checkDepth(depth)
	if c.n == 0 {
		return nullColumn(0)
	}
	info := infoOf(c.typ)
	switch info.encode {
	case classInterface:
		v := make([]any, c.n)
		for i := range v {
			if x := c.at(i); !x.IsNil() {
				v[i] = x.Elem().Interface()
			}
		}
		return g.dynamic(v, depth)
	case classPointer, classMap, classSlice, classBytes:
		return g.nullable(c, info.encode, depth)
	}
	return g.present(c, info, depth)
}

func (g *gatherer) nullable(c cells, k class, depth int) *column {
	var nulls []bool
	count := 0
	for i := range c.n {
		if c.at(i).IsNil() {
			if nulls == nil {
				nulls = make([]bool, c.n)
			}
			nulls[i] = true
			count++
		}
	}
	if count == c.n {
		return nullColumn(c.n)
	}
	if nulls != nil {
		c = c.without(nulls)
	}
	var out *column
	if k == classPointer {
		g.enter()
		rows := make([]reflect.Value, c.n)
		for i := range rows {
			rows[i] = c.at(i).Elem()
		}
		out = g.typed(listed(c.typ.Elem(), rows), depth)
		g.hops--
	} else {
		out = g.present(c, infoOf(c.typ), depth)
	}
	return withNulls(out, nulls)
}

func withNulls(c *column, nulls []bool) *column {
	if nulls == nil {
		return c
	}
	if c.kind == kindNull {
		return nullColumn(len(nulls))
	}
	if c.nulls != nil {
		i := 0
		for row, null := range nulls {
			if !null {
				nulls[row] = c.nulls[i]
				i++
			}
		}
	}
	c.nulls = nulls
	return c
}

func (g *gatherer) present(c cells, info *typeInfo, depth int) *column {
	n := c.n
	switch info.encode {
	case classCustom, classJSON:
		v := make([]any, n)
		for i := range v {
			v[i] = g.represent(c.at(i), info.encode)
		}
		g.enter()
		defer func() { g.hops-- }()
		return g.dynamic(v, depth)
	case classText:
		texts := make([]string, n)
		for i := range texts {
			texts[i] = marshalText(c.at(i))
		}
		return &column{kind: kindText, n: n, texts: texts}
	case classTime:
		v := make([]time.Time, n)
		for i := range v {
			v[i] = c.at(i).Interface().(time.Time)
		}
		return timeColumn(v)
	case classBig:
		v := make([]any, n)
		for i := range v {
			v[i] = interfaceOf(c.at(i), nil)
		}
		return integers(v)
	case classNumber:
		v := make([]any, n)
		for i := range v {
			v[i] = number(c.at(i).String())
		}
		return g.dynamic(v, depth)
	case classBool:
		bools := make([]bool, n)
		for i := range bools {
			bools[i] = c.at(i).Bool()
		}
		return &column{kind: kindBool, n: n, bools: bools}
	case classInt:
		ints := make([]int64, n)
		for i := range ints {
			ints[i] = c.at(i).Int()
		}
		return &column{kind: kindInt, n: n, ints: ints}
	case classUint:
		ints := make([]int64, n)
		for i := range ints {
			x := c.at(i).Uint()
			if x > math.MaxInt64 {
				texts := make([]string, n)
				for j := range texts {
					texts[j] = strconv.FormatUint(c.at(j).Uint(), 10)
				}
				return &column{kind: kindBig, n: n, texts: texts}
			}
			ints[i] = int64(x)
		}
		return &column{kind: kindInt, n: n, ints: ints}
	case classFloat:
		floats := make([]float64, n)
		for i := range floats {
			floats[i] = c.at(i).Float()
		}
		return &column{kind: kindFloat, n: n, floats: floats}
	case classString:
		texts := make([]string, n)
		for i := range texts {
			texts[i] = c.at(i).String()
		}
		return &column{kind: kindText, n: n, texts: texts}
	case classBytes:
		blobs := make([][]byte, n)
		for i := range blobs {
			blobs[i] = c.at(i).Bytes()
		}
		return &column{kind: kindBytes, n: n, blobs: blobs}
	case classByteArray:
		blobs := make([][]byte, n)
		for i := range blobs {
			v := c.at(i)
			if !v.CanAddr() {
				p := reflect.New(v.Type()).Elem()
				p.Set(v)
				v = p
			}
			blobs[i] = v.Bytes()
		}
		return &column{kind: kindBytes, n: n, blobs: blobs}
	case classSlice, classArray:
		return g.list(c, depth)
	case classStruct:
		return g.structs(c, info, depth)
	case classMap:
		return g.maps(c, depth)
	}
	fail(&UnsupportedTypeError{c.typ})
	return nil
}

func (g *gatherer) represent(v reflect.Value, k class) any {
	if k == classCustom {
		out, err := interfaceOf(v, marshalerType).(Marshaler).MarshalROJSON()
		if err != nil {
			fail(err)
		}
		return out
	}
	text, err := interfaceOf(v, jsonMarshalerType).(json.Marshaler).MarshalJSON()
	if err != nil {
		fail(err)
	}
	var out any
	d := json.NewDecoder(bytes.NewReader(text))
	d.UseNumber()
	if err := d.Decode(&out); err != nil {
		fail(err)
	}
	return out
}

func marshalText(v reflect.Value) string {
	b, err := interfaceOf(v, textMarshalerType).(encoding.TextMarshaler).MarshalText()
	if err != nil {
		fail(err)
	}
	return string(b)
}

func number(s string) any {
	if !json.Valid([]byte(s)) {
		unsupported("invalid json.Number " + strconv.Quote(clip(s)))
	}
	if !strings.ContainsAny(s, ".eE") {
		if x, err := strconv.ParseInt(s, 10, 64); err == nil {
			return x
		}
		if len(s) <= maxDigits && validBig(s) {
			x, _ := new(big.Int).SetString(s, 10)
			return x
		}
		unsupported("json.Number with more than 4300 digits")
	}
	x, err := strconv.ParseFloat(s, 64)
	if err != nil {
		unsupported("json.Number out of range")
	}
	return x
}

func validBig(s string) bool {
	if s == "0" {
		return true
	}
	if strings.HasPrefix(s, "-") {
		s = s[1:]
	}
	if s == "" || s[0] < '1' || s[0] > '9' {
		return false
	}
	for i := 1; i < len(s); i++ {
		if s[i]-'0' > 9 {
			return false
		}
	}
	return true
}

func integers(v []any) *column {
	ints := make([]int64, len(v))
	for i, x := range v {
		switch x := x.(type) {
		case int64:
			ints[i] = x
			continue
		case *big.Int:
			if x.IsInt64() {
				ints[i] = x.Int64()
				continue
			}
		}
		texts := make([]string, len(v))
		for j, y := range v {
			if b, ok := y.(*big.Int); ok {
				if b.BitLen() > 4*maxDigits {
					unsupported("integer with more than 4300 digits")
				}
				texts[j] = b.String()
			} else {
				texts[j] = strconv.FormatInt(y.(int64), 10)
			}
			if len(texts[j]) > maxDigits {
				unsupported("integer with more than 4300 digits")
			}
		}
		return &column{kind: kindBig, n: len(v), texts: texts}
	}
	return &column{kind: kindInt, n: len(v), ints: ints}
}

func (g *gatherer) list(c cells, depth int) *column {
	sizes := make([]int, c.n)
	total := 0
	for i := range sizes {
		sizes[i] = c.at(i).Len()
		total += sizes[i]
	}
	out := &column{kind: kindList, n: c.n, sizes: sizes}
	elem := c.typ.Elem()
	switch {
	case c.typ == anySliceType:
		items := make([]any, 0, total)
		for i := range c.n {
			items = append(items, c.at(i).Interface().([]any)...)
		}
		out.items = g.dynamic(items, depth+1)
	case c.n == 1:
		out.items = g.typed(contiguous(elem, c.at(0)), depth+1)
	default:
		rows := make([]reflect.Value, 0, total)
		for i := range c.n {
			v := c.at(i)
			for k := range sizes[i] {
				rows = append(rows, v.Index(k))
			}
		}
		out.items = g.typed(listed(elem, rows), depth+1)
	}
	return out
}

func (g *gatherer) structs(c cells, info *typeInfo, depth int) *column {
	n := c.n
	c = c.direct()
	type source struct {
		cells  cells
		absent []bool
	}
	sources := make([]source, len(info.fields))
	names, total := 0, 0
	control := false
	for k := range info.fields {
		f := &info.fields[k]
		s := &sources[k]
		if len(f.path) == 1 {
			s.cells = c.child(f.path[0], f.typ)
			if f.omitEmpty || f.omitZero {
				for i := range n {
					if f.absent(s.cells.at(i)) {
						if s.absent == nil {
							s.absent = make([]bool, n)
						}
						s.absent[i] = true
					}
				}
				if s.absent != nil {
					s.cells = s.cells.without(s.absent)
				}
			}
		} else {
			rows := make([]reflect.Value, 0, n)
			for i := range n {
				if v, ok := f.in(c.at(i)); ok {
					rows = append(rows, v)
				} else {
					if s.absent == nil {
						s.absent = make([]bool, n)
					}
					s.absent[i] = true
				}
			}
			s.cells = listed(f.typ, rows)
		}
		if s.cells.n > 0 {
			names++
			total += s.cells.n
			control = control || hasControl(f.name)
		}
	}
	if (n == 1 && control) || (names > mapFrom && (names*n > 8*total || total < 4*names)) {
		rows := make([]map[string]any, n)
		for i := range rows {
			rows[i] = structMap(c.at(i), info)
		}
		return gatherMaps(rows, depth, g.dynamic)
	}
	if n > 1 && sparse(names, n, total) && !control {
		parts := make([]*column, n)
		for i := range parts {
			parts[i] = g.structRecord(c.at(i), info, depth)
		}
		return &column{kind: kindRecords, n: n, nested: &nested{parts: parts}}
	}
	fields := make([]field, 0, names)
	for k, s := range sources {
		if s.cells.n > 0 {
			fields = append(fields, field{info.fields[k].name, s.absent, g.typed(s.cells, depth+1)})
		}
	}
	return &column{kind: kindObject, n: n, nested: &nested{fields: fields}}
}

func (g *gatherer) structRecord(v reflect.Value, info *typeInfo, depth int) *column {
	var fields []field
	for k := range info.fields {
		f := &info.fields[k]
		if x, ok := f.in(v); ok {
			fields = append(fields, field{name: f.name, values: g.typed(listed(f.typ, []reflect.Value{x}), depth+1)})
		}
	}
	return &column{kind: kindObject, n: 1, nested: &nested{fields: fields}}
}

func sparse(names, n, total int) bool {
	return n <= fewRecords && total > 0 && names*n >= 2*total
}

func hasControl(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 {
			return true
		}
	}
	return false
}

func structMap(v reflect.Value, info *typeInfo) map[string]any {
	m := make(map[string]any, len(info.fields))
	for k := range info.fields {
		if x, ok := info.fields[k].in(v); ok {
			m[info.fields[k].name] = x.Interface()
		}
	}
	return m
}

func (g *gatherer) maps(c cells, depth int) *column {
	if c.typ == anyMapType {
		rows := make([]map[string]any, c.n)
		for i := range rows {
			rows[i] = c.at(i).Interface().(map[string]any)
		}
		return gatherMaps(rows, depth, g.dynamic)
	}
	rows := make([]map[string]reflect.Value, c.n)
	for i := range rows {
		rows[i] = namedValues(c.at(i))
	}
	return gatherMaps(rows, depth, func(v []reflect.Value, depth int) *column {
		return g.typed(listed(c.typ.Elem(), v), depth)
	})
}

func namedValues(v reflect.Value) map[string]reflect.Value {
	m := make(map[string]reflect.Value, v.Len())
	for it := v.MapRange(); it.Next(); {
		name := keyName(it.Key())
		if _, twice := m[name]; twice {
			unsupported("map keys with the same text " + strconv.Quote(name))
		}
		m[name] = it.Value()
	}
	return m
}

func keyName(k reflect.Value) string {
	if k.Kind() == reflect.Interface {
		if k.IsNil() {
			unsupported("nil map key")
		}
		k = k.Elem()
	}
	if k.Kind() == reflect.String {
		return k.String()
	}
	if k.Type().Implements(textMarshalerType) {
		if k.Kind() == reflect.Pointer && k.IsNil() {
			return ""
		}
		return marshalText(k)
	}
	switch baseClass(k.Type()) {
	case classInt:
		return strconv.FormatInt(k.Int(), 10)
	case classUint:
		return strconv.FormatUint(k.Uint(), 10)
	}
	fail(&UnsupportedTypeError{k.Type()})
	return ""
}

type mapField[V any] struct {
	name   string
	values []V
	at     []int32
}

func (f *mapField[V]) add(row int, v V) {
	if f.at == nil && len(f.values) != row {
		f.at = make([]int32, len(f.values), len(f.values)+4)
		for i := range f.at {
			f.at[i] = int32(i)
		}
	}
	if f.at != nil {
		f.at = append(f.at, int32(row))
	}
	f.values = append(f.values, v)
}

func (f *mapField[V]) absent(n int) []bool {
	if len(f.values) == n {
		return nil
	}
	out := make([]bool, n)
	if f.at == nil {
		for i := len(f.values); i < n; i++ {
			out[i] = true
		}
		return out
	}
	for i := range out {
		out[i] = true
	}
	for _, i := range f.at {
		out[i] = false
	}
	return out
}

func gatherMaps[V any](rows []map[string]V, depth int, child func([]V, int) *column) *column {
	n := len(rows)
	var fields []mapField[V]
	index := map[string]int{}
	total := 0
	control := false
	var fresh []string
	for row, m := range rows {
		total += len(m)
		fresh = fresh[:0]
		if len(fields) <= 2*len(m)+lookupSlack {
			found := 0
			for i := range fields {
				f := &fields[i]
				if v, ok := m[f.name]; ok {
					f.add(row, v)
					found++
				}
			}
			if found < len(m) {
				for name := range m {
					if _, ok := index[name]; !ok {
						fresh = append(fresh, name)
					}
				}
			}
		} else {
			for name, v := range m {
				if i, ok := index[name]; ok {
					fields[i].add(row, v)
				} else {
					fresh = append(fresh, name)
				}
			}
		}
		slices.Sort(fresh)
		for _, name := range fresh {
			index[name] = len(fields)
			control = control || hasControl(name)
			f := mapField[V]{name: name}
			switch {
			case row > 0:
				f.at = make([]int32, 0, 4)
			case len(fresh) <= 256:
				f.values = make([]V, 0, n)
			}
			f.add(row, m[name])
			fields = append(fields, f)
		}
	}
	if (n == 1 && control) || preferMap(fields, n, total) {
		return mapColumn(rows, total, depth, child)
	}
	if n > 1 && sparse(len(fields), n, total) && !control {
		parts := make([]*column, n)
		for i := range parts {
			parts[i] = recordOf(rows[i], depth, child)
		}
		return &column{kind: kindRecords, n: n, nested: &nested{parts: parts}}
	}
	out := make([]field, len(fields))
	for i := range fields {
		f := &fields[i]
		out[i] = field{f.name, f.absent(n), child(f.values, depth+1)}
	}
	slices.SortStableFunc(out, func(a, b field) int { return a.values.family() - b.values.family() })
	return &column{kind: kindObject, n: n, nested: &nested{fields: out}}
}

func (c *column) family() int {
	switch c.kind {
	case kindFloat:
		return 1
	case kindText, kindDate, kindUUID:
		return 2
	case kindList, kindObject, kindMap, kindMixed, kindRecords:
		return 3
	case kindBytes:
		return 4
	}
	return 0
}

func recordOf[V any](m map[string]V, depth int, child func([]V, int) *column) *column {
	names := make([]string, 0, len(m))
	for name := range m {
		names = append(names, name)
	}
	slices.Sort(names)
	fields := make([]field, len(names))
	for i, name := range names {
		fields[i] = field{name: name, values: child([]V{m[name]}, depth+1)}
	}
	return &column{kind: kindObject, n: 1, nested: &nested{fields: fields}}
}

func preferMap[V any](fields []mapField[V], n, total int) bool {
	k := len(fields)
	if k <= mapFrom {
		return false
	}
	if int64(k)*int64(n) > 8*int64(total) {
		return true
	}
	if total >= 4*k {
		return false
	}
	if k > manyFields {
		return true
	}
	first := classUnsupported
	for i := range fields {
		for _, v := range fields[i].values {
			x, dynamic := any(v).(any)
			if !dynamic {
				continue
			}
			if r, ok := x.(reflect.Value); ok {
				if r.Kind() != reflect.Interface {
					return true
				}
				if r.IsNil() {
					continue
				}
				x = r.Elem().Interface()
			}
			c := dynamicClass(x)
			if c == classUnsupported {
				continue
			}
			if first == classUnsupported {
				first = c
			} else if first != c {
				return false
			}
		}
	}
	return true
}

func mapColumn[V any](rows []map[string]V, total, depth int, child func([]V, int) *column) *column {
	sizes := make([]int, len(rows))
	names := make([]string, 0, total)
	values := make([]V, 0, total)
	for i, m := range rows {
		sizes[i] = len(m)
		start := len(names)
		for name := range m {
			names = append(names, name)
		}
		slices.Sort(names[start:])
		for _, name := range names[start:] {
			values = append(values, m[name])
		}
	}
	return &column{kind: kindMap, n: len(rows), sizes: sizes, texts: names, items: child(values, depth+1)}
}

func dynamicClass(x any) class {
	switch x.(type) {
	case nil:
		return classUnsupported
	case string:
		return classString
	case int64, *big.Int:
		return classInt
	case float64:
		return classFloat
	case bool:
		return classBool
	case []byte:
		return classBytes
	case map[string]any:
		return classMap
	case []any:
		return classSlice
	}
	t := reflect.TypeOf(x)
	for t.Kind() == reflect.Pointer {
		t = t.Elem()
	}
	switch k := infoOf(t).encode; k {
	case classUint, classBig, classNumber:
		return classInt
	case classText, classTime:
		return classString
	case classByteArray:
		return classBytes
	case classStruct:
		return classMap
	case classArray:
		return classSlice
	default:
		return k
	}
}

func collect[T any](v []any) []T {
	out := make([]T, len(v))
	for i, x := range v {
		y, ok := x.(T)
		if !ok {
			return nil
		}
		out[i] = y
	}
	return out
}

func (g *gatherer) dynamic(v []any, depth int) *column {
	checkDepth(depth)
	count := 0
	for _, x := range v {
		if x == nil {
			count++
		}
	}
	if count == len(v) {
		return nullColumn(len(v))
	}
	var nulls []bool
	if count > 0 {
		nulls = make([]bool, len(v))
		kept := make([]any, 0, len(v)-count)
		for i, x := range v {
			if x == nil {
				nulls[i] = true
			} else {
				kept = append(kept, x)
			}
		}
		v = kept
	}
	if c := g.uniform(v, depth); c != nil {
		return withNulls(c, nulls)
	}
	return withNulls(g.diverse(v, depth), nulls)
}

func (g *gatherer) uniform(v []any, depth int) *column {
	n := len(v)
	switch x := v[0].(type) {
	case string:
		if texts := collect[string](v); texts != nil {
			return &column{kind: kindText, n: n, texts: texts}
		}
		return nil
	case int64:
		if ints := collect[int64](v); ints != nil {
			return &column{kind: kindInt, n: n, ints: ints}
		}
		return nil
	case float64:
		if floats := collect[float64](v); floats != nil {
			return &column{kind: kindFloat, n: n, floats: floats}
		}
		return nil
	case bool:
		if bools := collect[bool](v); bools != nil {
			return &column{kind: kindBool, n: n, bools: bools}
		}
		return nil
	case map[string]any:
		if x == nil {
			break
		}
		rows := collect[map[string]any](v)
		if rows == nil {
			return nil
		}
		for _, m := range rows {
			if m == nil {
				return nil
			}
		}
		return gatherMaps(rows, depth, g.dynamic)
	}
	t := reflect.TypeOf(v[0])
	for _, x := range v {
		if reflect.TypeOf(x) != t {
			return nil
		}
	}
	rows := make([]reflect.Value, n)
	for i, x := range v {
		rows[i] = reflect.ValueOf(x)
	}
	return g.typed(listed(t, rows), depth)
}

func (g *gatherer) canonical(x any) any {
	for range maxHops {
		switch y := x.(type) {
		case nil, int64, float64, string, bool:
			return x
		case time.Time:
			return timeColumn([]time.Time{y}).firstText()
		case *big.Int:
			if y == nil {
				return nil
			}
			return x
		}
		v := reflect.ValueOf(x)
		info := infoOf(v.Type())
		switch info.encode {
		case classPointer:
			if v.IsNil() {
				return nil
			}
			x = v.Elem().Interface()
		case classCustom, classJSON:
			x = g.represent(v, info.encode)
		case classText:
			return marshalText(v)
		case classBig:
			return interfaceOf(v, nil)
		case classNumber:
			return number(v.String())
		case classBool:
			return v.Bool()
		case classInt:
			return v.Int()
		case classUint:
			if u := v.Uint(); u > math.MaxInt64 {
				return new(big.Int).SetUint64(u)
			}
			return int64(v.Uint())
		case classFloat:
			return v.Float()
		case classString:
			return v.String()
		case classBytes:
			if v.IsNil() {
				return nil
			}
			return v.Bytes()
		case classByteArray:
			p := reflect.New(v.Type()).Elem()
			p.Set(v)
			return p.Bytes()
		case classMap:
			if v.IsNil() {
				return nil
			}
			if m, ok := x.(map[string]any); ok {
				return m
			}
			m := make(map[string]any, v.Len())
			for name, y := range namedValues(v) {
				m[name] = y.Interface()
			}
			return m
		case classStruct:
			return structMap(v, info)
		case classSlice, classArray:
			if info.encode == classSlice && v.IsNil() {
				return nil
			}
			if s, ok := x.([]any); ok {
				return s
			}
			s := make([]any, v.Len())
			for i := range s {
				s[i] = v.Index(i).Interface()
			}
			return s
		default:
			fail(&UnsupportedTypeError{v.Type()})
		}
	}
	unsupported("cyclic pointers")
	return nil
}

func (c *column) firstText() string {
	if c.kind == kindDate {
		return string(c.layout.append(make([]byte, 0, 40), c.ints[0]))
	}
	return c.texts[0]
}

func (g *gatherer) diverse(v []any, depth int) *column {
	var nulls []bool
	kept := make([]any, 0, len(v))
	for i, x := range v {
		if x = g.canonical(x); x != nil {
			kept = append(kept, x)
			continue
		}
		if nulls == nil {
			nulls = make([]bool, len(v))
		}
		nulls[i] = true
	}
	if len(kept) == 0 {
		return nullColumn(len(v))
	}
	var order [classArray + 1]int
	var parts [][]any
	tags := make([]uint32, len(kept))
	for i, x := range kept {
		c := dynamicClass(x)
		if order[c] == 0 {
			parts = append(parts, nil)
			order[c] = len(parts)
		}
		tags[i] = uint32(order[c] - 1)
	}
	if len(parts) == 1 {
		return withNulls(g.canonicalColumn(kept, depth), nulls)
	}
	for i, x := range kept {
		parts[tags[i]] = append(parts[tags[i]], x)
	}
	columns := make([]*column, len(parts))
	for i, part := range parts {
		checkDepth(depth + 1)
		columns[i] = g.canonicalColumn(part, depth+1)
	}
	return withNulls(&column{kind: kindMixed, n: len(kept), nested: &nested{tags: tags, parts: columns}}, nulls)
}

func (g *gatherer) canonicalColumn(v []any, depth int) *column {
	n := len(v)
	switch dynamicClass(v[0]) {
	case classInt:
		return integers(v)
	case classFloat:
		return &column{kind: kindFloat, n: n, floats: collect[float64](v)}
	case classString:
		return &column{kind: kindText, n: n, texts: collect[string](v)}
	case classBool:
		return &column{kind: kindBool, n: n, bools: collect[bool](v)}
	case classBytes:
		return &column{kind: kindBytes, n: n, blobs: collect[[]byte](v)}
	case classMap:
		return gatherMaps(collect[map[string]any](v), depth, g.dynamic)
	}
	return g.list(listed(anySliceType, valuesOf(v)), depth)
}

func valuesOf(v []any) []reflect.Value {
	rows := make([]reflect.Value, len(v))
	for i, x := range v {
		rows[i] = reflect.ValueOf(x)
	}
	return rows
}
