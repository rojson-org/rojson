//! C interface of the ROJSON core, for the PHP extension. `../core.h` declares it in C.
//!
//! Nothing here calls PHP: a fatal error in PHP uses `longjmp`, which must never cross a Rust
//! function. The C code reads and creates the PHP values, and calls these functions.
//!
//! Module rules, which the caller must follow:
//! - A pointer and a size describe memory that is readable during the call.
//! - Every `Builder`, `Row`, `Record`, `Options`, `Opened` and `Column` comes from a function of
//!   this module and was not freed. Adding a value to a builder invalidates the pointers that its
//!   previous value returned.
//! - After `rj_row_field` sets `stored`, the tag must stand for the same name until the builder
//!   is freed.
//! - The input of `rj_document_open` stays valid until `rj_document_free`.
#![allow(clippy::missing_safety_doc)]

use std::cell::RefCell;
use std::ffi::c_void;
use std::mem::MaybeUninit;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr::{null, null_mut};

use rojson::{uuid_text, Builder, Column, Document, Options, Record, Row, Sink, Tagged};

#[repr(C)]
pub struct Buffer {
    p: *mut u8,
    n: usize,
}

impl From<Vec<u8>> for Buffer {
    fn from(v: Vec<u8>) -> Self {
        let b = Box::leak(v.into_boxed_slice());
        Buffer {
            p: b.as_mut_ptr(),
            n: b.len(),
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_buffer_free(buffer: Buffer) {
    // SAFETY: `buffer` comes from `Buffer::from` and is freed only once.
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(buffer.p, buffer.n)) });
}

unsafe fn slice<'a>(p: *const u8, n: usize) -> &'a [u8] {
    // SAFETY: see the module rules.
    unsafe { std::slice::from_raw_parts(p, n) }
}

fn guarded<T>(large: bool, f: impl FnOnce() -> Result<T, rojson::Error>) -> Result<T, String> {
    let run = || match catch_unwind(AssertUnwindSafe(f)) {
        Ok(r) => r.map_err(|e| e.to_string()),
        Err(_) => Err("internal ROJSON error".into()),
    };
    if !large {
        return run();
    }
    let mut previous = MaybeUninit::<libc::sigset_t>::uninit();
    // SAFETY: both sets are local, and `previous` is read only after it is filled.
    unsafe {
        let mut all = MaybeUninit::<libc::sigset_t>::uninit();
        libc::sigfillset(all.as_mut_ptr());
        let ok = libc::pthread_sigmask(libc::SIG_SETMASK, all.as_ptr(), previous.as_mut_ptr()) == 0;
        let r = run();
        if ok {
            libc::pthread_sigmask(libc::SIG_SETMASK, previous.as_ptr(), null_mut());
        }
        r
    }
}

