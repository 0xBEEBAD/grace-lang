#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static void qsort_rec(int64_t *a, int64_t lo, int64_t hi) {
    while (lo < hi) {
        int64_t pivot = a[lo + ((hi - lo) >> 1)];
        int64_t i = lo;
        int64_t j = hi;
        while (i <= j) {
            while (a[i] < pivot) i++;
            while (a[j] > pivot) j--;
            if (i <= j) {
                int64_t tmp = a[i];
                a[i] = a[j];
                a[j] = tmp;
                i++;
                j--;
            }
        }
        if (j - lo < hi - i) {
            if (lo < j) qsort_rec(a, lo, j);
            lo = i;
        } else {
            if (i < hi) qsort_rec(a, i, hi);
            hi = j;
        }
    }
}

int main(void) {
    const int64_t n = 2000000;
    int64_t *a = (int64_t *)malloc((size_t)n * sizeof(int64_t));
    if (!a) return 1;
    int64_t state = 42;
    for (int64_t i = 0; i < n; i++) {
        state = (state * 1103515245 + 12345) & 2147483647;
        a[i] = state;
    }
    qsort_rec(a, 0, n - 1);
    int64_t checksum = 0;
    for (int64_t i = 0; i < n; i++) {
        if (i > 0 && a[i - 1] > a[i]) return 2;
        checksum = (checksum * 31 + a[i]) & 2147483647;
    }
    free(a);
    printf("%lld\n", (long long)checksum);
    return 0;
}
