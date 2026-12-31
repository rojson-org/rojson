use rojson::{dumps, loads, Value};

const URL: &str = "http://localhost:8000/orders";
const CONTENT_TYPE: &str = "application/vnd.rojson";

fn field<'a>(value: &'a Value, name: &str) -> Option<&'a Value> {
    match value {
        Value::Object(fields) => fields.iter().find(|(key, _)| &**key == name).map(|(_, value)| value),
        _ => None,
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let bytes = ureq::get(URL).header("Accept", CONTENT_TYPE).call()?.body_mut().read_to_vec()?;
    let orders = loads(&bytes)?;
    if let Value::List(items) = &orders {
        if let Some(Value::Text(name)) = field(&items[0], "customer").and_then(|customer| field(customer, "name")) {
            println!("{name}");
        }
    }

    let bytes = ureq::post(URL)
        .header("Content-Type", CONTENT_TYPE)
        .send(&dumps(&orders)?[..])?
        .body_mut()
        .read_to_vec()?;
    if let Some(Value::Int(n)) = field(&loads(&bytes)?, "received") {
        println!("{n}");
    }
    Ok(())
}