#[no_mangle]
pub extern "C" fn rj_builder_new() -> *mut Builder {
    Box::into_raw(Box::default())
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_free(builder: *mut Builder) {
    // SAFETY: `builder` comes from `rj_builder_new`.
    drop(unsafe { Box::from_raw(builder) });
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_null(builder: &mut Builder) {
    builder.null();
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_bool(builder: &mut Builder, x: bool) {
    builder.bool(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_int(builder: &mut Builder, x: i64) {
    builder.int(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_float(builder: &mut Builder, x: f64) {
    builder.float(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_text(
    builder: &mut Builder,
    p: *const u8,
    n: usize,
    verified: bool,
) -> bool {
    // SAFETY: see the module rules. The caller sets `verified` only for text that is valid UTF-8.
    let s = unsafe {
        let b = slice(p, n);
        if verified {
            std::str::from_utf8_unchecked(b)
        } else {
            match std::str::from_utf8(b) {
                Ok(s) => s,
                Err(_) => return false,
            }
        }
    };
    builder.text(s);
    true
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_bytes(builder: &mut Builder, p: *const u8, n: usize) {
    // SAFETY: see the module rules.
    builder.bytes(unsafe { slice(p, n) });
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_integer(builder: &mut Builder, p: *const u8, n: usize) -> bool {
    // SAFETY: see the module rules.
    let b = unsafe { slice(p, n) };
    std::str::from_utf8(b).is_ok_and(|s| builder.integer(s).is_ok())
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_list(builder: &mut Builder, n: usize) -> *mut Builder {
    builder.list(n)
}

#[repr(C)]
pub struct Slot([usize; 2]);
const _: () = assert!(size_of::<Row<'_>>() <= size_of::<Slot>());
const _: () = assert!(align_of::<Row<'_>>() <= align_of::<Slot>());

#[no_mangle]
pub unsafe extern "C" fn rj_builder_object(
    builder: &mut Builder,
    expected: usize,
    slot: *mut Slot,
) {
    // SAFETY: the slot has the size and alignment of a row, and a row needs no drop.
    unsafe { slot.cast::<Row<'_>>().write(builder.object(expected)) };
}

#[no_mangle]
pub unsafe extern "C" fn rj_row_field(
    row: *mut Slot,
    p: *const u8,
    n: usize,
    tag: usize,
    stored: &mut bool,
) -> *mut Builder {
    // SAFETY: `rj_builder_object` filled the slot. For the name, see the module rules.
    let (row, name) = unsafe { (&mut *row.cast::<Row<'_>>(), slice(p, n)) };
    if tag != 0 {
        if let Tagged::Found(m) = row.tagged_field(tag) {
            return m;
        }
    }
    let Ok(name) = std::str::from_utf8(name) else {
        return null_mut();
    };
    row.field(name);
    if tag != 0 {
        *stored = row.tag(tag);
    }
    row.last()
}

#[no_mangle]
pub unsafe extern "C" fn rj_builder_finish(
    builder: &Builder,
    compress: bool,
    large: bool,
    ok: &mut bool,
) -> Buffer {
    let r = guarded(large, || builder.finish(compress));
    *ok = r.is_ok();
    r.unwrap_or_else(String::into_bytes).into()
}

#[no_mangle]
pub static RJ_MAX_FIELDS: usize = Record::MAX_FIELDS;

#[no_mangle]
pub extern "C" fn rj_record_new(compress: bool) -> *mut Record {
    Box::into_raw(Box::new(Record::new(compress)))
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_free(r: *mut Record) {
    // SAFETY: `r` comes from `rj_record_new`.
    drop(unsafe { Box::from_raw(r) });
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_field(r: &mut Record, p: *const u8, n: usize) -> bool {
    // SAFETY: see the module rules.
    std::str::from_utf8(unsafe { slice(p, n) }).is_ok_and(|s| r.field(s))
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_null(r: &mut Record) {
    r.null();
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_bool(r: &mut Record, x: bool) {
    r.bool(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_int(r: &mut Record, x: i64) {
    r.int(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_float(r: &mut Record, x: f64) {
    r.float(x);
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_text(r: &mut Record, p: *const u8, n: usize) -> bool {
    // SAFETY: see the module rules.
    let s = std::str::from_utf8(unsafe { slice(p, n) });
    s.map(|s| r.text(s)).is_ok()
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_open(r: &mut Record) {
    r.open();
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_close(r: &mut Record) {
    r.close();
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_value(
    r: &mut Record,
    builder: &Builder,
    large: bool,
    error: &mut Buffer,
) -> bool {
    match guarded(large, || r.value(builder)) {
        Ok(()) => true,
        Err(e) => {
            *error = e.into_bytes().into();
            false
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_record_finish(
    r: *mut Record,
    compress: bool,
    large: bool,
    ok: &mut bool,
) -> Buffer {
    // SAFETY: `r` comes from `rj_record_new` and is not used after this.
    let r = unsafe { Box::from_raw(r) };
    let r = guarded(large, || Ok(r.finish(compress)));
    *ok = r.is_ok();
    r.unwrap_or_else(String::into_bytes).into()
}

const SMALL: usize = 4096;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Step {
    kind: u32,
    n: u32,
    x: Content,
}

#[repr(C)]
#[derive(Clone, Copy)]
union Content {
    int: i64,
    float: f64,
    p: *const c_void,
}

#[derive(Default)]
struct Tape {
    steps: Vec<Step>,
    columns: Vec<Box<Column<'static>>>,
}

impl Tape {
    fn push(&mut self, kind: u32, n: usize, x: Content) -> Result<(), rojson::Error> {
        self.steps.push(Step {
            kind,
            n: n as u32,
            x,
        });
        Ok(())
    }

    fn push_text(&mut self, kind: u32, x: &'static [u8]) -> Result<(), Failure> {
        std::str::from_utf8(x).map_err(|_| Failure("invalid UTF-8".into()))?;
        let p = x.as_ptr().cast();
        Ok(self.push(kind, x.len(), Content { p })?)
    }
}

struct Failure(String);

impl From<rojson::Error> for Failure {
    fn from(e: rojson::Error) -> Self {
        Failure(e.to_string())
    }
}

impl Sink<'static> for Tape {
    type Object = (usize, u32);
    type Value = ();
    type Error = Failure;

    fn int(&mut self, int: i64) -> Result<(), Failure> {
        Ok(self.push(0, 0, Content { int })?)
    }
    fn float(&mut self, float: f64) -> Result<(), Failure> {
        Ok(self.push(1, 0, Content { float })?)
    }
    fn text(&mut self, x: &'static [u8]) -> Result<(), Failure> {
        self.push_text(2, x)
    }
    fn null(&mut self) -> Result<(), Failure> {
        Ok(self.push(3, 0, Content { int: 0 })?)
    }
    fn bool(&mut self, x: bool) -> Result<(), Failure> {
        Ok(self.push(4, 0, Content { int: x.into() })?)
    }
    fn list(&mut self, x: Vec<()>) -> Result<(), Failure> {
        Ok(self.push(5, x.len(), Content { int: 0 })?)
    }
    fn column(&mut self, x: Column<'static>) -> Result<(), Failure> {
        let x = Box::new(x);
        let p = (&raw const *x).cast();
        self.columns.push(x);
        Ok(self.push(6, 0, Content { p })?)
    }
    fn open(&mut self) -> Self::Object {
        self.steps.push(Step {
            kind: 7,
            n: 0,
            x: Content { int: 0 },
        });
        (self.steps.len() - 1, 0)
    }
    fn field(&mut self, o: &mut Self::Object, name: &'static [u8], _: ()) -> Result<bool, Failure> {
        o.1 += 1;
        self.push_text(8, name).map(|()| true)
    }
    fn close(&mut self, (i, n): Self::Object) -> Result<(), Failure> {
        self.steps[i].n = n;
        Ok(())
    }
}

pub struct Opened {
    generated: RefCell<Vec<Box<(String, Vec<usize>)>>>,
    root: Column<'static>,
    tape: Tape,
    _doc: Box<Document<'static>>,
}

#[no_mangle]
pub extern "C" fn rj_options_new(max_values: u64, max_bytes: u64) -> *mut Options {
    Box::into_raw(Box::new(Options {
        fields: None,
        max_values: Some(max_values),
        max_bytes: Some(max_bytes),
    }))
}

#[no_mangle]
pub unsafe extern "C" fn rj_options_field(options: &mut Options, p: *const u8, n: usize) {
    let fields = options.fields.get_or_insert_with(Default::default);
    if !p.is_null() {
        // SAFETY: see the module rules.
        if let Ok(s) = std::str::from_utf8(unsafe { slice(p, n) }) {
            fields.insert(s.into());
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_options_free(options: *mut Options) {
    // SAFETY: `options` comes from `rj_options_new`.
    drop(unsafe { Box::from_raw(options) });
}

#[no_mangle]
pub unsafe extern "C" fn rj_document_open(
    p: *const u8,
    n: usize,
    options: &Options,
    error: &mut Buffer,
) -> *mut Opened {
    // SAFETY: see the module rules.
    let b: &'static [u8] = unsafe { slice(p, n) };
    let open = || {
        let doc = guarded(false, || Document::open(b, options))?;
        let doc = Box::new(doc);
        // SAFETY: `doc` is boxed, so it never moves. It never changes, and it is dropped after `root`.
        let pinned: &'static Document<'static> = unsafe { &*(&raw const *doc) };
        let mut tape = Tape::default();
        let mut root = Column::Null(0);
        let mut done = false;
        if options.fields.is_none() && doc.size() < SMALL {
            tape.steps.reserve(64);
            let attempt = catch_unwind(AssertUnwindSafe(|| pinned.record(options, &mut tape)));
            match attempt {
                Ok(None) => {}
                Ok(Some(r)) => {
                    r.map_err(|e| e.0)?;
                    done = true;
                }
                Err(_) => return Err("internal ROJSON error".into()),
            }
        }
        if !done {
            root = guarded(doc.size() >= 1 << 14, || pinned.root(options))?;
        }
        Ok::<_, String>(Opened {
            tape,
            generated: RefCell::default(),
            root,
            _doc: doc,
        })
    };
    match open() {
        Ok(a) => Box::into_raw(Box::new(a)),
        Err(e) => {
            *error = e.into_bytes().into();
            null_mut()
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_document_free(document: *mut Opened) {
    // SAFETY: `document` comes from `rj_document_open`.
    drop(unsafe { Box::from_raw(document) });
}

#[no_mangle]
pub unsafe extern "C" fn rj_document_root(document: &Opened) -> *const Column<'static> {
    &raw const document.root
}

#[no_mangle]
pub unsafe extern "C" fn rj_document_tape(document: &Opened, n: &mut usize) -> *const Step {
    *n = document.tape.steps.len();
    if *n == 0 {
        return null();
    }
    document.tape.steps.as_ptr()
}

#[repr(C)]
pub struct View {
    kind: u32,
    n: usize,
    a: *const c_void,
    b: *const c_void,
    m: usize,
}

#[no_mangle]
pub unsafe extern "C" fn rj_column_view(document: &Opened, c: &Column<'static>, v: &mut View) {
    fn p<T>(x: *const T) -> *const c_void {
        x.cast()
    }
    let empty = null();
    let generate = |s: String, ends: Vec<usize>| {
        let t = Box::new((s, ends));
        let r = (4, t.1.len(), p(t.0.as_ptr()), p(t.1.as_ptr()), 0);
        document.generated.borrow_mut().push(t);
        r
    };
    let (kind, n, first, second, m) = match c {
        Column::Null(n) => (0, *n, empty, empty, 0),
        Column::Bool(v) => (1, v.len(), p(v.as_ptr()), empty, 0),
        Column::Int(v) => (2, v.len(), p(v.as_ptr()), empty, 0),
        Column::Float(v) => (3, v.len(), p(v.as_ptr()), empty, 0),
        Column::Text(t) => {
            let (contents, ends, gap) = t.parts();
            (4, ends.len(), p(contents.as_ptr()), p(ends.as_ptr()), gap)
        }
        Column::BigInt(t) => {
            let (contents, ends, gap) = t.parts();
            (5, ends.len(), p(contents.as_ptr()), p(ends.as_ptr()), gap)
        }
        Column::Bytes(t) => {
            let (contents, ends) = t.parts();
            (6, ends.len(), p(contents.as_ptr()), p(ends.as_ptr()), 0)
        }
        Column::Date(d) => {
            let mut s = String::with_capacity(d.values.len() * 26);
            let ends = (0..d.values.len()).map(|i| {
                d.text(i, &mut s);
                s.len()
            });
            let ends = ends.collect();
            generate(s, ends)
        }
        Column::Uuid(u) => {
            let s = u.iter().map(|u| uuid_text(*u)).collect();
            generate(s, (1..=u.len()).map(|i| 36 * i).collect())
        }
        Column::Dictionary { distinct, indices } => (
            7,
            indices.len(),
            p(indices.as_ptr()),
            p(&raw const **distinct),
            0,
        ),
        Column::List { lengths, items } => (
            8,
            lengths.len(),
            p(lengths.as_ptr()),
            p(&raw const **items),
            0,
        ),
        Column::Object { count, fields } => (9, *count, empty, empty, fields.len()),
        Column::Map {
            lengths,
            names,
            values,
            ..
        } => (
            10,
            lengths.len(),
            p(lengths.as_ptr()),
            p(&raw const **values),
            names.len(),
        ),
        Column::Records(v) => (11, v.len(), empty, empty, v.len()),
        Column::Mixed { tags, columns } => (12, tags.len(), p(tags.as_ptr()), empty, columns.len()),
        Column::Nullable { nulls, values } => (
            13,
            nulls.len(),
            p(nulls.as_ptr()),
            p(&raw const **values),
            0,
        ),
    };
    *v = View {
        kind,
        n,
        a: first,
        b: second,
        m,
    };
}

#[repr(C)]
pub struct Slice {
    p: *const u8,
    n: usize,
}

impl From<&str> for Slice {
    fn from(s: &str) -> Self {
        Slice {
            p: s.as_ptr(),
            n: s.len(),
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_column_field(
    c: &Column<'static>,
    i: usize,
    name: &mut Slice,
    absent: &mut *const bool,
) -> *const Column<'static> {
    let Column::Object { fields, .. } = c else {
        return null();
    };
    let c = &fields[i];
    *name = (&*c.name).into();
    *absent = c.absent.as_ref().map_or(null(), |a| a.as_ptr());
    &raw const c.values
}

#[no_mangle]
pub unsafe extern "C" fn rj_column_part(c: &Column<'static>, i: usize) -> *const Column<'static> {
    match c {
        Column::Records(v) | Column::Mixed { columns: v, .. } => &raw const v[i],
        _ => null(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn rj_column_name(c: &Column<'static>, i: usize) -> Slice {
    match c {
        Column::Map { names, keep, .. } if keep.as_ref().is_none_or(|m| m[i]) => {
            (&*names[i]).into()
        }
        _ => Slice { p: null(), n: 0 },
    }
}
