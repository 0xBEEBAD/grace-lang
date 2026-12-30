fn main() {
    let n: usize = 100_000_000;
    let mut b = vec![0u8; n];
    let mut i = 0;
    while i < n {
        b[i] = ((i.wrapping_mul(19).wrapping_add(7)) & 255) as u8;
        i += 4096;
    }
    let c = crc32fast::hash(&b);
    println!("{}", c);
}
