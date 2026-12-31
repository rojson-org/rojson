use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::hash::{BuildHasher, Hash};
use std::iter::Peekable;

use libdeflater::{CompressionLvl, Compressor};

use crate::reader::SeenNames;
use crate::*;

type FastHasher = foldhash::fast::RandomState;
type FastMap<K, V> = HashMap<K, V, FastHasher>;

const LEVEL: i32 = 7;
const SMALL_BODY_LEVEL: i32 = 9;
const SMALL_BODY: usize = 256 << 10;
const MIN_DEFLATE: usize = 48;
const MIN_SIZED_FIELD: usize = 64;
const MIN_SIZED_RECORD_FIELD: usize = 1024;
const MIN_ZERO_TERMINATED: usize = 48;
const MIN_COMPRESSIBILITY_CHECK: usize = 64 << 10;
const MEAN_ZERO_TERMINATED: usize = 6;
const MIN_BLOCK: usize = 4 << 10;
const MIN_BLOCK_DOCUMENT: usize = 64 << 10;
const MEAN_BLOCK: usize = 32 << 10;
const MIN_PARALLEL_BYTES: usize = 256 << 10;
const MIN_PARALLEL_CELLS: usize = 100_000;
const MIN_MAP_FIELDS: usize = 32;
const MAX_FORM_FIELDS: usize = 1024;
const MAX_RECORDS: usize = 16;

fn varint(out: &mut Vec<u8>, mut n: u64) {
    while n > 127 {
        out.push(n as u8 | 128);
        n >>= 7;
    }
    out.push(n as u8);
}

fn varint_size(n: u64) -> usize {
    (64 - (n | 1).leading_zeros() as usize).div_ceil(7)
}

fn zigzag(n: i64) -> u64 {
    ((n << 1) ^ (n >> 63)) as u64
}

fn bytes(out: &mut Vec<u8>, b: &[u8]) {
    varint(out, b.len() as u64);
    out.extend_from_slice(b);
}

fn bit_width(max: u64) -> usize {
    match 64 - max.leading_zeros() as usize {
        3 => 4,
        b => match b {
            0..=2 | 4 => b,
            _ => b.next_power_of_two().max(8),
        },
    }
}

fn uints_size(n: usize, max: u64) -> usize {
    match n {
        0 => 0,
        1 => varint_size(max),
        _ => 1 + (n * bit_width(max)).div_ceil(8),
    }
}

fn pack_bits(out: &mut Vec<u8>, v: impl Iterator<Item = u8>, w: usize) {
    let (mut acc, mut bits) = (0, 0);
    for x in v {
        acc |= x << bits;
        bits += w;
        if bits == 8 {
            out.push(acc);
            (acc, bits) = (0, 0);
        }
    }
    if bits > 0 {
        out.push(acc);
    }
}

fn byte_planes(out: &mut Vec<u8>, v: impl ExactSizeIterator<Item = u64> + Clone, k: usize) {
    out.reserve(v.len() * k);
    for b in 0..k {
        out.extend(v.clone().map(|x| (x >> (8 * b)) as u8));
    }
}

fn uints(out: &mut Vec<u8>, v: impl ExactSizeIterator<Item = u64> + Clone, max: u64) {
    if v.len() < 2 {
        return v.for_each(|x| varint(out, x));
    }
    let w = bit_width(max);
    out.push(w as u8);
    match w {
        0 => {}
        1 | 2 | 4 => pack_bits(out, v.map(|x| x as u8), w),
        _ => byte_planes(out, v, w / 8),
    }
}

fn bitmap(out: &mut Vec<u8>, v: impl Iterator<Item = bool>) {
    pack_bits(out, v.map(u8::from), 1);
}

struct IntPlan {
    delta: bool,
    min: i64,
    range: u64,
    size: usize,
}

fn plan(v: &[i64]) -> IntPlan {
    let (lo, hi) = v
        .iter()
        .fold((i64::MAX, i64::MIN), |(a, b), x| (a.min(*x), b.max(*x)));
    let range = hi.wrapping_sub(lo) as u64;
    let size = if v.len() < 2 {
        varint_size(zigzag(lo))
    } else {
        1 + varint_size(zigzag(lo)) + uints_size(v.len(), range)
    };
    let base = IntPlan {
        delta: false,
        min: lo,
        range,
        size,
    };
    if v.len() < 2 {
        return base;
    }
    let (mut lo, mut hi, mut fits) = (i64::MAX, i64::MIN, true);
    for p in v.windows(2) {
        let (d, overflowed) = p[1].overflowing_sub(p[0]);
        fits &= !overflowed;
        lo = lo.min(d);
        hi = hi.max(d);
    }
    let range = hi.wrapping_sub(lo) as u64;
    let size =
        1 + varint_size(zigzag(v[0])) + varint_size(zigzag(lo)) + uints_size(v.len() - 1, range);
    if fits && size < base.size {
        IntPlan {
            delta: true,
            min: lo,
            range,
            size,
        }
    } else {
        base
    }
}

fn ints(out: &mut Vec<u8>, v: &[i64], p: &IntPlan) {
    if v.len() < 2 {
        return varint(out, zigzag(p.min));
    }
    out.push(u8::from(p.delta));
    if p.delta {
        varint(out, zigzag(v[0]));
        varint(out, zigzag(p.min));
        let d = v
            .windows(2)
            .map(|w| w[1].wrapping_sub(w[0]).wrapping_sub(p.min) as u64);
        uints(out, d, p.range);
    } else {
        varint(out, zigzag(p.min));
        uints(out, v.iter().map(|x| x.wrapping_sub(p.min) as u64), p.range);
    }
}

struct ByteStrings<'a> {
    items: Vec<&'a [u8]>,
    joined: Option<&'a [u8]>,
}

fn total_and_max(v: &[&[u8]]) -> (usize, u64) {
    v.iter()
        .fold((0, 0), |(t, m), s| (t + s.len(), m.max(s.len() as u64)))
}

fn texts(out: &mut Vec<u8>, t: &ByteStrings<'_>, zero_terminated: bool) {
    let (total, max) = total_and_max(&t.items);
    if zero_terminated
        && t.items.len() > 1
        && total + t.items.len() >= MIN_ZERO_TERMINATED
        && total >= MEAN_ZERO_TERMINATED * t.items.len()
        && !t.items.iter().any(|s| s.contains(&0))
    {
        out.reserve(total + t.items.len() + 1);
        out.push(ZERO_TERMINATED);
        for s in &t.items {
            out.extend_from_slice(s);
            out.push(0);
        }
        return;
    }
    uints(out, t.items.iter().map(|s| s.len() as u64), max);
    if let Some(b) = t.joined {
        return out.extend_from_slice(b);
    }
    out.reserve(total);
    t.items.iter().for_each(|s| out.extend_from_slice(s));
}

fn scaled(x: f64, m: f64) -> Option<i64> {
    let y = x * m;
    let i = (y + 0.5f64.copysign(y)) as i64;
    let fits = !y.is_nan() && i.unsigned_abs() < DECIMAL_LIMIT as u64;
    (fits && i as f64 / m == x && (i != 0 || x.is_sign_positive())).then_some(i)
}

