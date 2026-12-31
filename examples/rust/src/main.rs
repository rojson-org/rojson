use axum::body::Bytes;
use axum::extract::DefaultBodyLimit;
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{routing::get, Json, Router};
use rojson::{dumps, loads_with, Builder, Options, Value};
use serde_json::json;

const CONTENT_TYPE: &str = "application/vnd.rojson";
const MAX_SIZE: usize = 10 << 20;
const ORDERS: [(i64, &str, f64); 2] = [(1, "Kelly", 59.9), (2, "Lucas", 12.5)];

fn encode_orders() -> Result<Vec<u8>, rojson::Error> {
    let mut builder = Builder::default();
    let list = builder.list(ORDERS.len());
    for (id, name, total) in ORDERS {
        let mut order = list.object(3);
        order.field("id").int(id);
        order.field("customer").object(1).field("name").text(name);
        order.field("total").float(total);
    }
    builder.finish(true)
}

async fn list(headers: HeaderMap) -> Response {
    let accept = headers.get(header::ACCEPT).and_then(|v| v.to_str().ok()).unwrap_or("");
    if accept.contains(CONTENT_TYPE) {
        return match encode_orders() {
            Ok(bytes) => ([(header::CONTENT_TYPE, CONTENT_TYPE), (header::VARY, "Accept")], bytes).into_response(),
            Err(_) => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
        };
    }
    let data = ORDERS.map(|(id, name, total)| json!({"id": id, "customer": {"name": name}, "total": total}));
    ([(header::VARY, "Accept")], Json(data)).into_response()
}

async fn receive(body: Bytes) -> Response {
    let limits = Options {
        max_values: Some(1_000_000),
        max_bytes: Some(50_000_000),
        ..Options::default()
    };
    let Ok(Value::List(received)) = loads_with(&body, &limits) else {
        return StatusCode::BAD_REQUEST.into_response();
    };
    let receipt = Value::Object(vec![("received".into(), Value::Int(received.len() as i64))]);
    match dumps(&receipt) {
        Ok(bytes) => ([(header::CONTENT_TYPE, CONTENT_TYPE)], bytes).into_response(),
        Err(_) => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
    }
}

#[tokio::main]
async fn main() -> std::io::Result<()> {
    let app = Router::new()
        .route("/orders", get(list).post(receive))
        .layer(DefaultBodyLimit::max(MAX_SIZE));
    axum::serve(tokio::net::TcpListener::bind("0.0.0.0:8000").await?, app).await
}
