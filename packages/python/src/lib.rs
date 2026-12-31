#![deny(unsafe_code)]

mod direct;

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::sync::{Mutex, MutexGuard};

use direct::Item;
use pyo3::exceptions::{PyTypeError, PyValueError};
use pyo3::prelude::*;
use pyo3::sync::PyOnceLock;
use pyo3::types::{
    PyBool, PyByteArray, PyBytes, PyDict, PyFloat, PyInt, PyList, PyMemoryView, PyString, PyTuple,
    PyType,
};
use rojson::{uuid_text, Builder, Column, Document, Options, Record, Sink, Tagged, MAX_DEPTH};

#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

pyo3::create_exception!(
    rojson,
    ROJSONDecodeError,
    PyValueError,
    "The ROJSON document is invalid, corrupted or above the limits."
);

fn decode_error(e: rojson::Error) -> PyErr {
    ROJSONDecodeError::new_err(e.to_string())
}

fn value_error(e: rojson::Error) -> PyErr {
    PyValueError::new_err(e.to_string())
}

struct Converter<'a, 'py> {
    default: Option<&'a Bound<'py, PyAny>>,
    skipkeys: bool,
    allow_nan: bool,
    sort_keys: bool,
    tagged_keys: RefCell<Vec<Bound<'py, PyAny>>>,
}

