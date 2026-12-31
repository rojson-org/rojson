#![allow(unsafe_code)]

use std::mem::ManuallyDrop;

use pyo3::exceptions::PyRuntimeError;
use pyo3::ffi;
use pyo3::prelude::*;
use pyo3::types::{PyDict, PyList, PyString};
use rojson::{cores, parallel, Builder, Tagged, MAX_DEPTH};

pub enum Item<'a, 'py> {
    Text(&'a str),
    Int(i64),
    Float(f64),
    Dict(&'a Bound<'py, PyDict>),
    List(&'a Bound<'py, PyList>),
    Other,
}

impl<'a, 'py> Item<'a, 'py> {
    #[inline(always)]
    pub fn from_object(x: &'a Bound<'py, PyAny>) -> PyResult<Self> {
        let p = x.as_ptr();
        // SAFETY: `x` is a live object. Each read happens only after its exact type is checked.
        unsafe {
            let t = ffi::Py_TYPE(p);
            if t == &raw mut ffi::PyUnicode_Type {
                return as_utf8(x).map(Item::Text);
            }
            if t == &raw mut ffi::PyLong_Type {
                let mut overflow = 0;
                let i = ffi::PyLong_AsLongLongAndOverflow(p, &mut overflow);
                return Ok(if overflow == 0 {
                    Item::Int(i)
                } else {
                    Item::Other
                });
            }
            if t == &raw mut ffi::PyFloat_Type {
                return Ok(Item::Float(ffi::PyFloat_AS_DOUBLE(p)));
            }
            if t == &raw mut ffi::PyDict_Type {
                return Ok(Item::Dict(x.cast_unchecked()));
            }
            if t == &raw mut ffi::PyList_Type {
                return Ok(Item::List(x.cast_unchecked()));
            }
        }
        Ok(Item::Other)
    }

    fn is_scalar(p: *mut ffi::PyObject) -> bool {
        // SAFETY: `p` is a live object, and only its type is read.
        unsafe {
            let t = ffi::Py_TYPE(p);
            t == &raw mut ffi::PyUnicode_Type
                || t == &raw mut ffi::PyLong_Type
                || t == &raw mut ffi::PyFloat_Type
        }
    }
}

#[inline(always)]
fn as_utf8<'a>(x: &'a Bound<'_, PyAny>) -> PyResult<&'a str> {
    let p = x.as_ptr();
    // SAFETY: `x` is a `str`. Its UTF-8 bytes are valid, immutable, and live as long as it does.
    unsafe {
        let mut n = 0;
        let b = ffi::PyUnicode_AsUTF8AndSize(p, &mut n);
        if b.is_null() {
            return Err(PyErr::fetch(x.py()));
        }
        let b = std::slice::from_raw_parts(b.cast::<u8>(), n as usize);
        Ok(std::str::from_utf8_unchecked(b))
    }
}

/// # Safety
/// `p` must be alive until `f` starts.
#[inline(always)]
unsafe fn lend<'py, T>(
    py: Python<'py>,
    p: *mut ffi::PyObject,
    f: impl FnOnce(&Bound<'py, PyAny>) -> T,
) -> T {
    // SAFETY: the caller keeps `p` alive. `ManuallyDrop` avoids releasing a reference that was not taken.
    unsafe {
        if Item::is_scalar(p) {
            f(&ManuallyDrop::new(Bound::from_owned_ptr(py, p)))
        } else {
            f(&Bound::from_borrowed_ptr(py, p))
        }
    }
}

#[inline(always)]
pub fn each_item<'py>(
    l: &Bound<'py, PyList>,
    mut f: impl FnMut(&Bound<'py, PyAny>) -> PyResult<()>,
) -> PyResult<()> {
    let (n, mut i) = (l.len(), 0);
    while i < l.len() {
        // SAFETY: `i` was just checked against the length of the list, and no other code ran since then.
        unsafe { lend(l.py(), ffi::PyList_GET_ITEM(l.as_ptr(), i as _), &mut f)? }
        i += 1;
    }
    if i != n {
        return Err(PyRuntimeError::new_err(
            "list changed while it was being written",
        ));
    }
    Ok(())
}

#[inline(always)]
pub fn each_pair<'py>(
    d: &Bound<'py, PyDict>,
    mut f: impl FnMut(&Bound<'py, PyAny>, &Bound<'py, PyAny>) -> PyResult<()>,
) -> PyResult<()> {
    let (n, mut count, mut pos) = (d.len(), 0, 0);
    let (mut k, mut v) = (std::ptr::null_mut(), std::ptr::null_mut());
    // SAFETY: `d` is a live dict, and `PyDict_Next` checks `pos` against its current size. The borrowed
    // key and value are delivered before any other code runs.
    unsafe {
        while ffi::PyDict_Next(d.as_ptr(), &mut pos, &mut k, &mut v) != 0 {
            count += 1;
            lend(d.py(), k, |k| lend(d.py(), v, |v| f(k, v)))?;
        }
    }
    if count != n || d.len() != n {
        return Err(PyRuntimeError::new_err(
            "dict changed while it was being written",
        ));
    }
    Ok(())
}

