#include <stdint.h>
#include <stdio.h>

static __attribute__((noinline)) int64_t lcg_tail(int64_t n, int64_t state) {
    if (n <= 0) return state;
    int64_t next = (state * 1103515245LL + 12345LL) & 2147483647LL;
    return lcg_tail(n - 1, next);
}

int main(void) {
    printf("%lld\n", (long long)lcg_tail(50000000, 42));
    return 0;
}
