use sha2::{Digest, Sha256};

fn main() {
    let n: usize = 67_108_864;
    let mut b = vec![0u8; n];
    let mut i = 0;
    while i < n {
        b[i] = ((i.wrapping_mul(31).wrapping_add(17)) & 255) as u8;
        i += 4096;
    }
    let digest = Sha256::digest(&b);
    println!("{}", hex::encode(digest));
}
