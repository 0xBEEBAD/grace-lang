#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    const int64_t n = 512;
    const int64_t nn = n * n;
    double *a = (double *)calloc((size_t)nn, sizeof(double));
    double *b = (double *)calloc((size_t)nn, sizeof(double));
    double *c = (double *)calloc((size_t)nn, sizeof(double));
    if (!a || !b || !c) return 1;

    for (int64_t i = 0; i < n; i++) {
        int64_t row = i * n;
        for (int64_t j = 0; j < n; j++) {
            a[row + j] = (double)((i * 131 + j * 17 + 7) % 97) * 0.01;
            b[row + j] = (double)((i * 53 + j * 89 + 11) % 89) * 0.01;
        }
    }

    for (int64_t i = 0; i < n; i++) {
        double *ci = c + i * n;
        const double *ai = a + i * n;
        for (int64_t k = 0; k < n; k++) {
            double aik = ai[k];
            const double *bk = b + k * n;
            for (int64_t j = 0; j < n; j++) {
                ci[j] += aik * bk[j];
            }
        }
    }

    double acc = 0.0;
    for (int64_t i = 0; i < n; i++) {
        acc += c[i * n + i] + c[i * n + (n - 1 - i)];
    }
    int64_t checksum = (int64_t)(acc * 1000.0 + 0.5);
    printf("%lld\n", (long long)checksum);
    free(a);
    free(b);
    free(c);
    return 0;
}
