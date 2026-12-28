#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    const int64_t n = 50000000;
    uint8_t *is_comp = (uint8_t *)calloc((size_t)n, 1);
    if (!is_comp) return 1;

    int64_t p = 2;
    while (p * p < n) {
        if (is_comp[p] == 0) {
            int64_t j = p * p;
            while (j < n) {
                is_comp[j] = 1;
                j += p;
            }
        }
        p += 1;
    }

    int64_t count = 0;
    int64_t sum = 0;
    for (int64_t i = 2; i < n; i++) {
        if (is_comp[i] == 0) {
            count += 1;
            sum += i;
        }
    }
    free(is_comp);
    printf("%lld\n", (long long)(count ^ sum));
    return 0;
}
