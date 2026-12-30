use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes256Gcm, Nonce,
};

fn main() {
    let n: usize = 33_554_432;
    let mut key = [0u8; 32];
    for i in 0..32 {
        key[i] = ((i * 7 + 3) & 255) as u8;
    }
    let mut nonce_bytes = [0u8; 12];
    for i in 0..12 {
        nonce_bytes[i] = ((i * 11 + 5) & 255) as u8;
    }
    let mut aad = [0u8; 16];
    for i in 0..16 {
        aad[i] = ((i * 13 + 1) & 255) as u8;
    }
    let mut pt = vec![0u8; n];
    let mut i = 0;
    while i < n {
        pt[i] = ((i * 17 + 9) & 255) as u8;
        i += 4096;
    }

    let cipher = Aes256Gcm::new_from_slice(&key).unwrap();
    let nonce = Nonce::from_slice(&nonce_bytes);
    let sealed = cipher
        .encrypt(nonce, Payload { msg: &pt, aad: &aad })
        .unwrap();
    let out = cipher
        .decrypt(nonce, Payload { msg: &sealed, aad: &aad })
        .unwrap();
    if out.len() != n {
        std::process::exit(2);
    }

    let mut sum: i64 = out.len() as i64;
    for t in 0..16 {
        sum += sealed[n + t] as i64;
    }
    let mut j = 0;
    while j < n {
        sum += out[j] as i64;
        j += 4096;
    }
    println!("{}", sum);
}
