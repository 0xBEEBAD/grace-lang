#[inline(never)]
fn lcg_loop(mut n: i64, mut state: i64) -> i64 {
    while n > 0 {
        state = (state.wrapping_mul(1103515245).wrapping_add(12345)) & 2147483647;
        n -= 1;
    }
    state
}

fn main() {
    let out = lcg_loop(std::hint::black_box(50_000_000), std::hint::black_box(42));
    println!("{}", out);
}
