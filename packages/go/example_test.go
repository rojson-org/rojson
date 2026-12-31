package rojson_test

import (
	"bytes"
	"fmt"
	"log"

	"github.com/rojson-org/rojson-go"
)

func Example() {
	type Order struct {
		ID       int64  `rojson:"id"`
		Customer string `rojson:"customer"`
	}
	data, err := rojson.Marshal([]Order{{1, "Kelly"}, {2, "Lucas"}})
	if err != nil {
		log.Fatal(err)
	}
	var orders []Order
	if err := rojson.Unmarshal(data, &orders); err != nil {
		log.Fatal(err)
	}
	fmt.Println(orders)
	// Output: [{1 Kelly} {2 Lucas}]
}

func ExampleFields() {
	data, err := rojson.Marshal([]map[string]any{{"id": 1, "customer": "Kelly"}, {"id": 2, "customer": "Lucas"}})
	if err != nil {
		log.Fatal(err)
	}
	var v any
	if err := rojson.Unmarshal(data, &v, rojson.Fields("id")); err != nil {
		log.Fatal(err)
	}
	fmt.Println(v)
	// Output: [map[id:1] map[id:2]]
}

func ExampleReadStream() {
	type Event struct {
		ID int `rojson:"id"`
	}
	var file bytes.Buffer
	w := rojson.NewStreamWriter(&file)
	for id := range 3 {
		if err := w.Write(Event{id}); err != nil {
			log.Fatal(err)
		}
	}
	if err := w.Flush(); err != nil {
		log.Fatal(err)
	}
	for event, err := range rojson.ReadStream[Event](&file) {
		if err != nil {
			log.Fatal(err)
		}
		fmt.Println(event.ID)
	}
	// Output:
	// 0
	// 1
	// 2
}
