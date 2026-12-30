fn main() {
    let w_px: usize = 1024;
    let h_px: usize = 1024;
    let n_spheres: usize = 16;

    let mut sx = [0.0f64; 16];
    let mut sy = [0.0f64; 16];
    let mut sz = [0.0f64; 16];
    let mut sr = [0.0f64; 16];
    let mut sr2 = [0.0f64; 16];
    let mut inv_sr = [0.0f64; 16];
    let mut cr = [0.0f64; 16];
    let mut cg = [0.0f64; 16];
    let mut cb = [0.0f64; 16];
    let mut refl = [0.0f64; 16];

    sx[0] = 0.0;
    sy[0] = -1001.0;
    sz[0] = 4.0;
    sr[0] = 1000.0;
    sr2[0] = 1000.0 * 1000.0;
    inv_sr[0] = 1.0 / 1000.0;
    cr[0] = 0.72;
    cg[0] = 0.72;
    cb[0] = 0.68;
    refl[0] = 0.25;

    for i in 1..n_spheres {
        let k = i - 1;
        let row = k / 5;
        let col = k % 5;
        let row_off = if (row & 1) == 1 { 0.45 } else { -0.25 };
        let col_odd = if (col & 1) == 1 { 0.4 } else { 0.0 };
        sx[i] = ((col as i64 - 2) as f64) * 1.9 + row_off;
        sy[i] = -0.15 + ((k % 3) as f64) * 0.72 + (row as f64) * 0.35;
        sz[i] = 1.2 + (row as f64) * 2.4 + col_odd;
        let rad = 0.55 + ((k % 4) as f64) * 0.14;
        sr[i] = rad;
        sr2[i] = rad * rad;
        inv_sr[i] = 1.0 / rad;
        cr[i] = 0.2 + (((i * 37) % 10) as f64) * 0.08;
        cg[i] = 0.2 + (((i * 53) % 10) as f64) * 0.08;
        cb[i] = 0.2 + (((i * 71) % 10) as f64) * 0.08;
        refl[i] = 0.15 + ((k % 4) as f64) * 0.15;
    }

    let light_x = 6.0f64;
    let light_y = 10.0f64;
    let light_z = -4.0f64;
    let inv_w = 1.0 / 1024.0;
    let inv_h = 1.0 / 1024.0;

    let mut sum_r = 0.0f64;
    let mut sum_g = 0.0f64;
    let mut sum_b = 0.0f64;
    let mut wsum_r = 0.0f64;
    let mut wsum_g = 0.0f64;
    let mut wsum_b = 0.0f64;

    for y in 0..h_px {
        let v = (0.5 - ((y as f64) + 0.5) * inv_h) * 2.0;
        for x in 0..w_px {
            let u = (((x as f64) + 0.5) * inv_w - 0.5) * 2.0;
            let dz0 = 1.6f64;
            let inv_len = 1.0 / (u * u + v * v + dz0 * dz0).sqrt();
            let mut rox = 0.0f64;
            let mut roy = 1.8f64;
            let mut roz = -6.0f64;
            let mut rdx = u * inv_len;
            let mut rdy = v * inv_len;
            let mut rdz = dz0 * inv_len;

            let mut acc_r = 0.0f64;
            let mut acc_g = 0.0f64;
            let mut acc_b = 0.0f64;
            let mut atten = 1.0f64;

            for bounce in 0..3 {
                let mut best_t = 1.0e20f64;
                let mut hit: isize = -1;
                for i in 0..n_spheres {
                    let ocx = rox - sx[i];
                    let ocy = roy - sy[i];
                    let ocz = roz - sz[i];
                    let b = ocx * rdx + ocy * rdy + ocz * rdz;
                    let c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[i];
                    let disc = b * b - c;
                    if disc > 0.0 {
                        let t = -b - disc.sqrt();
                        if t > 1.0e-4 && t < best_t {
                            best_t = t;
                            hit = i as isize;
                        }
                    }
                }

                if hit < 0 {
                    let sky = 0.5 * (rdy + 1.0);
                    acc_r += atten * (0.2 + 0.3 * sky);
                    acc_g += atten * (0.35 + 0.4 * sky);
                    acc_b += atten * (0.6 + 0.35 * sky);
                    break;
                }

                let hi = hit as usize;
                let hx = rox + best_t * rdx;
                let hy = roy + best_t * rdy;
                let hz = roz + best_t * rdz;
                let ir = inv_sr[hi];
                let nx = (hx - sx[hi]) * ir;
                let ny = (hy - sy[hi]) * ir;
                let nz = (hz - sz[hi]) * ir;

                let lvx = light_x - hx;
                let lvy = light_y - hy;
                let lvz = light_z - hz;
                let ldist = (lvx * lvx + lvy * lvy + lvz * lvz).sqrt();
                let inv_ld = 1.0 / ldist;
                let lx = lvx * inv_ld;
                let ly = lvy * inv_ld;
                let lz = lvz * inv_ld;

                let ndotl = nx * lx + ny * ly + nz * lz;
                let mut diff = 0.0f64;
                if ndotl > 0.0 {
                    let sox = hx + nx * 1.0e-4;
                    let soy = hy + ny * 1.0e-4;
                    let soz = hz + nz * 1.0e-4;
                    let mut in_shadow = false;
                    for j in 0..n_spheres {
                        let ocx = sox - sx[j];
                        let ocy = soy - sy[j];
                        let ocz = soz - sz[j];
                        let b = ocx * lx + ocy * ly + ocz * lz;
                        let c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[j];
                        let disc = b * b - c;
                        if disc > 0.0 {
                            let st = -b - disc.sqrt();
                            if st > 1.0e-4 && st < ldist {
                                in_shadow = true;
                                break;
                            }
                        }
                    }
                    if !in_shadow {
                        diff = ndotl;
                    }
                }

                let shade = 0.12 + 0.88 * diff;
                let kr = refl[hi];
                let local_w = if bounce == 2 { atten } else { atten * (1.0 - kr) };
                acc_r += local_w * cr[hi] * shade;
                acc_g += local_w * cg[hi] * shade;
                acc_b += local_w * cb[hi] * shade;

                if bounce < 2 && kr > 0.0 {
                    atten *= kr;
                    let dot_rn = rdx * nx + rdy * ny + rdz * nz;
                    let two_dot = 2.0 * dot_rn;
                    rdx -= two_dot * nx;
                    rdy -= two_dot * ny;
                    rdz -= two_dot * nz;
                    rox = hx + nx * 1.0e-4;
                    roy = hy + ny * 1.0e-4;
                    roz = hz + nz * 1.0e-4;
                } else {
                    break;
                }
            }

            if acc_r > 1.0 { acc_r = 1.0; }
            if acc_g > 1.0 { acc_g = 1.0; }
            if acc_b > 1.0 { acc_b = 1.0; }
            sum_r += acc_r;
            sum_g += acc_g;
            sum_b += acc_b;
            let pw = (((x * 7 + y * 13) & 15) + 1) as f64;
            wsum_r += acc_r * pw;
            wsum_g += acc_g * pw;
            wsum_b += acc_b * pw;
        }
    }

    let cr_i = (sum_r * 100.0 + 0.5) as i64;
    let cg_i = (sum_g * 100.0 + 0.5) as i64;
    let cb_i = (sum_b * 100.0 + 0.5) as i64;
    let wr_i = (wsum_r * 10.0 + 0.5) as i64;
    let wg_i = (wsum_g * 10.0 + 0.5) as i64;
    let wb_i = (wsum_b * 10.0 + 0.5) as i64;
    let checksum = cr_i * 3 + cg_i * 5 + cb_i * 7 + wr_i + wg_i + wb_i;
    println!("{}", checksum);
}