impl<'py> Converter<'_, 'py> {
    fn build(&self, x: &Bound<'py, PyAny>, depth: usize) -> PyResult<Builder> {
        if !self.sort_keys {
            if let Some(m) = direct::build(x, self.allow_nan, depth) {
                return Ok(m);
            }
        }
        let mut m = Builder::default();
        self.value(x, &mut m, depth)?;
        Ok(m)
    }

    fn value(&self, x: &Bound<'py, PyAny>, m: &mut Builder, depth: usize) -> PyResult<()> {
        if depth > MAX_DEPTH {
            return Err(PyValueError::new_err(format!(
                "more than {MAX_DEPTH} levels, or a circular reference"
            )));
        }
        match direct::Item::from_object(x)? {
            Item::Text(s) => m.text(s),
            Item::Int(i) => m.int(i),
            Item::Float(f) => return self.float(f, m),
            Item::Dict(d) => return self.dict(d, m, depth),
            Item::List(l) => {
                let items = m.list(l.len());
                return direct::each_item(l, |y| self.value(y, items, depth + 1));
            }
            Item::Other => return self.uncommon_type(x, m, depth),
        }
        Ok(())
    }

    fn uncommon_type(&self, x: &Bound<'py, PyAny>, m: &mut Builder, depth: usize) -> PyResult<()> {
        if x.is_none() {
            m.null();
        } else if let Ok(b) = x.cast::<PyBool>() {
            m.bool(b.is_true());
        } else if let Ok(t) = x.cast::<PyTuple>() {
            return self.list(t.len(), t.iter(), m, depth);
        } else if let Ok(b) = x.cast::<PyBytes>() {
            m.bytes(b.as_bytes());
        } else if let Ok(s) = x.cast::<PyString>() {
            m.text(s.to_str()?);
        } else if let Ok(i) = x.cast::<PyInt>() {
            return integer(i, m);
        } else if let Ok(f) = x.cast::<PyFloat>() {
            return self.float(f.value(), m);
        } else if let Ok(d) = x.cast::<PyDict>() {
            return self.dict(d, m, depth);
        } else if let Ok(l) = x.cast::<PyList>() {
            return self.list(l.len(), l.iter(), m, depth);
        } else if let Ok(b) = x.cast::<PyByteArray>() {
            m.bytes(&b.to_vec());
        } else if let Ok(b) = x.cast::<PyMemoryView>() {
            m.bytes(b.call_method0("tobytes")?.cast::<PyBytes>()?.as_bytes());
        } else {
            return self.standard_type(x, m, depth);
        }
        Ok(())
    }

    fn write_record(&self, d: &Bound<'py, PyDict>, r: &mut Record, depth: usize) -> PyResult<bool> {
        let can_fit = d.len() <= Record::MAX_FIELDS
            || (d.len() <= Record::MAX_MIXED_FIELDS && direct::has_mixed_scalars(d));
        if !can_fit || depth >= MAX_DEPTH {
            return Ok(false);
        }
        let mut fits = true;
        direct::each_pair(d, |k, x| {
            if !fits {
                return Ok(());
            }
            let Item::Text(name) = Item::from_object(k)? else {
                fits = false;
                return Ok(());
            };
            fits = r.field(name);
            match Item::from_object(x)? {
                Item::Text(s) => r.text(s),
                Item::Int(i) => r.int(i),
                Item::Float(f) if f.is_finite() => r.float(f),
                Item::Dict(d) if fits => {
                    r.open();
                    fits = self.write_record(d, r, depth + 1)?;
                    r.close();
                }
                _ if x.is_none() => r.null(),
                _ => match x.cast::<PyBool>() {
                    Ok(b) => r.bool(b.is_true()),
                    Err(_) => r.value(&self.build(x, depth + 1)?).map_err(value_error)?,
                },
            }
            Ok(())
        })?;
        Ok(fits)
    }

    fn float(&self, f: f64, m: &mut Builder) -> PyResult<()> {
        if !self.allow_nan && !f.is_finite() {
            return Err(PyValueError::new_err(
                "NaN or infinity, and allow_nan is False",
            ));
        }
        m.float(f);
        Ok(())
    }

    fn list(
        &self,
        n: usize,
        items: impl Iterator<Item = Bound<'py, PyAny>>,
        m: &mut Builder,
        depth: usize,
    ) -> PyResult<()> {
        let m = m.list(n);
        for y in items {
            self.value(&y, m, depth + 1)?;
        }
        Ok(())
    }

    fn dict(&self, d: &Bound<'py, PyDict>, m: &mut Builder, depth: usize) -> PyResult<()> {
        let mut row = m.object(d.len());
        let mut field = |k: &Bound<'py, PyAny>, v: &Bound<'py, PyAny>| -> PyResult<()> {
            let tag = k.as_ptr() as usize;
            if let Tagged::Found(m) = row.tagged_field(tag) {
                return self.value(v, m, depth + 1);
            }
            if let Ok(s) = k.cast_exact::<PyString>() {
                row.field(s.to_str()?);
                if row.tag(tag) {
                    self.tagged_keys.borrow_mut().push(k.clone());
                }
                return self.value(v, row.last(), depth + 1);
            }
            match self.key_name(k)? {
                Some(s) => self.value(v, row.field(&s), depth + 1),
                None => Ok(()),
            }
        };
        if self.sort_keys {
            let items = d.items();
            items.sort()?;
            return items.iter().try_for_each(|pair| {
                let (k, v) = pair.extract()?;
                field(&k, &v)
            });
        }
        if self.default.is_some() {
            return d.items().iter().try_for_each(|pair| {
                let (k, v) = pair.extract()?;
                field(&k, &v)
            });
        }
        direct::each_pair(d, field)
    }

    fn key_name(&self, k: &Bound<'py, PyAny>) -> PyResult<Option<String>> {
        if let Ok(s) = k.cast::<PyString>() {
            return Ok(Some(s.to_str()?.into()));
        }
        if k.is_none() {
            return Ok(Some("null".into()));
        }
        if let Ok(b) = k.cast::<PyBool>() {
            return Ok(Some(b.is_true().to_string()));
        }
        if let Ok(f) = k.cast::<PyFloat>() {
            let f = f.value();
            return Ok(Some(match f {
                _ if f.is_nan() => "NaN".into(),
                f64::INFINITY => "Infinity".into(),
                f64::NEG_INFINITY => "-Infinity".into(),
                _ => PyFloat::new(k.py(), f).repr()?.extract()?,
            }));
        }
        if let Ok(i) = k.cast::<PyInt>() {
            return decimal(i).map(Some);
        }
        if self.skipkeys {
            return Ok(None);
        }
        Err(PyTypeError::new_err(format!(
            "keys must be str, int, float, bool or None, not {}",
            k.get_type().name()?
        )))
    }

    fn standard_type(&self, x: &Bound<'py, PyAny>, m: &mut Builder, depth: usize) -> PyResult<()> {
        static DATE: PyOnceLock<Py<PyType>> = PyOnceLock::new();
        static ENUM: PyOnceLock<Py<PyType>> = PyOnceLock::new();
        let py = x.py();
        if x.is_instance(DATE.import(py, "datetime", "date")?)? {
            return self.value(&x.call_method0("isoformat")?, m, depth);
        }
        if x.is_instance(uuid_type(py)?)? {
            return self.value(x.str()?.as_any(), m, depth);
        }
        if x.is_instance(ENUM.import(py, "enum", "Enum")?)? {
            return self.value(&x.getattr("value")?, m, depth + 1);
        }
        if !x.is_instance_of::<PyType>() && x.hasattr("__dataclass_fields__")? {
            let d = PyDict::new(py);
            for f in py
                .import("dataclasses")?
                .call_method1("fields", (x,))?
                .try_iter()?
            {
                let name = f?.getattr("name")?.cast_into::<PyString>()?;
                d.set_item(&name, x.getattr(&name)?)?;
            }
            return self.dict(&d, m, depth);
        }
        match self.default {
            Some(f) => self.value(&f.call1((x,))?, m, depth + 1),
            None => Err(PyTypeError::new_err(format!(
                "unsupported type: {}",
                x.get_type().name()?
            ))),
        }
    }
}

