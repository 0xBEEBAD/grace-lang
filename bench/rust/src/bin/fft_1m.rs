fn main() {
    let n: usize = 1_048_576;
    let mut re = vec![0.0f64; n];
    let mut im = vec![0.0f64; n];

    let mut st: i64 = 12345;
    for i in 0..n {
        st = (st * 1103515245 + 12345) & 2147483647;
        re[i] = ((((st >> 16) & 1023) - 512) as f64) * 0.001953125;
        st = (st * 1103515245 + 12345) & 2147483647;
        im[i] = ((((st >> 16) & 1023) - 512) as f64) * 0.001953125;
    }

    let mut j: usize = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while (j & bit) != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }

    let neg_tau: f64 = -6.28318530717958647692;
    let mut len: usize = 2;
    while len <= n {
        let half = len >> 1;
        let ang = neg_tau / (len as f64);
        let wlen_re = ang.cos();
        let wlen_im = ang.sin();
        let mut i: usize = 0;
        while i < n {
            let mut w_re = 1.0f64;
            let mut w_im = 0.0f64;
            for k in 0..half {
                let u = i + k;
                let v = u + half;
                let rv = re[v];
                let iv = im[v];
                let vr = rv * w_re - iv * w_im;
                let vi = rv * w_im + iv * w_re;
                let ur = re[u];
                let ui = im[u];
                re[u] = ur + vr;
                im[u] = ui + vi;
                re[v] = ur - vr;
                im[v] = ui - vi;
                let nw_re = w_re * wlen_re - w_im * wlen_im;
                w_im = w_re * wlen_im + w_im * wlen_re;
                w_re = nw_re;
            }
            i += len;
        }
        len <<= 1;
    }

    let mut sum_mag = 0.0f64;
    let mut w_re_sum = 0.0f64;
    let mut w_im_sum = 0.0f64;
    for k in 0..n {
        let r = re[k];
        let m = im[k];
        sum_mag += (r * r + m * m).sqrt();
        let w = (((k * 37 + 13) & 63) + 1) as f64;
        w_re_sum += r * w;
        w_im_sum += m * w;
    }
    let q_mag = (sum_mag * 0.01 + 0.5) as i64;
    let q_re = (w_re_sum.abs() * 0.01 + 0.5) as i64;
    let q_im = (w_im_sum.abs() * 0.01 + 0.5) as i64;
    println!("{}", q_mag + q_re + q_im);
}
