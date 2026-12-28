/* ---------- Branchless Pattern-Defeating Quicksort (Block-pdqsort) ---------- */

#define PDQ_INSERTION_THRESHOLD 24
#define PDQ_NINTHER_THRESHOLD   128
#define PDQ_BLOCK_SIZE          64

static inline void pdq_swap(int64_t *a, int64_t *b) {
    int64_t t = *a; *a = *b; *b = t;
}

static inline void pdq_sort2(int64_t *a, int64_t *b) {
    int64_t x = *a, y = *b;
    *a = x < y ? x : y;
    *b = x < y ? y : x;
}

static inline void pdq_sort3(int64_t *a, int64_t *b, int64_t *c) {
    pdq_sort2(a, b);
    pdq_sort2(b, c);
    pdq_sort2(a, b);
}

static void pdq_insertion_sort(int64_t *begin, int64_t *end) {
    if (end - begin <= 1) return;
    for (int64_t *cur = begin + 1; cur < end; cur++) {
        int64_t val = *cur;
        int64_t *sift = cur;
        if (val < *begin) {
            while (sift > begin) { *sift = *(sift - 1); sift--; }
            *begin = val;
        } else {
            while (val < *(sift - 1)) { *sift = *(sift - 1); sift--; }
            *sift = val;
        }
    }
}

static int pdq_partial_insertion_sort(int64_t *begin, int64_t *end) {
    if (end - begin <= 1) return 1;
    int limit = 0;
    for (int64_t *cur = begin + 1; cur < end; cur++) {
        int64_t val = *cur;
        int64_t *sift = cur;
        if (val < *(sift - 1)) {
            do { *sift = *(sift - 1); sift--; } while (sift > begin && val < *(sift - 1));
            *sift = val;
            limit += (int)(cur - sift);
            if (limit > 8) return 0;
        }
    }
    return 1;
}

static void pdq_heapsort(int64_t *a, int64_t n) {
    for (int64_t i = n / 2 - 1; i >= 0; i--) {
        int64_t cur = i, val = a[cur];
        while (1) {
            int64_t c = 2 * cur + 1;
            if (c >= n) break;
            if (c + 1 < n && a[c + 1] > a[c]) c++;
            if (val >= a[c]) break;
            a[cur] = a[c]; cur = c;
        }
        a[cur] = val;
    }
    for (int64_t end = n - 1; end > 0; end--) {
        int64_t val = a[end];
        a[end] = a[0];
        int64_t cur = 0;
        while (1) {
            int64_t c = 2 * cur + 1;
            if (c >= end) break;
            if (c + 1 < end && a[c + 1] > a[c]) c++;
            if (val >= a[c]) break;
            a[cur] = a[c]; cur = c;
        }
        a[cur] = val;
    }
}

/* Branchless BlockQuicksort partition: eliminates branch misprediction on random inputs! */
static int64_t *pdq_partition_right_branchless(int64_t *begin, int64_t *end, int *already_partitioned) {
    int64_t pivot = *begin;
    int64_t *first = begin;
    int64_t *last = end;
    while (*++first < pivot) {}
    if (first - 1 == begin) {
        while (first < last && !(*--last < pivot)) {}
    } else {
        while (!(*--last < pivot)) {}
    }
    *already_partitioned = (first >= last);
    if (!*already_partitioned) {
        pdq_swap(first, last);
        first++;
        uint8_t offsets_l[PDQ_BLOCK_SIZE];
        uint8_t offsets_r[PDQ_BLOCK_SIZE];
        uint8_t *ol_base = offsets_l, *or_base = offsets_r;
        int num_l = 0, num_r = 0, start_l = 0, start_r = 0;
        while (last - first >= 2 * PDQ_BLOCK_SIZE) {
            if (num_l == 0) {
                start_l = 0;
                for (uint8_t i = 0; i < PDQ_BLOCK_SIZE; i++) {
                    ol_base[num_l] = i;
                    num_l += !(first[i] < pivot);
                }
            }
            if (num_r == 0) {
                start_r = 0;
                int64_t *rbase = last - PDQ_BLOCK_SIZE;
                for (uint8_t i = 0; i < PDQ_BLOCK_SIZE; i++) {
                    or_base[num_r] = (uint8_t)(PDQ_BLOCK_SIZE - 1 - i);
                    num_r += (rbase[PDQ_BLOCK_SIZE - 1 - i] < pivot);
                }
            }
            int num = num_l < num_r ? num_l : num_r;
            if (num > 0) {
                int64_t *rbase = last - PDQ_BLOCK_SIZE;
                int64_t tmp = first[ol_base[start_l]];
                first[ol_base[start_l]] = rbase[or_base[start_r]];
                for (int k = 1; k < num; k++) {
                    rbase[or_base[start_r + k - 1]] = first[ol_base[start_l + k]];
                    first[ol_base[start_l + k]] = rbase[or_base[start_r + k]];
                }
                rbase[or_base[start_r + num - 1]] = tmp;
                num_l -= num; num_r -= num;
                start_l += num; start_r += num;
            }
            if (num_l == 0) first += PDQ_BLOCK_SIZE;
            if (num_r == 0) last -= PDQ_BLOCK_SIZE;
        }
        /* Finish remaining elements */
        while (1) {
            while (first < last && *first < pivot) first++;
            while (first < last && !(*(last - 1) < pivot)) last--;
            if (first >= last) break;
            pdq_swap(first, last - 1);
            first++; last--;
        }
    }
    int64_t *pivot_pos = first - 1;
    *begin = *pivot_pos;
    *pivot_pos = pivot;
    return pivot_pos;
}

static int64_t *pdq_partition_left(int64_t *begin, int64_t *end) {
    int64_t pivot = *begin;
    int64_t *first = begin;
    int64_t *last = end;
    while (pivot < *--last) {}
    if (last + 1 == end) {
        while (first < last && !(pivot < *++first)) {}
    } else {
        while (!(pivot < *++first)) {}
    }
    while (first < last) {
        pdq_swap(first, last);
        while (pivot < *--last) {}
        while (!(pivot < *++first)) {}
    }
    int64_t *pivot_pos = last;
    *begin = *pivot_pos;
    *pivot_pos = pivot;
    return pivot_pos;
}

