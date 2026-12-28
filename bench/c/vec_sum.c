#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static __attribute__((noinline)) int64_t sum_passes(const int64_t *v, int64_t len, int64_t passes) {
    int64_t acc = 0;
    for (int64_t p = 0; p < passes; p++) {
        for (int64_t i = 0; i < len; i++) {
            acc += v[i];
        }
    }
    return acc;
}

int main(void) {
    int64_t len = 1000000;
    int64_t *v = (int64_t *)malloc((size_t)len * sizeof(int64_t));
    for (int64_t i = 0; i < len; i++) v[i] = (i * 17 + 3) % 997;
    int64_t total = sum_passes(v, len, 500);
    printf("%lld\n", (long long)total);
    free(v);
    return 0;
}
