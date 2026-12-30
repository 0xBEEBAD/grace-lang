// bench/std_grace/toml.grace — Pure-Grace TOML v1.0.0 parser on 10,000-service (~2.2 MB) config

use std.toml
use std.fs

pub fn main() -> i64 with fs.Read {
    let raw = fs.read_text("/tmp/grace_std_bench/config.toml")
    let doc = toml.parse(raw)
    if !doc.is_valid() { return 2 }
    println(doc.len())
    0
}
