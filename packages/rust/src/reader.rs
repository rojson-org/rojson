use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::HashSet;
use std::sync::atomic::AtomicU64;

use flate2::{Decompress, FlushDecompress, Status};

use crate::*;

/// Options for reading.
#[derive(Clone, Debug, Default)]
pub struct Options {
    /// Fields to open in the root object, or in the root list of objects. The others are skipped.
    pub fields: Option<HashSet<String>>,
    /// Maximum number of values, over all columns. If `None`, it depends on the document size.
    pub max_values: Option<u64>,
    /// Maximum size of the opened data. If `None`, it depends on the document size.
    pub max_bytes: Option<u64>,
}

impl Options {
    /// Maximum number of values in a document of `received` bytes.
    pub fn value_limit(&self, received: usize) -> u64 {
        self.max_values
            .unwrap_or_else(|| (262_144 + 8 * received as u64).min(50_000_000))
    }

    /// Maximum size of the opened data of a document of `received` bytes.
    pub fn byte_limit(&self, received: usize) -> u64 {
        self.max_bytes
            .unwrap_or_else(|| ((16 << 20) + 64 * received as u64).min(1 << 30))
    }
}

/// Many texts, stored one after the other.
#[derive(Clone, Debug)]
pub struct Texts<'a> {
    joined: Cow<'a, str>,
    ends: Vec<usize>,
    gap: usize,
}

impl Texts<'_> {
    fn into_owned(self) -> Texts<'static> {
        Texts {
            joined: self.joined.into_owned().into(),
            ends: self.ends,
            gap: self.gap,
        }
    }
    /// The joined texts, where each one ends, and how many bytes separate them.
    #[doc(hidden)]
    pub fn parts(&self) -> (&str, &[usize], usize) {
        (&self.joined, &self.ends, self.gap)
    }
    pub fn len(&self) -> usize {
        self.ends.len()
    }
    pub fn is_empty(&self) -> bool {
        self.ends.is_empty()
    }
    pub fn iter(&self) -> impl ExactSizeIterator<Item = &str> {
        let mut start = 0;
        self.ends
            .iter()
            .map(move |end| &self.joined[std::mem::replace(&mut start, *end + self.gap)..*end])
    }
}

/// Many binary values, stored one after the other.
#[derive(Clone, Debug)]
pub struct Blobs<'a> {
    joined: Cow<'a, [u8]>,
    ends: Vec<usize>,
}

impl Blobs<'_> {
    /// The joined values, and where each one ends.
    #[doc(hidden)]
    pub fn parts(&self) -> (&[u8], &[usize]) {
        (&self.joined, &self.ends)
    }
    pub fn iter(&self) -> impl ExactSizeIterator<Item = &[u8]> {
        let mut start = 0;
        self.ends
            .iter()
            .map(move |end| &self.joined[std::mem::replace(&mut start, *end)..*end])
    }
}

/// A field of a column of objects.
#[derive(Clone, Debug)]
pub struct Field<'a> {
    pub name: Cow<'a, str>,
    /// One per object. `true` means that the object does not have the field. Then `values` skips it.
    pub absent: Option<Vec<bool>>,
    pub values: Column<'a>,
}

