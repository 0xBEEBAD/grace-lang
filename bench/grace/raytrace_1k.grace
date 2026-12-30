// bench/grace/raytrace_1k.grace — Pure-Math 3D Sphere Raytracer (1024 x 1024, 16 spheres)
// Diffuse lighting, hard shadows, and 2-bounce reflections in f64 + hardware sqrt.

use std.math

pub fn main() -> i64 {
    let w_px: i64 = 1024
    let h_px: i64 = 1024
    let n_spheres: i64 = 16

    var sx = Vec[f64].zeroed(n_spheres)
    var sy = Vec[f64].zeroed(n_spheres)
    var sz = Vec[f64].zeroed(n_spheres)
    var sr = Vec[f64].zeroed(n_spheres)
    var sr2 = Vec[f64].zeroed(n_spheres)
    var inv_sr = Vec[f64].zeroed(n_spheres)
    var cr = Vec[f64].zeroed(n_spheres)
    var cg = Vec[f64].zeroed(n_spheres)
    var cb = Vec[f64].zeroed(n_spheres)
    var refl = Vec[f64].zeroed(n_spheres)

    // Floor sphere
    sx[0] = 0.0
    sy[0] = -1001.0
    sz[0] = 4.0
    sr[0] = 1000.0
    sr2[0] = 1000.0 * 1000.0
    inv_sr[0] = 1.0 / 1000.0
    cr[0] = 0.72
    cg[0] = 0.72
    cb[0] = 0.68
    refl[0] = 0.25

    for i in 1..n_spheres {
        let k = i - 1
        let row = k / 5
        let col = k % 5
        let row_off: f64 = if (row & 1) == 1 { 0.45 } else { -0.25 }
        let col_odd: f64 = if (col & 1) == 1 { 0.4 } else { 0.0 }
        sx[i] = ((col - 2) as f64) * 1.9 + row_off
        sy[i] = -0.15 + ((k % 3) as f64) * 0.72 + (row as f64) * 0.35
        sz[i] = 1.2 + (row as f64) * 2.4 + col_odd
        let rad: f64 = 0.55 + ((k % 4) as f64) * 0.14
        sr[i] = rad
        sr2[i] = rad * rad
        inv_sr[i] = 1.0 / rad
        cr[i] = 0.2 + (((i * 37) % 10) as f64) * 0.08
        cg[i] = 0.2 + (((i * 53) % 10) as f64) * 0.08
        cb[i] = 0.2 + (((i * 71) % 10) as f64) * 0.08
        refl[i] = 0.15 + ((k % 4) as f64) * 0.15
    }

    let light_x: f64 = 6.0
    let light_y: f64 = 10.0
    let light_z: f64 = -4.0
    let inv_w: f64 = 1.0 / 1024.0
    let inv_h: f64 = 1.0 / 1024.0

    var sum_r: f64 = 0.0
    var sum_g: f64 = 0.0
    var sum_b: f64 = 0.0
    var wsum_r: f64 = 0.0
    var wsum_g: f64 = 0.0
    var wsum_b: f64 = 0.0

    for y in 0..h_px {
        let v: f64 = (0.5 - ((y as f64) + 0.5) * inv_h) * 2.0
        for x in 0..w_px {
            let u: f64 = (((x as f64) + 0.5) * inv_w - 0.5) * 2.0
            let dz0: f64 = 1.6
            let inv_len = 1.0 / math.sqrt(u * u + v * v + dz0 * dz0)
            var rox: f64 = 0.0
            var roy: f64 = 1.8
            var roz: f64 = -6.0
            var rdx: f64 = u * inv_len
            var rdy: f64 = v * inv_len
            var rdz: f64 = dz0 * inv_len

            var acc_r: f64 = 0.0
            var acc_g: f64 = 0.0
            var acc_b: f64 = 0.0
            var atten: f64 = 1.0

            var bounce: i64 = 0
            while bounce < 3 {
                var best_t: f64 = 1.0e20
                var hit: i64 = -1
                var i: i64 = 0
                while i < n_spheres {
                    let ocx = rox - sx[i]
                    let ocy = roy - sy[i]
                    let ocz = roz - sz[i]
                    let b = ocx * rdx + ocy * rdy + ocz * rdz
                    let c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[i]
                    let disc = b * b - c
                    if disc > 0.0 {
                        let t = -b - math.sqrt(disc)
                        if t > 1.0e-4 && t < best_t {
                            best_t = t
                            hit = i
                        }
                    }
                    i += 1
                }

                if hit < 0 {
                    let sky = 0.5 * (rdy + 1.0)
                    acc_r += atten * (0.2 + 0.3 * sky)
                    acc_g += atten * (0.35 + 0.4 * sky)
                    acc_b += atten * (0.6 + 0.35 * sky)
                    break
                }

                let hx = rox + best_t * rdx
                let hy = roy + best_t * rdy
                let hz = roz + best_t * rdz
                let ir = inv_sr[hit]
                let nx = (hx - sx[hit]) * ir
                let ny = (hy - sy[hit]) * ir
                let nz = (hz - sz[hit]) * ir

                let lvx = light_x - hx
                let lvy = light_y - hy
                let lvz = light_z - hz
                let ldist = math.sqrt(lvx * lvx + lvy * lvy + lvz * lvz)
                let inv_ld = 1.0 / ldist
                let lx = lvx * inv_ld
                let ly = lvy * inv_ld
                let lz = lvz * inv_ld

                let ndotl = nx * lx + ny * ly + nz * lz
                var diff: f64 = 0.0
                if ndotl > 0.0 {
                    let sox = hx + nx * 1.0e-4
                    let soy = hy + ny * 1.0e-4
                    let soz = hz + nz * 1.0e-4
                    var in_shadow: bool = false
                    var j: i64 = 0
                    while j < n_spheres {
                        let ocx = sox - sx[j]
                        let ocy = soy - sy[j]
                        let ocz = soz - sz[j]
                        let b = ocx * lx + ocy * ly + ocz * lz
                        let c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[j]
                        let disc = b * b - c
                        if disc > 0.0 {
                            let st = -b - math.sqrt(disc)
                            if st > 1.0e-4 && st < ldist {
                                in_shadow = true
                                break
                            }
                        }
                        j += 1
                    }
                    if !in_shadow {
                        diff = ndotl
                    }
                }

                let shade = 0.12 + 0.88 * diff
                let kr = refl[hit]
                let local_w = if bounce == 2 { atten } else { atten * (1.0 - kr) }
                acc_r += local_w * cr[hit] * shade
                acc_g += local_w * cg[hit] * shade
                acc_b += local_w * cb[hit] * shade

                if bounce < 2 && kr > 0.0 {
                    atten = atten * kr
                    let dot_rn = rdx * nx + rdy * ny + rdz * nz
                    let two_dot = 2.0 * dot_rn
                    rdx = rdx - two_dot * nx
                    rdy = rdy - two_dot * ny
                    rdz = rdz - two_dot * nz
                    rox = hx + nx * 1.0e-4
                    roy = hy + ny * 1.0e-4
                    roz = hz + nz * 1.0e-4
                } else {
                    break
                }
                bounce += 1
            }

            if acc_r > 1.0 { acc_r = 1.0 }
            if acc_g > 1.0 { acc_g = 1.0 }
            if acc_b > 1.0 { acc_b = 1.0 }
            sum_r += acc_r
            sum_g += acc_g
            sum_b += acc_b
            let pw: f64 = (((x * 7 + y * 13) & 15) + 1) as f64
            wsum_r += acc_r * pw
            wsum_g += acc_g * pw
            wsum_b += acc_b * pw
        }
    }

    let cr_i = (sum_r * 100.0 + 0.5) as i64
    let cg_i = (sum_g * 100.0 + 0.5) as i64
    let cb_i = (sum_b * 100.0 + 0.5) as i64
    let wr_i = (wsum_r * 10.0 + 0.5) as i64
    let wg_i = (wsum_g * 10.0 + 0.5) as i64
    let wb_i = (wsum_b * 10.0 + 0.5) as i64
    let checksum = cr_i * 3 + cg_i * 5 + cb_i * 7 + wr_i + wg_i + wb_i
    println(checksum)
    0
}
