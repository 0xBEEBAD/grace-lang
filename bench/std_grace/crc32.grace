// bench/std_grace/crc32.grace — Pure-Grace IEEE CRC-32 over 100 MB buffer

use std.compress

pub fn main() -> i64 {
    let n: i64 = 100_000_000
    var b = Bytes.zeroed(n)
    var i: i64 = 0
    while i < n {
        b[i] = (i * 19 + 7) & 255
        i += 4096
    }
    let c = compress.crc32_bytes(b)
    println(c)
    0
}