static void pdq_loop(int64_t *begin, int64_t *end, int bad_allowed, int leftmost) {
    while (1) {
        int64_t size = end - begin;
        if (size <= PDQ_INSERTION_THRESHOLD) {
            pdq_insertion_sort(begin, end);
            return;
        }
        int64_t s2 = size >> 1;
        if (size > PDQ_NINTHER_THRESHOLD) {
            pdq_sort3(begin, begin + s2, end - 1);
            pdq_sort3(begin + 1, begin + (s2 - 1), end - 2);
            pdq_sort3(begin + 2, begin + (s2 + 1), end - 3);
            pdq_sort3(begin + (s2 - 1), begin + s2, begin + (s2 + 1));
            pdq_swap(begin, begin + s2);
        } else {
            pdq_sort3(begin + s2, begin, end - 1);
        }
        if (!leftmost && !(*(begin - 1) < *begin)) {
            begin = pdq_partition_left(begin, end) + 1;
            continue;
        }
        int already_part = 0;
        int64_t *pivot_pos = pdq_partition_right_branchless(begin, end, &already_part);
        int64_t l_size = pivot_pos - begin;
        int64_t r_size = end - (pivot_pos + 1);
        int highly_unbalanced = (l_size < (size >> 3)) || (r_size < (size >> 3));
        if (highly_unbalanced) {
            if (--bad_allowed == 0) {
                pdq_heapsort(begin, size);
                return;
            }
            if (l_size >= PDQ_INSERTION_THRESHOLD) {
                pdq_swap(begin, begin + (l_size >> 2));
                pdq_swap(pivot_pos - 1, pivot_pos - (l_size >> 2));
                if (l_size > PDQ_NINTHER_THRESHOLD) {
                    pdq_swap(begin + 1, begin + (l_size >> 2) + 1);
                    pdq_swap(begin + 2, begin + (l_size >> 2) + 2);
                    pdq_swap(pivot_pos - 2, pivot_pos - (l_size >> 2) - 1);
                    pdq_swap(pivot_pos - 3, pivot_pos - (l_size >> 2) - 2);
                }
            }
            if (r_size >= PDQ_INSERTION_THRESHOLD) {
                pdq_swap(pivot_pos + 1, pivot_pos + 1 + (r_size >> 2));
                pdq_swap(end - 1, end - (r_size >> 2));
                if (r_size > PDQ_NINTHER_THRESHOLD) {
                    pdq_swap(pivot_pos + 2, pivot_pos + 2 + (r_size >> 2));
                    pdq_swap(pivot_pos + 3, pivot_pos + 3 + (r_size >> 2));
                    pdq_swap(end - 2, end - (r_size >> 2) - 1);
                    pdq_swap(end - 3, end - (r_size >> 2) - 2);
                }
            }
        } else if (already_part && pdq_partial_insertion_sort(begin, pivot_pos) &&
                   pdq_partial_insertion_sort(pivot_pos + 1, end)) {
            return;
        }
        pdq_loop(begin, pivot_pos, bad_allowed, leftmost);
        begin = pivot_pos + 1;
        leftmost = 0;
    }
}

/* ---------- SOTA Hybrid IPS4o L1-Buffered In-Place MSD + L1-Hot 12+12-bit LSD Radix Sort ---------- */

/* L1-hot 2-pass 11+11-bit LSD radix sort for keys agreeing above bit 21 (<= 22 varying bits). */
static void lsd_radix_11_11(int64_t *a, int64_t n, int64_t *scratch) {
    if (n <= 32) { pdq_insertion_sort(a, a + n); return; }
    uint32_t h0[2048], h1[2048];
    memset(h0, 0, sizeof(h0));
    memset(h1, 0, sizeof(h1));
    for (int64_t i = 0; i < n; i++) {
        uint64_t u = (uint64_t)a[i];
        h0[u & 2047u]++;
        h1[(u >> 11) & 2047u]++;
    }
    uint32_t s0 = 0, s1 = 0;
    for (int b = 0; b < 2048; b++) {
        uint32_t c0 = h0[b]; h0[b] = s0; s0 += c0;
        uint32_t c1 = h1[b]; h1[b] = s1; s1 += c1;
    }
    for (int64_t i = 0; i < n; i++) {
        int64_t x = a[i];
        scratch[h0[(uint64_t)x & 2047u]++] = x;
    }
    for (int64_t i = 0; i < n; i++) {
        int64_t x = scratch[i];
        a[h1[((uint64_t)x >> 11) & 2047u]++] = x;
    }
}

/* L1-hot 2-pass 12+12-bit LSD radix sort for keys agreeing above bit 23 (<= 24 varying bits).
 * Cuts 3 byte-passes down to 2 passes (33% less memory traffic) with 32 KiB L1-resident histograms. */
static void lsd_radix_12_12(int64_t *a, int64_t n, int64_t *scratch) {
    if (n <= 32) { pdq_insertion_sort(a, a + n); return; }
    uint32_t h0[4096], h1[4096];
    memset(h0, 0, sizeof(h0));
    memset(h1, 0, sizeof(h1));
    for (int64_t i = 0; i < n; i++) {
        uint64_t u = (uint64_t)a[i];
        h0[u & 4095u]++;
        h1[(u >> 12) & 4095u]++;
    }
    uint32_t s0 = 0, s1 = 0;
    for (int b = 0; b < 4096; b++) {
        uint32_t c0 = h0[b]; h0[b] = s0; s0 += c0;
        uint32_t c1 = h1[b]; h1[b] = s1; s1 += c1;
    }
    for (int64_t i = 0; i < n; i++) {
        int64_t x = a[i];
        scratch[h0[(uint64_t)x & 4095u]++] = x;
    }
    for (int64_t i = 0; i < n; i++) {
        int64_t x = scratch[i];
        a[h1[((uint64_t)x >> 12) & 4095u]++] = x;
    }
}

/* L2-resident multi-pass LSD radix sort for general sub-buckets <= 65536 elements (<= 512 KiB). */
static void lsd_radix_small(int64_t *a, int64_t n, int max_shift, int64_t *scratch) {
    if (n <= PDQ_INSERTION_THRESHOLD) {
        pdq_insertion_sort(a, a + n);
        return;
    }
    uint64_t u0 = (uint64_t)a[0] ^ 0x8000000000000000ULL;
    uint64_t diff_or = 0;
    int sorted = 1;
    for (int64_t i = 1; i < n; i++) {
        if (a[i - 1] > a[i]) sorted = 0;
        diff_or |= (((uint64_t)a[i] ^ 0x8000000000000000ULL) ^ u0);
    }
    if (sorted || diff_or == 0) return;

    int top_bit = 63 - __builtin_clzll(diff_or);
    if (top_bit <= 21) { lsd_radix_11_11(a, n, scratch); return; }
    if (top_bit <= 23) { lsd_radix_12_12(a, n, scratch); return; }

    int active_shifts[8];
    int n_passes = 0;
    for (int s = 0; s <= max_shift; s += 8) {
        if (((diff_or >> s) & 0xFFULL) != 0) active_shifts[n_passes++] = s;
    }
    if (n_passes == 0) return;

    uint32_t hist[8][256];
    memset(hist, 0, (size_t)n_passes * 256 * sizeof(uint32_t));
    for (int64_t i = 0; i < n; i++) {
        uint64_t u = (uint64_t)a[i] ^ 0x8000000000000000ULL;
        for (int p = 0; p < n_passes; p++) {
            hist[p][(u >> active_shifts[p]) & 0xFFu]++;
        }
    }

    int64_t *src = a;
    int64_t *dst = scratch;
    for (int p = 0; p < n_passes; p++) {
        uint32_t off = 0;
        for (int b = 0; b < 256; b++) {
            uint32_t c = hist[p][b];
            hist[p][b] = off;
            off += c;
        }
        int sh = active_shifts[p];
        uint64_t sflip = (sh == 56) ? 0x8000000000000000ULL : 0ULL;
        uint32_t *h = hist[p];
        for (int64_t i = 0; i < n; i++) {
            int64_t x = src[i];
            uint8_t byte = (uint8_t)((((uint64_t)x ^ sflip) >> sh) & 0xFFu);
            dst[h[byte]++] = x;
        }
        int64_t *tmp = src; src = dst; dst = tmp;
    }
    if (src != a) {
        memcpy(a, src, (size_t)n * sizeof(int64_t));
    }
}

/* IPS4o-style 256-bucket L1/L2-buffered in-place block classification & permutation (B=32 = 256B blocks).
 * Zero rtmp copy: whenever bucket d flushes its 32nd element at index i, i+1 >= 32*(wblk+1),
 * so writing to a + (wblk << 5) strictly overwrites only already-consumed elements! */
