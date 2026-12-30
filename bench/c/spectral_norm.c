#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static inline double eval_a(int64_t i, int64_t j) {
    int64_t ij = i + j;
    return 1.0 / (double)((ij * (ij + 1) / 2) + i + 1);
}

static void mult_av(const double *v, double *out, int64_t n) {
    for (int64_t i = 0; i < n; i++) {
        double s = 0.0;
        for (int64_t j = 0; j < n; j++) {
            s += eval_a(i, j) * v[j];
        }
        out[i] = s;
    }
}

static void mult_atv(const double *v, double *out, int64_t n) {
    for (int64_t i = 0; i < n; i++) {
        double s = 0.0;
        for (int64_t j = 0; j < n; j++) {
            s += eval_a(j, i) * v[j];
        }
        out[i] = s;
    }
}

static void mult_atav(const double *v, double *out, double *tmp, int64_t n) {
    mult_av(v, tmp, n);
    mult_atv(tmp, out, n);
}

int main(void) {
    const int64_t n = 2500;
    double *u = (double *)calloc((size_t)n, sizeof(double));
    double *v = (double *)calloc((size_t)n, sizeof(double));
    double *tmp = (double *)calloc((size_t)n, sizeof(double));
    if (!u || !v || !tmp) return 1;
    for (int64_t i = 0; i < n; i++) u[i] = 1.0;

    for (int iter = 0; iter < 10; iter++) {
        mult_atav(u, v, tmp, n);
        mult_atav(v, u, tmp, n);
    }
    double vbv = 0.0, vv = 0.0;
    for (int64_t i = 0; i < n; i++) {
        vbv += u[i] * v[i];
        vv += v[i] * v[i];
    }
    double ans = sqrt(vbv / vv);
    int64_t checksum = (int64_t)(ans * 1000000000.0 + 0.5);
    printf("%lld\n", (long long)checksum);
    free(u);
    free(v);
    free(tmp);
    return 0;
}
