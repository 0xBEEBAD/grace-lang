// bench/std_grace/gzip.grace — Pure-Grace Gzip compress + decompress of 4 MiB structured payload

use std.compress
use std.fs

pub fn main() -> i64 with fs.Read {
    let raw = fs.read_bytes("/tmp/grace_std_bench/payload_4m.txt")
    let gz = compress.gzip_compress(raw)
    let dec = compress.gzip_decompress(gz)
    if dec.len() != raw.len() { return 2 }
    var sum: i64 = dec.len()
    var i: i64 = 0
    while i < dec.len() {
        sum += dec[i]
        i += 4096
    }
    println(sum)
    0
}
