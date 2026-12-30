use base64::Engine;

fn main() {
    let n: usize = 33_554_432;
    let mut b = vec![0u8; n];
    let mut i = 0;
    while i < n {
        b[i] = ((i.wrapping_mul(13).wrapping_add(5)) & 255) as u8;
        i += 4096;
    }
    let encoded = base64::engine::general_purpose::STANDARD.encode(&b);
    let dec = base64::engine::general_purpose::STANDARD.decode(&encoded).unwrap();
    let mut sum: i64 = dec.len() as i64;
    let mut j = 0;
    while j < dec.len() {
        sum += dec[j] as i64;
        j += 4096;
    }
    println!("{}", sum);
}
