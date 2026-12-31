package rojson

import (
	"encoding"
	"encoding/json"
	"math/big"
	"reflect"
	"slices"
	"strings"
	"sync"
	"time"
)

// Marshaler is implemented by types that choose how they are represented. The returned value is encoded in place of the
// original one.
type Marshaler interface {
	MarshalROJSON() (any, error)
}

// Unmarshaler is implemented by types that rebuild themselves. The argument is what Unmarshal stores in an empty
// interface; it must not be modified.
type Unmarshaler interface {
	UnmarshalROJSON(value any) error
}

type class byte

const (
	classUnsupported class = iota
	classCustom
	classJSON
	classText
	classTime
	classBig
	classNumber
	classBool
	classInt
	classUint
	classFloat
	classString
	classBytes
	classByteArray
	classInterface
	classPointer
	classStruct
	classMap
	classSlice
	classArray
)

var (
	marshalerType       = reflect.TypeFor[Marshaler]()
	unmarshalerType     = reflect.TypeFor[Unmarshaler]()
	jsonMarshalerType   = reflect.TypeFor[json.Marshaler]()
	jsonUnmarshalerType = reflect.TypeFor[json.Unmarshaler]()
	textMarshalerType   = reflect.TypeFor[encoding.TextMarshaler]()
	textUnmarshalerType = reflect.TypeFor[encoding.TextUnmarshaler]()
	timeType            = reflect.TypeFor[time.Time]()
	bigType             = reflect.TypeFor[big.Int]()
	numberType          = reflect.TypeFor[json.Number]()
	anyType             = reflect.TypeFor[any]()
	stringType          = reflect.TypeFor[string]()
	anySliceType        = reflect.TypeFor[[]any]()
	anyMapType          = reflect.TypeFor[map[string]any]()
)

type typeInfo struct {
	encode  class
	decode  class
	flat    bool
	fields  []structField
	indexes map[string]int
}

type structField struct {
	name      string
	path      []int
	typ       reflect.Type
	tagged    bool
	omitEmpty bool
	omitZero  bool
	optional  bool
}

var typeCache sync.Map

func infoOf(t reflect.Type) *typeInfo {
	if x, ok := typeCache.Load(t); ok {
		return x.(*typeInfo)
	}
	info := &typeInfo{}
	base := baseClass(t)
	info.encode, info.decode = base, base
	if base == classStruct {
		info.fields = structFields(t)
		info.indexes = make(map[string]int, len(info.fields))
		for i, f := range info.fields {
			info.indexes[f.name] = i
		}
	}
	if base != classPointer && base != classInterface && base != classTime && base != classBig && base != classNumber {
		either := func(i reflect.Type) bool { return t.Implements(i) || reflect.PointerTo(t).Implements(i) }
		switch {
		case either(marshalerType):
			info.encode = classCustom
		case either(jsonMarshalerType):
			info.encode = classJSON
		case either(textMarshalerType):
			info.encode = classText
		}
		switch {
		case either(unmarshalerType):
			info.decode = classCustom
		case either(jsonUnmarshalerType):
			info.decode = classJSON
		case either(textUnmarshalerType):
			info.decode = classText
		}
	}
	info.flat = isFlat(t)
	x, _ := typeCache.LoadOrStore(t, info)
	return x.(*typeInfo)
}

func baseClass(t reflect.Type) class {
	switch t {
	case timeType:
		return classTime
	case bigType:
		return classBig
	case numberType:
		return classNumber
	}
	switch t.Kind() {
	case reflect.Bool:
		return classBool
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return classInt
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64, reflect.Uintptr:
		return classUint
	case reflect.Float32, reflect.Float64:
		return classFloat
	case reflect.String:
		return classString
	case reflect.Interface:
		return classInterface
	case reflect.Pointer:
		return classPointer
	case reflect.Struct:
		return classStruct
	case reflect.Map:
		return classMap
	case reflect.Slice:
		if plainByte(t.Elem()) {
			return classBytes
		}
		return classSlice
	case reflect.Array:
		if plainByte(t.Elem()) {
			return classByteArray
		}
		return classArray
	}
	return classUnsupported
}

func plainByte(t reflect.Type) bool {
	if t.Kind() != reflect.Uint8 {
		return false
	}
	p := reflect.PointerTo(t)
	return !p.Implements(marshalerType) && !p.Implements(jsonMarshalerType) && !p.Implements(textMarshalerType)
}

func isFlat(t reflect.Type) bool {
	if t == timeType {
		return true
	}
	switch t.Kind() {
	case reflect.Interface, reflect.Pointer, reflect.Map, reflect.Slice, reflect.Chan, reflect.Func, reflect.UnsafePointer:
		return false
	case reflect.Array:
		return isFlat(t.Elem())
	case reflect.Struct:
		for i := range t.NumField() {
			if !isFlat(t.Field(i).Type) {
				return false
			}
		}
	}
	return true
}

func parseTag(f reflect.StructField) (name string, options []string, skip bool) {
	tag, ok := f.Tag.Lookup("rojson")
	if !ok {
		tag = f.Tag.Get("json")
	}
	if tag == "-" {
		return "", nil, true
	}
	parts := strings.Split(tag, ",")
	return parts[0], parts[1:], false
}

type embedded struct {
	typ      reflect.Type
	path     []int
	optional bool
}