fn scales() -> impl Iterator<Item = (u8, f64)> {
    (0..=MAX_SCALE).map(|e| (e, f64::from(10u32.pow(e.into()))))
}

fn decimal(v: &[f64]) -> Option<(u8, Vec<i64>)> {
    let mut out = Vec::with_capacity(v.len());
    scales().find_map(|(e, m)| {
        out.clear();
        for &x in v {
            out.push(scaled(x, m)?);
        }
        Some((e, std::mem::take(&mut out)))
    })
}

#[derive(Clone, Debug, Default)]
struct Segments {
    buf: Vec<u8>,
    ends: Vec<usize>,
}

impl Segments {
    #[inline]
    fn push(&mut self, x: &[u8]) {
        self.buf.extend_from_slice(x);
        self.ends.push(self.buf.len());
    }

    fn append(&mut self, other: &Segments) {
        let start = self.buf.len();
        self.buf.extend_from_slice(&other.buf);
        self.ends.extend(other.ends.iter().map(|f| start + f));
    }

    fn get(&self, i: usize) -> &[u8] {
        let start = if i == 0 { 0 } else { self.ends[i - 1] };
        &self.buf[start..self.ends[i]]
    }

    fn all(&self) -> Vec<&[u8]> {
        let mut start = 0;
        self.ends
            .iter()
            .map(|end| &self.buf[std::mem::replace(&mut start, *end)..*end])
            .collect()
    }

    fn texts(&self) -> ByteStrings<'_> {
        ByteStrings {
            items: self.all(),
            joined: Some(&self.buf),
        }
    }
}

/// A column that you fill. Each call adds one value.
///
/// ```
/// use rojson::Builder;
/// let mut builder = Builder::default();
/// let people = builder.list(2);
/// for (name, age) in [("Kelly", 34), ("Lucas", 28)] {
///     let mut row = people.object(2);
///     row.field("name").text(name);
///     row.field("age").int(age);
/// }
/// let bytes = builder.finish(true)?;
/// # assert!(rojson::loads(&bytes).is_ok());
/// # Ok::<(), rojson::Error>(())
/// ```
#[derive(Clone, Debug, Default)]
pub struct Builder {
    n: usize,
    nulls: Vec<usize>,
    data: Data,
}

#[derive(Clone, Debug, Default)]
enum Data {
    #[default]
    Empty,
    Bool(Vec<bool>),
    Int(Vec<i64>),
    BigInt(Segments),
    Float(Vec<f64>),
    Text(Segments),
    Bytes(Segments),
    List(Vec<usize>, Box<Builder>),
    Object(Box<Objects>),
    Map(Box<Maps>),
    Mixed(Vec<u8>, Vec<Builder>),
}

#[derive(Clone, Debug, Default)]
struct Objects {
    n: usize,
    total: usize,
    fields: Vec<FieldBuilder>,
    index: FastMap<Box<str>, usize>,
    next: usize,
    reviewed: usize,
    repeated: Option<Box<str>>,
}

#[derive(Clone, Debug)]
struct FieldBuilder {
    name: Box<str>,
    tag: usize,
    last: usize,
    present: Option<Vec<usize>>,
    values: Builder,
}

impl FieldBuilder {
    #[inline]
    fn extend_present(&mut self, pending: usize, from: usize, n: usize) {
        if self.last != from && self.present.is_none() {
            self.present = Some((0..self.values.n + pending).collect());
        }
        if let Some(p) = &mut self.present {
            p.extend(from..from + n);
        }
        self.last = from + n;
    }
}

#[derive(Clone, Debug, Default)]
struct Maps {
    lengths: Vec<usize>,
    names: Segments,
    distinct: HashSet<u64, FastHasher>,
    hasher: FastHasher,
    values: Builder,
    reviewed: usize,
}

fn better_as_map(k: usize, n: usize, total: usize, mixed: impl Fn() -> bool) -> bool {
    k > MIN_MAP_FIELDS
        && (k.saturating_mul(n) > 8 * total || (total < 4 * k && (k > MAX_FORM_FIELDS || !mixed())))
}

impl Objects {
    fn field(&mut self, name: &str) -> &mut Builder {
        let i = match self.fields.get(self.next) {
            Some(c) if *c.name == *name => self.next,
            _ => self.find_or_add(name),
        };
        self.receive(i)
    }

    #[inline]
    fn receive(&mut self, i: usize) -> &mut Builder {
        self.next = i + 1;
        self.total += 1;
        if self.fields[i].last + 1 != self.n {
            self.out_of_sequence(i);
        }
        let c = &mut self.fields[i];
        if let Some(p) = &mut c.present {
            p.push(self.n - 1);
        }
        c.last = self.n;
        &mut c.values
    }

    #[cold]
    fn out_of_sequence(&mut self, i: usize) {
        let c = &mut self.fields[i];
        if c.last == self.n {
            self.repeated.get_or_insert_with(|| c.name.clone());
        } else if c.present.is_none() {
            c.present = Some((0..c.values.n).collect());
        }
    }

    fn find_or_add(&mut self, name: &str) -> usize {
        let found = if self.index.is_empty() {
            self.fields.iter().position(|c| *c.name == *name)
        } else {
            self.index.get(name).copied()
        };
        found.unwrap_or_else(|| {
            let i = self.fields.len();
            self.fields.push(FieldBuilder {
                name: name.into(),
                tag: 0,
                last: 0,
                present: None,
                values: Builder::default(),
            });
            if !self.index.is_empty() {
                self.index.insert(name.into(), i);
            } else if i == 16 {
                let names = self.fields.iter().enumerate();
                self.index = names.map(|(i, c)| (c.name.clone(), i)).collect();
            }
            i
        })
    }

    fn append(&mut self, other: Objects) {
        let before = self.n;
        self.n += other.n;
        self.total += other.total;
        if let Some(name) = other.repeated {
            self.repeated.get_or_insert(name);
        }
        for (j, c) in other.fields.into_iter().enumerate() {
            let same = self.fields.get(j).is_some_and(|x| x.name == c.name);
            let i = if same { j } else { self.find_or_add(&c.name) };
            let current = &mut self.fields[i];
            match &c.present {
                None => current.extend_present(0, before, c.values.n),
                Some(p) => p
                    .iter()
                    .enumerate()
                    .for_each(|(k, i)| current.extend_present(k, before + i, 1)),
            }
            current.values.append(c.values);
        }
    }

    fn better_as_map(&self) -> bool {
        let classes = || self.fields.iter().map(|c| c.values.data.class());
        let mixed = || {
            let mut c = classes().filter(|c| *c != NULL);
            c.next().is_some_and(|a| a == MIXED || c.any(|b| b != a))
        };
        better_as_map(self.fields.len(), self.n, self.total, mixed)
            || (self.n == 1 && self.has_control_in_names())
    }

    fn has_control_in_names(&self) -> bool {
        self.fields.iter().any(|c| c.name.bytes().any(|b| b < 0x20))
    }

    fn better_as_records(&self) -> bool {
        (2..=MAX_RECORDS).contains(&self.n)
            && self.fields.len() * self.n >= 2 * self.total
            && self.total > 0
            && !self.has_control_in_names()
    }
}

