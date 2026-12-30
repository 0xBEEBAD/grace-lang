// bench/std_grace/aes_gcm.grace — Pure-Grace hardware AES-NI + PCLMULQDQ AES-256-GCM
// Seal + authenticate + open 32 MiB payload, printing tag + recovered byte checksum.

use std.crypto

pub fn main() -> i64 {
    let n: i64 = 33_554_432
    var key = Bytes.zeroed(32)
    for i in 0..32 { key[i] = (i * 7 + 3) & 255 }
    var nonce = Bytes.zeroed(12)
    for i in 0..12 { nonce[i] = (i * 11 + 5) & 255 }
    var aad = Bytes.zeroed(16)
    for i in 0..16 { aad[i] = (i * 13 + 1) & 255 }
    var pt = Bytes.zeroed(n)
    var i: i64 = 0
    while i < n {
        pt[i] = (i * 17 + 9) & 255
        i += 4096
    }

    let sealed = crypto.aes_gcm_seal(key, nonce, aad, pt)
    var out = Bytes.with_capacity(n)
    let ok = crypto.aes_gcm_open_into(key, nonce, aad, sealed, mut out)
    if !ok || out.len() != n { return 2 }

    var sum: i64 = out.len()
    for t in 0..16 {
        sum += sealed[n + t]
    }
    var j: i64 = 0
    while j < n {
        sum += out[j]
        j += 4096
    }
    println(sum)
    0
}
