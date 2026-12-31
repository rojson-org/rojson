package main

import (
	"bytes"
	"fmt"
	"io"
	"log"
	"net/http"
	"time"

	"github.com/rojson-org/rojson-go"
)

const url = "http://localhost:8000/orders"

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

var client = &http.Client{Timeout: 30 * time.Second}

func send(method string, body io.Reader, destination any) error {
	request, err := http.NewRequest(method, url, body)
	if err != nil {
		return err
	}
	request.Header.Set("Accept", rojson.ContentType)
	if body != nil {
		request.Header.Set("Content-Type", rojson.ContentType)
	}
	response, err := client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("unexpected response: %s", response.Status)
	}
	return rojson.NewDecoder(response.Body).Decode(destination)
}

func run() error {
	var orders []Order
	if err := send(http.MethodGet, nil, &orders); err != nil {
		return err
	}
	if len(orders) == 0 {
		return fmt.Errorf("no orders received")
	}
	fmt.Println(orders[0].Customer.Name)

	data, err := rojson.Marshal(orders)
	if err != nil {
		return err
	}
	var receipt Receipt
	if err := send(http.MethodPost, bytes.NewReader(data), &receipt); err != nil {
		return err
	}
	fmt.Println(receipt.Received)
	return nil
}

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}
