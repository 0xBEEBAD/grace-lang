// bench/std_grace/crc32c.grace — Hardware SSE4.2 CRC-32C over 100 MB buffer

use std.hash

pub fn main() -> i64 {
    let n: i64 = 100_000_000
    var b = Bytes.zeroed(n)
    var i: i64 = 0
    while i < n {
        b[i] = (i * 19 + 7) & 255
        i += 4096
    }
    let c = hash.crc32c_bytes(b)
    println(c)
    0
}
