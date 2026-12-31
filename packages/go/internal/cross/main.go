package main

import (
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/rojson-org/rojson-go"
	"github.com/rojson-org/rojson-go/internal/marked"
)

func read(line string) ([]byte, error) {
	data, err := hex.DecodeString(line)
	if err != nil {
		return nil, err
	}
	var v any
	if err := rojson.Unmarshal(data, &v); err != nil {
		return []byte("ERROR"), nil
	}
	return marked.Append(nil, v), nil
}

func write(line string, compress bool) ([]byte, error) {
	v, err := marked.Parse(line)
	if err != nil {
		return nil, err
	}
	data, err := rojson.Marshal(v, rojson.Compress(compress))
	if err != nil {
		return nil, err
	}
	return []byte(hex.EncodeToString(data)), nil
}

func run(mode string) error {
	input, err := io.ReadAll(os.Stdin)
	if err != nil {
		return err
	}
	var output []byte
	for _, line := range strings.Split(string(input), "\n") {
		var reply []byte
		switch mode {
		case "read":
			reply, err = read(line)
		case "write", "write-plain":
			reply, err = write(line, mode == "write")
		default:
			err = fmt.Errorf("unknown mode %q", mode)
		}
		if err != nil {
			return err
		}
		output = append(append(output, reply...), '\n')
	}
	_, err = os.Stdout.Write(output)
	return err
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: cross read|write|write-plain")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
