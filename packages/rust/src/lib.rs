//! ROJSON stores and transports data in `.rojson` files. Each field name is written once, and
//! you can open only the fields you need.
//!
//! ```
//! use rojson::Value;
//! let data = Value::List(vec![Value::Int(7), Value::Text("Zürich".into())]);
//! let bytes = rojson::dumps(&data)?;
//! assert_eq!(rojson::loads(&bytes)?, data);
//! # Ok::<(), rojson::Error>(())
//! ```
//!
//! Use [`Builder`] to write without creating a [`Value`] first. Use [`Document`] to read whole
//! columns.
#![forbid(unsafe_code)]

mod dates;
mod reader;
mod writer;

use std::borrow::Cow;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::Arc;

pub use dates::Dates;
pub use reader::{
    loads, loads_with, uuid_text, Blobs, Column, Document, Field, Options, Sink, Texts,
};
pub use writer::{dumps, dumps_with, Builder, Record, Row, Tagged};

const MAGIC: [u8; 3] = *b"ROJ";
const VERSION: u8 = 5;
const COMPRESSED: u8 = 0x80;
const NULL: u8 = 0;
const INT: u8 = 1;
const FLOAT: u8 = 2;
const DECIMAL: u8 = 3;
const TEXT: u8 = 4;
const DICTIONARY: u8 = 5;
const BOOL: u8 = 6;
const LIST: u8 = 7;
const OBJECT: u8 = 8;
const MIXED: u8 = 9;
const BIG_INT: u8 = 10;
const DATE: u8 = 11;
const UUID: u8 = 12;
const MAP: u8 = 13;
const BYTES: u8 = 14;
const RECORDS: u8 = 15;
const HAS_NULLS: u8 = 0x10;
const HAS_ABSENT: u8 = 0x20;
const HAS_LENGTH: u8 = 0x40;
const RECORD_BLOCK: u8 = 0x0f;
const RECORD_LENGTH: u8 = 0x10;
const RECORD_END: u8 = 0x1f;
/// Levels of nested lists and objects accepted when writing and reading.
pub const MAX_DEPTH: usize = 128;
const ZERO_TERMINATED: u8 = 3;
const MAX_DIGITS: usize = 4300;
const MAX_SCALE: u8 = 9;
const DECIMAL_LIMIT: i64 = 1 << 53;

/// A value of the ROJSON data model: JSON's, plus bytes, NaN and infinity.
#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    Null,
    Bool(bool),
    Int(i64),
    /// Integer beyond 64 bits, in decimal.
    BigInt(Box<str>),
    Float(f64),
    Text(Arc<str>),
    Bytes(Arc<[u8]>),
    List(Vec<Value>),
    /// Fields in writing order. A repeated name is an error when writing.
    Object(Vec<(Arc<str>, Value)>),
}

/// The data cannot be written, or the document is invalid, corrupted or above the limits.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Error(Cow<'static, str>);

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

type Result<T> = std::result::Result<T, Error>;

fn fail<T>(m: impl Into<Cow<'static, str>>) -> Result<T> {
    Err(Error(m.into()))
}

fn is_valid_integer(s: &str) -> bool {
    let d = s.strip_prefix('-').unwrap_or(s).as_bytes();
    s == "0"
        || (s.len() <= MAX_DIGITS
            && d.first().is_some_and(|c| *c != b'0')
            && d.iter().all(u8::is_ascii_digit))
}

#[doc(hidden)]
pub fn cores() -> usize {
    std::thread::available_parallelism().map_or(1, |n| n.get().min(8))
}

#[doc(hidden)]
pub fn parallel<T: Send>(n: usize, f: impl Fn(usize) -> T + Sync) -> Vec<T> {
    let next = AtomicUsize::new(0);
    let work = || {
        let mut out = Vec::new();
        loop {
            let i = next.fetch_add(1, Relaxed);
            if i >= n {
                return out;
            }
            out.push((i, f(i)));
        }
    };
    let mut results = std::thread::scope(|s| {
        let workers: Vec<_> = (1..cores().min(n)).map(|_| s.spawn(work)).collect();
        let mut results = work();
        for t in workers {
            match t.join() {
                Ok(v) => results.extend(v),
                Err(e) => std::panic::resume_unwind(e),
            }
        }
        results
    });
    results.sort_unstable_by_key(|(i, _)| *i);
    results.into_iter().map(|(_, x)| x).collect()
}
