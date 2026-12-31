package rojson

import (
	"math"
	"time"
)

const (
	minDay = -719162
	maxDay = 2932896

	layoutSpace     = 4
	layoutOmitsZero = 8
	validLayouts    = 0b1100_1100_1110_1111
)

type dateLayout struct {
	code byte
	zone string
}

func (l dateLayout) unitsPerSecond() int64 {
	switch l.code & 3 {
	case 2:
		return 1e3
	case 3:
		return 1e6
	}
	return 1
}

func (l dateLayout) unitsPerDay() int64 {
	if l.code == 0 {
		return 1
	}
	return 86400 * l.unitsPerSecond()
}

func digits(s string) int {
	x := 0
	for i := 0; i < len(s); i++ {
		d := s[i] - '0'
		if d > 9 {
			return math.MinInt32
		}
		x = 10*x + int(d)
	}
	return x
}

var monthDays = [13]int{0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}

func parseDay(s string) (int64, bool) {
	if s[4] != '-' || s[7] != '-' {
		return 0, false
	}
	y, m, d := digits(s[:4]), digits(s[5:7]), digits(s[8:10])
	if y < 1 || m < 1 || m > 12 || d < 1 {
		return 0, false
	}
	last := monthDays[m]
	if m == 2 && y%4 == 0 && (y%100 != 0 || y%400 == 0) {
		last = 29
	}
	if d > last {
		return 0, false
	}
	if m <= 2 {
		y--
		m += 12
	}
	return int64(365*y + y/4 - y/100 + y/400 + (153*(m-3)+2)/5 + d - 719469), true
}

func civil(day int64) (year, month, dayOfMonth int) {
	z := int(day) + 719468
	era := z / 146097
	if z < 0 {
		era = (z - 146096) / 146097
	}
	doe := z - era*146097
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365
	doy := doe - (365*yoe + yoe/4 - yoe/100)
	mp := (5*doy + 2) / 153
	dayOfMonth = doy - (153*mp+2)/5 + 1
	month = mp + 3
	year = yoe + era*400
	if month > 12 {
		month -= 12
		year++
	}
	return year, month, dayOfMonth
}

func validZone(s string) bool {
	if s == "" || s == "Z" {
		return true
	}
	return len(s) == 6 && (s[0] == '+' || s[0] == '-') && s[3] == ':' && digits(s[1:3]) >= 0 && digits(s[4:]) >= 0
}

func parseDates(v []string) ([]int64, dateLayout, bool) {
	var none dateLayout
	first := v[0]
	if len(first) < 10 {
		return nil, none, false
	}
	if _, ok := parseDay(first); !ok {
		return nil, none, false
	}
	if len(first) == 10 {
		out := make([]int64, len(v))
		for i, s := range v {
			if len(s) != 10 {
				return nil, none, false
			}
			d, ok := parseDay(s)
			if !ok {
				return nil, none, false
			}
			out[i] = d
		}
		return out, none, true
	}
	separator := first[10]
	if len(first) < 19 || (separator != 'T' && separator != ' ') {
		return nil, none, false
	}
	p := 19
	if p < len(first) && first[p] == '.' {
		for p++; p < len(first) && first[p]-'0' <= 9; p++ {
		}
	}
	zone := first[p:]
	if !validZone(zone) {
		return nil, none, false
	}
	whole, places, omits := 19+len(zone), 0, false
	for _, s := range v {
		switch extra := len(s) - whole - 1; {
		case extra == -1:
			omits = true
		case (extra != 3 && extra != 6) || (places != 0 && places != extra) || s[19] != '.':
			return nil, none, false
		default:
			places = extra
		}
	}
	omits = omits && places != 0
	layout := dateLayout{byte(1 + places/3), zone}
	if separator == ' ' {
		layout.code |= layoutSpace
	}
	if omits {
		layout.code |= layoutOmitsZero
	}
	scale := layout.unitsPerSecond()
	out := make([]int64, len(v))
	for i, s := range v {
		day, ok := parseDay(s)
		hour, minute, second := digits(s[11:13]), digits(s[14:16]), digits(s[17:19])
		if !ok || hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 ||
			s[10] != separator || s[13] != ':' || s[16] != ':' || s[len(s)-len(zone):] != zone {
			return nil, none, false
		}
		fraction := 0
		if len(s) != whole {
			fraction = digits(s[20 : 20+places])
			if fraction < 0 || (omits && fraction == 0) {
				return nil, none, false
			}
		}
		out[i] = (86400*day+int64(3600*hour+60*minute+second))*scale + int64(fraction)
	}
	return out, layout, true
}

func appendPadded(b []byte, x, width int) []byte {
	var buf [9]byte
	for i := width - 1; i >= 0; i-- {
		buf[i] = byte('0' + x%10)
		x /= 10
	}
	return append(b, buf[:width]...)
}

func floorDiv(a, b int64) (int64, int64) {
	q, r := a/b, a%b
	if r < 0 {
		q--
		r += b
	}
	return q, r
}

