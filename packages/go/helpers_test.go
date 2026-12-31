package rojson_test

import (
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash/crc32"
	"os"
	"testing"

	"github.com/rojson-org/rojson-go"
	"github.com/rojson-org/rojson-go/internal/marked"
)

type conformanceCase struct {
	Name string `json:"name"`
	JSON string `json:"json"`
	Data string `json:"hex"`
}

type conformanceKit struct {
	Valid   []conformanceCase `json:"valid"`
	Invalid []conformanceCase `json:"invalid"`
}

func loadKit(t testing.TB) conformanceKit {
	t.Helper()
	text, err := os.ReadFile("testdata/conformance.json")
	if err != nil {
		t.Fatal(err)
	}
	var kit conformanceKit
	if err := json.Unmarshal(text, &kit); err != nil {
		t.Fatal(err)
	}
	if len(kit.Valid) == 0 || len(kit.Invalid) == 0 {
		t.Fatal("empty conformance kit")
	}
	return kit
}

func (c conformanceCase) bytes(t testing.TB) []byte {
	t.Helper()
	data, err := hex.DecodeString(c.Data)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func (c conformanceCase) value(t testing.TB) any {
	t.Helper()
	v, err := marked.Parse(c.JSON)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func encode(t testing.TB, v any, options ...rojson.EncodeOption) []byte {
	t.Helper()
	data, err := rojson.Marshal(v, options...)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func decode[T any](t testing.TB, data []byte, options ...rojson.DecodeOption) T {
	t.Helper()
	var v T
	if err := rojson.Unmarshal(data, &v, options...); err != nil {
		t.Fatal(err)
	}
	return v
}

func seal(body []byte) []byte {
	return binary.LittleEndian.AppendUint32(body, crc32.ChecksumIEEE(body))
}

func document(body ...byte) []byte {
	return seal(append([]byte{'R', 'O', 'J', 5}, body...))
}

func isDataError(err error) bool {
	return errors.Is(err, rojson.ErrInvalid) || errors.Is(err, rojson.ErrLimit)
}

func wantError[E error](t testing.TB, err error) E {
	t.Helper()
	var target E
	if !errors.As(err, &target) {
		t.Fatalf("got error %v (%T), want %T", err, err, target)
	}
	return target
}
