#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    const int64_t n = 500000;
    const int64_t m = n * 4;
    const int64_t inf = 1000000000000000LL;
    const int64_t mod_v = 1000000007LL;

    int32_t *head = (int32_t *)malloc((size_t)(n + 1) * sizeof(int32_t));
    int32_t *edge_to = (int32_t *)malloc((size_t)m * sizeof(int32_t));
    int32_t *edge_w = (int32_t *)malloc((size_t)m * sizeof(int32_t));
    int64_t *dist = (int64_t *)malloc((size_t)n * sizeof(int64_t));
    if (!head || !edge_to || !edge_w || !dist) return 1;

    int64_t state = 42;
    for (int64_t u = 0; u < n; u++) {
        int64_t base = u * 4;
        head[u] = (int32_t)base;
        state = (state * 1103515245LL + 12345LL) & 2147483647LL;
        int64_t next_u = u + 1;
        if (next_u == n) next_u = 0;
        edge_to[base] = (int32_t)next_u;
        edge_w[base] = (int32_t)((state % 1000) + 1);
        for (int64_t k = 1; k < 4; k++) {
            state = (state * 1103515245LL + 12345LL) & 2147483647LL;
            int64_t v = state % n;
            state = (state * 1103515245LL + 12345LL) & 2147483647LL;
            int64_t w = (state % 1000) + 1;
            edge_to[base + k] = (int32_t)v;
            edge_w[base + k] = (int32_t)w;
        }
    }
    head[n] = (int32_t)m;

    for (int64_t i = 0; i < n; i++) dist[i] = inf;
    dist[0] = 0;

    int64_t hcap = 65536;
    int64_t *hd = (int64_t *)malloc((size_t)hcap * sizeof(int64_t));
    int32_t *hu = (int32_t *)malloc((size_t)hcap * sizeof(int32_t));
    if (!hd || !hu) return 1;
    hd[0] = 0;
    hu[0] = 0;
    int64_t hsize = 1;

    while (hsize > 0) {
        int64_t d = hd[0];
        int32_t u = hu[0];
        hsize -= 1;
        if (hsize > 0) {
            int64_t last_d = hd[hsize];
            int32_t last_u = hu[hsize];
            int64_t i = 0;
            for (;;) {
                int64_t left = (i << 1) + 1;
                if (left >= hsize) break;
                int64_t smallest = left;
                int64_t right = left + 1;
                if (right < hsize && hd[right] < hd[left]) {
                    smallest = right;
                }
                if (last_d <= hd[smallest]) break;
                hd[i] = hd[smallest];
                hu[i] = hu[smallest];
                i = smallest;
            }
            hd[i] = last_d;
            hu[i] = last_u;
        }

        if (d > dist[u]) {
            continue;
        }

        int32_t e_start = head[u];
        int32_t e_end = head[u + 1];
        for (int32_t e = e_start; e < e_end; e++) {
            int32_t v = edge_to[e];
            int64_t nd = d + (int64_t)edge_w[e];
            if (nd < dist[v]) {
                dist[v] = nd;
                int64_t pos = hsize;
                hsize += 1;
                if (hsize > hcap) {
                    hcap *= 2;
                    hd = (int64_t *)realloc(hd, (size_t)hcap * sizeof(int64_t));
                    hu = (int32_t *)realloc(hu, (size_t)hcap * sizeof(int32_t));
                    if (!hd || !hu) return 1;
                }
                while (pos > 0) {
                    int64_t p = (pos - 1) >> 1;
                    if (hd[p] <= nd) break;
                    hd[pos] = hd[p];
                    hu[pos] = hu[p];
                    pos = p;
                }
                hd[pos] = nd;
                hu[pos] = v;
            }
        }
    }

    int64_t sum = 0;
    for (int64_t i = 0; i < n; i++) {
        sum = (sum + dist[i]) % mod_v;
    }
    printf("%lld\n", (long long)sum);

    free(head);
    free(edge_to);
    free(edge_w);
    free(dist);
    free(hd);
    free(hu);
    return 0;
}