pub fn has_mixed_scalars(d: &Bound<'_, PyDict>) -> bool {
    let is_scalar = |t| {
        [
            &raw mut ffi::PyUnicode_Type,
            &raw mut ffi::PyLong_Type,
            &raw mut ffi::PyFloat_Type,
            &raw mut ffi::PyBool_Type,
        ]
        .contains(&t)
    };
    let (mut pos, mut k, mut v) = (0, std::ptr::null_mut(), std::ptr::null_mut());
    let mut first: *mut ffi::PyTypeObject = std::ptr::null_mut();
    // SAFETY: `d` is a live dict, and only the types of its values are read here.
    unsafe {
        while ffi::PyDict_Next(d.as_ptr(), &mut pos, &mut k, &mut v) != 0 {
            let t = ffi::Py_TYPE(v);
            if !is_scalar(t) {
                continue;
            }
            if first.is_null() {
                first = t;
            } else if t != first {
                return true;
            }
        }
    }
    false
}

pub fn str_from_utf8<'py>(py: Python<'py>, b: &[u8]) -> Option<Bound<'py, PyString>> {
    // SAFETY: the pointer and the length come from `b`. The result is a new `str`, or null with an
    // exception, which is cleared.
    unsafe {
        let p = ffi::PyUnicode_FromStringAndSize(b.as_ptr().cast(), b.len() as _);
        if p.is_null() {
            ffi::PyErr_Clear();
            return None;
        }
        Some(Bound::from_owned_ptr(py, p).cast_into_unchecked())
    }
}

type ObjectPtr = *mut ffi::PyObject;

const BATCH_SIZE: usize = 128;
const PREFETCH_AHEAD: usize = 6;
const CHUNK_SIZE: usize = 2048;

#[inline(always)]
fn prefetch<T>(p: *const T) {
    #[cfg(target_arch = "x86_64")]
    // SAFETY: this is only a hint to the processor. Any address is allowed.
    unsafe {
        use std::arch::x86_64::{_mm_prefetch, _MM_HINT_T0};
        _mm_prefetch::<_MM_HINT_T0>(p.cast());
    }
    #[cfg(not(target_arch = "x86_64"))]
    let _ = p;
}

struct Unsupported;

pub fn build(x: &Bound<'_, PyAny>, allow_nan: bool, depth: usize) -> Option<Builder> {
    let mut m = Builder::default();
    let l = Batch {
        allow_nan,
        holds_gil: true,
    };
    // SAFETY: `x` is alive and keeps everything inside it alive. This thread holds the GIL to the end.
    unsafe { l.values(&[x.as_ptr()], &mut m, depth) }.ok()?;
    Some(m)
}

struct SharedItems<'a>(&'a [ObjectPtr]);
// SAFETY: the threads only read the objects, and the thread that holds the GIL waits for them.
unsafe impl Sync for SharedItems<'_> {}

impl<'a> SharedItems<'a> {
    fn chunk(&self, i: usize) -> &'a [ObjectPtr] {
        &self.0[i * CHUNK_SIZE..self.0.len().min((i + 1) * CHUNK_SIZE)]
    }
}

#[derive(Clone, Copy)]
struct Batch {
    allow_nan: bool,
    holds_gil: bool,
}

