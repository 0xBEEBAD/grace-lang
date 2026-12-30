// bench/grace/mt_mandelbrot.grace — Multi-Threaded 4000 x 4000 Mandelbrot across 8 OS threads
// Splits rows across 8 OS threads via std.thread.spawn; exact same checksum as mandelbrot_4k.

use std.thread

fn mandel_rows(y_start: i64, y_end: i64, y_step: i64) -> i64 {
    let scale: f64 = 1.0 / 4000.0
    let bytes_per_row: i64 = 500
    var strip_sum: i64 = 0
    var y: i64 = y_start
    while y < y_end {
        let ci: f64 = ((y * 2 - 4000) as f64) * scale
        var row_hash: i64 = (y + 1) & 2147483647
        var row_bits: i64 = 0
        var xb: i64 = 0
        while xb < bytes_per_row {
            let x0 = xb * 8
            var byte_acc: i64 = 0
            var b: i64 = 0
            while b < 8 {
                let cr: f64 = (((x0 + b) * 2 - 6000) as f64) * scale
                var zr: f64 = 0.0
                var zi: f64 = 0.0
                var zr2: f64 = 0.0
                var zi2: f64 = 0.0
                var in_set: i64 = 1
                var it: i64 = 0
                while it < 50 {
                    let t = zr * zi
                    zi = (t + t) + ci
                    zr = (zr2 - zi2) + cr
                    zr2 = zr * zr
                    zi2 = zi * zi
                    if zr2 + zi2 > 4.0 {
                        in_set = 0
                        break
                    }
                    it += 1
                }
                byte_acc = (byte_acc << 1) | in_set
                row_bits += in_set
                b += 1
            }
            row_hash = (row_hash * 131 + byte_acc) & 2147483647
            xb += 1
        }
        strip_sum += (row_hash << 12) + row_bits
        y += y_step
    }
    strip_sum
}

pub fn main() -> i64 {
    var t0 = thread.spawn(|| { mandel_rows(0, 4000, 8) })
    var t1 = thread.spawn(|| { mandel_rows(1, 4000, 8) })
    var t2 = thread.spawn(|| { mandel_rows(2, 4000, 8) })
    var t3 = thread.spawn(|| { mandel_rows(3, 4000, 8) })
    var t4 = thread.spawn(|| { mandel_rows(4, 4000, 8) })
    var t5 = thread.spawn(|| { mandel_rows(5, 4000, 8) })
    var t6 = thread.spawn(|| { mandel_rows(6, 4000, 8) })
    var t7 = thread.spawn(|| { mandel_rows(7, 4000, 8) })

    let total = t0.join() + t1.join() + t2.join() + t3.join() + t4.join() + t5.join() + t6.join() + t7.join()
    println(total)
    0
}
