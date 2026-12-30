use std::thread;

fn mandel_rows(y_start: i64, y_end: i64, y_step: i64) -> i64 {
    let scale: f64 = 1.0 / 4000.0;
    let bytes_per_row: i64 = 500;
    let mut strip_sum: i64 = 0;
    let mut y = y_start;
    while y < y_end {
        let ci = ((y * 2 - 4000) as f64) * scale;
        let mut row_hash: i64 = (y + 1) & 2147483647;
        let mut row_bits: i64 = 0;
        for xb in 0..bytes_per_row {
            let x0 = xb * 8;
            let mut byte_acc: i64 = 0;
            for b in 0..8 {
                let cr = (((x0 + b) * 2 - 6000) as f64) * scale;
                let mut zr = 0.0f64;
                let mut zi = 0.0f64;
                let mut zr2 = 0.0f64;
                let mut zi2 = 0.0f64;
                let mut in_set: i64 = 1;
                for _ in 0..50 {
                    let t = zr * zi;
                    zi = (t + t) + ci;
                    zr = (zr2 - zi2) + cr;
                    zr2 = zr * zr;
                    zi2 = zi * zi;
                    if zr2 + zi2 > 4.0 {
                        in_set = 0;
                        break;
                    }
                }
                byte_acc = (byte_acc << 1) | in_set;
                row_bits += in_set;
            }
            row_hash = (row_hash * 131 + byte_acc) & 2147483647;
        }
        strip_sum += (row_hash << 12) + row_bits;
        y += y_step;
    }
    strip_sum
}

fn main() {
    let mut handles = Vec::with_capacity(8);
    for t in 0..8i64 {
        handles.push(thread::spawn(move || mandel_rows(t, 4000, 8)));
    }
    let mut total: i64 = 0;
    for h in handles {
        total += h.join().unwrap();
    }
    println!("{}", total);
}
