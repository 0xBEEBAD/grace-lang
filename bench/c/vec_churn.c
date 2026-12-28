#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    int64_t *data;
    int64_t len;
    int64_t cap;
} Vec;

static inline void vec_push(Vec *v, int64_t x) {
    if (__builtin_expect(v->len >= v->cap, 0)) {
        int64_t ncap = v->cap == 0 ? 8 : v->cap * 2;
        v->data = (int64_t *)realloc(v->data, (size_t)ncap * sizeof(int64_t));
        v->cap = ncap;
    }
    v->data[v->len++] = x;
}

int main(void) {
    const int64_t n = 1000000;
    int64_t total = 0;
    for (int64_t r = 0; r < 500; r++) {
        Vec v = { (int64_t *)malloc((size_t)n * sizeof(int64_t)), 0, n };
        if (!v.data) return 1;
        for (int64_t i = 0; i < n; i++) {
            vec_push(&v, (i * 17 + r) % 997);
        }
        int64_t s = 0;
        for (int64_t i = 0; i < v.len; i++) {
            s += v.data[i];
        }
        total += s;
        free(v.data);
    }
    printf("%lld\n", (long long)total);
    return 0;
}