/// A decoded column. Its contents were already checked.
#[derive(Clone, Debug)]
pub enum Column<'a> {
    Null(usize),
    Bool(Vec<bool>),
    Int(Vec<i64>),
    BigInt(Texts<'a>),
    Float(Vec<f64>),
    Text(Texts<'a>),
    Bytes(Blobs<'a>),
    /// Each index points to a value in `distinct`, which has no lists, objects or nulls.
    Dictionary {
        distinct: Box<Column<'a>>,
        indices: Vec<u32>,
    },
    Date(Dates<'a>),
    Uuid(Vec<u128>),
    List {
        lengths: Vec<usize>,
        items: Box<Column<'a>>,
    },
    Object {
        count: usize,
        fields: Vec<Field<'a>>,
    },
    /// Objects with many different keys. If `keep` exists, it tells which pairs
    /// [`Options::fields`] selected.
    Map {
        lengths: Vec<usize>,
        names: Vec<Arc<str>>,
        values: Box<Column<'a>>,
        keep: Option<Vec<bool>>,
    },
    /// Objects with few fields in common. Each column holds one object.
    Records(Vec<Column<'a>>),
    /// `tags[i]` tells which column holds the next value.
    Mixed {
        tags: Vec<u32>,
        columns: Vec<Column<'a>>,
    },
    /// `values` skips the nulls.
    Nullable {
        nulls: Vec<bool>,
        values: Box<Column<'a>>,
    },
}

struct Budget {
    values: AtomicU64,
    bytes: AtomicU64,
}

#[allow(deprecated)]
fn deduct(balance: &AtomicU64, n: u64) -> bool {
    balance
        .fetch_update(Relaxed, Relaxed, |s| s.checked_sub(n))
        .is_ok()
}

struct Reader<'a, 'l> {
    input: &'a [u8],
    pos: usize,
    budget: &'l Budget,
    compressed: bool,
    single_threaded: bool,
}

struct SizedField<'a> {
    index: usize,
    kind: u8,
    input: &'a [u8],
}

const MIN_PARALLEL_BYTES: usize = 512 << 10;

type FieldFilter<'c> = Option<&'c HashSet<String>>;

fn too_deep() -> Error {
    Error(format!("more than {MAX_DEPTH} levels").into())
}

fn truncated<T>() -> Result<T> {
    fail("truncated data")
}

impl<'a> Reader<'a, '_> {
    fn spend(&self, n: usize) -> Result<()> {
        if deduct(&self.budget.values, n as u64) {
            return Ok(());
        }
        fail("too many values: above the limit")
    }

    fn spend_name(&self, name: &str, uses: usize) -> Result<()> {
        let n = (name.len() as u64).saturating_mul(uses as u64);
        if name.len() <= 64 || deduct(&self.budget.bytes, n) {
            return Ok(());
        }
        fail("field names above the byte limit")
    }

    fn take_bytes(&mut self, n: usize) -> Result<&'a [u8]> {
        match self.input[self.pos..].get(..n) {
            Some(r) => {
                self.pos += n;
                Ok(r)
            }
            None => truncated(),
        }
    }

    fn byte(&mut self) -> Result<u8> {
        Ok(self.take_bytes(1)?[0])
    }

    fn varint(&mut self) -> Result<u64> {
        let mut n = 0;
        for shift in (0..70).step_by(7) {
            let b = self.byte()?;
            if shift == 63 && b > 1 {
                break;
            }
            n |= u64::from(b & 127) << shift;
            if b < 128 {
                return Ok(n);
            }
        }
        fail("varint above 64 bits")
    }

    fn length(&mut self) -> Result<usize> {
        usize::try_from(self.varint()?).or_else(|_| fail("length above the limit"))
    }

    fn zigzag(&mut self) -> Result<i64> {
        let n = self.varint()?;
        Ok((n >> 1) as i64 ^ -((n & 1) as i64))
    }

    fn bytes(&mut self) -> Result<&'a [u8]> {
        let n = self.length()?;
        self.take_bytes(n)
    }

    fn text(&mut self) -> Result<&'a str> {
        std::str::from_utf8(self.bytes()?).or_else(|_| fail("invalid UTF-8"))
    }

    fn uints<T>(&mut self, n: usize, mut f: impl FnMut(u64) -> T) -> Result<Vec<T>> {
        if n < 2 {
            return (0..n).map(|_| self.varint().map(&mut f)).collect();
        }
        let w = usize::from(self.byte()?);
        if !matches!(w, 0 | 1 | 2 | 4 | 8 | 16 | 32 | 64) {
            return fail(format!("invalid width: {w}"));
        }
        let Some(bits) = n.checked_mul(w) else {
            return truncated();
        };
        let d = self.take_bytes(bits.div_ceil(8))?;
        Ok(match w {
            0 => (0..n).map(|_| f(0)).collect(),
            1 | 2 | 4 => {
                let (p, m) = (8 / w, (1u8 << w) - 1);
                (0..n)
                    .map(|i| f(u64::from(d[i / p] >> (i % p * w) & m)))
                    .collect()
            }
            _ => from_planes(d, n, w / 8).map(f).collect(),
        })
    }

    fn bitmap(&mut self, n: usize) -> Result<(Vec<bool>, usize)> {
        let d = self.take_bytes(n.div_ceil(8))?;
        let mut sum = 0;
        let mut m = Vec::with_capacity(n);
        for i in 0..n {
            let x = d[i / 8] >> (i % 8) & 1 == 1;
            sum += usize::from(x);
            m.push(x);
        }
        Ok((m, sum))
    }

    fn indices(&mut self, n: usize, q: usize) -> Result<Vec<u32>> {
        let mut max = 0;
        let v = self.uints(n, |x| {
            max = max.max(x);
            x as u32
        })?;
        if n > 0 && (max >= q as u64 || max > u64::from(u32::MAX)) {
            return fail("index out of range");
        }
        Ok(v)
    }

    fn ints(&mut self, n: usize) -> Result<Vec<i64>> {
        if n < 2 {
            return (0..n).map(|_| self.zigzag()).collect();
        }
        let mut ok = true;
        let v = match self.byte()? {
            0 => {
                let lo = self.zigzag()?;
                let max = i64::MAX.wrapping_sub(lo) as u64;
                self.uints(n, |x| {
                    ok &= x <= max;
                    lo.wrapping_add(x as i64)
                })?
            }
            1 => {
                let (v0, lo) = (self.zigzag()?, self.zigzag()?);
                let mut x = v0;
                let mut v = self.uints(n - 1, |d| {
                    let y = i128::from(x) + i128::from(lo) + i128::from(d);
                    x = y as i64;
                    ok &= i128::from(x) == y;
                    x
                })?;
                v.insert(0, v0);
                v
            }
            m => return fail(format!("invalid integer mode: {m}")),
        };
        if !ok {
            return fail("integer out of range");
        }
        Ok(v)
    }

    fn segments(&mut self, n: usize) -> Result<(Vec<usize>, &'a [u8])> {
        let mut sum = Some(0u64);
        let ends = self.uints(n, |x| {
            sum = sum.and_then(|s| s.checked_add(x));
            sum.unwrap_or(0) as usize
        })?;
        let total = sum.and_then(|s| usize::try_from(s).ok());
        total.map_or_else(truncated, |t| Ok((ends, self.take_bytes(t)?)))
    }

    fn texts(&mut self, n: usize) -> Result<Texts<'a>> {
        if n > 1 && self.input.get(self.pos) == Some(&ZERO_TERMINATED) {
            return self.zero_terminated_texts(n);
        }
        let (ends, b) = self.segments(n)?;
        let joined = std::str::from_utf8(b).or_else(|_| fail("invalid UTF-8"))?;
        if !joined.is_ascii() && !ends.iter().all(|f| joined.is_char_boundary(*f)) {
            return fail("invalid UTF-8");
        }
        let joined = joined.into();
        let gap = 0;
        Ok(Texts { joined, ends, gap })
    }

    fn zero_terminated_texts(&mut self, n: usize) -> Result<Texts<'a>> {
        self.pos += 1;
        let rest = &self.input[self.pos..];
        if n > rest.len() {
            return truncated();
        }
        let zeros = rest.iter().enumerate().filter(|(_, b)| **b == 0);
        let ends: Vec<usize> = zeros.map(|(i, _)| i).take(n).collect();
        let Some(end) = ends.get(n - 1) else {
            return truncated();
        };
        self.pos += end + 1;
        let joined = std::str::from_utf8(&rest[..*end]).or_else(|_| fail("invalid UTF-8"))?;
        Ok(Texts {
            joined: joined.into(),
            ends,
            gap: 1,
        })
    }

    fn dates(&mut self, n: usize) -> Result<Dates<'a>> {
        let (layout, suffix) = (self.byte()?, self.text()?);
        if !dates::is_valid_layout(layout) || !dates::is_valid_suffix(suffix) {
            return fail("invalid date layout");
        }
        if layout == 0 && !suffix.is_empty() {
            return fail("date without time cannot have an offset");
        }
        let values = self.ints(n)?;
        let (min, max) = dates::valid_range(layout);
        if !values.iter().all(|x| (min..=max).contains(x)) {
            return fail("date out of range");
        }
        Ok(Dates {
            layout,
            suffix: suffix.into(),
            values,
        })
    }

    fn objects(&mut self, n: usize, depth: usize, filter: FieldFilter) -> Result<Column<'a>> {
        let mut out: Vec<(&'a str, Option<FieldColumn<'a>>)> = Vec::new();
        let mut pending = Vec::new();
        let mut cost = 0;
        let mut seen = SeenNames::default();
        let mut remaining = if n == 1 { 0 } else { self.varint()? };
        self.spend(usize::try_from(remaining).unwrap_or(usize::MAX))?;
        loop {
            let (name, kind) = if n == 1 {
                let (name, kind) = self.record_name()?;
                if kind == RECORD_END {
                    break;
                }
                (name, kind)
            } else {
                if remaining == 0 {
                    break;
                }
                remaining -= 1;
                (self.text()?, self.byte()?)
            };
            if !seen.insert(name.as_bytes()) {
                return fail(format!("repeated field: {name:?}"));
            }
            if n > 1 {
                self.spend_name(name, n)?;
            }
            let wanted = filter.is_none_or(|c| c.contains(name));
            if kind & HAS_LENGTH == 0 {
                if kind & COMPRESSED != 0 {
                    return fail("compressed block without a size");
                }
                let c = if n == 1 && kind == TEXT {
                    self.spend(1)?;
                    (None, Column::Text(self.zero_terminated_text()?))
                } else {
                    self.field_body(kind, n, depth)?
                };
                if wanted {
                    out.push((name, Some(c)));
                }
                continue;
            }
            let input = self.bytes()?;
            if wanted {
                let weight = if kind & COMPRESSED == 0 { 1 } else { 4 };
                cost += input.len().saturating_mul(weight);
                let index = out.len();
                pending.push(SizedField { index, kind, input });
                out.push((name, None));
            }
        }
        let read =
            |t: &SizedField<'a>, single_threaded| self.sized_field(t, n, depth, single_threaded);
        let columns = if self.single_threaded || pending.len() < 2 || cost < MIN_PARALLEL_BYTES {
            pending
                .iter()
                .map(|t| read(t, self.single_threaded))
                .collect()
        } else {
            parallel(pending.len(), |i| read(&pending[i], true))
        };
        for (t, c) in pending.iter().zip(columns) {
            out[t.index].1 = Some(c?);
        }
        let fields = out.into_iter().filter_map(|(name, c)| {
            let (absent, values) = c?;
            let name = name.into();
            Some(Field {
                name,
                absent,
                values,
            })
        });
        let fields = fields.collect();
        Ok(Column::Object { count: n, fields })
    }

    fn record_name(&mut self) -> Result<(&'a str, u8)> {
        let (name, kind) = self.raw_name()?;
        let name = std::str::from_utf8(name).or_else(|_| fail("invalid UTF-8"))?;
        Ok((name, kind))
    }

    #[inline]
    fn raw_name(&mut self) -> Result<(&'a [u8], u8)> {
        let rest = &self.input[self.pos..];
        let Some(t) = rest.iter().position(|b| *b < 0x20) else {
            return truncated();
        };
        self.pos += t + 1;
        let name = &rest[..t];
        let kind = match rest[t] {
            RECORD_END if !name.is_empty() => return fail("field name without a value"),
            RECORD_END => RECORD_END,
            RECORD_BLOCK => match self.byte()? {
                kind @ 0..RECORD_BLOCK => kind | HAS_LENGTH | COMPRESSED,
                kind => return fail(format!("unknown type: {kind}")),
            },
            kind if kind & RECORD_LENGTH != 0 => kind & !RECORD_LENGTH | HAS_LENGTH,
            kind => kind,
        };
        Ok((name, kind))
    }

    fn zero_terminated_text(&mut self) -> Result<Texts<'a>> {
        let joined = self.str_until_zero()?;
        Ok(Texts {
            joined: joined.into(),
            ends: vec![joined.len()],
            gap: 0,
        })
    }

    fn str_until_zero(&mut self) -> Result<&'a str> {
        std::str::from_utf8(self.raw_until_zero()?).or_else(|_| fail("invalid UTF-8"))
    }

    fn decimal(&mut self) -> Result<f64> {
        let e = self.byte()?;
        if e > MAX_SCALE {
            return fail(format!("invalid scale: {e}"));
        }
        let x = self.zigzag()?;
        if x.unsigned_abs() >= DECIMAL_LIMIT as u64 {
            return fail("integer out of range");
        }
        Ok(x as f64 / f64::from(10u32.pow(e.into())))
    }

    #[inline]
    fn raw_until_zero(&mut self) -> Result<&'a [u8]> {
        let rest = &self.input[self.pos..];
        let Some(t) = rest.iter().position(|b| *b == 0) else {
            return truncated();
        };
        self.pos += t + 1;
        Ok(&rest[..t])
    }

    fn sized_field(
        &self,
        t: &SizedField<'a>,
        n: usize,
        depth: usize,
        single_threaded: bool,
    ) -> Result<FieldColumn<'a>> {
        let mut r = Reader {
            input: t.input,
            pos: 0,
            budget: self.budget,
            compressed: self.compressed,
            single_threaded,
        };
        if t.kind & COMPRESSED == 0 {
            return r.read_to_end(|r| r.field_body(t.kind, n, depth));
        }
        if self.compressed {
            return fail("nested compressed block");
        }
        let b = r.decompress()?;
        let mut r = Reader {
            input: &b,
            pos: 0,
            budget: self.budget,
            compressed: true,
            single_threaded,
        };
        let (absent, values) = r.read_to_end(|r| r.field_body(t.kind, n, depth))?;
        Ok((absent, values.into_owned()))
    }

    fn read_to_end<T>(&mut self, f: impl FnOnce(&mut Self) -> Result<T>) -> Result<T> {
        let x = f(self)?;
        if self.pos != self.input.len() {
            return fail("trailing bytes");
        }
        Ok(x)
    }

    fn field_body(&mut self, kind: u8, n: usize, depth: usize) -> Result<FieldColumn<'a>> {
        let (mut absent, mut m) = (None, n);
        if kind & HAS_ABSENT != 0 {
            self.spend(n.div_ceil(8))?;
            let (bitmap, sum) = self.bitmap(n)?;
            absent = Some(bitmap);
            m -= sum;
        }
        let kind = kind & !(HAS_ABSENT | HAS_LENGTH | COMPRESSED);
        Ok((absent, self.column_of_kind(kind, m, depth + 1, None)?))
    }

    fn decompress(&mut self) -> Result<Vec<u8>> {
        let size = self.varint()?;
        let z = &self.input[self.pos..];
        self.pos = self.input.len();
        if size > (z.len() as u64).saturating_mul(1032) {
            return fail("invalid compressed block");
        }
        if !deduct(&self.budget.bytes, size) {
            return fail("opened data above the byte limit");
        }
        inflate(z, size as usize)
    }

    fn lengths(&mut self, n: usize) -> Result<(Vec<usize>, usize)> {
        let mut total = Some(0usize);
        let lengths = self.uints(n, |x| {
            let x = usize::try_from(x).unwrap_or(usize::MAX);
            total = total.and_then(|t| t.checked_add(x));
            x
        })?;
        total.map_or_else(|| fail("lengths above the limit"), |t| Ok((lengths, t)))
    }

    fn maps(&mut self, n: usize, depth: usize, filter: FieldFilter) -> Result<Column<'a>> {
        let (lengths, total) = self.lengths(n)?;
        self.spend(total)?;
        let kind = self.byte()?;
        if !matches!(kind, TEXT | DICTIONARY | DATE | UUID) {
            return fail("field name must be text");
        }
        let mut names = Vec::with_capacity(total);
        for x in self.payload(kind, total, depth, None)?.into_values() {
            let Value::Text(s) = x else {
                return fail("field name must be text");
            };
            self.spend_name(&s, 1)?;
            names.push(s);
        }
        let values = Box::new(self.column(total, depth + 1, None)?);
        let mut rest = &names[..];
        for t in &lengths {
            let (current, r) = rest.split_at(*t);
            let mut seen = SeenNames::default();
            if !current.iter().all(|s| seen.insert(s.as_bytes())) {
                return fail("repeated field");
            }
            rest = r;
        }
        let keep = filter.map(|c| names.iter().map(|s| c.contains(&**s)).collect());
        Ok(Column::Map {
            lengths,
            names,
            values,
            keep,
        })
    }

    fn column(&mut self, n: usize, depth: usize, filter: FieldFilter) -> Result<Column<'a>> {
        if depth > MAX_DEPTH {
            return Err(too_deep());
        }
        let kind = self.byte()?;
        self.column_of_kind(kind, n, depth, filter)
    }

    fn column_of_kind(
        &mut self,
        kind: u8,
        n: usize,
        depth: usize,
        filter: FieldFilter,
    ) -> Result<Column<'a>> {
        if depth > MAX_DEPTH {
            return Err(too_deep());
        }
        self.spend(n)?;
        if kind & HAS_NULLS == 0 {
            return self.payload(kind, n, depth, filter);
        }
        let (nulls, sum) = self.bitmap(n)?;
        let values = Box::new(self.payload(kind & !HAS_NULLS, n - sum, depth, filter)?);
        Ok(Column::Nullable { nulls, values })
    }

    fn payload(
        &mut self,
        kind: u8,
        n: usize,
        depth: usize,
        filter: FieldFilter,
    ) -> Result<Column<'a>> {
        Ok(match kind {
            NULL => Column::Null(n),
            INT => Column::Int(self.ints(n)?),
            FLOAT => {
                let Some(size) = n.checked_mul(8) else {
                    return truncated();
                };
                let d = self.take_bytes(size)?;
                Column::Float(from_planes(d, n, 8).map(f64::from_bits).collect())
            }
            DECIMAL => {
                let e = self.byte()?;
                if e > MAX_SCALE {
                    return fail(format!("invalid scale: {e}"));
                }
                let m = f64::from(10u32.pow(e.into()));
                let v = self.ints(n)?;
                if v.iter().any(|x| x.unsigned_abs() >= DECIMAL_LIMIT as u64) {
                    return fail("integer out of range");
                }
                Column::Float(v.into_iter().map(|x| x as f64 / m).collect())
            }
            TEXT => Column::Text(self.texts(n)?),
            DICTIONARY => {
                let q = self.length()?;
                if q > n {
                    return fail("dictionary larger than its column");
                }
                self.spend(q)?;
                let kind = self.byte()?;
                if !matches!(
                    kind,
                    INT | FLOAT | DECIMAL | TEXT | BIG_INT | DATE | UUID | BYTES
                ) {
                    return fail("dictionary of non-scalar values");
                }
                let distinct = Box::new(self.payload(kind, q, depth, None)?);
                Column::Dictionary {
                    distinct,
                    indices: self.indices(n, q)?,
                }
            }
            BOOL => Column::Bool(self.bitmap(n)?.0),
            LIST => {
                let (lengths, total) = self.lengths(n)?;
                let items = Box::new(self.column(total, depth + 1, filter)?);
                Column::List { lengths, items }
            }
            OBJECT => self.objects(n, depth, filter)?,
            MIXED => {
                let q = self.length()?;
                if q > n {
                    return fail("too many types in a mixed column");
                }
                let tags = self.indices(n, q)?;
                let mut counts = vec![0; q];
                tags.iter().for_each(|t| counts[*t as usize] += 1);
                let columns = counts
                    .into_iter()
                    .map(|c| self.column(c, depth + 1, filter))
                    .collect::<Result<_>>()?;
                Column::Mixed { tags, columns }
            }
            BIG_INT => {
                let v = self.texts(n)?;
                if !v.iter().all(is_valid_integer) {
                    return fail("invalid big integer");
                }
                Column::BigInt(v)
            }
            DATE => Column::Date(self.dates(n)?),
            UUID => {
                let Some(size) = n.checked_mul(16) else {
                    return truncated();
                };
                let u = |c: &[u8]| c.iter().fold(0, |n, b| n << 8 | u128::from(*b));
                Column::Uuid(self.take_bytes(size)?.chunks_exact(16).map(u).collect())
            }
            MAP => self.maps(n, depth, filter)?,
            RECORDS if n > 1 => {
                let one = |_| self.objects(1, depth, filter);
                Column::Records((0..n).map(one).collect::<Result<_>>()?)
            }
            BYTES => {
                let (ends, b) = self.segments(n)?;
                let joined = b.into();
                Column::Bytes(Blobs { joined, ends })
            }
            _ => return fail(format!("unknown type: {kind}")),
        })
    }
}