func structFields(t reflect.Type) []structField {
	var out []structField
	level := []embedded{{typ: t}}
	visited := map[reflect.Type]bool{}
	hidden := map[string]bool{}
	for len(level) > 0 {
		var next []embedded
		var found []structField
		for _, e := range level {
			if visited[e.typ] {
				continue
			}
			for i := range e.typ.NumField() {
				f := e.typ.Field(i)
				inner := f.Type
				if inner.Kind() == reflect.Pointer && inner.Name() == "" {
					inner = inner.Elem()
				}
				if !f.IsExported() && (!f.Anonymous || inner.Kind() != reflect.Struct) {
					continue
				}
				name, options, skip := parseTag(f)
				if skip {
					continue
				}
				path := append(slices.Clone(e.path), i)
				if f.Anonymous && name == "" && inner.Kind() == reflect.Struct {
					next = append(next, embedded{inner, path, e.optional || inner != f.Type})
					continue
				}
				if !f.IsExported() {
					continue
				}
				field := structField{
					name:      name,
					path:      path,
					typ:       f.Type,
					tagged:    name != "",
					omitEmpty: slices.Contains(options, "omitempty"),
					omitZero:  slices.Contains(options, "omitzero"),
					optional:  e.optional,
				}
				if name == "" {
					field.name = f.Name
				}
				found = append(found, field)
			}
		}
		for _, e := range level {
			visited[e.typ] = true
		}
		names := make([]string, len(found))
		for i, f := range found {
			names[i] = f.name
		}
		out = append(out, dominant(found, hidden)...)
		for _, name := range names {
			hidden[name] = true
		}
		level = next
	}
	slices.SortStableFunc(out, func(a, b structField) int { return slices.Compare(a.path, b.path) })
	return out
}

func dominant(found []structField, hidden map[string]bool) []structField {
	type rank struct{ plain, tagged int }
	count := map[string]rank{}
	for _, f := range found {
		r := count[f.name]
		if f.tagged {
			r.tagged++
		} else {
			r.plain++
		}
		count[f.name] = r
	}
	return slices.DeleteFunc(found, func(f structField) bool {
		r := count[f.name]
		return hidden[f.name] || r.tagged > 1 || (r.tagged == 1 && !f.tagged) || (r.tagged == 0 && r.plain > 1)
	})
}

func isEmpty(v reflect.Value) bool {
	switch v.Kind() {
	case reflect.Array, reflect.Map, reflect.Slice, reflect.String:
		return v.Len() == 0
	case reflect.Bool, reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64,
		reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64, reflect.Uintptr,
		reflect.Float32, reflect.Float64, reflect.Interface, reflect.Pointer:
		return v.IsZero()
	}
	return false
}

func isZero(v reflect.Value) bool {
	if x, ok := v.Interface().(interface{ IsZero() bool }); ok {
		if (v.Kind() == reflect.Pointer || v.Kind() == reflect.Interface) && v.IsNil() {
			return true
		}
		return x.IsZero()
	}
	return v.IsZero()
}

func (f *structField) absent(v reflect.Value) bool {
	return (f.omitEmpty && isEmpty(v)) || (f.omitZero && isZero(v))
}

func (f *structField) in(v reflect.Value) (reflect.Value, bool) {
	for i, k := range f.path {
		if i > 0 && v.Kind() == reflect.Pointer {
			if v.IsNil() {
				return reflect.Value{}, false
			}
			v = v.Elem()
		}
		v = v.Field(k)
	}
	return v, !f.absent(v)
}

func (f *structField) allocate(v reflect.Value) reflect.Value {
	for i, k := range f.path {
		if i > 0 && v.Kind() == reflect.Pointer {
			if v.IsNil() {
				if !v.CanSet() {
					fail(&UnmarshalTypeError{Value: "object", Type: v.Type(), Field: f.name})
				}
				v.Set(reflect.New(v.Type().Elem()))
			}
			v = v.Elem()
		}
		v = v.Field(k)
	}
	return v
}

func interfaceOf(v reflect.Value, want reflect.Type) any {
	if v.CanAddr() {
		return v.Addr().Interface()
	}
	if want != nil && v.Type().Implements(want) {
		return v.Interface()
	}
	p := reflect.New(v.Type())
	p.Elem().Set(v)
	return p.Interface()
}

type cells struct {
	typ   reflect.Type
	rows  []reflect.Value
	base  reflect.Value
	field int
	n     int
}

func listed(typ reflect.Type, rows []reflect.Value) cells {
	return cells{typ: typ, rows: rows, field: -1, n: len(rows)}
}

func contiguous(typ reflect.Type, base reflect.Value) cells {
	return cells{typ: typ, base: base, field: -1, n: base.Len()}
}

func (c *cells) at(i int) reflect.Value {
	var v reflect.Value
	if c.rows != nil {
		v = c.rows[i]
	} else {
		v = c.base.Index(i)
	}
	if c.field >= 0 {
		v = v.Field(c.field)
	}
	return v
}

func (c *cells) direct() cells {
	if c.field < 0 {
		return *c
	}
	rows := make([]reflect.Value, c.n)
	for i := range rows {
		rows[i] = c.at(i)
	}
	return listed(c.typ, rows)
}

func (c *cells) child(field int, typ reflect.Type) cells {
	return cells{typ: typ, rows: c.rows, base: c.base, field: field, n: c.n}
}

func (c *cells) without(marks []bool) cells {
	rows := make([]reflect.Value, 0, c.n)
	for i, m := range marks {
		if !m {
			rows = append(rows, c.at(i))
		}
	}
	return listed(c.typ, rows)
}