impl Maps {
    fn field(&mut self, name: &str) -> &mut Builder {
        self.names.push(name.as_bytes());
        self.distinct.insert(self.hasher.hash_one(name));
        if let Some(t) = self.lengths.last_mut() {
            *t += 1;
        }
        &mut self.values
    }

    fn better_as_map(&self) -> bool {
        let n = self.lengths.len();
        let mixed = || matches!(self.values.data, Data::Mixed(..));
        better_as_map(self.distinct.len(), n, self.names.ends.len(), mixed)
            || (n == 1 && self.names.buf.iter().any(|b| *b < 0x20))
    }
}

/// Result of [`Row::tagged_field`].
pub enum Tagged<'a> {
    /// The next field has this tag.
    Found(&'a mut Builder),
    /// It does not. Call [`Row::field`] with the name.
    NameNeeded,
}

/// The object being written.
pub struct Row<'a>(Target<'a>);

enum Target<'a> {
    Object(&'a mut Objects),
    Map(&'a mut Maps),
}

impl Row<'_> {
    /// Returns the column of the field. Add exactly one value to it.
    pub fn field(&mut self, name: &str) -> &mut Builder {
        match &mut self.0 {
            Target::Object(o) => o.field(name),
            Target::Map(m) => m.field(name),
        }
    }

    /// A faster [`Row::field`]. The tag is a number that stands for the name, such as its address.
    /// The same tag must always mean the same name.
    #[inline]
    pub fn tagged_field(&mut self, tag: usize) -> Tagged<'_> {
        if let Target::Object(o) = &mut self.0 {
            if o.fields.get(o.next).is_some_and(|c| c.tag == tag) {
                return Tagged::Found(o.receive(o.next));
            }
        }
        Tagged::NameNeeded
    }

    /// The column of the last field.
    pub fn last(&mut self) -> &mut Builder {
        match &mut self.0 {
            Target::Object(o) => &mut o.fields[o.next - 1].values,
            Target::Map(m) => &mut m.values,
        }
    }

    /// Gives a tag to the last field, if it has none. Returns `true` if it did.
    pub fn tag(&mut self, tag: usize) -> bool {
        if let Target::Object(o) = &mut self.0 {
            let c = &mut o.fields[o.next - 1];
            if c.tag == 0 {
                c.tag = tag;
                return true;
            }
        }
        false
    }
}

impl Builder {
    pub fn null(&mut self) {
        self.nulls.push(self.n);
        self.n += 1;
    }

    pub fn bool(&mut self, x: bool) {
        match &mut self.data {
            Data::Bool(v) => v.push(x),
            _ => return self.part(BOOL).bool(x),
        }
        self.n += 1;
    }

    #[inline]
    pub fn int(&mut self, x: i64) {
        match &mut self.data {
            Data::Int(v) => v.push(x),
            Data::BigInt(v) => v.push(x.to_string().as_bytes()),
            _ => return self.part(INT).int(x),
        }
        self.n += 1;
    }

    /// Adds an integer of any size, given in decimal.
    pub fn integer(&mut self, s: &str) -> Result<()> {
        if !is_valid_integer(s) {
            return fail("invalid integer, or integer too large");
        }
        if let Ok(x) = s.parse() {
            self.int(x);
            return Ok(());
        }
        match &mut self.data {
            Data::BigInt(v) => v.push(s.as_bytes()),
            Data::Int(v) => {
                let mut t = Segments::default();
                v.iter().for_each(|x| t.push(x.to_string().as_bytes()));
                t.push(s.as_bytes());
                self.data = Data::BigInt(t);
            }
            _ => return self.part(INT).integer(s),
        }
        self.n += 1;
        Ok(())
    }

    #[inline]
    pub fn float(&mut self, x: f64) {
        match &mut self.data {
            Data::Float(v) => v.push(x),
            _ => return self.part(FLOAT).float(x),
        }
        self.n += 1;
    }

    #[inline]
    pub fn text(&mut self, s: &str) {
        match &mut self.data {
            Data::Text(v) => v.push(s.as_bytes()),
            _ => return self.part(TEXT).text(s),
        }
        self.n += 1;
    }

    pub fn bytes(&mut self, b: &[u8]) {
        match &mut self.data {
            Data::Bytes(v) => v.push(b),
            _ => return self.part(BYTES).bytes(b),
        }
        self.n += 1;
    }

    /// Starts a list and returns the column of its items. Add exactly `length` values to it.
    pub fn list(&mut self, length: usize) -> &mut Builder {
        let d = self.compound(LIST);
        if let Data::List(t, items) = d {
            t.push(length);
            return items;
        }
        unreachable!("compound(LIST) returns a list")
    }