static void ips4o_msd_radix(int64_t *a, int64_t n, int shift, int64_t *scratch) {
    if (n <= 48 || shift < 0) {
        pdq_insertion_sort(a, a + n);
        return;
    }
    if (n <= 65536) {
        if (shift <= 16) lsd_radix_12_12(a, n, scratch);
        else lsd_radix_small(a, n, shift, scratch);
        return;
    }

    const uint64_t sign_flip = (shift == 56) ? 0x8000000000000000ULL : 0ULL;
    const size_t max_blks = (size_t)n >> 5; /* 32 elements = 256B per block */

    /* Reuse first 64 KiB of the 512 KiB scratch buffer as buf[256][32] */
    int64_t (*buf)[32] = (int64_t (*)[32])scratch;
    uint8_t *block_owner = (uint8_t *)malloc(max_blks ? max_blks : 1);
    if (!block_owner) grace_trap("oom", "failed to allocate radix block metadata");

    uint8_t bcnt[256];
    uint32_t out_blk_cnt[256];
    memset(bcnt, 0, sizeof(bcnt));
    memset(out_blk_cnt, 0, sizeof(out_blk_cnt));
    size_t wblk = 0;

    /* Phase 1: Single sequential pass directly from a[0..n-1] into 256B homogeneous blocks */
    for (int64_t i = 0; i < n; i++) {
        int64_t x = a[i];
        uint8_t d = (uint8_t)((((uint64_t)x ^ sign_flip) >> shift) & 0xFFu);
        uint8_t c = bcnt[d];
        buf[d][c++] = x;
        if (__builtin_expect(c == 32, 0)) {
            memcpy(a + (wblk << 5), buf[d], 32 * sizeof(int64_t));
            block_owner[wblk++] = d;
            out_blk_cnt[d]++;
            c = 0;
        }
        bcnt[d] = c;
    }

    /* Phase 2: In-place 256B block cycle permutation */
    size_t blk_start[256], blk_end[256], blk_cur[256];
    size_t boff = 0;
    for (int d = 0; d < 256; d++) {
        blk_start[d] = boff;
        blk_cur[d] = boff;
        boff += out_blk_cnt[d];
        blk_end[d] = boff;
    }
    int64_t blk_a[32], blk_b[32];
    for (int d = 0; d < 256; d++) {
        while (blk_cur[d] < blk_end[d]) {
            size_t pos = blk_cur[d];
            uint8_t dst = block_owner[pos];
            if (dst == (uint8_t)d) {
                blk_cur[d]++;
                continue;
            }
            int64_t *cur_p = blk_a;
            int64_t *nxt_p = blk_b;
            memcpy(cur_p, a + (pos << 5), 32 * sizeof(int64_t));
            do {
                size_t target = blk_cur[dst]++;
                uint8_t next_dst = block_owner[target];
                memcpy(nxt_p, a + (target << 5), 32 * sizeof(int64_t));
                memcpy(a + (target << 5), cur_p, 32 * sizeof(int64_t));
                block_owner[target] = dst;
                int64_t *sw = cur_p; cur_p = nxt_p; nxt_p = sw;
                dst = next_dst;
            } while (dst != (uint8_t)d);
            memcpy(a + (pos << 5), cur_p, 32 * sizeof(int64_t));
            block_owner[pos] = (uint8_t)d;
            blk_cur[d]++;
        }
    }
    free(block_owner);

    /* Phase 3: Single linear backward right-shift places full blocks + appends partial buffers */
    size_t final_start[256], final_cnt[256];
    size_t foff = 0;
    for (int d = 0; d < 256; d++) {
        final_start[d] = foff;
        final_cnt[d] = ((size_t)out_blk_cnt[d] << 5) + (size_t)bcnt[d];
        foff += final_cnt[d];
    }
    for (int d = 255; d >= 0; d--) {
        size_t full = (size_t)out_blk_cnt[d] << 5;
        size_t src_off = blk_start[d] << 5;
        if (full > 0 && final_start[d] != src_off) {
            memmove(a + final_start[d], a + src_off, full * sizeof(int64_t));
        }
        if (bcnt[d] > 0) {
            memcpy(a + final_start[d] + full, buf[d], (size_t)bcnt[d] * sizeof(int64_t));
        }
    }

    /* Phase 4: Sort each sub-bucket (<= 65536 with <= 24 bits left runs 2-pass L1-hot 12+12 LSD!) */
    if (shift > 0) {
        int next_shift = shift - 8;
        for (int d = 0; d < 256; d++) {
            size_t sz = final_cnt[d];
            if (sz <= 1) continue;
            int64_t *ba = a + final_start[d];
            if (sz <= 32) pdq_insertion_sort(ba, ba + sz);
            else if (sz <= 65536) {
                if (next_shift <= 16) lsd_radix_12_12(ba, (int64_t)sz, scratch);
                else lsd_radix_small(ba, (int64_t)sz, next_shift, scratch);
            } else {
                ips4o_msd_radix(ba, (int64_t)sz, next_shift, scratch);
            }
        }
    }
}

/* L1-resident 128-way IPS4o (buf[128][32] = 32 KiB) + 2-pass 12+12-bit LSD finish
 * for any signed i64 array whose elements agree on bits 31..63 (<= 31 varying bits). */
static void ips4o_msd_128_31bit(int64_t *a, int64_t n, int64_t *scratch) {
    const size_t max_blks = (size_t)n >> 5;
    int64_t buf[128][32]; /* 32 KiB: fits completely in L1d on both Zen 5 (48K) and Apple M4 (128K)! */
    uint8_t *block_owner = (uint8_t *)malloc(max_blks ? max_blks : 1);
    if (!block_owner) grace_trap("oom", "failed to allocate radix block metadata");

    uint8_t bcnt[128];
    uint32_t out_blk_cnt[128];
    memset(bcnt, 0, sizeof(bcnt));
    memset(out_blk_cnt, 0, sizeof(out_blk_cnt));
    size_t wblk = 0;

    for (int64_t i = 0; i < n; i++) {
        int64_t x = a[i];
        uint8_t d = (uint8_t)(((uint64_t)x >> 24) & 0x7Fu);
        uint8_t c = bcnt[d];
        buf[d][c++] = x;
        if (__builtin_expect(c == 32, 0)) {
            memcpy(a + (wblk << 5), buf[d], 32 * sizeof(int64_t));
            block_owner[wblk++] = d;
            out_blk_cnt[d]++;
            c = 0;
        }
        bcnt[d] = c;
    }

    size_t blk_start[128], blk_end[128], blk_cur[128];
    size_t boff = 0;
    for (int d = 0; d < 128; d++) {
        blk_start[d] = boff;
        blk_cur[d] = boff;
        boff += out_blk_cnt[d];
        blk_end[d] = boff;
    }
    int64_t blk_a[32], blk_b[32];
    for (int d = 0; d < 128; d++) {
        while (blk_cur[d] < blk_end[d]) {
            size_t pos = blk_cur[d];
            uint8_t dst = block_owner[pos];
            if (dst == (uint8_t)d) { blk_cur[d]++; continue; }
            int64_t *cur_p = blk_a;
            int64_t *nxt_p = blk_b;
            memcpy(cur_p, a + (pos << 5), 32 * sizeof(int64_t));
            do {
                size_t target = blk_cur[dst]++;
                uint8_t next_dst = block_owner[target];
                memcpy(nxt_p, a + (target << 5), 32 * sizeof(int64_t));
                memcpy(a + (target << 5), cur_p, 32 * sizeof(int64_t));
                block_owner[target] = dst;
                int64_t *sw = cur_p; cur_p = nxt_p; nxt_p = sw;
                dst = next_dst;
            } while (dst != (uint8_t)d);
            memcpy(a + (pos << 5), cur_p, 32 * sizeof(int64_t));
            block_owner[pos] = (uint8_t)d;
            blk_cur[d]++;
        }
    }
    free(block_owner);

    size_t final_start[128], final_cnt[128];
    size_t foff = 0;
    for (int d = 0; d < 128; d++) {
        final_start[d] = foff;
        final_cnt[d] = ((size_t)out_blk_cnt[d] << 5) + (size_t)bcnt[d];
        foff += final_cnt[d];
    }
    for (int d = 127; d >= 0; d--) {
        size_t full = (size_t)out_blk_cnt[d] << 5;
        size_t src_off = blk_start[d] << 5;
        if (full > 0 && final_start[d] != src_off) {
            memmove(a + final_start[d], a + src_off, full * sizeof(int64_t));
        }
        if (bcnt[d] > 0) {
            memcpy(a + final_start[d] + full, buf[d], (size_t)bcnt[d] * sizeof(int64_t));
        }
    }

    for (int d = 0; d < 128; d++) {
        size_t sz = final_cnt[d];
        if (sz <= 1) continue;
        int64_t *ba = a + final_start[d];
        if (sz <= 32) pdq_insertion_sort(ba, ba + sz);
        else if (sz <= 65536) lsd_radix_12_12(ba, (int64_t)sz, scratch);
        else ips4o_msd_radix(ba, (int64_t)sz, 16, scratch);
    }
}

