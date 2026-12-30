#include <stdint.h>
#include <stdio.h>

static int64_t fannkuch(int64_t n) {
    int64_t perm[11];
    int64_t perm1[11];
    int64_t count[11];
    for (int64_t i = 0; i < n; i++) {
        perm1[i] = i;
    }

    int64_t max_flips = 0;
    int64_t checksum = 0;
    int64_t perm_count = 0;
    int64_t r = n;

    for (;;) {
        while (r != 1) {
            count[r - 1] = r;
            r -= 1;
        }
        for (int64_t i = 0; i < n; i++) {
            perm[i] = perm1[i];
        }
        int64_t flips = 0;
        int64_t k = perm[0];
        while (k != 0) {
            int64_t lo = 0;
            int64_t hi = k;
            while (lo < hi) {
                int64_t tmp = perm[lo];
                perm[lo] = perm[hi];
                perm[hi] = tmp;
                lo += 1;
                hi -= 1;
            }
            flips += 1;
            k = perm[0];
        }
        if (flips > max_flips) {
            max_flips = flips;
        }
        if ((perm_count & 1) == 0) {
            checksum += flips;
        } else {
            checksum -= flips;
        }
        perm_count += 1;

        for (;;) {
            if (r == n) {
                return checksum * 1000 + max_flips;
            }
            int64_t p0 = perm1[0];
            for (int64_t i = 0; i < r; i++) {
                perm1[i] = perm1[i + 1];
            }
            perm1[r] = p0;
            count[r] -= 1;
            if (count[r] > 0) {
                break;
            }
            r += 1;
        }
    }
}

int main(void) {
    printf("%lld\n", (long long)fannkuch(11));
    return 0;
}