func (l dateLayout) append(b []byte, v int64) []byte {
	day, rest := floorDiv(v, l.unitsPerDay())
	year, month, dayOfMonth := civil(day)
	b = appendPadded(b, year, 4)
	b = append(b, '-')
	b = appendPadded(b, month, 2)
	b = append(b, '-')
	b = appendPadded(b, dayOfMonth, 2)
	if l.code == 0 {
		return b
	}
	if l.code&layoutSpace != 0 {
		b = append(b, ' ')
	} else {
		b = append(b, 'T')
	}
	units := l.unitsPerSecond()
	second, fraction := int(rest/units), int(rest%units)
	b = appendPadded(b, second/3600, 2)
	b = append(b, ':')
	b = appendPadded(b, second/60%60, 2)
	b = append(b, ':')
	b = appendPadded(b, second%60, 2)
	if places := 3 * int(l.code&3-1); places > 0 && (fraction != 0 || l.code&layoutOmitsZero == 0) {
		b = append(b, '.')
		b = appendPadded(b, fraction, places)
	}
	return append(b, l.zone...)
}

func (l dateLayout) texts(v []int64) []string {
	width := 10
	if l.code != 0 {
		width = 19 + len(l.zone)
		if places := 3 * int(l.code&3-1); places > 0 {
			width += 1 + places
		}
	}
	buf := make([]byte, 0, width*len(v))
	ends := make([]int, len(v))
	for i, x := range v {
		buf = l.append(buf, x)
		ends[i] = len(buf)
	}
	all := string(buf)
	out := make([]string, len(v))
	start := 0
	for i, end := range ends {
		out[i] = all[start:end]
		start = end
	}
	return out
}

func (l dateLayout) location() (*time.Location, int64, bool) {
	if l.zone == "" || l.zone == "Z" {
		return time.UTC, 0, true
	}
	hour, minute := digits(l.zone[1:3]), digits(l.zone[4:])
	if hour > 23 || minute > 59 {
		return nil, 0, false
	}
	offset := 3600*hour + 60*minute
	if l.zone[0] == '-' {
		offset = -offset
	}
	return time.FixedZone("", offset), int64(offset), true
}

func (l dateLayout) time(v int64, loc *time.Location, offset int64) time.Time {
	if l.code == 0 {
		return time.Unix(v*86400, 0).In(loc)
	}
	units := l.unitsPerSecond()
	second, fraction := floorDiv(v, units)
	return time.Unix(second-offset, fraction*(1e9/units)).In(loc)
}

func zoneOf(t time.Time) (string, int64) {
	_, offset := t.Zone()
	if offset == 0 {
		return "Z", 0
	}
	sign, abs := byte('+'), offset
	if offset < 0 {
		sign, abs = '-', -offset
	}
	if abs%60 != 0 || abs >= 86400 {
		unsupported("time zone offset is not a whole number of minutes below 24 hours")
	}
	b := append(make([]byte, 0, 6), sign)
	b = appendPadded(b, abs/3600, 2)
	b = append(b, ':')
	return string(appendPadded(b, abs/60%60, 2)), int64(offset)
}

func timeColumn(v []time.Time) *column {
	places := 0
	uniform := true
	zone, offset := zoneOf(v[0])
	var zones []string
	var offsets []int64
	for i, t := range v {
		for places < 9 && t.Nanosecond()%[...]int{1e9, 1e6, 1e3}[places/3] != 0 {
			places += 3
		}
		z, o := zone, offset
		if _, x := t.Zone(); int64(x) != offset {
			z, o = zoneOf(t)
			if uniform {
				uniform = false
				zones, offsets = make([]string, i, len(v)), make([]int64, i, len(v))
				for j := range i {
					zones[j], offsets[j] = zone, offset
				}
			}
		}
		if !uniform {
			zones, offsets = append(zones, z), append(offsets, o)
		}
		if local := t.Unix() + o; local < minDay*86400 || local >= (maxDay+1)*86400 {
			unsupported("year outside of 1 to 9999")
		}
	}
	if uniform && places <= 6 {
		layout := dateLayout{byte(1 + places/3), zone}
		units := layout.unitsPerSecond()
		ints := make([]int64, len(v))
		for i, t := range v {
			ints[i] = (t.Unix()+offset)*units + int64(t.Nanosecond())/(1e9/units)
		}
		return &column{kind: kindDate, n: len(v), ints: ints, layout: layout}
	}
	texts := make([]string, len(v))
	for i, t := range v {
		z, o := zone, offset
		if !uniform {
			z, o = zones[i], offsets[i]
		}
		b := dateLayout{code: 1}.append(make([]byte, 0, 40), t.Unix()+o)
		if places > 0 {
			b = append(b, '.')
			b = appendPadded(b, t.Nanosecond()/[...]int{1e6, 1e3, 1}[places/3-1], places)
		}
		texts[i] = string(append(b, z...))
	}
	return &column{kind: kindText, n: len(v), texts: texts}
}

func parseTime(s string) (time.Time, bool) {
	if v, layout, ok := parseDates([]string{s}); ok {
		if loc, offset, ok := layout.location(); ok {
			return layout.time(v[0], loc, offset), true
		}
		return time.Time{}, false
	}
	t, err := time.Parse(time.RFC3339Nano, s)
	return t, err == nil
}