/// Receives the values of a document whose root is an object, in the order they were written.
///
/// `'a` is the lifetime of the opened document. Texts and columns borrow from it.
pub trait Sink<'a> {
    type Object;
    type Value;
    type Error: From<Error>;

    fn int(&mut self, x: i64) -> std::result::Result<Self::Value, Self::Error>;
    fn float(&mut self, x: f64) -> std::result::Result<Self::Value, Self::Error>;
    /// The text was not checked. Reject it if it is not valid UTF-8.
    fn text(&mut self, x: &'a [u8]) -> std::result::Result<Self::Value, Self::Error>;
    fn null(&mut self) -> std::result::Result<Self::Value, Self::Error>;
    fn bool(&mut self, x: bool) -> std::result::Result<Self::Value, Self::Error>;
    /// A list of objects. Each one was already received.
    fn list(&mut self, x: Vec<Self::Value>) -> std::result::Result<Self::Value, Self::Error>;
    /// Any other value, as a column with one value.
    fn column(&mut self, x: Column<'a>) -> std::result::Result<Self::Value, Self::Error>;
    fn open(&mut self) -> Self::Object;
    /// Adds a field. Returns `false` if the object already has a field with this name. The name
    /// was not checked either: reject it if it is not valid UTF-8.
    fn field(
        &mut self,
        o: &mut Self::Object,
        name: &'a [u8],
        x: Self::Value,
    ) -> std::result::Result<bool, Self::Error>;
    fn close(&mut self, o: Self::Object) -> std::result::Result<Self::Value, Self::Error>;
}

impl<'a> Reader<'a, '_> {
    fn record<D: Sink<'a>>(
        &mut self,
        d: &mut D,
        depth: usize,
    ) -> std::result::Result<D::Value, D::Error> {
        let mut o = d.open();
        let mut scalars = 0;
        loop {
            let (name, kind) = self.raw_name()?;
            if kind == RECORD_END {
                break;
            }
            if kind != TEXT && depth >= MAX_DEPTH {
                return Err(too_deep().into());
            }
            scalars += 1;
            let x = match kind {
                INT => d.int(self.zigzag()?)?,
                TEXT => d.text(self.raw_until_zero()?)?,
                DECIMAL => d.float(self.decimal()?)?,
                NULL => d.null()?,
                BOOL => {
                    let b = self.byte()?;
                    d.bool(b & 1 == 1)?
                }
                OBJECT => self.record(d, depth + 1)?,
                LIST if self.at_record_list() => self.records(d, depth + 1)?,
                _ if kind == OBJECT | HAS_LENGTH || kind == LIST | HAS_LENGTH => {
                    let mut r = Reader {
                        input: self.bytes()?,
                        pos: 0,
                        budget: self.budget,
                        compressed: self.compressed,
                        single_threaded: self.single_threaded,
                    };
                    let x = if kind & !HAS_LENGTH == OBJECT {
                        r.record(d, depth + 1)?
                    } else if r.at_record_list() {
                        r.records(d, depth + 1)?
                    } else {
                        scalars -= 1;
                        d.column(r.column_of_kind(LIST, 1, depth + 1, None)?)?
                    };
                    r.read_to_end(|_| Ok(x))?
                }
                _ => {
                    scalars -= 1;
                    let (absent, c) = if kind & HAS_LENGTH == 0 {
                        self.field_body(kind, 1, depth)?
                    } else {
                        let input = self.bytes()?;
                        self.sized_field(
                            &SizedField {
                                index: 0,
                                kind,
                                input,
                            },
                            1,
                            depth,
                            self.single_threaded,
                        )?
                    };
                    if absent.is_some_and(|a| a[0]) {
                        continue;
                    }
                    d.column(c)?
                }
            };
            if !d.field(&mut o, name, x)? {
                let name = String::from_utf8_lossy(name);
                return Err(Error(format!("repeated field: {name:?}").into()).into());
            }
        }
        self.spend(scalars)?;
        d.close(o)
    }

    fn at_record_list(&self) -> bool {
        matches!(
            self.input[self.pos..],
            [1, OBJECT, ..] | [2..128, RECORDS, ..]
        )
    }

    fn records<D: Sink<'a>>(
        &mut self,
        d: &mut D,
        depth: usize,
    ) -> std::result::Result<D::Value, D::Error> {
        let n = self.byte()?;
        self.byte()?;
        if depth >= MAX_DEPTH {
            return Err(too_deep().into());
        }
        self.spend(n.into())?;
        let mut v = Vec::with_capacity(n.into());
        for _ in 0..n {
            v.push(self.record(d, depth + 1)?);
        }
        d.list(v)
    }
}

