// bench/grace/matmul.grace — Dense 512x512 f64 Matrix Multiply (i-k-j order, 268M FLOPs)
// Tests nested f64 multiply-add loops, cache-friendly row streaming, and DBM bounds elision.

pub fn main() -> i64 {
    let n: i64 = 512
    let nn: i64 = n * n
    var a = Vec[f64].zeroed(nn)
    var b = Vec[f64].zeroed(nn)
    var c = Vec[f64].zeroed(nn)

    for i in 0..n {
        let row = i * n
        for j in 0..n {
            a[row + j] = (((i * 131 + j * 17 + 7) % 97) as f64) * 0.01
            b[row + j] = (((i * 53 + j * 89 + 11) % 89) as f64) * 0.01
        }
    }

    for i in 0..n {
        let i_row = i * n
        for k in 0..n {
            let aik = a[i_row + k]
            let k_row = k * n
            for j in 0..n {
                c[i_row + j] = c[i_row + j] + aik * b[k_row + j]
            }
        }
    }

    var acc: f64 = 0.0
    for i in 0..n {
        acc += c[i * n + i] + c[i * n + (n - 1 - i)]
    }
    let checksum = (acc * 1000.0 + 0.5) as i64
    println(checksum)
    0
}