fn uuid_type(py: Python<'_>) -> PyResult<&Bound<'_, PyType>> {
    static UUID: PyOnceLock<Py<PyType>> = PyOnceLock::new();
    UUID.import(py, "uuid", "UUID")
}

fn decimal(i: &Bound<'_, PyInt>) -> PyResult<String> {
    let s = i.py().get_type::<PyInt>().call_method1("__repr__", (i,))?;
    s.extract()
}

fn integer(i: &Bound<'_, PyInt>, m: &mut Builder) -> PyResult<()> {
    if let Ok(x) = i.extract() {
        m.int(x);
        return Ok(());
    }
    m.integer(&decimal(i)?).map_err(value_error)
}

/// Converts obj to ROJSON bytes.
///
/// It accepts everything that json.dumps accepts, plus bytes, NaN, infinity, datetime, date, UUID,
/// Enum and dataclasses. Dates and UUIDs come back as str. To get objects, use loads(typed=True).
///
/// default: function called for unsupported types. Its result is written instead.
/// skipkeys: skips keys that are not str, int, float, bool or None, instead of raising TypeError.
/// allow_nan: if False, NaN and infinity raise ValueError.
/// sort_keys: writes the keys in alphabetical order.
/// compress: compresses the data if that makes it smaller.
/// cls: subclass of ROJSONEncoder that converts obj, as in json.dumps.
#[pyfunction]
#[pyo3(signature = (obj, *, default=None, skipkeys=false, allow_nan=true, sort_keys=false, compress=true, cls=None))]
#[allow(clippy::too_many_arguments)]
fn dumps<'py>(
    obj: &Bound<'py, PyAny>,
    default: Option<&Bound<'py, PyAny>>,
    skipkeys: bool,
    allow_nan: bool,
    sort_keys: bool,
    compress: bool,
    cls: Option<&Bound<'py, PyAny>>,
) -> PyResult<Bound<'py, PyBytes>> {
    let py = obj.py();
    if let Some(cls) = cls {
        let options = PyDict::new(py);
        options.set_item("default", default)?;
        options.set_item("skipkeys", skipkeys)?;
        options.set_item("allow_nan", allow_nan)?;
        options.set_item("sort_keys", sort_keys)?;
        options.set_item("compress", compress)?;
        let b = cls
            .call((), Some(&options))?
            .call_method1("encode", (obj,))?;
        return Ok(b.cast_into()?);
    }
    let converter = Converter {
        default,
        skipkeys,
        allow_nan,
        sort_keys,
        tagged_keys: RefCell::default(),
    };
    if let (Ok(d), None, false) = (obj.cast_exact::<PyDict>(), default, sort_keys || skipkeys) {
        let mut r = Record::new(compress);
        if converter.write_record(d, &mut r, 0)? {
            let b = if r.len() < SMALL {
                r.finish(compress)
            } else {
                py.detach(|| r.finish(compress))
            };
            return Ok(PyBytes::new(py, &b));
        }
    }
    let m = converter.build(obj, 0)?;
    let b = py.detach(|| {
        let b = m.finish(compress);
        drop(m);
        b
    });
    Ok(PyBytes::new(py, &b.map_err(value_error)?))
}

const SMALL: usize = 4096;

type NameSlots = Vec<Option<(Box<[u8]>, Py<PyString>)>>;

fn cached_names(_: Python<'_>) -> Option<MutexGuard<'static, NameSlots>> {
    static NAMES: Mutex<NameSlots> = Mutex::new(Vec::new());
    let mut v = NAMES.try_lock().ok()?;
    if v.is_empty() {
        v.resize_with(1024, || None);
    }
    Some(v)
}

fn intern_name<'py>(py: Python<'py>, s: &str) -> Bound<'py, PyString> {
    intern_in(py, s.as_bytes(), &mut cached_names(py)).unwrap_or_else(|| PyString::new(py, s))
}

fn intern_in<'py>(
    py: Python<'py>,
    s: &[u8],
    slots: &mut Option<MutexGuard<'static, NameSlots>>,
) -> Option<Bound<'py, PyString>> {
    let (Some(slots), true) = (slots, s.len() <= 32) else {
        return direct::str_from_utf8(py, s);
    };
    let h = s.chunks(8).fold(s.len() as u64, |h, c| {
        let mut b = [0; 8];
        b[..c.len()].copy_from_slice(c);
        (h ^ u64::from_le_bytes(b)).wrapping_mul(0x9e37_79b9_7f4a_7c15)
    });
    let count = slots.len();
    let slot = &mut slots[(h >> 40) as usize % count];
    if let Some((n, p)) = slot {
        if **n == *s {
            return Some(p.bind(py).clone());
        }
    }
    let p = PyString::intern(py, std::str::from_utf8(s).ok()?);
    *slot = Some((s.into(), p.clone().unbind()));
    Some(p)
}

