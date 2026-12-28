// bench/std_grace/mapint.grace — 16-way SSE2 SwissTable HashMap:
// 1,000,000 inserts + 1,000,000 lookups + 500,000 deletes

use std.collections.{HashMap}

pub fn main() -> i64 {
    let n: i64 = 1_000_000
    var m = HashMap.with_capacity(n)
    for i in 0..n {
        let k = (i * 2654435761) & 2147483647
        m.insert(k, i * 3 + 7)
    }
    var acc: i64 = 0
    for i in 0..n {
        let k = (i * 2654435761) & 2147483647
        acc += m.get_or(k, 0)
    }
    for i in 0..500_000 {
        let k = (i * 2654435761) & 2147483647
        m.remove(k)
    }
    println(acc + m.len())
    0
}