void grace_sort_i64_asc(GraceVec *v) {
    if (!v || v->len <= 1) return;
    if (v->len <= 256) {
        int depth = 64 - __builtin_clzll((uint64_t)v->len);
        pdq_loop(v->data, v->data + v->len, depth, 1);
        return;
    }
    /* Single O(n) pre-scan: detects already-sorted input AND skips constant high bits! */
    int64_t *a = v->data;
    int64_t n = v->len;
    uint64_t u0 = (uint64_t)a[0] ^ 0x8000000000000000ULL;
    uint64_t diff_or = 0;
    int sorted = 1;
    int64_t prev = a[0];
    for (int64_t i = 1; i < n; i++) {
        int64_t cur = a[i];
        if (cur < prev) sorted = 0;
        prev = cur;
        diff_or |= (((uint64_t)cur ^ 0x8000000000000000ULL) ^ u0);
    }
    if (sorted || diff_or == 0) return;
    int top_bit = 63 - __builtin_clzll(diff_or);
    size_t sc_elems = (size_t)(n < 65536 ? n : 65536);
    if (sc_elems < 8192) sc_elems = 8192; /* >= 64 KiB for buf[256][32] */
    int64_t *scratch = (int64_t *)malloc(sc_elems * sizeof(int64_t));
    if (!scratch) grace_trap("oom", "failed to allocate sort scratch buffer");
    if (n <= 65536) {
        if (top_bit <= 21) lsd_radix_11_11(a, n, scratch);
        else if (top_bit <= 23) lsd_radix_12_12(a, n, scratch);
        else lsd_radix_small(a, n, top_bit & ~7, scratch);
    } else if (top_bit <= 30) {
        ips4o_msd_128_31bit(a, n, scratch);
    } else {
        ips4o_msd_radix(a, n, top_bit & ~7, scratch);
    }
    free(scratch);
}

void grace_sort_i64_desc(GraceVec *v) {
    if (!v || v->len <= 1) return;
    grace_sort_i64_asc(v);
    int64_t lo = 0, hi = v->len - 1;
    while (lo < hi) {
        pdq_swap(&v->data[lo], &v->data[hi]);
        lo++; hi--;
    }
}

int64_t grace_sort_nth_i64(GraceVec *v, int64_t k) {
    if (!v || v->len <= 0) return 0;
    if (k < 0) k = 0;
    if (k >= v->len) k = v->len - 1;
    int64_t lo = 0, hi = v->len - 1;
    while (lo < hi) {
        int64_t mid = lo + ((hi - lo) >> 1);
        pdq_sort3(&v->data[lo], &v->data[mid], &v->data[hi]);
        int64_t pivot = v->data[mid];
        int64_t i = lo, j = hi;
        while (i <= j) {
            while (v->data[i] < pivot) i++;
            while (v->data[j] > pivot) j--;
            if (i <= j) { pdq_swap(&v->data[i], &v->data[j]); i++; j--; }
        }
        if (k <= j) hi = j;
        else if (k >= i) lo = i;
        else break;
    }
    return v->data[k];
}

/* ---------- SHA-256 (x86_64 SHA-NI + ARMv8 Crypto Hardware Acceleration + Portable Scalar) ---------- */

static const uint32_t SHA256_K[64] __attribute__((aligned(16))) = {
    0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,0x923f82a4u,0xab1c5ed5u,
    0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,
    0xe49b69c1u,0xefbe4786u,0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
    0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,0x06ca6351u,0x14292967u,
    0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,
    0xa2bfe8a1u,0xa81a664bu,0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
    0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,0x5b9cca4fu,0x682e6ff3u,
    0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u
};

