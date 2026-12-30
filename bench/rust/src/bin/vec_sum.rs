#[inline(never)]
fn sum_passes(v: &[i64], passes: usize) -> i64 {
    let mut acc: i64 = 0;
    for _ in 0..passes {
        for &x in v {
            acc = acc.wrapping_add(x);
        }
    }
    acc
}

fn main() {
    let mut v = Vec::with_capacity(1_000_000);
    for i in 0..1_000_000i64 {
        v.push((i * 17 + 3) % 997);
    }
    let total = sum_passes(std::hint::black_box(&v), std::hint::black_box(500));
    println!("{}", total);
}
