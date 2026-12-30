#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static void merge_pass(const int64_t *src, int64_t *dst, int64_t n, int64_t width) {
    for (int64_t left = 0; left < n; left += width * 2) {
        int64_t mid = left + width;
        if (mid > n) mid = n;
        int64_t right = left + width * 2;
        if (right > n) right = n;
        int64_t i = left, j = mid, k = left;
        while (i < mid && j < right) {
            int64_t vi = src[i];
            int64_t vj = src[j];
            if (vi <= vj) {
                dst[k++] = vi;
                i++;
            } else {
                dst[k++] = vj;
                j++;
            }
        }
        while (i < mid) dst[k++] = src[i++];
        while (j < right) dst[k++] = src[j++];
    }
}

int main(void) {
    const int64_t n = 2000000;
    int64_t *a = (int64_t *)malloc((size_t)n * sizeof(int64_t));
    int64_t *b = (int64_t *)malloc((size_t)n * sizeof(int64_t));
    if (!a || !b) return 1;

    int64_t state = 42;
    for (int64_t i = 0; i < n; i++) {
        state = (state * 1103515245LL + 12345LL) & 2147483647LL;
        a[i] = state;
    }

    int src_is_a = 1;
    for (int64_t width = 1; width < n; width *= 2) {
        if (src_is_a) merge_pass(a, b, n, width);
        else merge_pass(b, a, n, width);
        src_is_a = !src_is_a;
    }

    const int64_t *res = src_is_a ? a : b;
    int64_t checksum = 0;
    for (int64_t i = 0; i < n; i++) {
        if (i > 0 && res[i - 1] > res[i]) return 2;
        checksum = (checksum * 31LL + res[i]) & 2147483647LL;
    }
    printf("%lld\n", (long long)checksum);
    free(a);
    free(b);
    return 0;
}
