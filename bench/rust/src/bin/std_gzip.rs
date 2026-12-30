use flate2::{read::GzDecoder, write::GzEncoder, Compression};
use std::io::{Read, Write};

fn main() {
    let raw = std::fs::read("/tmp/grace_std_bench/payload_4m.txt").unwrap();
    let mut enc = GzEncoder::new(Vec::new(), Compression::default());
    enc.write_all(&raw).unwrap();
    let gz = enc.finish().unwrap();

    let mut dec = Vec::with_capacity(raw.len());
    GzDecoder::new(&gz[..]).read_to_end(&mut dec).unwrap();
    if dec.len() != raw.len() {
        std::process::exit(2);
    }
    let mut sum: i64 = dec.len() as i64;
    let mut i = 0;
    while i < dec.len() {
        sum += dec[i] as i64;
        i += 4096;
    }
    println!("{}", sum);
}
