package marked

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"math/big"
	"slices"
	"strconv"
	"strings"
)

func Parse(text string) (any, error) {
	d := json.NewDecoder(strings.NewReader(text))
	d.UseNumber()
	var v any
	if err := d.Decode(&v); err != nil {
		return nil, err
	}
	return unmark(v)
}

func unmark(v any) (any, error) {
	var err error
	switch x := v.(type) {
	case json.Number:
		if strings.ContainsAny(string(x), ".eE") {
			return x.Float64()
		}
		if n, err := x.Int64(); err == nil {
			return n, nil
		}
		n, ok := new(big.Int).SetString(string(x), 10)
		if !ok {
			return nil, fmt.Errorf("invalid number %s", x)
		}
		return n, nil
	case []any:
		for i := range x {
			if x[i], err = unmark(x[i]); err != nil {
				return nil, err
			}
		}
	case map[string]any:
		if len(x) == 1 {
			if s, ok := x["$bytes"].(string); ok {
				return hex.DecodeString(s)
			}
			if s, ok := x["$float"].(string); ok {
				return strconv.ParseFloat(s, 64)
			}
		}
		for k := range x {
			if x[k], err = unmark(x[k]); err != nil {
				return nil, err
			}
		}
	}
	return v, nil
}

func Append(b []byte, v any) []byte {
	switch x := v.(type) {
	case nil:
		return append(b, "null"...)
	case bool:
		return strconv.AppendBool(b, x)
	case int64:
		return strconv.AppendInt(b, x, 10)
	case *big.Int:
		return x.Append(b, 10)
	case float64:
		switch {
		case math.IsNaN(x):
			return append(b, `{"$float":"NaN"}`...)
		case math.IsInf(x, 1):
			return append(b, `{"$float":"inf"}`...)
		case math.IsInf(x, -1):
			return append(b, `{"$float":"-inf"}`...)
		}
		s := strconv.FormatFloat(x, 'g', -1, 64)
		if !strings.ContainsAny(s, ".e") {
			s += ".0"
		}
		return append(b, s...)
	case string:
		return appendText(b, x)
	case []byte:
		return append(hex.AppendEncode(append(b, `{"$bytes":"`...), x), `"}`...)
	case []any:
		b = append(b, '[')
		for i, y := range x {
			if i > 0 {
				b = append(b, ',')
			}
			b = Append(b, y)
		}
		return append(b, ']')
	case map[string]any:
		names := make([]string, 0, len(x))
		for name := range x {
			names = append(names, name)
		}
		slices.Sort(names)
		b = append(b, '{')
		for i, name := range names {
			if i > 0 {
				b = append(b, ',')
			}
			b = append(appendText(b, name), ':')
			b = Append(b, x[name])
		}
		return append(b, '}')
	}
	panic(fmt.Sprintf("unexpected type %T", v))
}

func appendText(b []byte, s string) []byte {
	text, err := json.Marshal(s)
	if err != nil {
		panic(err)
	}
	return append(b, text...)
}

func Equal(a, b any) bool {
	return string(Append(nil, a)) == string(Append(nil, b))
}