const LONG_NAME: usize = 64;

type PyValues<'py> = Vec<Bound<'py, PyAny>>;

#[derive(Default)]
struct Hooks<'py> {
    object: Option<Bound<'py, PyAny>>,
    pairs: Option<Bound<'py, PyAny>>,
    float: Option<Bound<'py, PyAny>>,
    int: Option<Bound<'py, PyAny>>,
    constant: Option<Bound<'py, PyAny>>,
    typed: bool,
}

impl<'py> Hooks<'py> {
    fn float(&self, py: Python<'py>, f: f64) -> PyResult<Bound<'py, PyAny>> {
        let x = PyFloat::new(py, f);
        let name = match f {
            _ if f.is_nan() => "NaN",
            f64::INFINITY => "Infinity",
            f64::NEG_INFINITY => "-Infinity",
            _ => {
                return match &self.float {
                    Some(g) => g.call1((x.repr()?,)),
                    None => Ok(x.into_any()),
                }
            }
        };
        match &self.constant {
            Some(g) => g.call1((name,)),
            None => Ok(x.into_any()),
        }
    }

    fn object(&self, d: Bound<'py, PyDict>) -> PyResult<Bound<'py, PyAny>> {
        match (&self.pairs, &self.object) {
            (Some(g), _) => g.call1((d.items(),)),
            (_, Some(g)) => g.call1((d,)),
            _ => Ok(d.into_any()),
        }
    }
}

struct ObjectSink<'a, 'py> {
    py: Python<'py>,
    hooks: &'a Hooks<'py>,
    names: Option<MutexGuard<'static, NameSlots>>,
}

struct Failure(PyErr);

fn invalid_utf8() -> PyErr {
    ROJSONDecodeError::new_err("invalid UTF-8")
}

impl From<rojson::Error> for Failure {
    fn from(e: rojson::Error) -> Self {
        Failure(decode_error(e))
    }
}

impl From<PyErr> for Failure {
    fn from(e: PyErr) -> Self {
        Failure(e)
    }
}

impl<'py> Sink<'_> for ObjectSink<'_, 'py> {
    type Object = (Bound<'py, PyDict>, usize);
    type Value = Bound<'py, PyAny>;
    type Error = Failure;

    fn int(&mut self, x: i64) -> Result<Self::Value, Failure> {
        match &self.hooks.int {
            Some(g) => Ok(g.call1((x.to_string(),))?),
            None => Ok(PyInt::new(self.py, x).into_any()),
        }
    }

    fn float(&mut self, x: f64) -> Result<Self::Value, Failure> {
        Ok(self.hooks.float(self.py, x)?)
    }

    fn text(&mut self, x: &[u8]) -> Result<Self::Value, Failure> {
        Ok(direct::str_from_utf8(self.py, x)
            .ok_or_else(invalid_utf8)?
            .into_any())
    }

    fn null(&mut self) -> Result<Self::Value, Failure> {
        Ok(self.py.None().into_bound(self.py))
    }

    fn bool(&mut self, x: bool) -> Result<Self::Value, Failure> {
        Ok(PyBool::new(self.py, x).to_owned().into_any())
    }

    fn list(&mut self, x: Vec<Self::Value>) -> Result<Self::Value, Failure> {
        Ok(PyList::new(self.py, x)?.into_any())
    }

    fn column(&mut self, x: Column<'_>) -> Result<Self::Value, Failure> {
        self.names = None;
        let x = single_object(self.py, x, self.hooks)?;
        self.names = cached_names(self.py);
        Ok(x)
    }

    fn open(&mut self) -> Self::Object {
        (PyDict::new(self.py), 0)
    }

    fn field(
        &mut self,
        o: &mut Self::Object,
        name: &[u8],
        x: Self::Value,
    ) -> Result<bool, Failure> {
        let name = intern_in(self.py, name, &mut self.names).ok_or_else(invalid_utf8)?;
        o.0.set_item(name, x)?;
        o.1 += 1;
        Ok(o.0.len() == o.1)
    }

    fn close(&mut self, o: Self::Object) -> Result<Self::Value, Failure> {
        Ok(self.hooks.object(o.0)?)
    }
}

fn single_object<'py>(
    py: Python<'py>,
    c: Column<'_>,
    hooks: &Hooks<'py>,
) -> PyResult<Bound<'py, PyAny>> {
    match c {
        Column::Text(v) => {
            if let Some(s) = v.iter().next() {
                return Ok(PyString::new(py, s).into_any());
            }
        }
        Column::Int(v) if hooks.int.is_none() => {
            if let Some(i) = v.first() {
                return Ok(i.into_pyobject(py)?.into_any());
            }
        }
        Column::Float(v) => {
            if let Some(f) = v.first() {
                return hooks.float(py, *f);
            }
        }
        Column::Object { count: 1, fields } => {
            let d = PyDict::new(py);
            for c in fields {
                if c.absent.is_none_or(|a| !a[0]) {
                    d.set_item(
                        intern_name(py, &c.name),
                        single_object(py, c.values, hooks)?,
                    )?;
                }
            }
            return hooks.object(d);
        }
        c => {
            if let Some(x) = to_objects(py, c, hooks)?.pop() {
                return Ok(x);
            }
        }
    }
    Err(ROJSONDecodeError::new_err("column without a value"))
}

fn to_objects<'py>(py: Python<'py>, c: Column<'_>, hooks: &Hooks<'py>) -> PyResult<PyValues<'py>> {
    Ok(match c {
        Column::Null(n) => vec![py.None().into_bound(py); n],
        Column::Bool(v) => v
            .into_iter()
            .map(|b| PyBool::new(py, b).to_owned().into_any())
            .collect(),
        Column::Int(v) => match &hooks.int {
            Some(g) => v
                .into_iter()
                .map(|i| g.call1((i.to_string(),)))
                .collect::<PyResult<_>>()?,
            None => v
                .into_iter()
                .map(|i| i.into_pyobject(py).map(Bound::into_any))
                .collect::<Result<_, _>>()?,
        },
        Column::Float(v) if hooks.float.is_none() && hooks.constant.is_none() => v
            .into_iter()
            .map(|f| PyFloat::new(py, f).into_any())
            .collect(),
        Column::Float(v) => v
            .into_iter()
            .map(|f| hooks.float(py, f))
            .collect::<PyResult<_>>()?,
        Column::BigInt(v) => {
            let int = py.get_type::<PyInt>().into_any();
            let int = hooks.int.as_ref().unwrap_or(&int);
            v.iter().map(|s| int.call1((s,))).collect::<PyResult<_>>()?
        }
        Column::Text(v) => v.iter().map(|s| PyString::new(py, s).into_any()).collect(),
        Column::Bytes(v) => v.iter().map(|b| PyBytes::new(py, b).into_any()).collect(),
        Column::Dictionary { distinct, indices } => {
            let u = to_objects(py, *distinct, hooks)?;
            indices.into_iter().map(|i| u[i as usize].clone()).collect()
        }
        Column::Date(d) => {
            let module = py.import("datetime")?;
            let class = match d.date_only() {
                true => "date",
                false => "datetime",
            };
            let parse = module.getattr(class)?.getattr("fromisoformat")?;
            let mut s = String::new();
            (0..d.values.len())
                .map(|i| {
                    s.clear();
                    d.text(i, &mut s);
                    if !hooks.typed {
                        return Ok(PyString::new(py, &s).into_any());
                    }
                    if s.ends_with('Z') {
                        s.pop();
                        s.push_str("+00:00");
                    }
                    parse.call1((&s,))
                })
                .collect::<PyResult<_>>()?
        }
        Column::Uuid(v) => {
            let class = uuid_type(py)?;
            v.into_iter()
                .map(|u| {
                    let s = PyString::new(py, &uuid_text(u)).into_any();
                    if hooks.typed {
                        class.call1((s,))
                    } else {
                        Ok(s)
                    }
                })
                .collect::<PyResult<_>>()?
        }
        Column::Map {
            lengths,
            names,
            values,
            keep,
        } => {
            let mut keep = keep.into_iter().flatten();
            let mut long_names = HashMap::new();
            let mut pairs = names.iter().zip(to_objects(py, *values, hooks)?);
            let mut out = Vec::with_capacity(lengths.len());
            for t in lengths {
                let d = PyDict::new(py);
                for (name, x) in pairs.by_ref().take(t) {
                    if !keep.next().unwrap_or(true) {
                        continue;
                    }
                    let name: &str = name;
                    if name.len() <= LONG_NAME {
                        d.set_item(name, x)?;
                    } else {
                        let n = long_names
                            .entry((name.as_ptr(), name.len()))
                            .or_insert_with(|| PyString::new(py, name));
                        d.set_item(&*n, x)?;
                    }
                }
                out.push(hooks.object(d)?);
            }
            out
        }
        Column::List { lengths, items } => {
            let mut items = to_objects(py, *items, hooks)?.into_iter();
            lengths
                .into_iter()
                .map(|t| PyList::new(py, items.by_ref().take(t)).map(Bound::into_any))
                .collect::<PyResult<_>>()?
        }
        Column::Object { count, fields } => {
            let mut cols = Vec::with_capacity(fields.len());
            for c in fields {
                let v = to_objects(py, c.values, hooks)?.into_iter();
                cols.push((intern_name(py, &c.name), c.absent, v));
            }
            (0..count)
                .map(|i| {
                    let d = PyDict::new(py);
                    for (name, absent, v) in &mut cols {
                        if absent.as_ref().is_some_and(|a| a[i]) {
                            continue;
                        }
                        if let Some(x) = v.next() {
                            d.set_item(&*name, x)?;
                        }
                    }
                    hooks.object(d)
                })
                .collect::<PyResult<_>>()?
        }
        Column::Records(v) => v
            .into_iter()
            .map(|c| single_object(py, c, hooks))
            .collect::<PyResult<_>>()?,
        Column::Mixed { tags, columns } => {
            let mut cols = columns
                .into_iter()
                .map(|c| to_objects(py, c, hooks).map(Vec::into_iter))
                .collect::<PyResult<Vec<_>>>()?;
            tags.into_iter()
                .filter_map(|t| cols[t as usize].next())
                .collect()
        }
        Column::Nullable { nulls, values } => scatter(py, &nulls, to_objects(py, *values, hooks)?),
    })
}

