package rojson

import (
	"bytes"
	"compress/flate"
	"encoding/binary"
	"hash/crc32"
	"io"
	"math"
	"math/bits"
	"slices"
	"sync"
)

const (
	headerSize    = 4
	minDeflate    = 48
	minBlock      = 4 << 10
	minBlocks     = 1 << 20
	meanBlock     = 64 << 10
	bestUpTo      = 64 << 10
	tinyUpTo      = 1 << 10
	bestLevel     = 6
	fastLevel     = 5
	minResistant  = 64 << 10
	maxExpansion  = 1032
	sampleSize    = 32 << 10
	sampleSlice   = 512
	resistantBits = 7.97
)

type block struct {
	start  int
	body   int
	end    int
	leaf   bool
	record bool
}

type appender struct {
	b []byte
}

func (a *appender) Write(p []byte) (int, error) {
	a.b = append(a.b, p...)
	return len(p), nil
}

type compressor struct {
	out appender
	w   *flate.Writer
}

var compressors = map[int]*sync.Pool{bestLevel: newCompressors(bestLevel), fastLevel: newCompressors(fastLevel)}

func newCompressors(level int) *sync.Pool {
	return &sync.Pool{New: func() any {
		c := &compressor{}
		w, err := flate.NewWriter(&c.out, level)
		if err != nil {
			panic(err)
		}
		c.w = w
		return c
	}}
}

func deflate(b []byte, level int) []byte {
	pool := compressors[level]
	c := pool.Get().(*compressor)
	c.out.b = make([]byte, 0, len(b)/4+64)
	c.w.Reset(&c.out)
	_, err := c.w.Write(b)
	if err == nil {
		err = c.w.Close()
	}
	out := c.out.b
	c.out.b = nil
	pool.Put(c)
	if err != nil {
		fail(err)
	}
	return out
}

func deflateTiny(b []byte) []byte {
	z := deflate(b, bestLevel)
	end := len(z) - 4
	if end < 1 || z[0]&1 != 0 || !bytes.Equal(z[end:], []byte{0, 0, 0xff, 0xff}) {
		return z
	}
	for end > 0 && z[end-1] == 0 {
		end--
	}
	if end == 0 {
		return z
	}
	marker := bits.Len8(z[end-1]) - 1
	short := slices.Clone(z[:end])
	short[end-1] &^= 1 << marker
	if marker == 0 {
		short = short[:end-1]
	}
	if len(short) == 0 {
		return z
	}
	short[0] |= 1
	if out, ok := inflate(short, len(b)); ok && bytes.Equal(out, b) {
		return short
	}
	return z
}

func resistant(b []byte) bool {
	if len(b) < minResistant {
		return false
	}
	var count [256]int
	total := 0
	step := len(b) / (sampleSize / sampleSlice)
	for i := 0; i < len(b); i += step {
		for _, x := range b[i:min(i+sampleSlice, len(b))] {
			count[x]++
			total++
		}
	}
	entropy := 0.0
	for _, c := range count {
		if c > 0 {
			p := float64(c) / float64(total)
			entropy -= p * math.Log2(p)
		}
	}
	if entropy < resistantBits {
		return false
	}
	resists := func(start, size int) bool {
		return len(deflate(b[start:start+size], bestLevel)) >= size/100*99
	}
	const short = sampleSize / 4
	for i := range 5 {
		if !resists((len(b)-short)/4*i, short) {
			return false
		}
	}
	return resists((len(b)-sampleSize)/2, sampleSize)
}

func shrink(b []byte, body int) []byte {
	if resistant(b) {
		return nil
	}
	if len(b) <= tinyUpTo {
		return deflateTiny(b)
	}
	if body <= bestUpTo {
		return deflate(b, bestLevel)
	}
	return deflate(b, fastLevel)
}

func (w *writer) finish(compress bool) []byte {
	out := w.b
	if compress && len(w.b) >= headerSize+minDeflate {
		if b := w.inBlocks(); b != nil {
			out = b
		} else if b := w.whole(); b != nil {
			out = b
		}
	}
	return binary.LittleEndian.AppendUint32(out, crc32.ChecksumIEEE(out))
}

func (w *writer) whole() []byte {
	body := w.b[headerSize:]
	z := shrink(body, len(body))
	if z == nil || varintSize(uint64(len(body)))+len(z) >= len(body) {
		return nil
	}
	out := writer{b: make([]byte, 0, len(z)+20)}
	out.b = append(out.b, 'R', 'O', 'J', formatVersion|deflated)
	out.varint(uint64(len(body)))
	return append(out.b, z...)
}

func (w *writer) inBlocks() []byte {
	leaves, total := 0, 0
	for _, x := range w.blocks {
		if x.leaf {
			leaves++
			total += x.end - x.body
		}
	}
	body := len(w.b) - headerSize
	if body < minBlocks || leaves < 2 || total < body/8*7 || total < leaves*meanBlock {
		return nil
	}
	slices.SortFunc(w.blocks, func(a, b block) int { return a.start - b.start })
	out := writer{b: make([]byte, 0, body/3)}
	rest := w.blocks
	w.rebuild(&out, 0, len(w.b), &rest, body)
	return out.b
}

func (w *writer) rebuild(out *writer, from, to int, rest *[]block, body int) {
	for len(*rest) > 0 && (*rest)[0].start < to {
		x := (*rest)[0]
		*rest = (*rest)[1:]
		out.b = append(out.b, w.b[from:x.start]...)
		from = x.end
		if !x.leaf {
			inner := writer{}
			w.rebuild(&inner, x.body, x.end, rest, body)
			out.varint(uint64(len(inner.b)))
			out.b = append(out.b, inner.b...)
			continue
		}
		plain := w.b[x.body:x.end]
		z := shrink(plain, body)
		size := varintSize(uint64(len(plain))) + len(z)
		if z == nil || size >= len(plain) {
			out.b = append(out.b, w.b[x.start:x.end]...)
			continue
		}
		last := len(out.b) - 1
		if x.record {
			t := out.b[last] &^ recordSize
			out.b[last] = recordBlock
			out.b = append(out.b, t)
		} else {
			out.b[last] |= deflated
		}
		out.varint(uint64(size))
		out.varint(uint64(len(plain)))
		out.b = append(out.b, z...)
	}
	out.b = append(out.b, w.b[from:to]...)
}

type decompressor struct {
	in *bytes.Reader
	r  io.ReadCloser
}

var decompressors = sync.Pool{New: func() any {
	in := bytes.NewReader(nil)
	return &decompressor{in, flate.NewReader(in)}
}}

func inflate(b []byte, size int) ([]byte, bool) {
	d := decompressors.Get().(*decompressor)
	defer func() {
		d.in.Reset(nil)
		decompressors.Put(d)
	}()
	d.in.Reset(b)
	if err := d.r.(flate.Resetter).Reset(d.in, nil); err != nil {
		return nil, false
	}
	out := make([]byte, size)
	if _, err := io.ReadFull(d.r, out); err != nil {
		return nil, false
	}
	var extra [1]byte
	if n, err := io.ReadFull(d.r, extra[:]); n != 0 || err != io.EOF {
		return nil, false
	}
	return out, d.in.Len() == 0
}
