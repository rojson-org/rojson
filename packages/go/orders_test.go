package rojson_test

import (
	"bytes"
	"compress/zlib"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"math/rand/v2"
	"testing"

	"github.com/rojson-org/rojson-go"
)

type customer struct {
	Name  string `json:"name"`
	Email string `json:"email"`
	State string `json:"state"`
	VIP   bool   `json:"vip"`
}

type item struct {
	SKU         string  `json:"sku"`
	Description string  `json:"description"`
	Quantity    int     `json:"quantity"`
	Price       float64 `json:"price"`
}

type order struct {
	ID       int64    `json:"id"`
	UUID     string   `json:"uuid"`
	Created  string   `json:"created"`
	Customer customer `json:"customer"`
	Items    []item   `json:"items"`
	Total    float64  `json:"total"`
	Coupon   *string  `json:"coupon"`
	Note     string   `json:"note,omitempty"`
}

func cents(x float64) float64 {
	return math.Round(x*100) / 100
}

func makeOrders(n int) []order {
	r := rand.New(rand.NewPCG(7, 7))
	names := []string{"Kelly", "Lucas", "Mariana", "Rodolfo", "Gustavo", "Zoë Müller", "André", "Beatriz"}
	states := []string{"SP", "RJ", "MG", "PR", "BA"}
	periods := []string{"morning", "afternoon", "evening"}
	products := make([]item, 300)
	for i := range products {
		products[i] = item{SKU: fmt.Sprintf("SKU-%04d", i), Description: fmt.Sprintf("Product number %d", i), Price: cents(5 + 895*r.Float64())}
	}
	orders := make([]order, n)
	for i := range orders {
		o := &orders[i]
		o.ID = int64(100000 + i)
		a, b := r.Uint64(), r.Uint64()
		o.UUID = fmt.Sprintf("%08x-%04x-%04x-%04x-%012x", a>>32, a>>16&0xffff, a&0xffff, b>>48, b&0xffffffffffff)
		o.Created = fmt.Sprintf("2026-%02d-%02dT%02d:%02d:%02dZ", 1+r.IntN(12), 1+r.IntN(28), r.IntN(24), r.IntN(60), r.IntN(60))
		o.Customer = customer{
			Name:  names[r.IntN(len(names))] + " " + names[r.IntN(len(names))],
			Email: fmt.Sprintf("customer%d@example.com", r.IntN(100000)),
			State: states[r.IntN(len(states))],
			VIP:   r.IntN(5) == 0,
		}
		for range 1 + r.IntN(4) {
			p := products[r.IntN(len(products))]
			p.Quantity = 1 + r.IntN(9)
			o.Items = append(o.Items, p)
			o.Total += float64(p.Quantity) * p.Price
		}
		o.Total = cents(o.Total)
		if r.IntN(10) < 3 {
			coupon := fmt.Sprintf("PROMO%d", 1+r.IntN(20))
			o.Coupon = &coupon
		}
		if r.IntN(10) < 3 {
			o.Note = "Deliver in the " + periods[r.IntN(len(periods))]
		}
	}
	return orders
}

type codec struct {
	name   string
	encode func(any) ([]byte, error)
	decode func([]byte, any) error
}

func zlibbed(v any) ([]byte, error) {
	text, err := json.Marshal(v)
	if err != nil {
		return nil, err
	}
	var b bytes.Buffer
	w := zlib.NewWriter(&b)
	if _, err := w.Write(text); err != nil {
		return nil, err
	}
	err = w.Close()
	return b.Bytes(), err
}

func unzlibbed(data []byte, v any) error {
	r, err := zlib.NewReader(bytes.NewReader(data))
	if err != nil {
		return err
	}
	text, err := io.ReadAll(r)
	if err != nil {
		return err
	}
	return json.Unmarshal(text, v)
}

var codecs = []codec{
	{"JSON", json.Marshal, json.Unmarshal},
	{"JSON+zlib", zlibbed, unzlibbed},
	{"ROJSON", func(v any) ([]byte, error) { return rojson.Marshal(v) }, func(b []byte, v any) error { return rojson.Unmarshal(b, v) }},
	{"ROJSON-open", func(v any) ([]byte, error) { return rojson.Marshal(v, rojson.Compress(false)) }, func(b []byte, v any) error { return rojson.Unmarshal(b, v) }},
}

func generic(b *testing.B, v any) any {
	data, err := rojson.Marshal(v)
	if err != nil {
		b.Fatal(err)
	}
	var out any
	if err := rojson.Unmarshal(data, &out); err != nil {
		b.Fatal(err)
	}
	return out
}

func benchmarkCodecs(b *testing.B, v any, fresh func() any) {
	for _, c := range codecs {
		data, err := c.encode(v)
		if err != nil {
			b.Fatal(err)
		}
		b.Run(c.name+"/encode", func(b *testing.B) {
			b.ReportAllocs()
			for range b.N {
				if _, err := c.encode(v); err != nil {
					b.Fatal(err)
				}
			}
			b.ReportMetric(float64(len(data)), "size")
		})
		b.Run(c.name+"/decode", func(b *testing.B) {
			b.ReportAllocs()
			for range b.N {
				if err := c.decode(data, fresh()); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

func BenchmarkStructs(b *testing.B) {
	benchmarkCodecs(b, makeOrders(30000), func() any { return new([]order) })
}

func BenchmarkAny(b *testing.B) {
	benchmarkCodecs(b, generic(b, makeOrders(30000)), func() any { return new(any) })
}

func BenchmarkSmall(b *testing.B) {
	benchmarkCodecs(b, makeOrders(2), func() any { return new([]order) })
}

func BenchmarkOneField(b *testing.B) {
	type onlyID struct {
		ID int64 `json:"id"`
	}
	orders := makeOrders(30000)
	for _, c := range codecs {
		data, err := c.encode(orders)
		if err != nil {
			b.Fatal(err)
		}
		if data[0] == 'R' {
			c.decode = func(data []byte, v any) error { return rojson.Unmarshal(data, v, rojson.Fields("id")) }
		}
		b.Run(c.name, func(b *testing.B) {
			for range b.N {
				var v []onlyID
				if err := c.decode(data, &v); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