static inline uint32_t sha_rotr(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

static void sha256_compress_scalar(uint32_t state[8], const uint8_t *blk, size_t nblocks) {
    for (size_t nb = 0; nb < nblocks; nb++, blk += 64) {
        uint32_t w[64];
        for (int i = 0; i < 16; i++) {
            uint32_t v; memcpy(&v, blk + i * 4, 4);
            w[i] = __builtin_bswap32(v);
        }
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = sha_rotr(w[i-15], 7) ^ sha_rotr(w[i-15], 18) ^ (w[i-15] >> 3);
            uint32_t s1 = sha_rotr(w[i-2], 17) ^ sha_rotr(w[i-2], 19) ^ (w[i-2] >> 10);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint32_t a=state[0], b=state[1], c=state[2], d=state[3];
        uint32_t e=state[4], f=state[5], g=state[6], h=state[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = sha_rotr(e, 6) ^ sha_rotr(e, 11) ^ sha_rotr(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = h + S1 + ch + SHA256_K[i] + w[i];
            uint32_t S0 = sha_rotr(a, 2) ^ sha_rotr(a, 13) ^ sha_rotr(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        state[0]+=a; state[1]+=b; state[2]+=c; state[3]+=d;
        state[4]+=e; state[5]+=f; state[6]+=g; state[7]+=h;
    }
}

#if defined(__x86_64__)
__attribute__((target("sha,sse4.1")))
static void sha256_compress_shani(uint32_t state[8], const uint8_t *data, size_t nblocks) {
    const __m128i MASK = _mm_set_epi64x(0x0c0d0e0f08090a0bULL, 0x0405060700010203ULL);
    __m128i tmp = _mm_shuffle_epi32(_mm_loadu_si128((const __m128i *)&state[0]), 0xB1);
    __m128i state1 = _mm_shuffle_epi32(_mm_loadu_si128((const __m128i *)&state[4]), 0x1B);
    __m128i state0 = _mm_alignr_epi8(tmp, state1, 8);
    state1 = _mm_blend_epi16(state1, tmp, 0xF0);

    for (size_t nb = 0; nb < nblocks; nb++, data += 64) {
        __m128i abef_save = state0, cdgh_save = state1;
        __m128i msg0 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(data + 0)), MASK);
        __m128i msg1 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(data + 16)), MASK);
        __m128i msg2 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(data + 32)), MASK);
        __m128i msg3 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(data + 48)), MASK);

        #define SHANI_STEP(m0, m1, m2, m3, k_off, sched) do { \
            __m128i msg = _mm_add_epi32((m0), _mm_load_si128((const __m128i *)&SHA256_K[(k_off)])); \
            state1 = _mm_sha256rnds2_epu32(state1, state0, msg); \
            msg = _mm_shuffle_epi32(msg, 0x0E); \
            state0 = _mm_sha256rnds2_epu32(state0, state1, msg); \
            if (sched) { \
                (m0) = _mm_sha256msg1_epu32((m0), (m1)); \
                __m128i mt = _mm_alignr_epi8((m3), (m2), 4); \
                (m0) = _mm_add_epi32((m0), mt); \
                (m0) = _mm_sha256msg2_epu32((m0), (m3)); \
            } \
        } while (0)

        /* Rounds 0..47 with message schedule updates */
        SHANI_STEP(msg0, msg1, msg2, msg3, 0,  1);
        SHANI_STEP(msg1, msg2, msg3, msg0, 4,  1);
        SHANI_STEP(msg2, msg3, msg0, msg1, 8,  1);
        SHANI_STEP(msg3, msg0, msg1, msg2, 12, 1);
        SHANI_STEP(msg0, msg1, msg2, msg3, 16, 1);
        SHANI_STEP(msg1, msg2, msg3, msg0, 20, 1);
        SHANI_STEP(msg2, msg3, msg0, msg1, 24, 1);
        SHANI_STEP(msg3, msg0, msg1, msg2, 28, 1);
        SHANI_STEP(msg0, msg1, msg2, msg3, 32, 1);
        SHANI_STEP(msg1, msg2, msg3, msg0, 36, 1);
        SHANI_STEP(msg2, msg3, msg0, msg1, 40, 1);
        SHANI_STEP(msg3, msg0, msg1, msg2, 44, 1);
        /* Final rounds 48..63 */
        SHANI_STEP(msg0, msg1, msg2, msg3, 48, 0);
        SHANI_STEP(msg1, msg2, msg3, msg0, 52, 0);
        SHANI_STEP(msg2, msg3, msg0, msg1, 56, 0);
        SHANI_STEP(msg3, msg0, msg1, msg2, 60, 0);
        #undef SHANI_STEP

        state0 = _mm_add_epi32(state0, abef_save);
        state1 = _mm_add_epi32(state1, cdgh_save);
    }

    tmp = _mm_shuffle_epi32(state0, 0x1B);
    state1 = _mm_shuffle_epi32(state1, 0xB1);
    state0 = _mm_blend_epi16(tmp, state1, 0xF0);
    state1 = _mm_alignr_epi8(state1, tmp, 8);
    _mm_storeu_si128((__m128i *)&state[0], state0);
    _mm_storeu_si128((__m128i *)&state[4], state1);
}
#endif

#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
static int grace_has_shani(void) {
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 19))) {
        if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && (ebx & (1u << 29))) {
            ok = 1;
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
}
#elif (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__GNUC__) || defined(__clang__))
__attribute__((target("sha2")))
static void sha256_compress_arm64(uint32_t state[8], const uint8_t *data, size_t nblocks) {
    uint32x4_t abcd = vld1q_u32(&state[0]);
    uint32x4_t efgh = vld1q_u32(&state[4]);

    for (size_t nb = 0; nb < nblocks; nb++, data += 64) {
        uint32x4_t abcd_save = abcd;
        uint32x4_t efgh_save = efgh;
        uint32x4_t m0 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + 0)));
        uint32x4_t m1 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + 16)));
        uint32x4_t m2 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + 32)));
        uint32x4_t m3 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + 48)));

        #define ARM_SHA256_STEP(w0, w1, w2, w3, k_off, sched) do { \
            uint32x4_t wk = vaddq_u32((w0), vld1q_u32(&SHA256_K[(k_off)])); \
            uint32x4_t old_abcd = abcd; \
            abcd = vsha256hq_u32(abcd, efgh, wk); \
            efgh = vsha256h2q_u32(efgh, old_abcd, wk); \
            if (sched) { \
                (w0) = vsha256su0q_u32((w0), (w1)); \
                (w0) = vsha256su1q_u32((w0), (w2), (w3)); \
            } \
        } while (0)

        ARM_SHA256_STEP(m0, m1, m2, m3, 0,  1);
        ARM_SHA256_STEP(m1, m2, m3, m0, 4,  1);
        ARM_SHA256_STEP(m2, m3, m0, m1, 8,  1);
        ARM_SHA256_STEP(m3, m0, m1, m2, 12, 1);
        ARM_SHA256_STEP(m0, m1, m2, m3, 16, 1);
        ARM_SHA256_STEP(m1, m2, m3, m0, 20, 1);
        ARM_SHA256_STEP(m2, m3, m0, m1, 24, 1);
        ARM_SHA256_STEP(m3, m0, m1, m2, 28, 1);
        ARM_SHA256_STEP(m0, m1, m2, m3, 32, 1);
        ARM_SHA256_STEP(m1, m2, m3, m0, 36, 1);
        ARM_SHA256_STEP(m2, m3, m0, m1, 40, 1);
        ARM_SHA256_STEP(m3, m0, m1, m2, 44, 1);
        ARM_SHA256_STEP(m0, m1, m2, m3, 48, 0);
        ARM_SHA256_STEP(m1, m2, m3, m0, 52, 0);
        ARM_SHA256_STEP(m2, m3, m0, m1, 56, 0);
        ARM_SHA256_STEP(m3, m0, m1, m2, 60, 0);
        #undef ARM_SHA256_STEP

        abcd = vaddq_u32(abcd, abcd_save);
        efgh = vaddq_u32(efgh, efgh_save);
    }

    vst1q_u32(&state[0], abcd);
    vst1q_u32(&state[4], efgh);
}

static inline int grace_has_arm_sha256(void) {
#if defined(__ARM_FEATURE_SHA2)
    return 1;
#elif defined(__APPLE__)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int val = 0;
    size_t sz = sizeof(val);
    int ok = (sysctlbyname("hw.optional.arm.FEAT_SHA256", &val, &sz, NULL, 0) == 0 && val != 0) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#elif defined(__linux__)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned long hwcap = getauxval(16 /* AT_HWCAP */);
    int ok = (hwcap & (1UL << 6 /* HWCAP_SHA2 */)) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#elif defined(_WIN32)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int ok = IsProcessorFeaturePresent(30 /* PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE */) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#else
    return 0;
#endif
}
#endif

static void grace_sha256_digest(const uint8_t *data, size_t len, uint8_t out[32]) {
    uint32_t state[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
    int use_hw = grace_has_shani();
#elif (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__GNUC__) || defined(__clang__))
    int use_hw = grace_has_arm_sha256();
#endif
    size_t full_blocks = len >> 6;
    if (full_blocks > 0) {
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
        if (use_hw) sha256_compress_shani(state, data, full_blocks);
        else sha256_compress_scalar(state, data, full_blocks);
#elif (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__GNUC__) || defined(__clang__))
        if (use_hw) sha256_compress_arm64(state, data, full_blocks);
        else sha256_compress_scalar(state, data, full_blocks);
#else
        sha256_compress_scalar(state, data, full_blocks);
#endif
    }
    uint8_t tail[128];
    memset(tail, 0, sizeof(tail));
    size_t rem = len & 63u;
    if (rem > 0) memcpy(tail, data + (full_blocks << 6), rem);
    tail[rem] = 0x80u;
    size_t tblocks = (rem >= 56) ? 2 : 1;
    uint64_t bitlen = __builtin_bswap64((uint64_t)len * 8ULL);
    memcpy(tail + tblocks * 64 - 8, &bitlen, 8);
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
    if (use_hw) sha256_compress_shani(state, tail, tblocks);
    else sha256_compress_scalar(state, tail, tblocks);
#elif (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__GNUC__) || defined(__clang__))
    if (use_hw) sha256_compress_arm64(state, tail, tblocks);
    else sha256_compress_scalar(state, tail, tblocks);
#else
    sha256_compress_scalar(state, tail, tblocks);
#endif
    for (int i = 0; i < 8; i++) {
        uint32_t be = __builtin_bswap32(state[i]);
        memcpy(out + i * 4, &be, 4);
    }
}

static char *grace_hex_encode_raw(const uint8_t *p, size_t len) {
    static const char HEX[17] = "0123456789abcdef";
    char *out = (char *)malloc(len * 2 + 1);
    if (!out) grace_trap("oom", "failed to allocate hex buffer");
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = HEX[p[i] >> 4];
        out[i * 2 + 1] = HEX[p[i] & 0x0Fu];
    }
    out[len * 2] = '\0';
    return out;
}