fn scatter<'py>(py: Python<'py>, nulls: &[bool], v: PyValues<'py>) -> PyValues<'py> {
    let mut v = v.into_iter();
    nulls
        .iter()
        .filter_map(|m| {
            if *m {
                Some(py.None().into_bound(py))
            } else {
                v.next()
            }
        })
        .collect()
}

fn open<'py, T>(
    b: &Bound<'py, PyAny>,
    fields: Option<&Bound<'py, PyAny>>,
    max_values: Option<u64>,
    max_bytes: Option<u64>,
    read_record: impl FnOnce(&Document<'_>, &Options) -> Option<PyResult<T>>,
    f: impl FnOnce(Column<'_>, u64) -> PyResult<T>,
) -> PyResult<T> {
    let py = b.py();
    let fields = match fields {
        Some(c) if c.is_instance_of::<PyString>() => {
            return Err(PyTypeError::new_err(
                "fields must be a list of names, not a str",
            ))
        }
        Some(c) => Some(
            c.try_iter()?
                .map(|x| x?.extract::<String>())
                .collect::<PyResult<HashSet<_>>>()?,
        ),
        None => None,
    };
    let options = Options {
        fields,
        max_values,
        max_bytes,
    };
    let b = match b.cast_exact::<PyBytes>() {
        Ok(b) => b.clone(),
        Err(_) => PyMemoryView::from(b)?
            .call_method0("tobytes")?
            .cast_into()?,
    };
    let data = b.as_bytes();
    let doc = if data.len() < SMALL {
        Document::open(data, &options)
    } else {
        py.detach(|| Document::open(data, &options))
    };
    let doc = doc.map_err(decode_error)?;
    if options.fields.is_none() && doc.size() < SMALL {
        if let Some(r) = read_record(&doc, &options) {
            return r;
        }
    }
    let root = py.detach(|| doc.root(&options)).map_err(decode_error)?;
    f(root, options.value_limit(data.len()))
}

/// Converts ROJSON bytes back to the original data.
///
/// fields: names to open in the root object, or in the root list of objects. The others are skipped.
/// typed: returns dates and UUIDs as date, datetime and UUID objects, not as str.
/// object_hook, object_pairs_hook, parse_float, parse_int, parse_constant: as in json.loads.
/// max_values, max_bytes: limits for the opened data. Data above them is rejected. By default,
/// they depend on the size of data. Very repetitive data may need higher limits.
/// cls: subclass of ROJSONDecoder that reads data, as in json.loads.
#[pyfunction]
#[pyo3(signature = (data, *, fields=None, typed=false, object_hook=None, object_pairs_hook=None,
    parse_float=None, parse_int=None, parse_constant=None,
    max_values=None, max_bytes=None, cls=None))]