fn from_planes(d: &[u8], n: usize, k: usize) -> impl Iterator<Item = u64> + '_ {
    let mut p: [&[u8]; 8] = [&[]; 8];
    for (i, p) in p.iter_mut().enumerate().take(k) {
        *p = &d[i * n..(i + 1) * n];
    }
    (0..n).map(move |i| (0..k).fold(0, |x, b| x | u64::from(p[b][i]) << (8 * b)))
}

type FieldColumn<'a> = (Option<Vec<bool>>, Column<'a>);

#[derive(Default)]
pub(crate) struct SeenNames<'a> {
    few: Vec<&'a [u8]>,
    many: HashSet<&'a [u8], foldhash::fast::RandomState>,
}

impl<'a> SeenNames<'a> {
    pub(crate) fn insert(&mut self, s: &'a [u8]) -> bool {
        if self.many.is_empty() {
            if self.few.contains(&s) {
                return false;
            }
            self.few.push(s);
            if self.few.len() == 16 {
                self.many.extend(self.few.drain(..));
            }
            return true;
        }
        self.many.insert(s)
    }
}

/// Converts a UUID to text.
pub fn uuid_text(u: u128) -> String {
    let h = format!("{u:032x}");
    [&h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..]].join("-")
}

impl Column<'_> {
    fn into_owned(self) -> Column<'static> {
        let boxed = |c: Box<Column<'_>>| Box::new(c.into_owned());
        match self {
            Column::Null(n) => Column::Null(n),
            Column::Bool(v) => Column::Bool(v),
            Column::Int(v) => Column::Int(v),
            Column::Float(v) => Column::Float(v),
            Column::Uuid(v) => Column::Uuid(v),
            Column::BigInt(t) => Column::BigInt(t.into_owned()),
            Column::Text(t) => Column::Text(t.into_owned()),
            Column::Bytes(b) => Column::Bytes(Blobs {
                joined: b.joined.into_owned().into(),
                ends: b.ends,
            }),
            Column::Date(d) => Column::Date(Dates {
                layout: d.layout,
                suffix: d.suffix.into_owned().into(),
                values: d.values,
            }),
            Column::Dictionary { distinct, indices } => Column::Dictionary {
                distinct: boxed(distinct),
                indices,
            },
            Column::List { lengths, items } => Column::List {
                lengths,
                items: boxed(items),
            },
            Column::Object { count, fields } => Column::Object {
                count,
                fields: fields
                    .into_iter()
                    .map(|c| Field {
                        name: c.name.into_owned().into(),
                        absent: c.absent,
                        values: c.values.into_owned(),
                    })
                    .collect(),
            },
            Column::Map {
                lengths,
                names,
                values,
                keep,
            } => Column::Map {
                lengths,
                names,
                values: boxed(values),
                keep,
            },
            Column::Records(v) => Column::Records(v.into_iter().map(Column::into_owned).collect()),
            Column::Mixed { tags, columns } => Column::Mixed {
                tags,
                columns: columns.into_iter().map(Column::into_owned).collect(),
            },
            Column::Nullable { nulls, values } => Column::Nullable {
                nulls,
                values: boxed(values),
            },
        }
    }

    /// Returns the values of the column, in order.
    pub fn into_values(self) -> Vec<Value> {
        match self {
            Column::Null(n) => vec![Value::Null; n],
            Column::Bool(v) => v.into_iter().map(Value::Bool).collect(),
            Column::Int(v) => v.into_iter().map(Value::Int).collect(),
            Column::Float(v) => v.into_iter().map(Value::Float).collect(),
            Column::BigInt(v) => v
                .iter()
                .map(|s| {
                    s.parse()
                        .map_or_else(|_| Value::BigInt(s.into()), Value::Int)
                })
                .collect(),
            Column::Text(v) => v.iter().map(|s| Value::Text(s.into())).collect(),
            Column::Bytes(v) => v.iter().map(|b| Value::Bytes(b.into())).collect(),
            Column::Dictionary { distinct, indices } => {
                let u = distinct.into_values();
                indices.into_iter().map(|i| u[i as usize].clone()).collect()
            }
            Column::Uuid(v) => v
                .into_iter()
                .map(|u| Value::Text(uuid_text(u).into()))
                .collect(),
            Column::Map {
                lengths,
                names,
                values,
                keep,
            } => {
                let mut keep = keep.into_iter().flatten();
                let mut it = names
                    .into_iter()
                    .zip(values.into_values())
                    .map(|pair| keep.next().unwrap_or(true).then_some(pair));
                lengths
                    .into_iter()
                    .map(|t| Value::Object(it.by_ref().take(t).flatten().collect()))
                    .collect()
            }
            Column::Date(d) => {
                let mut s = String::new();
                (0..d.values.len())
                    .map(|i| {
                        s.clear();
                        d.text(i, &mut s);
                        Value::Text(s.as_str().into())
                    })
                    .collect()
            }
            Column::List { lengths, items } => {
                let mut it = items.into_values().into_iter();
                lengths
                    .into_iter()
                    .map(|t| Value::List(it.by_ref().take(t).collect()))
                    .collect()
            }
            Column::Object { count, fields } => {
                let mut cols: Vec<_> = fields
                    .into_iter()
                    .map(|c| {
                        (
                            Arc::<str>::from(&*c.name),
                            c.absent,
                            c.values.into_values().into_iter(),
                        )
                    })
                    .collect();
                (0..count)
                    .map(|i| {
                        let mut o = Vec::with_capacity(cols.len());
                        for (name, absent, v) in &mut cols {
                            if absent.as_ref().is_some_and(|a| a[i]) {
                                continue;
                            }
                            o.extend(v.next().map(|x| (name.clone(), x)));
                        }
                        Value::Object(o)
                    })
                    .collect()
            }
            Column::Records(v) => v.into_iter().flat_map(Column::into_values).collect(),
            Column::Mixed { tags, columns } => {
                let mut cols: Vec<_> = columns
                    .into_iter()
                    .map(|c| c.into_values().into_iter())
                    .collect();
                tags.into_iter()
                    .filter_map(|t| cols[t as usize].next())
                    .collect()
            }
            Column::Nullable { nulls, values } => {
                let mut it = values.into_values().into_iter();
                nulls
                    .into_iter()
                    .filter_map(|null| if null { Some(Value::Null) } else { it.next() })
                    .collect()
            }
        }
    }
}