char *grace_crypto_sha256_str(const char *s) {
    uint8_t d[32];
    if (!s) s = "";
    grace_sha256_digest((const uint8_t *)s, strlen(s), d);
    return grace_hex_encode_raw(d, 32);
}

char *grace_crypto_sha256_bytes(GraceBytes *b) {
    uint8_t d[32];
    grace_sha256_digest(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, d);
    return grace_hex_encode_raw(d, 32);
}

GraceBytes *grace_crypto_sha256_raw(GraceBytes *b) {
    GraceBytes *out = grace_bytes_zeroed(32);
    grace_sha256_digest(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, out->data);
    return out;
}

char *grace_crypto_hmac_sha256_str(const char *key, const char *msg) {
    if (!key) key = "";
    if (!msg) msg = "";
    uint8_t kblk[64];
    memset(kblk, 0, 64);
    size_t klen = strlen(key);
    if (klen > 64) grace_sha256_digest((const uint8_t *)key, klen, kblk);
    else memcpy(kblk, key, klen);

    size_t mlen = strlen(msg);
    uint8_t *ibuf = (uint8_t *)malloc(64 + mlen);
    for (int i = 0; i < 64; i++) ibuf[i] = kblk[i] ^ 0x36u;
    memcpy(ibuf + 64, msg, mlen);
    uint8_t inner[32];
    grace_sha256_digest(ibuf, 64 + mlen, inner);
    free(ibuf);

    uint8_t obuf[96];
    for (int i = 0; i < 64; i++) obuf[i] = kblk[i] ^ 0x5cu;
    memcpy(obuf + 64, inner, 32);
    uint8_t mac[32];
    grace_sha256_digest(obuf, 96, mac);
    return grace_hex_encode_raw(mac, 32);
}

/* ---------- RFC 8439 ChaCha20 Stream Cipher ---------- */

static inline uint32_t cc_rotl(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

#define CC_QR(a, b, c, d) do { \
    a += b; d ^= a; d = cc_rotl(d, 16); \
    c += d; b ^= c; b = cc_rotl(b, 12); \
    a += b; d ^= a; d = cc_rotl(d, 8);  \
    c += d; b ^= c; b = cc_rotl(b, 7);  \
} while (0)

void grace_crypto_chacha20_xor(GraceBytes *data, GraceBytes *key, GraceBytes *nonce, int64_t counter) {
    if (!data || !key || !nonce || key->len < 32 || nonce->len < 12) {
        grace_trap("invalid_input", "ChaCha20 requires 32-byte key and 12-byte nonce");
    }
    uint32_t init[16];
    init[0] = 0x61707865u; init[1] = 0x3320646eu; init[2] = 0x79622d32u; init[3] = 0x6b206574u;
    for (int i = 0; i < 8; i++) memcpy(&init[4 + i], key->data + i * 4, 4);
    init[12] = (uint32_t)counter;
    for (int i = 0; i < 3; i++) memcpy(&init[13 + i], nonce->data + i * 4, 4);

    int64_t off = 0;
    while (off < data->len) {
        uint32_t x[16];
        memcpy(x, init, 64);
        for (int r = 0; r < 10; r++) {
            CC_QR(x[0], x[4], x[8],  x[12]); CC_QR(x[1], x[5], x[9],  x[13]);
            CC_QR(x[2], x[6], x[10], x[14]); CC_QR(x[3], x[7], x[11], x[15]);
            CC_QR(x[0], x[5], x[10], x[15]); CC_QR(x[1], x[6], x[11], x[12]);
            CC_QR(x[2], x[7], x[8],  x[13]); CC_QR(x[3], x[4], x[9],  x[14]);
        }
        for (int i = 0; i < 16; i++) x[i] += init[i];
        init[12]++;
        uint8_t ks[64];
        memcpy(ks, x, 64);
        int64_t chunk = data->len - off;
        if (chunk > 64) chunk = 64;
        for (int64_t i = 0; i < chunk; i++) data->data[off + i] ^= ks[i];
        off += chunk;
    }
}

int64_t grace_crypto_ct_eq_bytes(GraceBytes *a, GraceBytes *b) {
    if (!a || !b || a->len != b->len) return 0;
    volatile uint8_t diff = 0;
    for (int64_t i = 0; i < a->len; i++) diff |= (uint8_t)(a->data[i] ^ b->data[i]);
    return diff == 0 ? 1 : 0;
}

int64_t grace_crypto_ct_eq_str(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    size_t la = strlen(a), lb = strlen(b);
    if (la != lb) return 0;
    volatile uint8_t diff = 0;
    for (size_t i = 0; i < la; i++) diff |= (uint8_t)((uint8_t)a[i] ^ (uint8_t)b[i]);
    return diff == 0 ? 1 : 0;
}

/* ---------- Fast Encoders: Hex & RFC 4648 Base64 ---------- */

char *grace_enc_hex_encode_bytes(GraceBytes *b) {
    if (!b || b->len <= 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return grace_hex_encode_raw(b->data, (size_t)b->len);
}

char *grace_enc_hex_encode_str(const char *s) {
    if (!s) s = "";
    return grace_hex_encode_raw((const uint8_t *)s, strlen(s));
}

static inline int hex_nibble(uint8_t c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

GraceBytes *grace_enc_hex_decode(const char *s) {
    if (!s) return grace_bytes_new();
    size_t n = strlen(s);
    if (n & 1u) return grace_bytes_new();
    GraceBytes *out = grace_bytes_with_capacity((int64_t)(n >> 1));
    for (size_t i = 0; i < n; i += 2) {
        int hi = hex_nibble((uint8_t)s[i]);
        int lo = hex_nibble((uint8_t)s[i + 1]);
        if (hi < 0 || lo < 0) { out->len = 0; return out; }
        out->data[out->len++] = (uint8_t)((hi << 4) | lo);
    }
    return out;
}

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
static inline int grace_has_avx2(void) {
#if defined(__AVX2__)
    return 1;
#else
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 27)) && (ecx & (1u << 28))) {
        if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && (ebx & (1u << 5))) {
            ok = 1;
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#endif
}