#[allow(clippy::too_many_arguments)]
fn loads<'py>(
    data: &Bound<'py, PyAny>,
    fields: Option<&Bound<'py, PyAny>>,
    typed: bool,
    object_hook: Option<Bound<'py, PyAny>>,
    object_pairs_hook: Option<Bound<'py, PyAny>>,
    parse_float: Option<Bound<'py, PyAny>>,
    parse_int: Option<Bound<'py, PyAny>>,
    parse_constant: Option<Bound<'py, PyAny>>,
    max_values: Option<u64>,
    max_bytes: Option<u64>,
    cls: Option<&Bound<'py, PyAny>>,
) -> PyResult<Bound<'py, PyAny>> {
    if let Some(cls) = cls {
        let options = PyDict::new(data.py());
        options.set_item("fields", fields)?;
        options.set_item("typed", typed)?;
        options.set_item("object_hook", object_hook)?;
        options.set_item("object_pairs_hook", object_pairs_hook)?;
        options.set_item("parse_float", parse_float)?;
        options.set_item("parse_int", parse_int)?;
        options.set_item("parse_constant", parse_constant)?;
        options.set_item("max_values", max_values)?;
        options.set_item("max_bytes", max_bytes)?;
        return cls
            .call((), Some(&options))?
            .call_method1("decode", (data,));
    }
    let hooks = Hooks {
        object: object_hook,
        pairs: object_pairs_hook,
        float: parse_float,
        int: parse_int,
        constant: parse_constant,
        typed,
    };
    let py = data.py();
    let read_record = |doc: &Document<'_>, options: &Options| {
        let names = cached_names(py);
        let hooks = &hooks;
        let r = doc.record(options, &mut ObjectSink { py, hooks, names })?;
        Some(r.map_err(|e| e.0))
    };
    open(
        data,
        fields,
        max_values,
        max_bytes,
        read_record,
        |root, _| single_object(py, root, &hooks),
    )
}