    /// Starts an object. `expected_fields` may be an estimate.
    pub fn object(&mut self, expected_fields: usize) -> Row<'_> {
        let d = self.compound(OBJECT);
        match d {
            Data::Object(o) if o.n == 0 && expected_fields > MIN_MAP_FIELDS => {
                *d = Data::Map(Box::default());
            }
            Data::Object(o)
                if o.fields.len() > MIN_MAP_FIELDS
                    && o.total >= 2 * o.reviewed
                    && o.better_as_map() =>
            {
                *d = o.to_map();
            }
            Data::Map(m) if m.names.ends.len() >= 2 * m.reviewed && !m.better_as_map() => {
                *d = m.to_object();
            }
            _ => {}
        }
        Row(match d {
            Data::Object(o) => {
                o.n += 1;
                o.next = 0;
                Target::Object(o)
            }
            Data::Map(m) => {
                m.lengths.push(0);
                Target::Map(m)
            }
            _ => unreachable!("compound(OBJECT) returns an object"),
        })
    }

    /// Adds all values of another column, in order. This column keeps its own field tags.
    pub fn append(&mut self, other: Builder) {
        if self.n == 0 {
            *self = other;
            return;
        }
        let same_layout = matches!(other.data, Data::Empty)
            || (self.data.class() == other.data.class()
                && !matches!(self.data, Data::Mixed(..) | Data::BigInt(_) | Data::Map(_))
                && !matches!(other.data, Data::BigInt(_) | Data::Map(_)));
        if !same_layout {
            let mut c = Cursor::new(&other);
            return (0..other.n).for_each(|_| c.copy_next(self));
        }
        match (&mut self.data, other.data) {
            (Data::Bool(a), Data::Bool(b)) => a.extend(b),
            (Data::Int(a), Data::Int(b)) => a.extend(b),
            (Data::Float(a), Data::Float(b)) => a.extend(b),
            (Data::Text(a), Data::Text(b)) | (Data::Bytes(a), Data::Bytes(b)) => a.append(&b),
            (Data::List(a, items), Data::List(b, others)) => {
                a.extend(b);
                items.append(*others);
            }
            (Data::Object(a), Data::Object(b)) => a.append(*b),
            _ => {}
        }
        self.nulls.extend(other.nulls.iter().map(|i| self.n + i));
        self.n += other.n;
    }

    /// Copies the field tags to `tags`, in order. Returns `true` if [`Builder::objects`] can be
    /// used on this column.
    pub fn tags(&self, tags: &mut Vec<usize>) -> bool {
        tags.clear();
        if let Data::Object(o) = &self.data {
            if o.fields.len() <= MIN_MAP_FIELDS {
                tags.extend(o.fields.iter().map(|c| c.tag));
            }
        }
        !tags.is_empty() && !tags.contains(&0)
    }

    /// Adds `n` objects with the fields of [`Builder::tags`], in that order. `has(i, j)` tells
    /// whether object `i` has field `j`. Without it, every object has every field. Then add the
    /// values to each returned column: one for each object that has the field.
    pub fn objects(
        &mut self,
        n: usize,
        has: Option<impl Fn(usize, usize) -> bool>,
    ) -> impl Iterator<Item = &mut Builder> {
        self.n += n;
        let fields = match &mut self.data {
            Data::Object(o) => {
                let before = o.n;
                o.n += n;
                for (j, c) in o.fields.iter_mut().enumerate() {
                    let Some(has) = &has else {
                        o.total += n;
                        c.extend_present(0, before, n);
                        continue;
                    };
                    let mut pending = 0;
                    for i in (0..n).filter(|i| has(*i, j)) {
                        c.extend_present(pending, before + i, 1);
                        pending += 1;
                    }
                    o.total += pending;
                }
                &mut o.fields[..]
            }
            _ => &mut [],
        };
        fields.iter_mut().map(|c| &mut c.values)
    }

    fn compound(&mut self, class: u8) -> &mut Data {
        let m = if self.data.class() == class {
            self
        } else {
            self.part(class)
        };
        m.n += 1;
        &mut m.data
    }

    #[inline(never)]
    fn part(&mut self, class: u8) -> &mut Builder {
        if matches!(self.data, Data::Empty) {
            self.data = Data::new(class);
            return self;
        }
        if !matches!(self.data, Data::Mixed(..)) {
            let n = self.n - self.nulls.len();
            let first = Builder {
                n,
                nulls: Vec::new(),
                data: std::mem::take(&mut self.data),
            };
            self.data = Data::Mixed(vec![0; n], vec![first]);
        }
        self.n += 1;
        let Data::Mixed(tags, parts) = &mut self.data else {
            unreachable!("the column was just made mixed")
        };
        let found = parts.iter().position(|p| p.data.class() == class);
        let i = found.unwrap_or_else(|| {
            parts.push(Builder {
                data: Data::new(class),
                ..Builder::default()
            });
            parts.len() - 1
        });
        tags.push(i as u8);
        &mut parts[i]
    }

    /// Adds a complete [`Value`].
    pub fn value(&mut self, x: &Value) -> Result<()> {
        self.value_at(x, 0)
    }

    fn value_at(&mut self, x: &Value, depth: usize) -> Result<()> {
        if depth > MAX_DEPTH {
            return too_deep();
        }
        match x {
            Value::Null => self.null(),
            Value::Bool(b) => self.bool(*b),
            Value::Int(i) => self.int(*i),
            Value::BigInt(s) => self.integer(s)?,
            Value::Float(f) => self.float(*f),
            Value::Text(s) => self.text(s),
            Value::Bytes(b) => self.bytes(b),
            Value::List(v) => {
                let items = self.list(v.len());
                return v.iter().try_for_each(|y| items.value_at(y, depth + 1));
            }
            Value::Object(o) => {
                let mut row = self.object(o.len());
                return o
                    .iter()
                    .try_for_each(|(k, y)| row.field(k).value_at(y, depth + 1));
            }
        }
        Ok(())
    }

    fn is_small(&self) -> bool {
        fn spend(m: &Builder, balance: &mut usize) -> bool {
            let here = match &m.data {
                Data::Empty => 0,
                Data::Bool(v) => v.len() / 8,
                Data::Int(v) => v.len(),
                Data::Float(v) => 2 * v.len(),
                Data::BigInt(t) | Data::Text(t) | Data::Bytes(t) => t.buf.len() + t.ends.len(),
                Data::List(t, _) => t.len(),
                Data::Object(_) => 0,
                Data::Map(m) => m.names.buf.len(),
                Data::Mixed(t, _) => t.len(),
            };
            let Some(rest) = balance.checked_sub(here) else {
                return false;
            };
            *balance = rest;
            match &m.data {
                Data::List(_, items) => spend(items, balance),
                Data::Object(o) => o.fields.iter().all(|c| spend(&c.values, balance)),
                Data::Map(m) => spend(&m.values, balance),
                Data::Mixed(_, parts) => parts.iter().all(|p| spend(p, balance)),
                _ => true,
            }
        }
        spend(self, &mut { MIN_BLOCK_DOCUMENT })
    }

    /// Returns the ROJSON bytes. The column must hold exactly one value: the document.
    pub fn finish(&self, compress: bool) -> Result<Vec<u8>> {
        if self.n != 1 {
            return fail("a document holds exactly one value");
        }
        let mut s = Output::document(compress && self.is_small());
        column(&mut s, Header::default(), self, 0)?;
        Ok(seal(s, compress))
    }
}

impl Data {
    fn class(&self) -> u8 {
        match self {
            Data::Empty => NULL,
            Data::Bool(_) => BOOL,
            Data::Int(_) | Data::BigInt(_) => INT,
            Data::Float(_) => FLOAT,
            Data::Text(_) => TEXT,
            Data::Bytes(_) => BYTES,
            Data::List(..) => LIST,
            Data::Object(_) | Data::Map(_) => OBJECT,
            Data::Mixed(..) => MIXED,
        }
    }

    fn new(class: u8) -> Self {
        match class {
            BOOL => Data::Bool(Vec::new()),
            INT => Data::Int(Vec::new()),
            FLOAT => Data::Float(Vec::new()),
            TEXT => Data::Text(Segments::default()),
            BYTES => Data::Bytes(Segments::default()),
            LIST => Data::List(Vec::new(), Box::default()),
            _ => Data::Object(Box::default()),
        }
    }
}

struct Cursor<'a> {
    source: &'a Builder,
    i: usize,
    null: usize,
    value: usize,
    children: Vec<Cursor<'a>>,
}

impl<'a> Cursor<'a> {
    fn new(m: &'a Builder) -> Self {
        let children = match &m.data {
            Data::List(_, items) => vec![Cursor::new(items)],
            Data::Object(o) => o.cursors(),
            Data::Map(m) => vec![Cursor::new(&m.values)],
            Data::Mixed(_, parts) => parts.iter().map(Cursor::new).collect(),
            _ => Vec::new(),
        };
        Cursor {
            source: m,
            i: 0,
            null: 0,
            value: 0,
            children,
        }
    }

    fn copy_next(&mut self, target: &mut Builder) {
        let i = self.i;
        self.i += 1;
        if self.source.nulls.get(self.null) == Some(&i) {
            self.null += 1;
            return target.null();
        }
        let v = self.value;
        self.value += 1;
        match &self.source.data {
            Data::Empty => unreachable!("an empty column only holds nulls"),
            Data::Bool(x) => target.bool(x[v]),
            Data::Int(x) => target.int(x[v]),
            Data::Float(x) => target.float(x[v]),
            Data::Bytes(x) => target.bytes(x.get(v)),
            Data::Text(x) => target.text(as_text(x.get(v))),
            Data::BigInt(x) => target
                .integer(as_text(x.get(v)))
                .expect("integers are validated when added"),
            Data::List(t, _) => {
                let items = target.list(t[v]);
                (0..t[v]).for_each(|_| self.children[0].copy_next(items));
            }
            Data::Object(o) => {
                let mut row = target.object(o.fields.len());
                o.copy_row(v, &mut self.children, &mut row);
            }
            Data::Map(m) => {
                let start = self.children[0].i;
                let mut row = target.object(m.lengths[v]);
                for j in start..start + m.lengths[v] {
                    self.children[0].copy_next(row.field(as_text(m.names.get(j))));
                }
            }
            Data::Mixed(tags, _) => self.children[usize::from(tags[v])].copy_next(target),
        }
    }
}

