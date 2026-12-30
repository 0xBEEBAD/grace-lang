#include <stdint.h>
#include <stdio.h>

static int64_t solve(int64_t cols, int64_t diag1, int64_t diag2, int64_t all_ones) {
    if (cols == all_ones) {
        return 1;
    }
    int64_t count = 0;
    int64_t avail = all_ones ^ (cols | diag1 | diag2);
    while (avail != 0) {
        int64_t bit = avail & (-avail);
        avail ^= bit;
        count += solve(cols | bit, ((diag1 | bit) << 1) & all_ones, (diag2 | bit) >> 1, all_ones);
    }
    return count;
}

int main(void) {
    int64_t all_ones = (1LL << 14) - 1;
    printf("%lld\n", (long long)solve(0, 0, 0, all_ones));
    return 0;
}
