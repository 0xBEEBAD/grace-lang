use std::collections::BinaryHeap;

fn main() {
    let n: usize = 1_000_000;
    let mut h: BinaryHeap<i64> = BinaryHeap::with_capacity(n);
    let mut st: i64 = 42;
    for _ in 0..n {
        st = (st.wrapping_mul(1103515245).wrapping_add(12345)) & 2147483647;
        h.push(st);
    }
    let mut prev: i64 = i64::MAX;
    let mut checksum: i64 = 0;
    while let Some(x) = h.pop() {
        if x > prev {
            std::process::exit(2);
        }
        prev = x;
        checksum = (checksum.wrapping_mul(31).wrapping_add(x)) & 2147483647;
    }
    println!("{}", checksum);
}