/// An opened ROJSON document. Its checksum was already verified.
#[derive(Clone, Debug)]
pub struct Document<'a> {
    body: Cow<'a, [u8]>,
    compressed: bool,
    received: usize,
}

impl<'a> Document<'a> {
    /// Verifies the header and the checksum, and decompresses the data if needed.
    pub fn open(b: &'a [u8], options: &Options) -> Result<Self> {
        if !b.starts_with(&MAGIC) {
            return fail("not a ROJSON document");
        }
        let version = b.get(3).copied().unwrap_or(0);
        if version == b'S' {
            return fail("this is a stream: use StreamReader");
        }
        if version & !COMPRESSED != VERSION {
            return fail("unsupported format version");
        }
        let bad_checksum = "checksum mismatch: truncated or corrupted data";
        if b.len() < 9 {
            return fail(bad_checksum);
        }
        let (rest, crc) = b.split_at(b.len() - 4);
        if crc32fast::hash(rest).to_le_bytes() != crc {
            return fail(bad_checksum);
        }
        let data = &rest[4..];
        let compressed = version & COMPRESSED != 0;
        let body = if compressed {
            let mut r = Reader {
                input: data,
                pos: 0,
                budget: &Budget {
                    values: 0.into(),
                    bytes: options.byte_limit(b.len()).into(),
                },
                compressed,
                single_threaded: true,
            };
            r.decompress()?.into()
        } else {
            data.into()
        };
        Ok(Document {
            body,
            compressed,
            received: b.len(),
        })
    }

