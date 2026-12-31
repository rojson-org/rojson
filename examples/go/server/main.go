package main

import (
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strings"
	"time"

	"github.com/rojson-org/rojson-go"
)

const maxSize = 10 << 20

type Customer struct {
	Name string `json:"name"`
}

type Order struct {
	ID       int64    `json:"id"`
	Customer Customer `json:"customer"`
	Total    float64  `json:"total"`
}

type Receipt struct {
	Received int `json:"received"`
}

var orders = []Order{
	{ID: 1, Customer: Customer{Name: "Kelly"}, Total: 59.9},
	{ID: 2, Customer: Customer{Name: "Lucas"}, Total: 12.5},
}

func respond(w http.ResponseWriter, contentType string, data []byte, err error) {
	if err != nil {
		log.Printf("could not encode the response: %v", err)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", contentType)
	if _, err := w.Write(data); err != nil {
		log.Printf("could not send the response: %v", err)
	}
}

func list(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Vary", "Accept")
	if strings.Contains(strings.Join(r.Header.Values("Accept"), ","), rojson.ContentType) {
		data, err := rojson.Marshal(orders)
		respond(w, rojson.ContentType, data, err)
		return
	}
	data, err := json.Marshal(orders)
	respond(w, "application/json", data, err)
}

func receive(w http.ResponseWriter, r *http.Request) {
	var received []Order
	body := http.MaxBytesReader(w, r.Body, maxSize)
	if err := rojson.NewDecoder(body).Decode(&received); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			http.Error(w, "content above 10 MB", http.StatusRequestEntityTooLarge)
			return
		}
		http.Error(w, "invalid content", http.StatusBadRequest)
		return
	}
	data, err := rojson.Marshal(Receipt{Received: len(received)})
	respond(w, rojson.ContentType, data, err)
}

func main() {
	routes := http.NewServeMux()
	routes.HandleFunc("GET /orders", list)
	routes.HandleFunc("POST /orders", receive)
	server := &http.Server{
		Addr:              ":8000",
		Handler:           routes,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       time.Minute,
	}
	log.Fatal(server.ListenAndServe())
}
