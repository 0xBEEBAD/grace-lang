#include <math.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int64_t w_px = 1024;
    const int64_t h_px = 1024;
    const int64_t n_spheres = 16;

    double sx[16], sy[16], sz[16], sr[16], sr2[16], inv_sr[16];
    double cr[16], cg[16], cb[16], refl[16];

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

    for (int64_t i = 1; i < n_spheres; i++) {
        int64_t k = i - 1;
        int64_t row = k / 5;
        int64_t col = k % 5;
        double row_off = ((row & 1) == 1) ? 0.45 : -0.25;
        double col_odd = ((col & 1) == 1) ? 0.4 : 0.0;
        sx[i] = (double)(col - 2) * 1.9 + row_off;
        sy[i] = -0.15 + (double)(k % 3) * 0.72 + (double)row * 0.35;
        sz[i] = 1.2 + (double)row * 2.4 + col_odd;
        double rad = 0.55 + (double)(k % 4) * 0.14;
        sr[i] = rad;
        sr2[i] = rad * rad;
        inv_sr[i] = 1.0 / rad;
        cr[i] = 0.2 + (double)((i * 37) % 10) * 0.08;
        cg[i] = 0.2 + (double)((i * 53) % 10) * 0.08;
        cb[i] = 0.2 + (double)((i * 71) % 10) * 0.08;
        refl[i] = 0.15 + (double)(k % 4) * 0.15;
    }

    const double light_x = 6.0;
    const double light_y = 10.0;
    const double light_z = -4.0;
    const double inv_w = 1.0 / 1024.0;
    const double inv_h = 1.0 / 1024.0;

    double sum_r = 0.0, sum_g = 0.0, sum_b = 0.0;
    double wsum_r = 0.0, wsum_g = 0.0, wsum_b = 0.0;

    for (int64_t y = 0; y < h_px; y++) {
        double v = (0.5 - ((double)y + 0.5) * inv_h) * 2.0;
        for (int64_t x = 0; x < w_px; x++) {
            double u = (((double)x + 0.5) * inv_w - 0.5) * 2.0;
            double dz0 = 1.6;
            double inv_len = 1.0 / sqrt(u * u + v * v + dz0 * dz0);
            double rox = 0.0, roy = 1.8, roz = -6.0;
            double rdx = u * inv_len, rdy = v * inv_len, rdz = dz0 * inv_len;

            double acc_r = 0.0, acc_g = 0.0, acc_b = 0.0;
            double atten = 1.0;

            for (int64_t bounce = 0; bounce < 3; bounce++) {
                double best_t = 1.0e20;
                int64_t hit = -1;
                for (int64_t i = 0; i < n_spheres; i++) {
                    double ocx = rox - sx[i];
                    double ocy = roy - sy[i];
                    double ocz = roz - sz[i];
                    double b = ocx * rdx + ocy * rdy + ocz * rdz;
                    double c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[i];
                    double disc = b * b - c;
                    if (disc > 0.0) {
                        double t = -b - sqrt(disc);
                        if (t > 1.0e-4 && t < best_t) {
                            best_t = t;
                            hit = i;
                        }
                    }
                }

                if (hit < 0) {
                    double sky = 0.5 * (rdy + 1.0);
                    acc_r += atten * (0.2 + 0.3 * sky);
                    acc_g += atten * (0.35 + 0.4 * sky);
                    acc_b += atten * (0.6 + 0.35 * sky);
                    break;
                }

                double hx = rox + best_t * rdx;
                double hy = roy + best_t * rdy;
                double hz = roz + best_t * rdz;
                double ir = inv_sr[hit];
                double nx = (hx - sx[hit]) * ir;
                double ny = (hy - sy[hit]) * ir;
                double nz = (hz - sz[hit]) * ir;

                double lvx = light_x - hx;
                double lvy = light_y - hy;
                double lvz = light_z - hz;
                double ldist = sqrt(lvx * lvx + lvy * lvy + lvz * lvz);
                double inv_ld = 1.0 / ldist;
                double lx = lvx * inv_ld;
                double ly = lvy * inv_ld;
                double lz = lvz * inv_ld;

                double ndotl = nx * lx + ny * ly + nz * lz;
                double diff = 0.0;
                if (ndotl > 0.0) {
                    double sox = hx + nx * 1.0e-4;
                    double soy = hy + ny * 1.0e-4;
                    double soz = hz + nz * 1.0e-4;
                    int in_shadow = 0;
                    for (int64_t j = 0; j < n_spheres; j++) {
                        double ocx = sox - sx[j];
                        double ocy = soy - sy[j];
                        double ocz = soz - sz[j];
                        double b = ocx * lx + ocy * ly + ocz * lz;
                        double c = ocx * ocx + ocy * ocy + ocz * ocz - sr2[j];
                        double disc = b * b - c;
                        if (disc > 0.0) {
                            double st = -b - sqrt(disc);
                            if (st > 1.0e-4 && st < ldist) {
                                in_shadow = 1;
                                break;
                            }
                        }
                    }
                    if (!in_shadow) {
                        diff = ndotl;
                    }
                }

                double shade = 0.12 + 0.88 * diff;
                double kr = refl[hit];
                double local_w = (bounce == 2) ? atten : atten * (1.0 - kr);
                acc_r += local_w * cr[hit] * shade;
                acc_g += local_w * cg[hit] * shade;
                acc_b += local_w * cb[hit] * shade;

                if (bounce < 2 && kr > 0.0) {
                    atten *= kr;
                    double dot_rn = rdx * nx + rdy * ny + rdz * nz;
                    double two_dot = 2.0 * dot_rn;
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

            if (acc_r > 1.0) acc_r = 1.0;
            if (acc_g > 1.0) acc_g = 1.0;
            if (acc_b > 1.0) acc_b = 1.0;
            sum_r += acc_r;
            sum_g += acc_g;
            sum_b += acc_b;
            double pw = (double)(((x * 7 + y * 13) & 15) + 1);
            wsum_r += acc_r * pw;
            wsum_g += acc_g * pw;
            wsum_b += acc_b * pw;
        }
    }

    int64_t cr_i = (int64_t)(sum_r * 100.0 + 0.5);
    int64_t cg_i = (int64_t)(sum_g * 100.0 + 0.5);
    int64_t cb_i = (int64_t)(sum_b * 100.0 + 0.5);
    int64_t wr_i = (int64_t)(wsum_r * 10.0 + 0.5);
    int64_t wg_i = (int64_t)(wsum_g * 10.0 + 0.5);
    int64_t wb_i = (int64_t)(wsum_b * 10.0 + 0.5);
    int64_t checksum = cr_i * 3 + cg_i * 5 + cb_i * 7 + wr_i + wg_i + wb_i;
    printf("%lld\n", (long long)checksum);
    return 0;
}
