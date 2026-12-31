mod common;

use common::{from_hex, from_json};
use rojson::{dumps, dumps_with, loads, loads_with, Options, Value};
use serde_json::Value as Json;

fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Float(a), Value::Float(b)) => {
            a.to_bits() == b.to_bits() || (a.is_nan() && b.is_nan())
        }
        (Value::List(a), Value::List(b)) => {
            a.len() == b.len() && a.iter().zip(b).all(|(a, b)| same(a, b))
        }
        (Value::Object(a), Value::Object(b)) => {
            a.len() == b.len()
                && a.iter()
                    .all(|(k, x)| b.iter().any(|(q, y)| k == q && same(x, y)))
        }
        _ => a == b,
    }
}

#[test]
fn conformance_kit() {
    let kit = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../spec/conformance.json"));
    let kit: Json = serde_json::from_str(&kit.unwrap()).unwrap();
    let text = |case: &Json, key: &str| case[key].as_str().unwrap().to_owned();
    let (valid, invalid) = (
        kit["valid"].as_array().unwrap(),
        kit["invalid"].as_array().unwrap(),
    );
    assert!(!valid.is_empty() && !invalid.is_empty());
    for case in valid {
        let (name, data) = (text(case, "name"), from_json(&text(case, "json")));
        let bytes = from_hex(&text(case, "hex"));
        assert!(same(&loads(&bytes).unwrap(), &data), "{name}");
        for compress in [true, false] {
            let bytes = dumps_with(&data, compress).unwrap();
            assert!(same(&loads(&bytes).unwrap(), &data), "{name}");
        }
    }
    for case in invalid {
        let bytes = from_hex(&text(case, "hex"));
        assert!(loads(&bytes).is_err(), "{}", text(case, "name"));
    }
}

#[test]
fn rejects_invalid_data_when_writing() {
    let repeated = Value::Object(vec![
        ("a".into(), Value::Int(1)),
        ("a".into(), Value::Int(2)),
    ]);
    let deep = (0..200).fold(Value::Null, |v, _| Value::List(vec![v]));
    for bad in [Value::BigInt("12x".into()), repeated, deep] {
        assert!(dumps(&bad).is_err());
        assert!(dumps(&Value::List(vec![Value::Null, bad])).is_err());
    }
}

#[test]
fn field_selection_and_limits() {
    let data = from_json(r#"[{"a":1,"b":{"a":"x"}},{"a":2,"b":null}]"#);
    let bytes = dumps(&data).unwrap();
    let only_b = Options {
        fields: Some(["b".to_owned()].into()),
        ..Options::default()
    };
    assert_eq!(
        loads_with(&bytes, &only_b).unwrap(),
        from_json(r#"[{"b":{"a":"x"}},{"b":null}]"#)
    );
    let few_values = Options {
        max_values: Some(3),
        ..Options::default()
    };
    assert!(loads_with(&bytes, &few_values).is_err());
    let bytes = dumps(&Value::Text("a".repeat(1000).into())).unwrap();
    let few_bytes = Options {
        max_bytes: Some(100),
        ..Options::default()
    };
    assert!(loads_with(&bytes, &few_bytes).is_err());
}
