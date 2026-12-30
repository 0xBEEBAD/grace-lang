#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    const int64_t n = 1048576;
    double *re = (double *)malloc((size_t)n * sizeof(double));
    double *im = (double *)malloc((size_t)n * sizeof(double));
    if (!re || !im) return 1;

    int64_t st = 12345;
    for (int64_t i = 0; i < n; i++) {
        st = (st * 1103515245LL + 12345LL) & 2147483647LL;
        re[i] = (double)(((st >> 16) & 1023) - 512) * 0.001953125;
        st = (st * 1103515245LL + 12345LL) & 2147483647LL;
        im[i] = (double)(((st >> 16) & 1023) - 512) * 0.001953125;
    }

    int64_t j = 0;
    for (int64_t i = 1; i < n; i++) {
        int64_t bit = n >> 1;
        while ((j & bit) != 0) {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if (i < j) {
            double tr = re[i]; re[i] = re[j]; re[j] = tr;
            double ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }

    const double neg_tau = -6.28318530717958647692;
    for (int64_t len = 2; len <= n; len <<= 1) {
        int64_t half = len >> 1;
        double ang = neg_tau / (double)len;
        double wlen_re = cos(ang);
        double wlen_im = sin(ang);
        for (int64_t i = 0; i < n; i += len) {
            double w_re = 1.0;
            double w_im = 0.0;
            for (int64_t k = 0; k < half; k++) {
                int64_t u = i + k;
                int64_t v = u + half;
                double rv = re[v];
                double iv = im[v];
                double vr = rv * w_re - iv * w_im;
                double vi = rv * w_im + iv * w_re;
                double ur = re[u];
                double ui = im[u];
                re[u] = ur + vr;
                im[u] = ui + vi;
                re[v] = ur - vr;
                im[v] = ui - vi;
                double nw_re = w_re * wlen_re - w_im * wlen_im;
                w_im = w_re * wlen_im + w_im * wlen_re;
                w_re = nw_re;
            }
        }
    }

    double sum_mag = 0.0;
    double w_re_sum = 0.0;
    double w_im_sum = 0.0;
    for (int64_t k = 0; k < n; k++) {
        double r = re[k];
        double m = im[k];
        sum_mag += sqrt(r * r + m * m);
        double w = (double)(((k * 37 + 13) & 63) + 1);
        w_re_sum += r * w;
        w_im_sum += m * w;
    }
    int64_t q_mag = (int64_t)(sum_mag * 0.01 + 0.5);
    int64_t q_re = (int64_t)(fabs(w_re_sum) * 0.01 + 0.5);
    int64_t q_im = (int64_t)(fabs(w_im_sum) * 0.01 + 0.5);
    printf("%lld\n", (long long)(q_mag + q_re + q_im));

    free(re);
    free(im);
    return 0;
}