fn as_text(b: &[u8]) -> &str {
    std::str::from_utf8(b).expect("only text is stored here")
}

impl Objects {
    fn cursors(&self) -> Vec<Cursor<'_>> {
        self.fields.iter().map(|c| Cursor::new(&c.values)).collect()
    }

    fn copy_row(&self, i: usize, cursors: &mut [Cursor<'_>], row: &mut Row<'_>) {
        for (c, cursor) in self.fields.iter().zip(cursors) {
            let has = match &c.present {
                Some(p) => p.get(cursor.i) == Some(&i),
                None => i < c.values.n,
            };
            if has {
                cursor.copy_next(row.field(&c.name));
            }
        }
    }

    fn to_map(&self) -> Data {
        let mut m = Box::<Maps>::default();
        let mut cursors = self.cursors();
        for i in 0..self.n {
            m.lengths.push(0);
            self.copy_row(i, &mut cursors, &mut Row(Target::Map(&mut m)));
        }
        m.reviewed = self.total;
        Data::Map(m)
    }
}

impl Maps {
    fn to_object(&self) -> Data {
        let mut o = Box::<Objects>::default();
        let mut cursor = Cursor::new(&self.values);
        for t in &self.lengths {
            o.n += 1;
            o.next = 0;
            for _ in 0..*t {
                let name = as_text(self.names.get(cursor.i));
                cursor.copy_next(o.field(name));
            }
        }
        o.reviewed = self.names.ends.len();
        Data::Object(o)
    }
}

#[derive(Default)]
struct Header {
    flags: u8,
    bitmaps: Vec<u8>,
}

impl Header {
    fn write(&self, out: &mut Vec<u8>, kind: u8) {
        out.push(kind | self.flags);
        out.extend_from_slice(&self.bitmaps);
    }
}