/// Opens a list of objects as {field: [values]}. Missing fields become None.
///
/// It is much faster than loads. The result works with pandas.DataFrame and polars.DataFrame.
#[pyfunction]
#[pyo3(signature = (data, *, fields=None, typed=false, max_values=None, max_bytes=None))]
fn loads_columns<'py>(
    data: &Bound<'py, PyAny>,
    fields: Option<&Bound<'py, PyAny>>,
    typed: bool,
    max_values: Option<u64>,
    max_bytes: Option<u64>,
) -> PyResult<Bound<'py, PyDict>> {
    let py = data.py();
    let hooks = Hooks {
        typed,
        ..Hooks::default()
    };
    open(
        data,
        fields,
        max_values,
        max_bytes,
        |_, _| None,
        |root, max_values| {
            let out = PyDict::new(py);
            let fields = match root {
                Column::List { items, .. } => match *items {
                    Column::Object { fields, .. } => fields,
                    Column::Null(0) => return Ok(out),
                    m @ (Column::Map { .. } | Column::Records(_)) => {
                        return pivot(py, m, &hooks, max_values)
                    }
                    _ => return Err(PyValueError::new_err("the data is not a list of objects")),
                },
                _ => return Err(PyValueError::new_err("the data is not a list of objects")),
            };
            for c in fields {
                let mut v = to_objects(py, c.values, &hooks)?;
                if let Some(a) = &c.absent {
                    v = scatter(py, a, v);
                }
                out.set_item(intern_name(py, &c.name), PyList::new(py, v)?)?;
            }
            Ok(out)
        },
    )
}

fn pivot<'py>(
    py: Python<'py>,
    m: Column<'_>,
    hooks: &Hooks<'py>,
    max_values: u64,
) -> PyResult<Bound<'py, PyDict>> {
    let out = PyDict::new(py);
    let rows = to_objects(py, m, hooks)?;
    for (i, row) in rows.iter().enumerate() {
        for (k, x) in row.cast::<PyDict>()? {
            let col = match out.get_item(&k)? {
                Some(c) => c.cast_into::<PyList>()?,
                None => {
                    if (out.len() as u64 + 1).saturating_mul(rows.len() as u64) > max_values {
                        return Err(ROJSONDecodeError::new_err(
                            "too many values: above the limit",
                        ));
                    }
                    let c = PyList::new(py, (0..rows.len()).map(|_| py.None()))?;
                    out.set_item(&k, &c)?;
                    c
                }
            };
            col.set_item(i, x)?;
        }
    }
    Ok(out)
}

#[pyfunction]
fn _describe(data: &Bound<'_, PyAny>) -> PyResult<Vec<String>> {
    let options = Options::default();
    open(
        data,
        None,
        options.max_values,
        options.max_bytes,
        |_, _| None,
        |root, _| {
            let mut out = vec![type_name(&root)];
            describe_fields(&root, 1, &mut out);
            Ok(out)
        },
    )
}

