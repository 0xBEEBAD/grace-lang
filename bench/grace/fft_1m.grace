// bench/grace/fft_1m.grace — 1,048,576-point (2^20) Iterative Cooley-Tukey Radix-2 f64 FFT
// Bit-reversal permutation + 20 butterfly stages with staged sin/cos twiddles.

use std.math

pub fn main() -> i64 {
    let n: i64 = 1_048_576
    var re = Vec[f64].zeroed(n)
    var im = Vec[f64].zeroed(n)

    var st: i64 = 12345
    for i in 0..n {
        st = (st * 1103515245 + 12345) & 2147483647
        re[i] = ((((st >> 16) & 1023) - 512) as f64) * 0.001953125
        st = (st * 1103515245 + 12345) & 2147483647
        im[i] = ((((st >> 16) & 1023) - 512) as f64) * 0.001953125
    }

    // Bit-reversal permutation
    var j: i64 = 0
    for i in 1..n {
        var bit = n >> 1
        while (j & bit) != 0 {
            j = j ^ bit
            bit = bit >> 1
        }
        j = j ^ bit
        if i < j {
            let tr = re[i]
            re[i] = re[j]
            re[j] = tr
            let ti = im[i]
            im[i] = im[j]
            im[j] = ti
        }
    }

    // 20 butterfly stages
    let neg_tau: f64 = -6.28318530717958647692
    var len: i64 = 2
    while len <= n {
        let half = len >> 1
        let ang = neg_tau / (len as f64)
        let wlen_re = math.cos(ang)
        let wlen_im = math.sin(ang)
        var i: i64 = 0
        while i < n {
            var w_re: f64 = 1.0
            var w_im: f64 = 0.0
            var k: i64 = 0
            while k < half {
                let u = i + k
                let v = u + half
                let rv = re[v]
                let iv = im[v]
                let vr = rv * w_re - iv * w_im
                let vi = rv * w_im + iv * w_re
                let ur = re[u]
                let ui = im[u]
                re[u] = ur + vr
                im[u] = ui + vi
                re[v] = ur - vr
                im[v] = ui - vi
                let nw_re = w_re * wlen_re - w_im * wlen_im
                w_im = w_re * wlen_im + w_im * wlen_re
                w_re = nw_re
                k += 1
            }
            i += len
        }
        len = len << 1
    }

    var sum_mag: f64 = 0.0
    var w_re_sum: f64 = 0.0
    var w_im_sum: f64 = 0.0
    for k in 0..n {
        let r = re[k]
        let m = im[k]
        sum_mag += math.sqrt(r * r + m * m)
        let w: f64 = (((k * 37 + 13) & 63) + 1) as f64
        w_re_sum += r * w
        w_im_sum += m * w
    }
    let q_mag = (sum_mag * 0.01 + 0.5) as i64
    let q_re = (math.fabs(w_re_sum) * 0.01 + 0.5) as i64
    let q_im = (math.fabs(w_im_sum) * 0.01 + 0.5) as i64
    println(q_mag + q_re + q_im)
    0
}