// SAFETY: a batch only reads objects of exact, known types. It runs no Python code, creates and
// releases no objects, changes no reference counts and raises no exceptions. The thread that holds
// the GIL waits for the others, so no object can change, and borrowed pointers stay valid to the
// end. Anything else returns `Unsupported`, and the document is written again, one value at a time.
#[allow(clippy::missing_safety_doc)]
impl Batch {
    unsafe fn values(
        self,
        v: &[ObjectPtr],
        m: &mut Builder,
        depth: usize,
    ) -> Result<(), Unsupported> {
        if depth > MAX_DEPTH {
            return Err(Unsupported);
        }
        let mut i = 0;
        // SAFETY: see `Batch`.
        unsafe {
            while let Some(p) = v.get(i) {
                let t = ffi::Py_TYPE(*p);
                let rest = &v[i..];
                let same = rest.iter().take_while(|p| ffi::Py_TYPE(**p) == t).count();
                let run = &rest[..same];
                i += same;
                if t == &raw mut ffi::PyUnicode_Type {
                    for p in run {
                        self.with_utf8(*p, |s| m.text(s))?;
                    }
                } else if t == &raw mut ffi::PyLong_Type {
                    for p in run {
                        let mut overflow = 0;
                        let x = ffi::PyLong_AsLongLongAndOverflow(*p, &mut overflow);
                        if overflow != 0 {
                            return Err(Unsupported);
                        }
                        m.int(x);
                    }
                } else if t == &raw mut ffi::PyFloat_Type {
                    for p in run {
                        let x = ffi::PyFloat_AS_DOUBLE(*p);
                        if !self.allow_nan && !x.is_finite() {
                            return Err(Unsupported);
                        }
                        m.float(x);
                    }
                } else if t == &raw mut ffi::PyDict_Type {
                    self.dicts(run, m, depth)?;
                } else if t == &raw mut ffi::PyList_Type {
                    self.lists(run, m, depth)?;
                } else if t == &raw mut ffi::PyBool_Type {
                    run.iter().for_each(|p| m.bool(*p == ffi::Py_True()));
                } else if *p == ffi::Py_None() {
                    run.iter().for_each(|_| m.null());
                } else {
                    return Err(Unsupported);
                }
            }
        }
        Ok(())
    }

    unsafe fn lists(
        self,
        v: &[ObjectPtr],
        m: &mut Builder,
        depth: usize,
    ) -> Result<(), Unsupported> {
        // SAFETY: see `Batch`. All of them are `list`, and the indices are inside them.
        unsafe {
            let size = |p: &ObjectPtr| ffi::PyList_GET_SIZE(*p) as usize;
            let Some((last, others)) = v.split_last() else {
                return Ok(());
            };
            for p in others {
                m.list(size(p));
            }
            let items = m.list(size(last));
            let large = others.is_empty() && size(last) >= 2 * CHUNK_SIZE;
            if self.holds_gil && large && cores() > 1 {
                let n = size(last);
                let all_items: Vec<_> = (0..n)
                    .map(|i| ffi::PyList_GET_ITEM(*last, i as _))
                    .collect();
                return self.split(&all_items, items, depth + 1);
            }
            let mut batch = Vec::with_capacity(v.iter().map(size).sum::<usize>().min(BATCH_SIZE));
            for p in v {
                for i in 0..size(p) {
                    batch.push(ffi::PyList_GET_ITEM(*p, i as _));
                    if batch.len() == BATCH_SIZE {
                        self.values(&batch, items, depth + 1)?;
                        batch.clear();
                    }
                }
            }
            self.values(&batch, items, depth + 1)
        }
    }

    unsafe fn split(
        self,
        v: &[ObjectPtr],
        m: &mut Builder,
        depth: usize,
    ) -> Result<(), Unsupported> {
        let items = SharedItems(v);
        let worker = Batch {
            holds_gil: false,
            ..self
        };
        let parts = parallel(v.len().div_ceil(CHUNK_SIZE), |i| {
            let mut m = Builder::default();
            for batch in items.chunk(i).chunks(BATCH_SIZE) {
                // SAFETY: see `SharedItems`.
                unsafe { worker.values(batch, &mut m, depth) }?;
            }
            Ok(m)
        });
        for p in parts {
            m.append(p?);
        }
        Ok(())
    }

    unsafe fn dicts(
        self,
        v: &[ObjectPtr],
        m: &mut Builder,
        depth: usize,
    ) -> Result<(), Unsupported> {
        let (mut tags, mut cells, mut column) = (Vec::new(), Vec::new(), Vec::new());
        let mut i = 0;
        // SAFETY: see `Batch`. The dicts keep their keys and values alive.
        unsafe {
            while i < v.len() {
                let (mut n, mut complete) = (0, true);
                if v.len() - i > 1 && m.tags(&mut tags) {
                    cells.clear();
                    cells.reserve(tags.len() * (v.len() - i));
                    let run = &v[i..];
                    for (j, p) in run.iter().enumerate() {
                        if let Some(p) = run.get(j + PREFETCH_AHEAD) {
                            let d = p.cast::<ffi::PyDictObject>();
                            let table = (*d).ma_keys.cast::<u8>();
                            (0..4).for_each(|k| prefetch(table.wrapping_add(64 * k)));
                        }
                        if !read_row(*p, &tags, &mut cells, &mut complete) {
                            break;
                        }
                        n += 1;
                    }
                }
                if n > 0 {
                    let k = tags.len();
                    let has = |i: usize, j: usize| !cells[i * k + j].is_null();
                    for (j, m) in m.objects(n, (!complete).then_some(has)).enumerate() {
                        column.clear();
                        let field_cells = cells[j..].iter().step_by(k).take(n);
                        if complete {
                            column.extend(field_cells);
                        } else {
                            column.extend(field_cells.filter(|p| !p.is_null()));
                        }
                        self.values(&column, m, depth + 1)?;
                    }
                    i += n;
                }
                if let Some(p) = v.get(i) {
                    self.dict(*p, m, depth)?;
                    i += 1;
                }
            }
        }
        Ok(())
    }