    /// Sends the values to `d` if the root is an object. Otherwise returns `None`: use
    /// [`Document::root`]. This method ignores [`Options::fields`].
    pub fn record<'b, D: Sink<'b>>(
        &'b self,
        options: &Options,
        d: &mut D,
    ) -> Option<std::result::Result<D::Value, D::Error>> {
        if self.body.first() != Some(&OBJECT) {
            return None;
        }
        let budget = Budget {
            values: options.value_limit(self.received).into(),
            bytes: options.byte_limit(self.received).into(),
        };
        let mut r = Reader {
            input: &self.body,
            pos: 1,
            budget: &budget,
            compressed: self.compressed,
            single_threaded: false,
        };
        let x = r.spend(1).map_err(D::Error::from);
        Some(
            x.and_then(|()| r.record(d, 0))
                .and_then(|x| r.read_to_end(|_| Ok(x)).map_err(D::Error::from)),
        )
    }

    /// Size of the opened data, in bytes.
    pub fn size(&self) -> usize {
        self.body.len()
    }

    /// Reads the root column. Its only value is the document.
    pub fn root(&self, options: &Options) -> Result<Column<'_>> {
        let mut r = Reader {
            input: &self.body,
            pos: 0,
            budget: &Budget {
                values: options.value_limit(self.received).into(),
                bytes: options.byte_limit(self.received).into(),
            },
            compressed: self.compressed,
            single_threaded: false,
        };
        r.read_to_end(|r| r.column(1, 0, options.fields.as_ref()))
    }
}

fn inflate(z: &[u8], size: usize) -> Result<Vec<u8>> {
    thread_local! {
        static DECOMPRESSOR: RefCell<Decompress> = RefCell::new(Decompress::new(false));
    }
    DECOMPRESSOR.with_borrow_mut(|d| {
        d.reset(false);
        let mut out = Vec::with_capacity(size + 1);
        let end = d.decompress_vec(z, &mut out, FlushDecompress::Finish);
        if !matches!(end, Ok(Status::StreamEnd))
            || d.total_in() != z.len() as u64
            || out.len() != size
        {
            return fail("invalid compressed block");
        }
        Ok(out)
    })
}

/// Converts ROJSON bytes back to the original data.
pub fn loads(b: &[u8]) -> Result<Value> {
    loads_with(b, &Options::default())
}

/// Like [`loads`], with options.
pub fn loads_with(b: &[u8], options: &Options) -> Result<Value> {
    let doc = Document::open(b, options)?;
    let root = doc.root(options)?;
    Ok(root.into_values().pop().unwrap_or(Value::Null))
}
