#![allow(dead_code)]
use rojson::Value;
use serde::de::Deserialize;
use serde_json::Value as Json;
use std::fmt::Write;

pub fn from_hex(s: &str) -> Vec<u8> {
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
        .collect()
}

pub fn from_json(s: &str) -> Value {
    let mut deserializer = serde_json::Deserializer::from_str(s);
    deserializer.disable_recursion_limit();
    convert(Json::deserialize(&mut deserializer).unwrap())
}

fn convert(v: Json) -> Value {
    match v {
        Json::Null => Value::Null,
        Json::Bool(b) => Value::Bool(b),
        Json::Number(n) => {
            let s = n.to_string();
            if s.contains(['.', 'e', 'E']) {
                Value::Float(s.parse().unwrap())
            } else {
                s.parse()
                    .map_or_else(|_| Value::BigInt(s.as_str().into()), Value::Int)
            }
        }
        Json::String(s) => Value::Text(s.into()),
        Json::Array(v) => Value::List(v.into_iter().map(convert).collect()),
        Json::Object(o) if o.len() == 1 && o.contains_key("$bytes") => {
            Value::Bytes(from_hex(o["$bytes"].as_str().unwrap()).into())
        }
        Json::Object(o) if o.len() == 1 && o.contains_key("$float") => {
            Value::Float(o["$float"].as_str().unwrap().parse().unwrap())
        }
        Json::Object(o) => {
            Value::Object(o.into_iter().map(|(k, v)| (k.into(), convert(v))).collect())
        }
    }
}

pub fn to_json(v: &Value, out: &mut String) {
    match v {
        Value::Null => out.push_str("null"),
        Value::Bool(b) => write!(out, "{b}").unwrap(),
        Value::Int(i) => write!(out, "{i}").unwrap(),
        Value::BigInt(s) => out.push_str(s),
        Value::Bytes(b) => {
            let hex: String = b.iter().map(|x| format!("{x:02x}")).collect();
            write!(out, r#"{{"$bytes":"{hex}"}}"#).unwrap()
        }
        Value::Float(f) if !f.is_finite() => write!(out, r#"{{"$float":"{f}"}}"#).unwrap(),
        Value::Float(f) => write!(out, "{f:?}").unwrap(),
        Value::Text(s) => out.push_str(&serde_json::to_string(&**s).unwrap()),
        Value::List(v) => {
            out.push('[');
            for (i, x) in v.iter().enumerate() {
                out.push_str(if i > 0 { "," } else { "" });
                to_json(x, out);
            }
            out.push(']');
        }
        Value::Object(o) => {
            out.push('{');
            for (i, (k, x)) in o.iter().enumerate() {
                out.push_str(if i > 0 { "," } else { "" });
                out.push_str(&serde_json::to_string(&**k).unwrap());
                out.push(':');
                to_json(x, out);
            }
            out.push('}');
        }
    }
}