fn type_name(c: &Column<'_>) -> String {
    match c {
        Column::Null(_) => "null".into(),
        Column::Bool(_) => "bool".into(),
        Column::Int(_) | Column::BigInt(_) => "int".into(),
        Column::Float(_) => "float".into(),
        Column::Text(_) => "str".into(),
        Column::Bytes(_) => "bytes".into(),
        Column::Dictionary { distinct, .. } => type_name(distinct),
        Column::Date(_) => "str (date)".into(),
        Column::Uuid(_) => "str (UUID)".into(),
        Column::Map { values, .. } => format!("dict[str, {}]", type_name(values)),
        Column::List { items, .. } => format!("list[{}]", type_name(items)),
        Column::Object { .. } | Column::Records(_) => "dict".into(),
        Column::Mixed { columns, .. } => columns
            .iter()
            .map(type_name)
            .collect::<Vec<_>>()
            .join(" | "),
        Column::Nullable { values, .. } => format!("{} | null", type_name(values)),
    }
}

fn describe_fields(c: &Column<'_>, depth: usize, out: &mut Vec<String>) {
    match c {
        Column::List { items, .. } => describe_fields(items, depth, out),
        Column::Nullable { values, .. } | Column::Map { values, .. } => {
            describe_fields(values, depth, out)
        }
        Column::Mixed { columns, .. } | Column::Records(columns) => {
            columns.iter().for_each(|c| describe_fields(c, depth, out))
        }
        Column::Object { fields, .. } => {
            for c in fields {
                let optional = if c.absent.is_some() {
                    " (optional)"
                } else {
                    ""
                };
                let indent = "  ".repeat(depth);
                out.push(format!(
                    "{indent}{}: {}{optional}",
                    c.name,
                    type_name(&c.values)
                ));
                describe_fields(&c.values, depth + 1, out);
            }
        }
        _ => {}
    }
}

#[pyfunction]
fn _schema<'py>(data: &Bound<'py, PyAny>) -> PyResult<Bound<'py, PyDict>> {
    let options = Options::default();
    open(
        data,
        None,
        options.max_values,
        options.max_bytes,
        |_, _| None,
        |root, _| json_schema(data.py(), &root),
    )
}

fn json_schema<'py>(py: Python<'py>, c: &Column<'_>) -> PyResult<Bound<'py, PyDict>> {
    let d = PyDict::new(py);
    let kind = match c {
        Column::Null(0) => return Ok(d),
        Column::Null(_) => "null",
        Column::Bool(_) => "boolean",
        Column::Int(_) | Column::BigInt(_) => "integer",
        Column::Float(_) => "number",
        Column::Text(_) => "string",
        Column::Bytes(_) => {
            d.set_item("contentEncoding", "base64")?;
            "string"
        }
        Column::Dictionary { distinct, .. } => return json_schema(py, distinct),
        Column::Date(x) => {
            if let Some(f) = x.json_format() {
                d.set_item("format", f)?;
            }
            "string"
        }
        Column::Uuid(_) => {
            d.set_item("format", "uuid")?;
            "string"
        }
        Column::List { items, .. } => {
            d.set_item("items", json_schema(py, items)?)?;
            "array"
        }
        Column::Map { values, .. } => {
            d.set_item("additionalProperties", json_schema(py, values)?)?;
            "object"
        }
        Column::Object { fields, .. } => {
            let (props, required) = (PyDict::new(py), PyList::empty(py));
            for c in fields {
                props.set_item(&*c.name, json_schema(py, &c.values)?)?;
                if c.absent.is_none() {
                    required.append(&*c.name)?;
                }
            }
            d.set_item("properties", props)?;
            d.set_item("required", required)?;
            "object"
        }
        Column::Mixed { columns, .. } | Column::Records(columns) => {
            let v = columns.iter().map(|c| json_schema(py, c));
            d.set_item("anyOf", v.collect::<PyResult<Vec<_>>>()?)?;
            return Ok(d);
        }
        Column::Nullable { values, .. } => {
            let null = PyDict::new(py);
            null.set_item("type", "null")?;
            d.set_item("anyOf", [json_schema(py, values)?, null])?;
            return Ok(d);
        }
    };
    d.set_item("type", kind)?;
    Ok(d)
}

#[pymodule(gil_used = true)]
fn _native(m: &Bound<'_, PyModule>) -> PyResult<()> {
    m.add("__version__", env!("CARGO_PKG_VERSION"))?;
    m.add("ROJSONDecodeError", m.py().get_type::<ROJSONDecodeError>())?;
    m.add_function(wrap_pyfunction!(dumps, m)?)?;
    m.add_function(wrap_pyfunction!(loads, m)?)?;
    m.add_function(wrap_pyfunction!(loads_columns, m)?)?;
    m.add_function(wrap_pyfunction!(_describe, m)?)?;
    m.add_function(wrap_pyfunction!(_schema, m)?)
}
