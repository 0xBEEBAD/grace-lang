fn main() {
    let n: i64 = 1_000_000;
    let mut total: i64 = 0;
    for r in 0..500i64 {
        let mut v = Vec::with_capacity(n as usize);
        for i in 0..n {
            v.push((i * 17 + r) % 997);
        }
        let mut s: i64 = 0;
        for &x in &v {
            s += x;
        }
        total += s;
    }
    println!("{}", total);
}