    #[inline(always)]
    unsafe fn with_utf8(self, p: ObjectPtr, f: impl FnOnce(&str)) -> Result<(), Unsupported> {
        // SAFETY: see `Batch`. `p` is a `str`.
        unsafe {
            if !self.holds_gil {
                return with_utf8(p, f);
            }
            let mut n = 0;
            let b = ffi::PyUnicode_AsUTF8AndSize(p, &mut n);
            if b.is_null() {
                ffi::PyErr_Clear();
                return Err(Unsupported);
            }
            let b = std::slice::from_raw_parts(b.cast::<u8>(), n as usize);
            f(std::str::from_utf8_unchecked(b));
        }
        Ok(())
    }

    unsafe fn dict(self, d: ObjectPtr, m: &mut Builder, depth: usize) -> Result<(), Unsupported> {
        // SAFETY: see `Batch`.
        unsafe {
            let mut row = m.object(ffi::PyDict_Size(d) as usize);
            let (mut pos, mut k, mut v) = (0, std::ptr::null_mut(), std::ptr::null_mut());
            while ffi::PyDict_Next(d, &mut pos, &mut k, &mut v) != 0 {
                let tag = k as usize;
                if let Tagged::Found(m) = row.tagged_field(tag) {
                    self.values(&[v], m, depth + 1)?;
                    continue;
                }
                if ffi::Py_TYPE(k) != &raw mut ffi::PyUnicode_Type {
                    return Err(Unsupported);
                }
                self.with_utf8(k, |s| {
                    row.field(s);
                })?;
                row.tag(tag);
                self.values(&[v], row.last(), depth + 1)?;
            }
        }
        Ok(())
    }
}

/// # Safety
/// `p` must be a live `str`.
#[inline(always)]
unsafe fn with_utf8(p: ObjectPtr, f: impl FnOnce(&str)) -> Result<(), Unsupported> {
    // SAFETY: length, width and data describe the same block of memory, which is immutable.
    unsafe {
        let n = ffi::PyUnicode_GET_LENGTH(p) as usize;
        let data = ffi::PyUnicode_DATA(p);
        let width = ffi::PyUnicode_KIND(p);
        if width == ffi::PyUnicode_1BYTE_KIND {
            let b = std::slice::from_raw_parts(data.cast::<u8>(), n);
            if b.is_ascii() {
                f(std::str::from_utf8_unchecked(b));
            } else {
                f(&b.iter().map(|b| char::from(*b)).collect::<String>());
            }
            return Ok(());
        }
        let s: Option<String> = if width == ffi::PyUnicode_2BYTE_KIND {
            let v = std::slice::from_raw_parts(data.cast::<u16>(), n);
            v.iter().map(|c| char::from_u32((*c).into())).collect()
        } else {
            let v = std::slice::from_raw_parts(data.cast::<u32>(), n);
            v.iter().map(|c| char::from_u32(*c)).collect()
        };
        f(&s.ok_or(Unsupported)?);
        Ok(())
    }
}

/// # Safety
/// `d` must be a live `dict`.
#[inline(always)]
unsafe fn read_row(
    d: ObjectPtr,
    tags: &[usize],
    cells: &mut Vec<ObjectPtr>,
    complete: &mut bool,
) -> bool {
    let (start, mut pos) = (cells.len(), 0);
    let (mut k, mut v) = (std::ptr::null_mut(), std::ptr::null_mut());
    let mut remaining = tags.iter();
    // SAFETY: guaranteed by the caller.
    unsafe {
        while ffi::PyDict_Next(d, &mut pos, &mut k, &mut v) != 0 {
            loop {
                match remaining.next() {
                    Some(m) if *m == k as usize => break,
                    Some(_) => {
                        *complete = false;
                        cells.push(std::ptr::null_mut());
                    }
                    None => {
                        cells.truncate(start);
                        return false;
                    }
                }
            }
            prefetch(v);
            cells.push(v);
        }
    }
    if remaining.len() > 0 {
        *complete = false;
        cells.resize(start + tags.len(), std::ptr::null_mut());
    }
    true
}
