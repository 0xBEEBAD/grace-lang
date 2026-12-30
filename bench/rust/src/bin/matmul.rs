fn main() {
    let n: usize = 512;
    let nn = n * n;
    let mut a = vec![0.0f64; nn];
    let mut b = vec![0.0f64; nn];
    let mut c = vec![0.0f64; nn];

    for i in 0..n {
        let row = i * n;
        for j in 0..n {
            a[row + j] = ((i * 131 + j * 17 + 7) % 97) as f64 * 0.01;
            b[row + j] = ((i * 53 + j * 89 + 11) % 89) as f64 * 0.01;
        }
    }

    for i in 0..n {
        let ci = &mut c[i * n..(i + 1) * n];
        let ai = &a[i * n..(i + 1) * n];
        for k in 0..n {
            let aik = ai[k];
            let bk = &b[k * n..(k + 1) * n];
            for j in 0..n {
                ci[j] += aik * bk[j];
            }
        }
    }

    let mut acc = 0.0f64;
    for i in 0..n {
        acc += c[i * n + i] + c[i * n + (n - 1 - i)];
    }
    let checksum = (acc * 1000.0 + 0.5) as i64;
    println!("{}", checksum);
}