enum Scalars<'a> {
    Int(Cow<'a, [i64]>, IntPlan),
    Decimal(u8, Vec<i64>, IntPlan),
    Float(Vec<u64>),
    Segments(u8, ByteStrings<'a>),
    Date(Dates<'a>, IntPlan),
    Uuid(Vec<u128>),
}

impl<'a> Scalars<'a> {
    fn from_ints(v: impl Into<Cow<'a, [i64]>>) -> Self {
        let v = v.into();
        let p = plan(&v);
        Scalars::Int(v, p)
    }

    fn from_floats(v: &[f64]) -> Self {
        match decimal(v) {
            Some((e, i)) => {
                let p = plan(&i);
                Scalars::Decimal(e, i, p)
            }
            None => Scalars::Float(v.iter().map(|x| x.to_bits()).collect()),
        }
    }

    fn from_texts(t: ByteStrings<'a>) -> Self {
        let v = &t.items;
        if let Some(u) = v.iter().map(|s| parse_uuid(s)).collect() {
            return Scalars::Uuid(u);
        }
        match dates::detect(v) {
            Some(d) => {
                let p = plan(&d.values);
                Scalars::Date(d, p)
            }
            None => Scalars::Segments(TEXT, t),
        }
    }

    fn kind(&self) -> u8 {
        match self {
            Scalars::Int(..) => INT,
            Scalars::Decimal(..) => DECIMAL,
            Scalars::Float(_) => FLOAT,
            Scalars::Segments(t, _) => *t,
            Scalars::Date(..) => DATE,
            Scalars::Uuid(_) => UUID,
        }
    }

    fn len(&self) -> usize {
        match self {
            Scalars::Int(v, _) => v.len(),
            Scalars::Decimal(_, v, _) => v.len(),
            Scalars::Float(v) => v.len(),
            Scalars::Segments(_, t) => t.items.len(),
            Scalars::Date(d, _) => d.values.len(),
            Scalars::Uuid(v) => v.len(),
        }
    }

    fn size(&self) -> usize {
        match self {
            Scalars::Int(_, p) => p.size,
            Scalars::Decimal(_, _, p) => 1 + p.size,
            Scalars::Float(v) => 8 * v.len(),
            Scalars::Segments(_, t) => {
                let (total, max) = total_and_max(&t.items);
                uints_size(t.items.len(), max) + total
            }
            Scalars::Date(d, p) => 2 + d.suffix.len() + p.size,
            Scalars::Uuid(v) => 16 * v.len(),
        }
    }

    fn payload(&self, out: &mut Vec<u8>, solid: bool) {
        match self {
            Scalars::Int(v, p) => ints(out, v, p),
            Scalars::Decimal(e, v, p) => {
                out.push(*e);
                ints(out, v, p);
            }
            Scalars::Float(v) => byte_planes(out, v.iter().copied(), 8),
            Scalars::Segments(t, v) => texts(out, v, solid && *t != BYTES),
            Scalars::Date(d, p) => {
                out.push(d.layout);
                bytes(out, d.suffix.as_bytes());
                ints(out, &d.values, p);
            }
            Scalars::Uuid(v) => v
                .iter()
                .for_each(|u| out.extend_from_slice(&u.to_be_bytes())),
        }
    }

    fn dictionary(&self) -> Option<(Scalars<'a>, Vec<u32>)> {
        let with_plan = |v: Vec<i64>| {
            let p = plan(&v);
            (v, p)
        };
        Some(match self {
            Scalars::Int(v, _) => {
                let (u, i) = distinct(v)?;
                (Scalars::from_ints(u), i)
            }
            Scalars::Decimal(e, v, _) => {
                let (u, i) = distinct(v)?;
                let (u, p) = with_plan(u);
                (Scalars::Decimal(*e, u, p), i)
            }
            Scalars::Float(v) => distinct(v).map(|(u, i)| (Scalars::Float(u), i))?,
            Scalars::Segments(t, x) => distinct(&x.items).map(|(items, i)| {
                let joined = None;
                (Scalars::Segments(*t, ByteStrings { items, joined }), i)
            })?,
            Scalars::Uuid(v) => distinct(v).map(|(u, i)| (Scalars::Uuid(u), i))?,
            Scalars::Date(d, _) => {
                let (u, i) = distinct(&d.values)?;
                let (values, p) = with_plan(u);
                let d = Dates {
                    layout: d.layout,
                    suffix: d.suffix.clone(),
                    values,
                };
                (Scalars::Date(d, p), i)
            }
        })
    }

    fn write(&self, s: &mut Output, header: &Header) {
        let (out, solid) = (&mut s.buf, s.solid);
        let (n, size) = (self.len(), self.size());
        if size > n {
            if let Some((u, indices)) = self.dictionary() {
                let q = u.len() as u64;
                if varint_size(q) + 1 + u.size() + uints_size(n, q - 1) < size {
                    header.write(out, DICTIONARY);
                    varint(out, q);
                    out.push(u.kind());
                    u.payload(out, solid);
                    return uints(out, indices.iter().map(|i| u64::from(*i)), q - 1);
                }
            }
        }
        header.write(out, self.kind());
        out.reserve(size);
        self.payload(out, solid);
    }
}

fn distinct<K: Hash + Eq + Copy>(v: &[K]) -> Option<(Vec<K>, Vec<u32>)> {
    const SAMPLE: usize = 1024;
    let mut pos: FastMap<K, u32> = FastMap::default();
    let mut distinct = Vec::new();
    let mut indices = Vec::with_capacity(v.len());
    for x in v {
        let i = *pos.entry(*x).or_insert_with(|| {
            distinct.push(*x);
            distinct.len() as u32 - 1
        });
        if distinct.len() * 2 > v.len()
            || (distinct.len() == SAMPLE && indices.len() == SAMPLE - 1 && v.len() > SAMPLE)
        {
            return None;
        }
        indices.push(i);
    }
    Some((distinct, indices))
}

fn parse_uuid(s: &[u8]) -> Option<u128> {
    let b: &[u8; 36] = s.try_into().ok()?;
    b.iter()
        .enumerate()
        .try_fold(0u128, |n, (i, c)| match (i, c) {
            (8 | 13 | 18 | 23, b'-') => Some(n),
            (8 | 13 | 18 | 23, _) => None,
            (_, b'0'..=b'9') => Some(n << 4 | u128::from(c - b'0')),
            (_, b'a'..=b'f') => Some(n << 4 | u128::from(c - b'a' + 10)),
            _ => None,
        })
}

#[derive(Default)]
struct Output {
    buf: Vec<u8>,
    blocks: Vec<Block>,
    solid: bool,
    single_threaded: bool,
}

const HEADER_LEN: usize = 4;

impl Output {
    fn document(solid: bool) -> Self {
        let mut b = Vec::with_capacity(256);
        b.extend_from_slice(&MAGIC);
        b.push(VERSION);
        Output {
            buf: b,
            solid,
            ..Output::default()
        }
    }
}

struct Block {
    start: usize,
    body: usize,
    end: usize,
    leaf: bool,
    record: bool,
}

impl Block {
    fn shift(&mut self, n: usize) {
        self.start += n;
        self.body += n;
        self.end += n;
    }
}

fn too_deep<T>() -> Result<T> {
    fail(format!("more than {MAX_DEPTH} levels"))
}

fn column(s: &mut Output, mut header: Header, m: &Builder, depth: usize) -> Result<()> {
    if depth > MAX_DEPTH {
        return too_deep();
    }
    if !m.nulls.is_empty() && !matches!(m.data, Data::Empty) {
        header.flags |= HAS_NULLS;
        bitmap_of(&mut header.bitmaps, m.n, &m.nulls, false);
    }
    if m.n == 1 && single_value(&mut s.buf, &header, &m.data) {
        return Ok(());
    }
    match &m.data {
        Data::Empty => header.write(&mut s.buf, NULL),
        Data::Bool(v) => {
            header.write(&mut s.buf, BOOL);
            bitmap(&mut s.buf, v.iter().copied());
        }
        Data::Int(v) => Scalars::from_ints(&v[..]).write(s, &header),
        Data::BigInt(v) => Scalars::Segments(BIG_INT, v.texts()).write(s, &header),
        Data::Float(v) => Scalars::from_floats(v).write(s, &header),
        Data::Text(v) => Scalars::from_texts(v.texts()).write(s, &header),
        Data::Bytes(v) => Scalars::Segments(BYTES, v.texts()).write(s, &header),
        Data::List(t, items) => {
            if t.iter().sum::<usize>() != items.n {
                return fail("list with a different number of items than declared");
            }
            header.write(&mut s.buf, LIST);
            lengths(&mut s.buf, t);
            column(s, Header::default(), items, depth + 1)?;
        }
        Data::Object(o) if o.better_as_map() => map_column(s, &header, &o.to_map(), depth)?,
        Data::Object(o) if o.better_as_records() => records_column(s, &header, o, depth)?,
        Data::Object(o) => object_column(s, &header, o, depth)?,
        Data::Map(m) if !m.better_as_map() => match m.to_object() {
            Data::Object(o) if o.better_as_records() => records_column(s, &header, &o, depth)?,
            Data::Object(o) => object_column(s, &header, &o, depth)?,
            _ => unreachable!("to_object returns an object"),
        },
        d @ Data::Map(_) => map_column(s, &header, d, depth)?,
        Data::Mixed(tags, parts) => {
            header.write(&mut s.buf, MIXED);
            varint(&mut s.buf, parts.len() as u64);
            let max = parts.len() as u64 - 1;
            uints(&mut s.buf, tags.iter().map(|t| u64::from(*t)), max);
            for p in parts {
                column(s, Header::default(), p, depth + 1)?;
            }
        }
    }
    Ok(())
}

fn single_value(out: &mut Vec<u8>, header: &Header, d: &Data) -> bool {
    match d {
        Data::Int(v) => {
            header.write(out, INT);
            varint(out, zigzag(v[0]));
        }
        Data::Float(v) => {
            float(out, header, v[0]);
        }
        Data::Text(v) => {
            let b = v.get(0);
            if parse_uuid(b).is_some() || dates::detect(&[b]).is_some() {
                return false;
            }
            header.write(out, TEXT);
            bytes(out, b);
        }
        _ => return false,
    }
    true
}

fn float(out: &mut Vec<u8>, header: &Header, x: f64) {
    if let Some((e, i)) = scales().find_map(|(e, m)| Some((e, scaled(x, m)?))) {
        header.write(out, DECIMAL);
        out.push(e);
        varint(out, zigzag(i));
    } else {
        header.write(out, FLOAT);
        out.extend_from_slice(&x.to_le_bytes());
    }
}

fn lengths(out: &mut Vec<u8>, t: &[usize]) {
    let max = t.iter().max().copied().unwrap_or(0) as u64;
    uints(out, t.iter().map(|x| *x as u64), max);
}

fn bitmap_of(out: &mut Vec<u8>, n: usize, positions: &[usize], invert: bool) {
    let start = out.len();
    out.resize(start + n.div_ceil(8), 0);
    let m = &mut out[start..];
    for p in positions {
        m[p / 8] |= 1 << (p % 8);
    }
    if invert {
        m.iter_mut().for_each(|b| *b = !*b);
        if n % 8 > 0 {
            m[n / 8] &= (1 << (n % 8)) - 1;
        }
    }
}

fn map_column(s: &mut Output, header: &Header, d: &Data, depth: usize) -> Result<()> {
    let Data::Map(m) = d else {
        unreachable!("only called with a map")
    };
    let names = m.names.all();
    if names.len() != m.values.n {
        return fail("field without a value");
    }
    let mut rest = &names[..];
    for t in &m.lengths {
        let (current, r) = rest.split_at(*t);
        let mut seen = SeenNames::default();
        if let Some(n) = current.iter().find(|n| !seen.insert(n)) {
            return fail(format!("repeated field: {:?}", as_text(n)));
        }
        rest = r;
    }
    header.write(&mut s.buf, MAP);
    lengths(&mut s.buf, &m.lengths);
    Scalars::from_texts(m.names.texts()).write(s, &Header::default());
    column(s, Header::default(), &m.values, depth + 1)
}

fn object_column(s: &mut Output, header: &Header, o: &Objects, depth: usize) -> Result<()> {
    if let Some(name) = &o.repeated {
        return fail(format!("repeated field: {name:?}"));
    }
    header.write(&mut s.buf, OBJECT);
    if o.n == 1 {
        for c in &o.fields {
            record_field(s, c, depth)?;
        }
        s.buf.push(RECORD_END);
        return Ok(());
    }
    varint(&mut s.buf, o.fields.len() as u64);
    if s.single_threaded || o.fields.len() < 2 || o.total < MIN_PARALLEL_CELLS {
        return o.fields.iter().try_for_each(|c| field(s, c, o.n, depth));
    }
    let parts = parallel(o.fields.len(), |i| {
        let mut s = Output {
            single_threaded: true,
            solid: s.solid,
            ..Output::default()
        };
        field(&mut s, &o.fields[i], o.n, depth).map(|()| s)
    });
    for p in parts {
        let mut p = p?;
        p.blocks.iter_mut().for_each(|b| b.shift(s.buf.len()));
        s.blocks.append(&mut p.blocks);
        s.buf.append(&mut p.buf);
    }
    Ok(())
}

fn records_column(s: &mut Output, header: &Header, o: &Objects, depth: usize) -> Result<()> {
    if let Some(name) = &o.repeated {
        return fail(format!("repeated field: {name:?}"));
    }
    header.write(&mut s.buf, RECORDS);
    let mut cursors = o.cursors();
    for i in 0..o.n {
        let mut current = Objects {
            n: 1,
            ..Objects::default()
        };
        o.copy_row(i, &mut cursors, &mut Row(Target::Object(&mut current)));
        for c in &current.fields {
            record_field(s, c, depth)?;
        }
        s.buf.push(RECORD_END);
    }
    Ok(())
}

fn field(s: &mut Output, c: &FieldBuilder, n: usize, depth: usize) -> Result<()> {
    let mut header = Header::default();
    let present = c.present.as_ref().map_or(c.values.n, Vec::len);
    if present != c.values.n {
        return fail(format!("field without a value: {:?}", c.name));
    }
    if present < n {
        header.flags = HAS_ABSENT;
        match &c.present {
            Some(p) => bitmap_of(&mut header.bitmaps, n, p, true),
            None => bitmap(&mut header.bitmaps, (0..n).map(|i| i >= present)),
        }
    }
    bytes(&mut s.buf, c.name.as_bytes());
    with_length(s, false, |s| column(s, header, &c.values, depth + 1))
}

fn record_field(s: &mut Output, c: &FieldBuilder, depth: usize) -> Result<()> {
    if c.values.n != 1 {
        return fail(format!("field without a value: {:?}", c.name));
    }
    s.buf.extend_from_slice(c.name.as_bytes());
    if let Data::Text(v) = &c.values.data {
        if record_text(s, v.get(0)) {
            return Ok(());
        }
    }
    with_length(s, true, |s| {
        column(s, Header::default(), &c.values, depth + 1)
    })
}

fn with_length(
    s: &mut Output,
    record: bool,
    f: impl FnOnce(&mut Output) -> Result<()>,
) -> Result<()> {
    let (kind_at, first_block) = (s.buf.len(), s.blocks.len());
    f(s)?;
    insert_length(s, kind_at, first_block, record);
    Ok(())
}

fn insert_length(s: &mut Output, kind_at: usize, first_block: usize, record: bool) {
    let start = kind_at + 1;
    let size = s.buf.len() - start;
    let text = record && s.buf[kind_at] == TEXT;
    if s.solid && !text {
        return;
    }
    let limit = match record {
        true if text => 0,
        true => MIN_SIZED_RECORD_FIELD,
        false => MIN_SIZED_FIELD,
    };
    if size < limit {
        return;
    }
    s.buf[kind_at] |= if record { RECORD_LENGTH } else { HAS_LENGTH };
    varint(&mut s.buf, size as u64);
    let k = s.buf.len() - start - size;
    s.buf[start..].rotate_right(k);
    s.blocks[first_block..].iter_mut().for_each(|b| b.shift(k));
    let leaf = s.blocks.len() == first_block;
    if !leaf || size >= MIN_BLOCK {
        s.blocks.push(Block {
            start,
            body: start + k,
            end: s.buf.len(),
            leaf,
            record,
        });
    }
}

/// Writes a small document whose root is an object. It is faster than [`Builder`] and gives the
/// same bytes.
///
/// It does not check two rules. Never repeat a name in an object, and never exceed
/// [`Record::MAX_FIELDS`] or [`Record::MAX_MIXED_FIELDS`].
pub struct Record {
    output: Output,
    open_objects: Vec<(usize, usize)>,
}

impl Record {
    /// Maximum number of fields in an object.
    pub const MAX_FIELDS: usize = MIN_MAP_FIELDS;
    /// The same maximum, for an object with values of different types. Nulls do not count.
    pub const MAX_MIXED_FIELDS: usize = MAX_FORM_FIELDS;

    /// Starts the document. Use the same `compress` in [`Record::finish`].
    pub fn new(compress: bool) -> Self {
        let mut s = Output::document(compress);
        s.buf.push(OBJECT);
        Record {
            output: s,
            open_objects: Vec::new(),
        }
    }

    /// Writes the name of the next value. If it returns `false`, use [`Builder`] instead.
    #[must_use]
    pub fn field(&mut self, name: &str) -> bool {
        self.output.buf.extend_from_slice(name.as_bytes());
        name.bytes().all(|b| b >= 0x20)
    }

    pub fn null(&mut self) {
        self.output.buf.push(NULL);
    }

    pub fn bool(&mut self, x: bool) {
        self.output.buf.extend([BOOL, x.into()]);
    }

    pub fn int(&mut self, x: i64) {
        self.output.buf.push(INT);
        varint(&mut self.output.buf, zigzag(x));
    }

    pub fn float(&mut self, x: f64) {
        float(&mut self.output.buf, &Header::default(), x);
    }

    pub fn text(&mut self, s: &str) {
        self.output.solid &= s.len() < MIN_BLOCK_DOCUMENT;
        if !record_text(&mut self.output, s.as_bytes()) {
            let (kind_at, first_block) = (self.output.buf.len(), self.output.blocks.len());
            let t = ByteStrings {
                items: vec![s.as_bytes()],
                joined: None,
            };
            Scalars::from_texts(t).write(&mut self.output, &Header::default());
            insert_length(&mut self.output, kind_at, first_block, true);
        }
    }

    /// Opens an object as the value of the current field; close it with [`Record::close`].
    pub fn open(&mut self) {
        self.open_objects
            .push((self.output.buf.len(), self.output.blocks.len()));
        self.output.buf.push(OBJECT);
    }

    pub fn close(&mut self) {
        self.output.buf.push(RECORD_END);
        if let Some((kind_at, first_block)) = self.open_objects.pop() {
            insert_length(&mut self.output, kind_at, first_block, true);
        }
    }

    /// Writes any other value.
    pub fn value(&mut self, m: &Builder) -> Result<()> {
        self.output.solid &= m.is_small();
        let depth = self.open_objects.len() + 1;
        with_length(&mut self.output, true, |s| {
            column(s, Header::default(), m, depth)
        })
    }

    /// Number of bytes written so far.
    #[allow(clippy::len_without_is_empty)]
    pub fn len(&self) -> usize {
        self.output.buf.len()
    }

    /// Closes the root object and returns the ROJSON bytes.
    pub fn finish(mut self, compress: bool) -> Vec<u8> {
        self.close();
        seal(self.output, compress)
    }
}

fn record_text(s: &mut Output, b: &[u8]) -> bool {
    let fits = (s.solid || b.len() < MIN_SIZED_RECORD_FIELD)
        && !b.contains(&0)
        && parse_uuid(b).is_none()
        && dates::detect(&[b]).is_none();
    if fits {
        s.buf.push(TEXT);
        s.buf.extend_from_slice(b);
        s.buf.push(0);
    }
    fits
}

fn seal(mut s: Output, compress: bool) -> Vec<u8> {
    let mut out = Vec::new();
    if compress && s.buf.len() >= HEADER_LEN + MIN_DEFLATE {
        out.extend_from_slice(&s.buf[..HEADER_LEN]);
        if !in_blocks(&mut s, &mut out) && !whole_body(&s.buf[HEADER_LEN..], &mut out) {
            out.clear();
        }
    }
    if out.is_empty() {
        out = s.buf;
    }
    let crc = crc32fast::hash(&out);
    out.extend_from_slice(&crc.to_le_bytes());
    out
}

fn whole_body(b: &[u8], out: &mut Vec<u8>) -> bool {
    let Some(z) = deflate(b, b.len()) else {
        return false;
    };
    let smaller = varint_size(b.len() as u64) + z.len() < b.len();
    if smaller {
        out[3] |= COMPRESSED;
        varint(out, b.len() as u64);
        out.extend_from_slice(&z);
    }
    smaller
}

fn in_blocks(s: &mut Output, out: &mut Vec<u8>) -> bool {
    let leaves: Vec<&[u8]> = s
        .blocks
        .iter()
        .filter(|b| b.leaf)
        .map(|b| &s.buf[b.body..b.end])
        .collect();
    let total: usize = leaves.iter().map(|b| b.len()).sum();
    let body = s.buf.len() - HEADER_LEN;
    if body < MIN_BLOCK_DOCUMENT
        || leaves.len() < 2
        || total < body / 8 * 7
        || total < leaves.len() * MEAN_BLOCK
    {
        return false;
    }
    let compressed = if total < MIN_PARALLEL_BYTES {
        leaves.iter().map(|b| deflate(b, body)).collect()
    } else {
        parallel(leaves.len(), |i| deflate(leaves[i], body))
    };
    let mut compressed: Vec<_> = s.blocks.iter().filter(|b| b.leaf).zip(compressed).collect();
    compressed.sort_unstable_by_key(|(b, _)| b.start);
    let mut z = compressed.into_iter().map(|(_, z)| z);
    let mut blocks: Vec<&Block> = s.blocks.iter().collect();
    blocks.sort_unstable_by_key(|b| b.start);
    reassemble(
        out,
        &s.buf,
        HEADER_LEN,
        s.buf.len(),
        &mut blocks.into_iter().peekable(),
        &mut z,
    );
    true
}

fn reassemble<'a>(
    out: &mut Vec<u8>,
    b: &[u8],
    mut p: usize,
    end: usize,
    blocks: &mut Peekable<impl Iterator<Item = &'a Block>>,
    compressed: &mut impl Iterator<Item = Option<Vec<u8>>>,
) {
    while let Some(x) = blocks.next_if(|x| x.start < end) {
        out.extend_from_slice(&b[p..x.start]);
        p = x.end;
        if !x.leaf {
            let mut inner = Vec::new();
            reassemble(&mut inner, b, x.body, x.end, blocks, compressed);
            bytes(out, &inner);
            continue;
        }
        let opened = (x.end - x.body) as u64;
        let z = compressed.next().flatten();
        let size = z
            .as_ref()
            .map_or(usize::MAX, |z| varint_size(opened) + z.len());
        let (Some(z), true) = (z, (size as u64) < opened) else {
            out.extend_from_slice(&b[x.start..x.end]);
            continue;
        };
        let kind = out.pop().unwrap_or_default();
        if x.record {
            out.extend([RECORD_BLOCK, kind & !RECORD_LENGTH]);
        } else {
            out.push(kind | COMPRESSED);
        }
        varint(out, size as u64);
        varint(out, opened);
        out.extend_from_slice(&z);
    }
    out.extend_from_slice(&b[p..end]);
}

fn already_compressed(b: &[u8]) -> bool {
    const SLICE: usize = 512;
    const SAMPLE: usize = 32 << 10;
    if b.len() < MIN_COMPRESSIBILITY_CHECK {
        return false;
    }
    let step = b.len() / (SAMPLE / SLICE);
    let mut counts = [0u32; 256];
    for x in b.chunks(step).flat_map(|c| &c[..c.len().min(SLICE)]) {
        counts[usize::from(*x)] += 1;
    }
    let n = f64::from(counts.iter().sum::<u32>());
    let ps = counts.iter().filter(|c| **c > 0).map(|c| f64::from(*c) / n);
    let bits: f64 = ps.map(|p| -p * p.log2()).sum();
    if bits < 7.97 {
        return false;
    }
    let resists = |start: usize, size: usize| {
        compress_at(&b[start..][..size], SMALL_BODY_LEVEL)
            .is_none_or(|z| z.len() >= size / 100 * 99)
    };
    let short = SAMPLE / 4;
    (0..5).all(|i| resists((b.len() - short) / 4 * i, short))
        && resists((b.len() - SAMPLE) / 2, SAMPLE)
}

fn deflate(b: &[u8], body: usize) -> Option<Vec<u8>> {
    if already_compressed(b) {
        return None;
    }
    compress_at(
        b,
        if body <= SMALL_BODY {
            SMALL_BODY_LEVEL
        } else {
            LEVEL
        },
    )
}

fn compress_at(b: &[u8], level: i32) -> Option<Vec<u8>> {
    thread_local! {
        static COMPRESSORS: RefCell<[Option<Compressor>; 2]> = const { RefCell::new([None, None]) };
    }
    COMPRESSORS.with_borrow_mut(|p| {
        let c = p[usize::from(level == SMALL_BODY_LEVEL)]
            .get_or_insert_with(|| Compressor::new(CompressionLvl::new(level).unwrap_or_default()));
        let mut out = vec![0; c.deflate_compress_bound(b.len())];
        let n = c.deflate_compress(b, &mut out).ok()?;
        out.truncate(n);
        Some(out)
    })
}

/// Converts data to ROJSON bytes. Compresses them if that makes them smaller.
pub fn dumps(data: &Value) -> Result<Vec<u8>> {
    dumps_with(data, true)
}

/// Like [`dumps`], but `compress` can turn compression off.
pub fn dumps_with(data: &Value, compress: bool) -> Result<Vec<u8>> {
    let mut m = Builder::default();
    m.value(data)?;
    m.finish(compress)
}