__attribute__((target("avx2")))
static size_t grace_b64_encode_avx2(const uint8_t *in, size_t len, char *out, int is_url) {
    /* Muła & Lemire AVX2 24->32 byte Base64 encoder (~15-20 GB/s!) */
    const __m256i shuf = _mm256_setr_epi8(
        1, 0, 2, 1,  4, 3, 5, 4,  7, 6, 8, 7,  10, 9, 11, 10,
        1, 0, 2, 1,  4, 3, 5, 4,  7, 6, 8, 7,  10, 9, 11, 10
    );
    const __m256i t0_mask = _mm256_set1_epi32(0x0fc0fc00);
    const __m256i t1_mul  = _mm256_set1_epi32(0x04000040);
    const __m256i t2_mask = _mm256_set1_epi32(0x003f03f0);
    const __m256i t3_mul  = _mm256_set1_epi32(0x01000010);
    const __m256i v51     = _mm256_set1_epi8(51);
    const __m256i v26     = _mm256_set1_epi8(26);
    const __m256i v13     = _mm256_set1_epi8(13);
    const __m256i lut = is_url
        ? _mm256_setr_epi8(
            'a'-26, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52,
            '0'-52, '0'-52, '0'-52, '-'-62, '_'-63, 'A', 0, 0,
            'a'-26, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52,
            '0'-52, '0'-52, '0'-52, '-'-62, '_'-63, 'A', 0, 0)
        : _mm256_setr_epi8(
            'a'-26, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52,
            '0'-52, '0'-52, '0'-52, '+'-62, '/'-63, 'A', 0, 0,
            'a'-26, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52, '0'-52,
            '0'-52, '0'-52, '0'-52, '+'-62, '/'-63, 'A', 0, 0);
    size_t i = 0, o = 0;
    /* Safe loop: reads 16B at in+i and 16B at in+i+12 => needs i+28 <= len */
    while (i + 28 <= len) {
        __m128i lo = _mm_loadu_si128((const __m128i *)(in + i));
        __m128i hi = _mm_loadu_si128((const __m128i *)(in + i + 12));
        __m256i v = _mm256_set_m128i(hi, lo);
        v = _mm256_shuffle_epi8(v, shuf);
        __m256i t0 = _mm256_and_si256(v, t0_mask);
        __m256i t1 = _mm256_mulhi_epu16(t0, t1_mul);
        __m256i t2 = _mm256_and_si256(v, t2_mask);
        __m256i t3 = _mm256_mullo_epi16(t2, t3_mul);
        __m256i idx = _mm256_or_si256(t1, t3);
        __m256i res = _mm256_subs_epu8(idx, v51);
        __m256i less = _mm256_cmpgt_epi8(v26, idx);
        res = _mm256_or_si256(res, _mm256_and_si256(less, v13));
        __m256i enc = _mm256_add_epi8(idx, _mm256_shuffle_epi8(lut, res));
        _mm256_storeu_si256((__m256i *)(out + o), enc);
        i += 24;
        o += 32;
    }
    return i;
}

__attribute__((target("avx2")))
static size_t grace_b64_decode_avx2(const char *s, size_t n, uint8_t *dst, int64_t *out_len) {
    /* Muła & Lemire AVX2 32->24 byte Base64 decoder (~15 GB/s!) */
    const __m256i lo_lut = _mm256_setr_epi8(
        0x14, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x18, 0x0A, 0x08, 0x08, 0x08, 0x09,
        0x14, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x1C, 0x18, 0x0A, 0x08, 0x08, 0x08, 0x09
    );
    const __m256i hi_lut = _mm256_setr_epi8(
        0x00, 0x00, 0x03, 0x04, 0x08, 0x10, 0x08, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x03, 0x04, 0x08, 0x10, 0x08, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    );
    const __m256i roll_lut = _mm256_setr_epi8(
        0, 0, 19, 4, -65, -65, -71, -71, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 19, 4, -65, -65, -71, -71, 0, 0, 0, 0, 0, 0, 0, 0
    );
    const __m256i mask_0f   = _mm256_set1_epi8(0x0F);
    const __m256i v_slash   = _mm256_set1_epi8('/');
    const __m256i v_neg3    = _mm256_set1_epi8(-3);
    const __m256i v_zero    = _mm256_setzero_si256();
    const __m256i mul_64_1  = _mm256_set1_epi32(0x01400140);
    const __m256i mul_4096  = _mm256_set1_epi32(0x00011000);
    const __m256i pack_shuf = _mm256_setr_epi8(
        2, 1, 0,  6, 5, 4,  10, 9, 8,  14, 13, 12,  -1, -1, -1, -1,
        2, 1, 0,  6, 5, 4,  10, 9, 8,  14, 13, 12,  -1, -1, -1, -1
    );
    size_t i = 0;
    int64_t o = 0;
    while (i + 36 <= n) {
        __m256i v = _mm256_loadu_si256((const __m256i *)(s + i));
        __m256i lo = _mm256_and_si256(v, mask_0f);
        __m256i hi = _mm256_and_si256(_mm256_srli_epi32(v, 4), mask_0f);
        __m256i valid = _mm256_and_si256(_mm256_shuffle_epi8(lo_lut, lo), _mm256_shuffle_epi8(hi_lut, hi));
        if (__builtin_expect(_mm256_movemask_epi8(_mm256_cmpeq_epi8(valid, v_zero)) != 0, 0)) {
            break;
        }
        __m256i eq2f = _mm256_cmpeq_epi8(v, v_slash);
        __m256i idx = _mm256_add_epi8(v, _mm256_shuffle_epi8(roll_lut, hi));
        idx = _mm256_add_epi8(idx, _mm256_and_si256(eq2f, v_neg3));
        __m256i merged = _mm256_maddubs_epi16(idx, mul_64_1);
        merged = _mm256_madd_epi16(merged, mul_4096);
        __m256i packed = _mm256_shuffle_epi8(merged, pack_shuf);
        _mm_storeu_si128((__m128i *)(dst + o), _mm256_castsi256_si128(packed));
        _mm_storeu_si128((__m128i *)(dst + o + 12), _mm256_extracti128_si256(packed, 1));
        i += 32;
        o += 24;
    }
    *out_len = o;
    return i;
}
#endif

static char *grace_b64_encode_raw(const uint8_t *in, size_t len, const char *tbl, int pad) {
    size_t cap = ((len + 2) / 3) * 4 + 1;
    char *out = (char *)malloc(cap);
    if (!out) grace_trap("oom", "failed to allocate Base64 output");
    grace_hint_hugepage(out, cap);
    size_t i = 0, o = 0;
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (len >= 32 && grace_has_avx2()) {
        i = grace_b64_encode_avx2(in, len, out, tbl[62] == '-');
        o = (i / 3) * 4;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    /* ARM64 NEON 48->64 byte Base64 encoder using vld3q_u8 + vqtbl4q_u8 + vst4q_u8 (~25-30 GB/s!) */
    if (len >= 48) {
        uint8x16x4_t b64_tbl = {{
            vld1q_u8((const uint8_t *)(tbl + 0)),
            vld1q_u8((const uint8_t *)(tbl + 16)),
            vld1q_u8((const uint8_t *)(tbl + 32)),
            vld1q_u8((const uint8_t *)(tbl + 48))
        }};
        const uint8x16_t mask3f = vdupq_n_u8(0x3Fu);
        while (i + 48 <= len) {
            uint8x16x3_t in3 = vld3q_u8(in + i);
            uint8x16_t i0 = vshrq_n_u8(in3.val[0], 2);
            uint8x16_t i1 = vandq_u8(vorrq_u8(vshlq_n_u8(in3.val[0], 4), vshrq_n_u8(in3.val[1], 4)), mask3f);
            uint8x16_t i2 = vandq_u8(vorrq_u8(vshlq_n_u8(in3.val[1], 2), vshrq_n_u8(in3.val[2], 6)), mask3f);
            uint8x16_t i3 = vandq_u8(in3.val[2], mask3f);
            uint8x16x4_t res = {{
                vqtbl4q_u8(b64_tbl, i0),
                vqtbl4q_u8(b64_tbl, i1),
                vqtbl4q_u8(b64_tbl, i2),
                vqtbl4q_u8(b64_tbl, i3)
            }};
            vst4q_u8((uint8_t *)(out + o), res);
            i += 48;
            o += 64;
        }
    }
#endif
    while (i + 3 <= len) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8) | (uint32_t)in[i+2];
        out[o]   = tbl[(v >> 18) & 63u];
        out[o+1] = tbl[(v >> 12) & 63u];
        out[o+2] = tbl[(v >> 6)  & 63u];
        out[o+3] = tbl[v & 63u];
        i += 3; o += 4;
    }
    size_t rem = len - i;
    if (rem == 1) {
        uint32_t v = (uint32_t)in[i] << 16;
        out[o++] = tbl[(v >> 18) & 63u];
        out[o++] = tbl[(v >> 12) & 63u];
        if (pad) { out[o++] = '='; out[o++] = '='; }
    } else if (rem == 2) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8);
        out[o++] = tbl[(v >> 18) & 63u];
        out[o++] = tbl[(v >> 12) & 63u];
        out[o++] = tbl[(v >> 6)  & 63u];
        if (pad) out[o++] = '=';
    }
    out[o] = '\0';
    return out;
}

