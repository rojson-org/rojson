use std::io::{read_to_string, stdin, stdout, Write};

#[path = "../tests/common/mod.rs"]
mod common;

fn main() {
    let mode = std::env::args().nth(1).unwrap_or_default();
    if !["read", "write", "write-plain"].contains(&mode.as_str()) {
        eprintln!("usage: cross read | write | write-plain");
        std::process::exit(2);
    }
    let input = read_to_string(stdin()).unwrap();
    let mut out = String::new();
    for line in input.split('\n') {
        if mode == "read" {
            match rojson::loads(&common::from_hex(line)) {
                Ok(v) => common::to_json(&v, &mut out),
                Err(_) => out.push_str("ERROR"),
            }
        } else {
            let b = rojson::dumps_with(&common::from_json(line), mode == "write").unwrap();
            out.extend(b.iter().map(|x| format!("{x:02x}")));
        }
        out.push('\n');
    }
    stdout().write_all(out.as_bytes()).unwrap();
}
