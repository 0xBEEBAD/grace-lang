// bench/grace/spectral_norm.grace — Benchmarks Game Spectral Norm (N = 2500, 10 power iterations)
// Tests O(N^2) f64 matrix-vector products, integer-to-float conversion, and division throughput.

use std.math

fn eval_a(i: i64, j: i64) -> f64 {
    let ij = i + j
    1.0 / (((ij * (ij + 1) / 2) + i + 1) as f64)
}

fn mult_av(v: Vec[f64], mut out: Vec[f64], n: i64) {
    for i in 0..n {
        var s: f64 = 0.0
        for j in 0..n {
            s += eval_a(i, j) * v[j]
        }
        out[i] = s
    }
}

fn mult_atv(v: Vec[f64], mut out: Vec[f64], n: i64) {
    for i in 0..n {
        var s: f64 = 0.0
        for j in 0..n {
            s += eval_a(j, i) * v[j]
        }
        out[i] = s
    }
}

fn mult_atav(v: Vec[f64], mut out: Vec[f64], mut tmp: Vec[f64], n: i64) {
    mult_av(v, mut tmp, n)
    mult_atv(tmp, mut out, n)
}

pub fn main() -> i64 {
    let n: i64 = 2500
    var u = Vec[f64].zeroed(n)
    var v = Vec[f64].zeroed(n)
    var tmp = Vec[f64].zeroed(n)
    for i in 0..n {
        u[i] = 1.0
    }
    for _ in 0..10 {
        mult_atav(u, mut v, mut tmp, n)
        mult_atav(v, mut u, mut tmp, n)
    }
    var vbv: f64 = 0.0
    var vv: f64 = 0.0
    for i in 0..n {
        vbv += u[i] * v[i]
        vv += v[i] * v[i]
    }
    let ans = math.sqrt(vbv / vv)
    let checksum = (ans * 1_000_000_000.0 + 0.5) as i64
    println(checksum)
    0
}