static const char B64_STD[65] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static const char B64_URL[65] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

char *grace_enc_base64_encode_bytes(GraceBytes *b) {
    return grace_b64_encode_raw(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, B64_STD, 1);
}

char *grace_enc_base64_encode_str(const char *s) {
    if (!s) s = "";
    return grace_b64_encode_raw((const uint8_t *)s, strlen(s), B64_STD, 1);
}

char *grace_enc_base64url_encode_bytes(GraceBytes *b) {
    return grace_b64_encode_raw(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, B64_URL, 0);
}

GraceBytes *grace_enc_base64_decode(const char *s) {
    static const int8_t LUT[256] = {
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,62,-1,62,-1,63,52,53,54,55,56,57,58,59,60,61,-1,-1,-1,-2,-1,-1,
        -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,-1,-1,-1,-1,63,
        -1,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1
    };
    if (!s) return grace_bytes_new();
    size_t n = strlen(s);
    if (n == 0) return grace_bytes_new();
    GraceBytes *out = grace_bytes_with_capacity((int64_t)((n / 4) * 3 + 16));
    size_t i = 0;
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (n >= 36 && grace_has_avx2()) {
        int64_t olen = 0;
        i = grace_b64_decode_avx2(s, n, out->data, &olen);
        out->len = olen;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    /* ARM64 NEON 64->48 byte Base64 decoder with exact 256-byte validation via disjoint vqtbl4q_u8.
     * Bit 6 (0x40) is set iff byte is valid Base64 (std or URL-safe); bits 0..5 hold exact 6-bit value. */
    if (n >= 64) {
        static const uint8_t DEC_LO[64] = {
            /* 0x20..0x2F: '+'=0x2B(62), '-'=0x2D(62), '/'=0x2F(63) */
            0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x7E,0x00,0x7E,0x00,0x7F,
            /* 0x30..0x3F: '0'..'9'(52..61), '='=0x3D(0 -> scalar pad) */
            0x74,0x75,0x76,0x77,0x78,0x79,0x7A,0x7B,0x7C,0x7D,0x00,0x00,0x00,0x00,0x00,0x00,
            /* 0x40..0x4F: 'A'..'O'(0..14) */
            0x00,0x40,0x41,0x42,0x43,0x44,0x45,0x46,0x47,0x48,0x49,0x4A,0x4B,0x4C,0x4D,0x4E,
            /* 0x50..0x5F: 'P'..'Z'(15..25), '_'=0x5F(63) */
            0x4F,0x50,0x51,0x52,0x53,0x54,0x55,0x56,0x57,0x58,0x59,0x00,0x00,0x00,0x00,0x7F
        };
        static const uint8_t DEC_HI[64] = {
            /* 0x60..0x6F: 'a'..'o'(26..40) */
            0x00,0x5A,0x5B,0x5C,0x5D,0x5E,0x5F,0x60,0x61,0x62,0x63,0x64,0x65,0x66,0x67,0x68,
            /* 0x70..0x7F: 'p'..'z'(41..51) */
            0x69,0x6A,0x6B,0x6C,0x6D,0x6E,0x6F,0x70,0x71,0x72,0x73,0x00,0x00,0x00,0x00,0x00,
            /* 0x80..0x9F: all invalid */
            0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
            0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
        };
        uint8x16x4_t t_lo = {{
            vld1q_u8(DEC_LO + 0), vld1q_u8(DEC_LO + 16), vld1q_u8(DEC_LO + 32), vld1q_u8(DEC_LO + 48)
        }};
        uint8x16x4_t t_hi = {{
            vld1q_u8(DEC_HI + 0), vld1q_u8(DEC_HI + 16), vld1q_u8(DEC_HI + 32), vld1q_u8(DEC_HI + 48)
        }};
        const uint8x16_t v20 = vdupq_n_u8(0x20u);
        const uint8x16_t v60 = vdupq_n_u8(0x60u);
        const uint8x16_t mask3f = vdupq_n_u8(0x3Fu);
        while (i + 64 <= n) {
            uint8x16x4_t c4 = vld4q_u8((const uint8_t *)(s + i));
            uint8x16_t m0 = vorrq_u8(vqtbl4q_u8(t_lo, vsubq_u8(c4.val[0], v20)), vqtbl4q_u8(t_hi, vsubq_u8(c4.val[0], v60)));
            uint8x16_t m1 = vorrq_u8(vqtbl4q_u8(t_lo, vsubq_u8(c4.val[1], v20)), vqtbl4q_u8(t_hi, vsubq_u8(c4.val[1], v60)));
            uint8x16_t m2 = vorrq_u8(vqtbl4q_u8(t_lo, vsubq_u8(c4.val[2], v20)), vqtbl4q_u8(t_hi, vsubq_u8(c4.val[2], v60)));
            uint8x16_t m3 = vorrq_u8(vqtbl4q_u8(t_lo, vsubq_u8(c4.val[3], v20)), vqtbl4q_u8(t_hi, vsubq_u8(c4.val[3], v60)));
            uint8x16_t ok = vandq_u8(vandq_u8(m0, m1), vandq_u8(m2, m3));
            if (__builtin_expect((vminvq_u8(ok) & 0x40u) == 0, 0)) break;
            uint8x16_t d0 = vandq_u8(m0, mask3f);
            uint8x16_t d1 = vandq_u8(m1, mask3f);
            uint8x16_t d2 = vandq_u8(m2, mask3f);
            uint8x16_t d3 = vandq_u8(m3, mask3f);
            uint8x16x3_t out3 = {{
                vorrq_u8(vshlq_n_u8(d0, 2), vshrq_n_u8(d1, 4)),
                vorrq_u8(vshlq_n_u8(d1, 4), vshrq_n_u8(d2, 2)),
                vorrq_u8(vshlq_n_u8(d2, 6), d3)
            }};
            vst3q_u8(out->data + out->len, out3);
            i += 64;
            out->len += 48;
        }
    }
#endif
    uint32_t acc = 0;
    int bits = 0;
    for (; i < n; i++) {
        int8_t v = LUT[(uint8_t)s[i]];
        if (v == -2) break;
        if (v < 0) { out->len = 0; return out; }
        acc = (acc << 6) | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out->data[out->len++] = (uint8_t)((acc >> bits) & 0xFFu);
        }
    }
    return out;
}
